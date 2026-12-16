//go:build with_gvisor && !windows

package libbox

import (
	"context"
	"encoding/binary"
	"fmt"
	"math"
	"net/netip"
	"testing"
	"time"

	"github.com/kafeifei/xdial/core/engine"
	M "github.com/sagernet/sing/common/metadata"
	N "github.com/sagernet/sing/common/network"
	"github.com/sagernet/sing/protocol/socks"
	"gvisor.dev/gvisor/pkg/tcpip"
	"gvisor.dev/gvisor/pkg/tcpip/checksum"
	"gvisor.dev/gvisor/pkg/tcpip/header"
	"sslcon/proto"
	"sslcon/session"
)

func waitForTunnelUDPPacket(
	t *testing.T,
	sess *session.ConnSession,
	wantIP string,
	wantPort uint16,
	timeout time.Duration,
) (srcPort uint16, payload []byte) {
	t.Helper()
	deadline := time.After(timeout)
	for {
		select {
		case pl := <-sess.PayloadOutTLS:
			if pl == nil || pl.Type != 0x00 || len(pl.Data) < header.IPv4MinimumSize {
				continue
			}
			ip := header.IPv4(pl.Data)
			if ip.Protocol() != uint8(header.UDPProtocolNumber) {
				continue
			}
			if ip.DestinationAddress() != tcpip.AddrFromSlice(parseIP4(t, wantIP)) {
				continue
			}
			udpHdr := header.UDP(ip.Payload())
			if udpHdr.DestinationPort() != wantPort {
				continue
			}
			return udpHdr.SourcePort(), append([]byte(nil), udpHdr.Payload()...)
		case <-deadline:
			t.Fatalf("timed out waiting for tunnel UDP to %s:%d", wantIP, wantPort)
		}
	}
}

func buildInboundTunnelUDPPacket(srcIP, dstIP netip.Addr, srcPort, dstPort uint16, payload []byte) []byte {
	udpLen := header.UDPMinimumSize + len(payload)
	totalLen := header.IPv4MinimumSize + udpLen
	pkt := make([]byte, totalLen)

	ipHdr := header.IPv4(pkt[:header.IPv4MinimumSize])
	s4 := srcIP.As4()
	d4 := dstIP.As4()
	ipHdr.Encode(&header.IPv4Fields{
		TotalLength: uint16(totalLen),
		TTL:         64,
		Protocol:    uint8(header.UDPProtocolNumber),
		SrcAddr:     tcpip.AddrFrom4(s4),
		DstAddr:     tcpip.AddrFrom4(d4),
	})
	ipHdr.SetChecksum(^ipHdr.CalculateChecksum())

	udpHdr := header.UDP(pkt[header.IPv4MinimumSize:])
	copy(udpHdr[header.UDPMinimumSize:], payload)
	udpHdr.Encode(&header.UDPFields{
		SrcPort: srcPort,
		DstPort: dstPort,
		Length:  uint16(udpLen),
	})
	xsum := udpHdr.CalculateChecksum(checksum.Combine(
		header.PseudoHeaderChecksum(header.UDPProtocolNumber, tcpip.AddrFrom4(s4), tcpip.AddrFrom4(d4), uint16(udpLen)),
		checksum.Checksum(payload, 0),
	))
	if xsum != math.MaxUint16 {
		xsum = ^xsum
	}
	udpHdr.SetChecksum(xsum)
	return pkt
}

func localPortMarkerDestination(localPort uint16) M.Socksaddr {
	raw := []byte{0x00, 0x58, 0x44, 0x02, 1 << 3, 0, 0}
	binary.BigEndian.PutUint16(raw[5:7], localPort)
	return M.Socksaddr{Fqdn: string(raw)}
}

// Observe each destination on the actual VPNBridge tunnel output and confirm
// Endpoint-Independent Mapping (one shared source port per UDP association).
func TestTransparentSOCKSUDPMultipleDestinationsOnVPNBridge(t *testing.T) {
	bridge, err := engine.NewVPNBridge("10.0.0.2", 1400)
	if err != nil {
		t.Fatal(err)
	}
	session := newFakeConnSession()
	bridge.Start(session)
	defer func() {
		close(session.CloseChan)
		bridge.Close()
	}()
	port := freeFlowCorrectionPort(t)
	config := fmt.Sprintf(`{
		"log":{"disabled":true},
		"inbounds":[{"type":"socks","tag":"flow","listen":"127.0.0.1","listen_port":%d,"xdial_flow_metadata":true}],
		"outbounds":[{"type":"vpn","tag":"vpn"}],"route":{"final":"vpn"}
	}`, port)
	_, _, stop := startBoxOffline(t, []byte(config), bridge)
	defer stop()
	client := socks.NewClient(N.SystemDialer, M.ParseSocksaddrHostPort("127.0.0.1", uint16(port)), socks.Version5, "", "")
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	conn, err := client.ListenPacket(ctx, M.ParseSocksaddr("192.0.2.10:3479"))
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	deadline, _ := ctx.Deadline()
	if err := conn.SetDeadline(deadline); err != nil {
		t.Fatal(err)
	}
	var sharedPort uint16
	for i, ip := range []string{"192.0.2.10", "192.0.2.20", "192.0.2.10", "192.0.2.20"} {
		if _, err := conn.WriteTo([]byte{byte(i)}, M.ParseSocksaddrHostPort(ip, 3479)); err != nil {
			t.Fatal(err)
		}
		gotPort, _ := waitForTunnelUDPPacket(t, session, ip, 3479, 3*time.Second)
		if sharedPort == 0 {
			sharedPort = gotPort
		} else if gotPort != sharedPort {
			t.Fatalf("destination %s observed source port %d, want shared EIM port %d", ip, gotPort, sharedPort)
		}
	}

	// Unsolicited packets from an uncontacted third-party peer or an uncontacted
	// port on a contacted peer must be dropped, while replies from both contacted
	// peers still arrive normally over the shared EIM source port.
	session.PayloadIn <- &proto.Payload{
		Type: 0x00,
		Data: buildInboundTunnelUDPPacket(
			netip.MustParseAddr("192.0.2.30"),
			netip.MustParseAddr("10.0.0.2"),
			3479,
			sharedPort,
			[]byte("unsolicited-third-party"),
		),
	}
	session.PayloadIn <- &proto.Payload{
		Type: 0x00,
		Data: buildInboundTunnelUDPPacket(
			netip.MustParseAddr("192.0.2.10"),
			netip.MustParseAddr("10.0.0.2"),
			9999,
			sharedPort,
			[]byte("uncontacted-port"),
		),
	}
	session.PayloadIn <- &proto.Payload{
		Type: 0x00,
		Data: buildInboundTunnelUDPPacket(
			netip.MustParseAddr("192.0.2.10"),
			netip.MustParseAddr("10.0.0.2"),
			3479,
			sharedPort,
			[]byte("reply-a"),
		),
	}
	session.PayloadIn <- &proto.Payload{
		Type: 0x00,
		Data: buildInboundTunnelUDPPacket(
			netip.MustParseAddr("192.0.2.20"),
			netip.MustParseAddr("10.0.0.2"),
			3479,
			sharedPort,
			[]byte("reply-b"),
		),
	}
	wantReplies := map[string]string{
		"192.0.2.10:3479": "reply-a",
		"192.0.2.20:3479": "reply-b",
	}
	gotReplies := make(map[string]string, len(wantReplies))
	buf := make([]byte, 64)
	for len(gotReplies) < len(wantReplies) {
		n, from, err := conn.ReadFrom(buf)
		if err != nil {
			t.Fatalf("ReadFrom contacted VPN peer (%d/%d): %v", len(gotReplies), len(wantReplies), err)
		}
		got := string(buf[:n])
		want, ok := wantReplies[from.String()]
		if !ok {
			t.Fatalf("received unexpected packet %q from uncontacted peer %v", got, from)
		}
		if got != want {
			t.Fatalf("peer %v sent %q, want %q", from, got, want)
		}
		gotReplies[from.String()] = got
	}
	if err := conn.SetReadDeadline(time.Now().Add(150 * time.Millisecond)); err != nil {
		t.Fatal(err)
	}
	if n, from, err := conn.ReadFrom(buf); err == nil {
		t.Fatalf("unexpected extra packet %q from %v after contacted replies", buf[:n], from)
	}
}

// Verify macOS Transparent Proxy SOCKS5 local-port marker preserves fixed UDP
// source ports (such as Screen Sharing High Performance 5900/5901) across
// sing-box -> vpnOutbound -> VPNBridge, and gracefully falls back on collision.
func TestTransparentSOCKSUDPPreservesLocalPortOnVPNBridge(t *testing.T) {
	vpnIP := netip.MustParseAddr("10.235.150.98")
	peerIP := netip.MustParseAddr("10.10.20.30")

	bridge, err := engine.NewVPNBridge(vpnIP.String(), 1400)
	if err != nil {
		t.Fatal(err)
	}
	sess := newFakeConnSession()
	bridge.Start(sess)
	defer func() {
		close(sess.CloseChan)
		bridge.Close()
	}()
	port := freeFlowCorrectionPort(t)
	config := fmt.Sprintf(`{
		"log":{"disabled":true},
		"inbounds":[{"type":"socks","tag":"flow","listen":"127.0.0.1","listen_port":%d,"xdial_flow_metadata":true}],
		"outbounds":[{"type":"vpn","tag":"vpn"}],"route":{"final":"vpn"}
	}`, port)
	_, _, stop := startBoxOffline(t, []byte(config), bridge)
	defer stop()

	client := socks.NewClient(N.SystemDialer, M.ParseSocksaddrHostPort("127.0.0.1", uint16(port)), socks.Version5, "", "")
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	deadline, _ := ctx.Deadline()

	conn1, err := client.ListenPacket(ctx, localPortMarkerDestination(5901))
	if err != nil {
		t.Fatal(err)
	}
	defer conn1.Close()
	if err := conn1.SetDeadline(deadline); err != nil {
		t.Fatal(err)
	}
	// First datagram carries the association marker; second is the real app datagram.
	if _, err := conn1.WriteTo([]byte{0}, localPortMarkerDestination(5901)); err != nil {
		t.Fatal(err)
	}
	if _, err := conn1.WriteTo([]byte("vrtcp"), M.SocksaddrFrom(peerIP, 5901)); err != nil {
		t.Fatal(err)
	}
	srcPort, payload := waitForTunnelUDPPacket(t, sess, peerIP.String(), 5901, 3*time.Second)
	if srcPort != 5901 || string(payload) != "vrtcp" {
		t.Fatalf("first association egress = port %d payload %q, want 5901 / vrtcp", srcPort, payload)
	}

	// Peer replies strictly to 10.235.150.98:5901.
	sess.PayloadIn <- &proto.Payload{
		Type: 0x00,
		Data: buildInboundTunnelUDPPacket(peerIP, vpnIP, 5901, 5901, []byte("hevc-rtp")),
	}
	buf := make([]byte, 64)
	n, from, err := conn1.ReadFrom(buf)
	if err != nil {
		t.Fatalf("ReadFrom peer reply: %v", err)
	}
	if string(buf[:n]) != "hevc-rtp" || from.String() != "10.10.20.30:5901" {
		t.Fatalf("got %q from %v, want hevc-rtp from 10.10.20.30:5901", buf[:n], from)
	}

	// Second association requesting the same busy port 5901 must fall back to an ephemeral port.
	conn2, err := client.ListenPacket(ctx, localPortMarkerDestination(5901))
	if err != nil {
		t.Fatal(err)
	}
	defer conn2.Close()
	if err := conn2.SetDeadline(deadline); err != nil {
		t.Fatal(err)
	}
	if _, err := conn2.WriteTo([]byte{0}, localPortMarkerDestination(5901)); err != nil {
		t.Fatal(err)
	}
	if _, err := conn2.WriteTo([]byte("second"), M.SocksaddrFrom(peerIP, 5902)); err != nil {
		t.Fatal(err)
	}
	srcPort2, payload2 := waitForTunnelUDPPacket(t, sess, peerIP.String(), 5902, 3*time.Second)
	if srcPort2 == 0 || srcPort2 == 5901 || string(payload2) != "second" {
		t.Fatalf("collision fallback egress = port %d payload %q, want ephemeral non-5901 / second", srcPort2, payload2)
	}
}
