//go:build !windows

package libbox

import (
	"context"
	"fmt"
	"net"
	"net/netip"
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
}
