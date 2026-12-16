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
	peerIP := netip.MustParseAddr("10.10.20.30")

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

	// Peer replies to 10.235.150.98:5901; ListenUDP socket must receive it directly.
	sess.PayloadIn <- &proto.Payload{
		Type: 0x00,
		Data: buildTestIPv4UDPPacket(peerIP, vpnIP, 5901, 5901, []byte("video-frame")),
	}
	_ = conn.SetReadDeadline(time.Now().Add(2 * time.Second))
	buf := make([]byte, 128)
	n, from, err := conn.ReadFrom(buf)
	if err != nil {
		t.Fatalf("ReadFrom: %v", err)
	}
	if string(buf[:n]) != "video-frame" {
		t.Fatalf("payload = %q, want video-frame", buf[:n])
	}
	if from.String() != "10.10.20.30:5901" {
		t.Fatalf("from = %q, want 10.10.20.30:5901", from.String())
	}
}

func TestVPNBridgeInboundUDPForwardsToLoopbackAndHandsOffToListenUDP(t *testing.T) {
	vpnIP := netip.MustParseAddr("10.235.150.98")
	peerIP := netip.MustParseAddr("10.10.20.30")

	localListener, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1), Port: 0})
	if err != nil {
		t.Fatalf("ListenUDP loopback: %v", err)
	}
	defer localListener.Close()
	localPort := uint16(localListener.LocalAddr().(*net.UDPAddr).Port)

	bridge, err := NewVPNBridge(vpnIP.String(), 1400)
	if err != nil {
		t.Fatalf("NewVPNBridge: %v", err)
	}
	defer bridge.Close()
	bridge.EnableInboundUDP(InboundUDPConfig{})

	sess := newTestTunnelSession()
	defer close(sess.CloseChan)
	bridge.Start(sess)

	// 1. Unsolicited inbound UDP from VPN peer -> delivered to loopback listener.
	sess.PayloadIn <- &proto.Payload{
		Type: 0x00,
		Data: buildTestIPv4UDPPacket(peerIP, vpnIP, 5901, localPort, []byte("inbound-rtp")),
	}
	_ = localListener.SetReadDeadline(time.Now().Add(2 * time.Second))
	recv := make([]byte, 128)
	n, replyTo, err := localListener.ReadFromUDP(recv)
	if err != nil {
		t.Fatalf("loopback ReadFromUDP: %v", err)
	}
	if string(recv[:n]) != "inbound-rtp" {
		t.Fatalf("loopback payload = %q, want inbound-rtp", recv[:n])
	}

	// 2. Reply from loopback listener -> sent back through tunnel with exact VPN src port.
	if _, err := localListener.WriteToUDP([]byte("loopback-rtcp"), replyTo); err != nil {
		t.Fatalf("loopback WriteToUDP: %v", err)
	}
	var out *proto.Payload
	select {
	case out = <-sess.PayloadOutTLS:
	case <-time.After(2 * time.Second):
		t.Fatal("timed out waiting for tunnel UDP reply")
	}
	ipHdr := header.IPv4(out.Data)
	if ipHdr.TransportProtocol() != header.UDPProtocolNumber {
		t.Fatalf("reply protocol = %d, want UDP", ipHdr.TransportProtocol())
	}
	if gotSrc := ipHdr.SourceAddress(); gotSrc != tcpip.AddrFrom4(vpnIP.As4()) {
		t.Fatalf("reply src IP = %s, want %s", gotSrc, vpnIP)
	}
	if gotDst := ipHdr.DestinationAddress(); gotDst != tcpip.AddrFrom4(peerIP.As4()) {
		t.Fatalf("reply dst IP = %s, want %s", gotDst, peerIP)
	}
	udpHdr := header.UDP(ipHdr.Payload())
	if udpHdr.SourcePort() != localPort || udpHdr.DestinationPort() != 5901 {
		t.Fatalf("reply ports = %d->%d, want %d->5901", udpHdr.SourcePort(), udpHdr.DestinationPort(), localPort)
	}
	if string(udpHdr.Payload()) != "loopback-rtcp" {
		t.Fatalf("reply payload = %q, want loopback-rtcp", udpHdr.Payload())
	}

	// 3. Seamless handoff: outbound ListenUDP(localPort) succeeds without EADDRINUSE
	//    and takes ownership of subsequent packets from the peer.
	outboundConn, err := bridge.ListenUDP(&net.UDPAddr{Port: int(localPort)})
	if err != nil {
		t.Fatalf("ListenUDP handoff on port %d failed: %v", localPort, err)
	}
	defer outboundConn.Close()

	sess.PayloadIn <- &proto.Payload{
		Type: 0x00,
		Data: buildTestIPv4UDPPacket(peerIP, vpnIP, 5901, localPort, []byte("after-handoff")),
	}
	_ = outboundConn.SetReadDeadline(time.Now().Add(2 * time.Second))
	n, from, err := outboundConn.ReadFrom(recv)
	if err != nil {
		t.Fatalf("outboundConn ReadFrom after handoff: %v", err)
	}
	if string(recv[:n]) != "after-handoff" {
		t.Fatalf("handoff payload = %q, want after-handoff", recv[:n])
	}
	if from.String() != "10.10.20.30:5901" {
		t.Fatalf("handoff from = %q, want 10.10.20.30:5901", from.String())
	}
}

func TestVPNBridgeInboundUDPExcludesReservedAndClosedPorts(t *testing.T) {
	vpnIP := netip.MustParseAddr("10.235.150.98")
	peerIP := netip.MustParseAddr("10.10.20.30")

	excludedListener, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1), Port: 0})
	if err != nil {
		t.Fatalf("ListenUDP excluded: %v", err)
	}
	defer excludedListener.Close()
	excludedPort := uint16(excludedListener.LocalAddr().(*net.UDPAddr).Port)

	// Allocate and immediately close a port to guarantee nothing is listening.
	closedProbe, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1), Port: 0})
	if err != nil {
		t.Fatalf("ListenUDP closed probe: %v", err)
	}
	closedPort := uint16(closedProbe.LocalAddr().(*net.UDPAddr).Port)
	_ = closedProbe.Close()

	bridge, err := NewVPNBridge(vpnIP.String(), 1400)
	if err != nil {
		t.Fatalf("NewVPNBridge: %v", err)
	}
	defer bridge.Close()
	bridge.EnableInboundUDP(InboundUDPConfig{
		ExcludePorts: []uint16{excludedPort},
	})

	sess := newTestTunnelSession()
	defer close(sess.CloseChan)
	bridge.Start(sess)

	// Excluded port must never receive VPN inbound packets and must trigger ICMP Port Unreachable.
	sess.PayloadIn <- &proto.Payload{
		Type: 0x00,
		Data: buildTestIPv4UDPPacket(peerIP, vpnIP, 5901, excludedPort, []byte("blocked")),
	}
	select {
	case out := <-sess.PayloadOutTLS:
		ipHdr := header.IPv4(out.Data)
		if ipHdr.TransportProtocol() != header.ICMPv4ProtocolNumber {
			t.Fatalf("expected ICMP Port Unreachable for excluded port, got proto %d", ipHdr.TransportProtocol())
		}
	case <-time.After(2 * time.Second):
		t.Fatal("timed out waiting for ICMP Port Unreachable on excluded port")
	}

	_ = excludedListener.SetReadDeadline(time.Now().Add(80 * time.Millisecond))
	buf := make([]byte, 32)
	if n, _, err := excludedListener.ReadFromUDP(buf); err == nil {
		t.Fatalf("excluded listener unexpectedly received %d bytes", n)
	}

	// Closed port: first datagram learns ECONNREFUSED; subsequent datagram gets ICMP Port Unreachable.
	sess.PayloadIn <- &proto.Payload{
		Type: 0x00,
		Data: buildTestIPv4UDPPacket(peerIP, vpnIP, 5901, closedPort, []byte("probe-1")),
	}
	// Give the loopback socket a brief moment to receive ECONNREFUSED and populate the refusal cache.
	deadline := time.Now().Add(2 * time.Second)
	gotICMP := false
	for time.Now().Before(deadline) && !gotICMP {
		time.Sleep(20 * time.Millisecond)
		sess.PayloadIn <- &proto.Payload{
			Type: 0x00,
			Data: buildTestIPv4UDPPacket(peerIP, vpnIP, 5901, closedPort, []byte("probe-2")),
		}
		select {
		case out := <-sess.PayloadOutTLS:
			ipHdr := header.IPv4(out.Data)
			if ipHdr.TransportProtocol() == header.ICMPv4ProtocolNumber {
				gotICMP = true
			}
		case <-time.After(50 * time.Millisecond):
		}
	}
	if !gotICMP {
		t.Fatal("expected ICMP Port Unreachable after loopback ECONNREFUSED on closed port")
	}
}
