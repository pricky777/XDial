//go:build !windows

package libbox

import (
	"bufio"
	"bytes"
	"context"
	"encoding/binary"
	"fmt"
	"net"
	"net/netip"
	"strings"
	"testing"
	"time"

	box "github.com/sagernet/sing-box"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/adapter/certificate"
	"github.com/sagernet/sing-box/adapter/endpoint"
	"github.com/sagernet/sing-box/adapter/inbound"
	"github.com/sagernet/sing-box/adapter/outbound"
	boxservice "github.com/sagernet/sing-box/adapter/service"
	"github.com/sagernet/sing-box/dns"
	"github.com/sagernet/sing-box/dns/transport/local"
	"github.com/sagernet/sing-box/log"
	"github.com/sagernet/sing-box/option"
	"github.com/sagernet/sing-box/protocol/socks"
	"github.com/sagernet/sing/common/json"
	M "github.com/sagernet/sing/common/metadata"
	N "github.com/sagernet/sing/common/network"
	socksclient "github.com/sagernet/sing/protocol/socks"
	"github.com/sagernet/sing/protocol/socks/socks5"
)

type routedInterfaceDialCapture struct {
	network        string
	destination    M.Socksaddr
	boundInterface string
	domain         string
}

type routedInterfaceCaptureOutbound struct {
	outbound.Adapter
	captures chan<- routedInterfaceDialCapture
}

func (o *routedInterfaceCaptureOutbound) DialContext(
	ctx context.Context,
	network string,
	destination M.Socksaddr,
) (net.Conn, error) {
	metadata := adapter.ContextFrom(ctx)
	var boundInterface, domain string
	if metadata != nil {
		boundInterface = metadata.XDialBoundInterface
		domain = metadata.Domain
	}
	o.captures <- routedInterfaceDialCapture{
		network:        network,
		destination:    destination,
		boundInterface: boundInterface,
		domain:         domain,
	}
	client, server := net.Pipe()
	_ = server.Close()
	return client, nil
}

func (o *routedInterfaceCaptureOutbound) ListenPacket(
	context.Context,
	M.Socksaddr,
) (net.PacketConn, error) {
	return nil, net.ErrClosed
}

// Verifies the Go side of the standalone Tailscale.app regression: an unbound
// TCP flow to a Tailnet host (100.68.10.114:22) routed by macOS to utun12
// arrives over the loopback SOCKS5 inbound in the 0x00 0x58 0x44 0x02 envelope
// and reaches the Direct outbound with destination 100.68.10.114:22 and
// XDialBoundInterface == "utun12".
func TestTransparentSOCKSTCPCarriesRoutedUtunInterfaceToDirect(t *testing.T) {
	ingressPort := freeFlowCorrectionPort(t)
	captures := make(chan routedInterfaceDialCapture, 2)

	inbounds := inbound.NewRegistry()
	socks.RegisterInbound(inbounds)
	outbounds := outbound.NewRegistry()
	outbound.Register[option.DirectOutboundOptions](
		outbounds,
		"direct",
		func(_ context.Context, _ adapter.Router, _ log.ContextLogger, tag string, _ option.DirectOutboundOptions) (adapter.Outbound, error) {
			return &routedInterfaceCaptureOutbound{
				Adapter:  outbound.NewAdapterWithDialerOptions("direct", tag, []string{N.NetworkTCP}, option.DialerOptions{}),
				captures: captures,
			}, nil
		},
	)

	transports := dns.NewTransportRegistry()
	local.RegisterTransport(transports)

	ctx := box.Context(
		context.Background(),
		inbounds,
		outbounds,
		endpoint.NewRegistry(),
		transports,
		boxservice.NewRegistry(),
		certificate.NewRegistry(),
	)
	config := fmt.Sprintf(`{
		"log": {"disabled": true},
		"inbounds": [{
			"type": "socks",
			"tag": "flow",
			"listen": "127.0.0.1",
			"listen_port": %d,
			"xdial_flow_metadata": true,
			"users": [{"username": "test-app", "password": "fixture"}]
		}],
		"outbounds": [{"type": "direct", "tag": "direct"}],
		"route": {"final": "direct"}
	}`, ingressPort)

	options, err := json.UnmarshalExtendedContext[option.Options](ctx, []byte(config))
	if err != nil {
		t.Fatalf("parse config: %v", err)
	}
	instance, err := box.New(box.Options{Options: options, Context: ctx})
	if err != nil {
		t.Fatalf("construct sing-box: %v", err)
	}
	if err := instance.Start(); err != nil {
		instance.Close()
		t.Fatalf("start sing-box: %v", err)
	}
	t.Cleanup(func() { instance.Close() })

	client := socksclient.NewClient(
		N.SystemDialer,
		M.ParseSocksaddrHostPort("127.0.0.1", uint16(ingressPort)),
		socksclient.Version5,
		"test-app",
		"fixture",
	)

	tailnetPeer := netip.MustParseAddr("100.68.10.114")
	// Exact wire format emitted by TransparentProxyFlowMetadata.encodeBoundFlow
	// for FlowSystemInterface(isBound: false, interfaceName: "utun12") without hostname:
	// magic (00 58 44 02) | flags (hasEndpoint|hasBoundInterface = 0x05) |
	// family (IPv4 = 0x01) | IPv4 bytes | ifname len | ifname bytes.
	envelope := []byte{0x00, 0x58, 0x44, 0x02, 0x05, 0x01}
	envelope = append(envelope, tailnetPeer.AsSlice()...)
	envelope = append(envelope, byte(len("utun12")))
	envelope = append(envelope, "utun12"...)

	dialCtx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	conn, err := client.DialContext(dialCtx, N.NetworkTCP, M.Socksaddr{
		Fqdn: string(envelope),
		Port: 22,
	})
	if err != nil {
		t.Fatalf("dial routed Tailnet flow through SOCKS5: %v", err)
	}
	_ = conn.Close()

	select {
	case got := <-captures:
		wantDest := M.SocksaddrFrom(tailnetPeer, 22)
		if got.network != N.NetworkTCP || got.destination != wantDest || got.boundInterface != "utun12" || got.domain != "" {
			t.Fatalf("unexpected direct dial capture: %+v (want dest=%s boundInterface=utun12)", got, wantDest)
		}
	case <-dialCtx.Done():
		t.Fatal("timed out waiting for direct dial capture")
	}

	t.Run("extended metadata retains the domain and IPv6 endpoint", func(t *testing.T) {
		const (
			port          = 443
			interfaceName = "utun12345678901"
		)
		label := strings.Repeat("a", 63)
		hostname := strings.Join([]string{label, label, label, strings.Repeat("b", 61)}, ".")
		address := netip.MustParseAddr("fd7a:115c:a1e0::53")
		marker := []byte{0x00, 0x58, 0x44, 0x02}
		envelope := append(bytes.Clone(marker), 0x07, 0x04)
		envelope = append(envelope, address.AsSlice()...)
		envelope = append(envelope, byte(len(hostname)))
		envelope = append(envelope, hostname...)
		envelope = append(envelope, byte(len(interfaceName)))
		envelope = append(envelope, interfaceName...)
		if len(envelope) != 292 {
			t.Fatalf("expected a maximum-length envelope, got %d bytes", len(envelope))
		}

		conn, err := net.DialTimeout("tcp", fmt.Sprintf("127.0.0.1:%d", ingressPort), 5*time.Second)
		if err != nil {
			t.Fatal(err)
		}
		defer conn.Close()
		if err := conn.SetDeadline(time.Now().Add(5 * time.Second)); err != nil {
			t.Fatal(err)
		}
		reader := bufio.NewReader(conn)
		if err := socks5.WriteAuthRequest(conn, socks5.AuthRequest{Methods: []byte{socks5.AuthTypeUsernamePassword}}); err != nil {
			t.Fatal(err)
		}
		if response, err := socks5.ReadAuthResponse(reader); err != nil || response.Method != socks5.AuthTypeUsernamePassword {
			t.Fatalf("SOCKS5 greeting: %+v, %v", response, err)
		}
		if err := socks5.WriteUsernamePasswordAuthRequest(conn, socks5.UsernamePasswordAuthRequest{Username: "test-app", Password: "fixture"}); err != nil {
			t.Fatal(err)
		}
		if response, err := socks5.ReadUsernamePasswordAuthResponse(reader); err != nil || response.Status != socks5.UsernamePasswordStatusSuccess {
			t.Fatalf("SOCKS5 authentication: %+v, %v", response, err)
		}
		var request bytes.Buffer
		if err := socks5.WriteRequest(&request, socks5.Request{Command: socks5.CommandConnect, Destination: M.Socksaddr{Fqdn: string(marker), Port: port}}); err != nil {
			t.Fatal(err)
		}
		request.Write(binary.BigEndian.AppendUint16(nil, uint16(len(envelope))))
		request.Write(envelope)
		if _, err := request.WriteTo(conn); err != nil {
			t.Fatal(err)
		}
		if response, err := socks5.ReadResponse(reader); err != nil || response.ReplyCode != socks5.ReplyCodeSuccess {
			t.Fatalf("SOCKS5 CONNECT with extended metadata: %+v, %v", response, err)
		}
		select {
		case got := <-captures:
			wantDest := M.SocksaddrFrom(address, port)
			if got.network != N.NetworkTCP || got.destination != wantDest || got.boundInterface != interfaceName || got.domain != hostname {
				t.Fatalf("unexpected direct dial capture: %+v (want dest=%s boundInterface=%s domain=%s)", got, wantDest, interfaceName, hostname)
			}
		case <-time.After(5 * time.Second):
			t.Fatal("timed out waiting for direct dial capture")
		}
	})
}
