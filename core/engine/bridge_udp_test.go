package engine

import (
	"bytes"
	"math"
	"net"
	"net/netip"
	"testing"
	"time"

	"sslcon/proto"
	"sslcon/session"

	"go.uber.org/atomic"
	"gvisor.dev/gvisor/pkg/tcpip"
	"gvisor.dev/gvisor/pkg/tcpip/checksum"
	"gvisor.dev/gvisor/pkg/tcpip/header"
)

func buildTestIPv4UDPPacket(srcIP, dstIP netip.Addr, srcPort, dstPort uint16, payload []byte) []byte {
	udpLen := header.UDPMinimumSize + len(payload)
	totalLen := header.IPv4MinimumSize + udpLen
	buf := make([]byte, totalLen)

	ipHdr := header.IPv4(buf[:header.IPv4MinimumSize])
	src4 := srcIP.As4()
	dst4 := dstIP.As4()
	ipHdr.Encode(&header.IPv4Fields{
		TotalLength: uint16(totalLen),
		TTL:         64,
		Protocol:    uint8(header.UDPProtocolNumber),
		SrcAddr:     tcpip.AddrFrom4(src4),
		DstAddr:     tcpip.AddrFrom4(dst4),
	})
	ipHdr.SetChecksum(^ipHdr.CalculateChecksum())

	udpHdr := header.UDP(buf[header.IPv4MinimumSize:])
	copy(udpHdr[header.UDPMinimumSize:], payload)
	udpHdr.Encode(&header.UDPFields{
		SrcPort: srcPort,
		DstPort: dstPort,
		Length:  uint16(udpLen),
	})
	xsum := udpHdr.CalculateChecksum(checksum.Combine(
		header.PseudoHeaderChecksum(header.UDPProtocolNumber, tcpip.AddrFrom4(src4), tcpip.AddrFrom4(dst4), uint16(udpLen)),
		checksum.Checksum(payload, 0),
	))
	if xsum != math.MaxUint16 {
		xsum = ^xsum
	}
	udpHdr.SetChecksum(xsum)
	return buf
}

func newTestTunnelSession() *session.ConnSession {
	return &session.ConnSession{
		CloseChan:      make(chan struct{}),
		PayloadIn:      make(chan *proto.Payload, 32),
		PayloadOutTLS:  make(chan *proto.Payload, 32),
		PayloadOutDTLS: make(chan *proto.Payload, 32),
		DtlsConnected:  atomic.NewBool(false),
	}
}

func TestVPNBridgeListenUDPPreservesSourcePortAndReceivesReplies(t *testing.T) {
	vpnIP := netip.MustParseAddr("10.235.150.98")
	peerA := netip.MustParseAddr("10.10.20.30")
	peerB := netip.MustParseAddr("10.10.20.31")

	bridge, err := NewVPNBridge(vpnIP.String(), 1400)
	if err != nil {
		t.Fatalf("NewVPNBridge: %v", err)
	}
	defer bridge.Close()

	sess := newTestTunnelSession()
	defer close(sess.CloseChan)
	bridge.Start(sess)

	conn, err := bridge.ListenUDP(&net.UDPAddr{Port: 5901})
	if err != nil {
		t.Fatalf("ListenUDP(5901): %v", err)
	}
	defer conn.Close()

	// net.IPv4 produces a 16-byte 4-in-6 slice; bridgeUDPConn must normalize it.
	if _, err := conn.WriteTo([]byte("rtcp-hello"), &net.UDPAddr{IP: net.IPv4(10, 10, 20, 30), Port: 5901}); err != nil {
		t.Fatalf("WriteTo: %v", err)
	}

	var out *proto.Payload
	select {
	case out = <-sess.PayloadOutTLS:
	case <-time.After(2 * time.Second):
		t.Fatal("timed out waiting for outbound UDP packet")
	}
	ipHdr := header.IPv4(out.Data)
	if ipHdr.TransportProtocol() != header.UDPProtocolNumber {
		t.Fatalf("protocol = %d, want UDP", ipHdr.TransportProtocol())
	}
	udpHdr := header.UDP(ipHdr.Payload())
	if got := udpHdr.SourcePort(); got != 5901 {
		t.Fatalf("outbound src port = %d, want 5901", got)
	}
	if got := udpHdr.DestinationPort(); got != 5901 {
		t.Fatalf("outbound dst port = %d, want 5901", got)
	}
	if !bytes.Equal(udpHdr.Payload(), []byte("rtcp-hello")) {
		t.Fatalf("outbound payload = %q, want rtcp-hello", udpHdr.Payload())
	}

	// Primary peer replies to 10.235.150.98:5901; ListenUDP socket receives it directly.
	sess.PayloadIn <- &proto.Payload{
		Type: 0x00,
		Data: buildTestIPv4UDPPacket(peerA, vpnIP, 5901, 5901, []byte("video-frame")),
	}
	_ = conn.SetReadDeadline(time.Now().Add(2 * time.Second))
	buf := make([]byte, 128)
	n, from, err := conn.ReadFrom(buf)
	if err != nil {
		t.Fatalf("ReadFrom peerA: %v", err)
	}
	if string(buf[:n]) != "video-frame" {
		t.Fatalf("payload = %q, want video-frame", buf[:n])
	}
	if from.String() != "10.10.20.30:5901" {
		t.Fatalf("from = %q, want 10.10.20.30:5901", from.String())
	}

	// Unconnected ListenUDP socket also accepts datagrams from another peer (EIM/Full-Cone).
	sess.PayloadIn <- &proto.Payload{
		Type: 0x00,
		Data: buildTestIPv4UDPPacket(peerB, vpnIP, 6000, 5901, []byte("peer-b")),
	}
	n, from, err = conn.ReadFrom(buf)
	if err != nil {
		t.Fatalf("ReadFrom peerB: %v", err)
	}
	if string(buf[:n]) != "peer-b" {
		t.Fatalf("payload = %q, want peer-b", buf[:n])
	}
	if from.String() != "10.10.20.31:6000" {
		t.Fatalf("from = %q, want 10.10.20.31:6000", from.String())
	}
}

func TestVPNBridgeListenUDPPortConflictAndUnmatchedPortReturnsICMP(t *testing.T) {
	vpnIP := netip.MustParseAddr("10.235.150.98")
	peerIP := netip.MustParseAddr("10.10.20.30")

	// Start a localhost-only UDP listener to verify unmatched tunnel traffic
	// never reaches loopback services.
	loopbackListener, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1), Port: 0})
	if err != nil {
		t.Fatalf("ListenUDP loopback: %v", err)
	}
	defer loopbackListener.Close()
	loopbackPort := uint16(loopbackListener.LocalAddr().(*net.UDPAddr).Port)

	bridge, err := NewVPNBridge(vpnIP.String(), 1400)
	if err != nil {
		t.Fatalf("NewVPNBridge: %v", err)
	}
	defer bridge.Close()

	sess := newTestTunnelSession()
	defer close(sess.CloseChan)
	bridge.Start(sess)

	// 1. Binding an already-occupied port fails so callers can fall back to an ephemeral port.
	first, err := bridge.ListenUDP(&net.UDPAddr{Port: 5900})
	if err != nil {
		t.Fatalf("first ListenUDP(5900): %v", err)
	}
	defer first.Close()
	if dup, err := bridge.ListenUDP(&net.UDPAddr{Port: 5900}); err == nil {
		dup.Close()
		t.Fatal("duplicate ListenUDP(5900) unexpectedly succeeded")
	}

	// 2. Unmatched inbound UDP targeting a port with a localhost listener must be
	// rejected immediately by gVisor with ICMP Port Unreachable and never reach loopback.
	sess.PayloadIn <- &proto.Payload{
		Type: 0x00,
		Data: buildTestIPv4UDPPacket(peerIP, vpnIP, 45678, loopbackPort, []byte("probe-loopback")),
	}
	select {
	case out := <-sess.PayloadOutTLS:
		ipHdr := header.IPv4(out.Data)
		if ipHdr.TransportProtocol() != header.ICMPv4ProtocolNumber {
			t.Fatalf("unmatched port protocol = %d, want ICMPv4", ipHdr.TransportProtocol())
		}
		icmp := header.ICMPv4(ipHdr.Payload())
		if icmp.Type() != header.ICMPv4DstUnreachable || icmp.Code() != header.ICMPv4PortUnreachable {
			t.Fatalf("icmp = (%d,%d), want Port Unreachable", icmp.Type(), icmp.Code())
		}
	case <-time.After(2 * time.Second):
		t.Fatal("timed out waiting for immediate ICMP Port Unreachable")
	}

	_ = loopbackListener.SetReadDeadline(time.Now().Add(100 * time.Millisecond))
	buf := make([]byte, 64)
	if n, _, err := loopbackListener.ReadFromUDP(buf); err == nil {
		t.Fatalf("localhost-only listener unexpectedly received %q from VPN tunnel", buf[:n])
	}
}
