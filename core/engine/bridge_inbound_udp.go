package engine

import (
	"errors"
	"fmt"
	"math"
	"net"
	"net/netip"
	"sync"
	"sync/atomic"
	"syscall"
	"time"

	"gvisor.dev/gvisor/pkg/buffer"
	"gvisor.dev/gvisor/pkg/tcpip"
	"gvisor.dev/gvisor/pkg/tcpip/adapters/gonet"
	"gvisor.dev/gvisor/pkg/tcpip/checksum"
	"gvisor.dev/gvisor/pkg/tcpip/header"
	"gvisor.dev/gvisor/pkg/tcpip/network/ipv4"
	"gvisor.dev/gvisor/pkg/tcpip/stack"
	"gvisor.dev/gvisor/pkg/tcpip/transport/udp"
)

const (
	defaultInboundUDPMaxSessions   = 128
	defaultInboundUDPIdleTimeout   = 60 * time.Second
	defaultInboundUDPRefusedTTL    = 250 * time.Millisecond
	inboundUDPMaxDatagramSize      = 65535
	inboundUDPRefusedCacheCapacity = 256
)

// InboundUDPConfig configures forwarding of unsolicited inbound UDP datagrams
// arriving on the AnyConnect tunnel address to local host listeners on loopback.
type InboundUDPConfig struct {
	// TargetHost is the loopback host to forward to; defaults to 127.0.0.1.
	TargetHost netip.Addr
	// ExcludePorts lists local ports that must never be forwarded from the VPN
	// (for example XDial's own loopback listeners). Ports 53 and 5353 are
	// always excluded in addition to this set.
	ExcludePorts []uint16
	// MaxSessions bounds concurrent inbound UDP NAT sessions (default 128).
	MaxSessions int
	// IdleTimeout closes inactive inbound UDP sessions (default 60s).
	IdleTimeout time.Duration
}

// EnableInboundUDP activates forwarding of unmatched inbound UDP packets
// addressed to the tunnel IPv4 address onto the host loopback target.
// Packets matching an active outbound UDP endpoint bound via ListenUDP /
// DialUDP are always delivered by gVisor's demuxer first and never reach this
// fallback handler.
func (b *VPNBridge) EnableInboundUDP(cfg InboundUDPConfig) {
	forwarder := newInboundUDPForwarder(b, cfg)
	b.mtuWatchMu.Lock()
	if b.closed {
		b.mtuWatchMu.Unlock()
		forwarder.Close()
		return
	}
	prev := b.inboundUDP.Swap(forwarder)
	b.mtuWatchMu.Unlock()
	if prev != nil {
		prev.Close()
	}
}

func (b *VPNBridge) handleUnmatchedInboundUDP(id stack.TransportEndpointID, pkt stack.PacketBufferPtr) bool {
	forwarder := b.inboundUDP.Load()
	if forwarder == nil {
		return false
	}
	return forwarder.handlePacket(id, pkt)
}

// sendUDP injects an IPv4 UDP datagram originating from (b.addr, localPort) to
// (remoteAddr, remotePort) into gVisor's routing path without binding localPort
// in gVisor's transport port table. That lets any outbound ListenUDP(localPort)
// bind the same port later without EADDRINUSE.
func (b *VPNBridge) sendUDP(localPort uint16, remoteAddr netip.Addr, remotePort uint16, payload []byte) error {
	if !remoteAddr.Is4() {
		return fmt.Errorf("destination address must be IPv4")
	}
	if localPort == 0 || remotePort == 0 {
		return fmt.Errorf("invalid UDP ports local=%d remote=%d", localPort, remotePort)
	}
	l4 := b.addr.As4()
	r4 := remoteAddr.As4()
	localTCPIP := tcpip.AddrFrom4(l4)
	remoteTCPIP := tcpip.AddrFrom4(r4)

	r, tcpErr := b.s.FindRoute(nicID, localTCPIP, remoteTCPIP, ipv4.ProtocolNumber, false)
	if tcpErr != nil {
		return fmt.Errorf("find route: %s", tcpErr)
	}
	defer r.Release()

	pkt := stack.NewPacketBuffer(stack.PacketBufferOptions{
		ReserveHeaderBytes: header.UDPMinimumSize + int(r.MaxHeaderLength()),
		Payload:            buffer.MakeWithData(payload),
	})
	defer pkt.DecRef()

	udpHdr := header.UDP(pkt.TransportHeader().Push(header.UDPMinimumSize))
	pkt.TransportProtocolNumber = udp.ProtocolNumber
	length := uint16(pkt.Size())
	udpHdr.Encode(&header.UDPFields{
		SrcPort: localPort,
		DstPort: remotePort,
		Length:  length,
	})
	xsum := udpHdr.CalculateChecksum(checksum.Combine(
		header.PseudoHeaderChecksum(udp.ProtocolNumber, localTCPIP, remoteTCPIP, length),
		pkt.Data().Checksum(),
	))
	if xsum != math.MaxUint16 {
		xsum = ^xsum
	}
	udpHdr.SetChecksum(xsum)

	if err := r.WritePacket(stack.NetworkHeaderParams{
		Protocol: udp.ProtocolNumber,
		TTL:      r.DefaultTTL(),
		TOS:      stack.DefaultTOS,
	}, pkt); err != nil {
		return fmt.Errorf("write udp packet: %s", err)
	}
	return nil
}

// bridgeUDPConn wraps gonet.UDPConn to normalize IPv4 destination addresses
// (including 16-byte 4-in-6 net.IP slices and non-*net.UDPAddr values) into
// 4-byte IPv4 *net.UDPAddr values required by gVisor's IPv4 UDP endpoint.
type bridgeUDPConn struct {
	*gonet.UDPConn
}

func (c *bridgeUDPConn) ReadFrom(p []byte) (int, net.Addr, error) {
	n, addr, err := c.UDPConn.ReadFrom(p)
	if err != nil {
		return n, addr, err
	}
	if normalized, ok := normalizeIPv4UDPAddr(addr); ok {
		return n, normalized, nil
	}
	return n, addr, nil
}

func (c *bridgeUDPConn) WriteTo(p []byte, addr net.Addr) (int, error) {
	if addr == nil {
		return c.UDPConn.WriteTo(p, nil)
	}
	normalized, ok := normalizeIPv4UDPAddr(addr)
	if !ok {
		return 0, fmt.Errorf("AnyConnect UDP destination must be IPv4: %v", addr)
	}
	return c.UDPConn.WriteTo(p, normalized)
}

func normalizeIPv4UDPAddr(addr net.Addr) (*net.UDPAddr, bool) {
	switch v := addr.(type) {
	case *net.UDPAddr:
		if v == nil || v.Port <= 0 || v.Port > 65535 {
			return nil, false
		}
		ip4 := v.IP.To4()
		if ip4 == nil {
			return nil, false
		}
		return &net.UDPAddr{IP: ip4, Port: v.Port}, true
	default:
		if v == nil {
			return nil, false
		}
		ap, err := netip.ParseAddrPort(v.String())
		if err != nil || !ap.Addr().Unmap().Is4() || ap.Port() == 0 {
			return nil, false
		}
		a4 := ap.Addr().Unmap().As4()
		return &net.UDPAddr{IP: net.IP(a4[:]), Port: int(ap.Port())}, true
	}
}

type inboundUDPKey struct {
	remoteAddr netip.Addr
	remotePort uint16
	localPort  uint16
}

type inboundUDPSession struct {
	key        inboundUDPKey
	conn       *net.UDPConn
	lastActive atomic.Int64
	closeOnce  sync.Once
}

func (s *inboundUDPSession) touch(now int64) {
	s.lastActive.Store(now)
}

func (s *inboundUDPSession) close() {
	s.closeOnce.Do(func() {
		_ = s.conn.Close()
	})
}

type inboundUDPForwarder struct {
	bridge       *VPNBridge
	targetHost   netip.Addr
	excludePorts map[uint16]struct{}
	maxSessions  int
	idleTimeout  time.Duration
	refusedTTL   time.Duration

	mu       sync.Mutex
	closed   bool
	sessions map[inboundUDPKey]*inboundUDPSession
	refused  map[uint16]int64
}

func newInboundUDPForwarder(bridge *VPNBridge, cfg InboundUDPConfig) *inboundUDPForwarder {
	target := cfg.TargetHost.Unmap()
	if !target.IsValid() || !target.Is4() {
		target = netip.AddrFrom4([4]byte{127, 0, 0, 1})
	}
	maxSessions := cfg.MaxSessions
	if maxSessions <= 0 {
		maxSessions = defaultInboundUDPMaxSessions
	}
	idleTimeout := cfg.IdleTimeout
	if idleTimeout <= 0 {
		idleTimeout = defaultInboundUDPIdleTimeout
	}
	excluded := map[uint16]struct{}{
		0:    {},
		53:   {},
		5353: {},
	}
	for _, port := range cfg.ExcludePorts {
		excluded[port] = struct{}{}
	}
	return &inboundUDPForwarder{
		bridge:       bridge,
		targetHost:   target,
		excludePorts: excluded,
		maxSessions:  maxSessions,
		idleTimeout:  idleTimeout,
		refusedTTL:   defaultInboundUDPRefusedTTL,
		sessions:     make(map[inboundUDPKey]*inboundUDPSession),
		refused:      make(map[uint16]int64),
	}
}

func (f *inboundUDPForwarder) handlePacket(id stack.TransportEndpointID, pkt stack.PacketBufferPtr) bool {
	if id.LocalPort == 0 || id.RemotePort == 0 {
		return false
	}
	if _, excluded := f.excludePorts[id.LocalPort]; excluded {
		return false
	}
	localAddr, ok := netip.AddrFromSlice(id.LocalAddress.AsSlice())
	if !ok || localAddr != f.bridge.addr {
		return false
	}
	remoteAddr, ok := netip.AddrFromSlice(id.RemoteAddress.AsSlice())
	if !ok || !remoteAddr.Is4() || remoteAddr.IsUnspecified() || remoteAddr.IsMulticast() || remoteAddr.IsLoopback() {
		return false
	}

	udpHdr := header.UDP(pkt.TransportHeader().Slice())
	if len(udpHdr) < header.UDPMinimumSize {
		return false
	}
	netHdr := pkt.Network()
	lengthValid, csumValid := header.UDPValid(
		udpHdr,
		func() uint16 { return pkt.Data().Checksum() },
		uint16(pkt.Data().Size()),
		pkt.NetworkProtocolNumber,
		netHdr.SourceAddress(),
		netHdr.DestinationAddress(),
		pkt.RXChecksumValidated,
	)
	if !lengthValid || !csumValid {
		return false
	}

	payloadLen := int(udpHdr.Length()) - header.UDPMinimumSize
	if payloadLen < 0 || payloadLen > pkt.Data().Size() {
		return false
	}
	payload := pkt.Data().AsRange().ToSlice()
	if len(payload) > payloadLen {
		payload = payload[:payloadLen]
	}

	key := inboundUDPKey{
		remoteAddr: remoteAddr,
		remotePort: id.RemotePort,
		localPort:  id.LocalPort,
	}
	session := f.getOrCreateSession(key)
	if session == nil {
		return false
	}
	session.touch(time.Now().UnixNano())
	if _, err := session.conn.Write(payload); err != nil {
		if isConnRefused(err) {
			f.markPortRefused(key.localPort)
			f.removeSession(key, session)
			session.close()
			return false
		}
		// Transient local write error (e.g. ENOBUFS); keep session alive.
	}
	return true
}

func (f *inboundUDPForwarder) getOrCreateSession(key inboundUDPKey) *inboundUDPSession {
	now := time.Now().UnixNano()

	f.mu.Lock()
	if f.closed {
		f.mu.Unlock()
		return nil
	}
	if session := f.sessions[key]; session != nil {
		f.mu.Unlock()
		return session
	}
	if until, ok := f.refused[key.localPort]; ok {
		if now < until {
			f.mu.Unlock()
			return nil
		}
		delete(f.refused, key.localPort)
	}
	f.mu.Unlock()

	t4 := f.targetHost.As4()
	raddr := &net.UDPAddr{IP: net.IP(t4[:]), Port: int(key.localPort)}
	laddr := &net.UDPAddr{IP: net.IP(t4[:]), Port: 0}
	conn, err := net.DialUDP("udp4", laddr, raddr)
	if err != nil {
		return nil
	}

	candidate := &inboundUDPSession{
		key:  key,
		conn: conn,
	}
	candidate.touch(now)

	var evicted *inboundUDPSession
	f.mu.Lock()
	if f.closed {
		f.mu.Unlock()
		candidate.close()
		return nil
	}
	if existing := f.sessions[key]; existing != nil {
		f.mu.Unlock()
		candidate.close()
		return existing
	}
	if len(f.sessions) >= f.maxSessions {
		evicted = f.evictOldestLocked()
	}
	f.sessions[key] = candidate
	f.mu.Unlock()

	if evicted != nil {
		evicted.close()
	}
	go f.readLoop(candidate)
	return candidate
}

func (f *inboundUDPForwarder) readLoop(session *inboundUDPSession) {
	defer func() {
		f.removeSession(session.key, session)
		session.close()
	}()
	buf := make([]byte, inboundUDPMaxDatagramSize)
	for {
		_ = session.conn.SetReadDeadline(time.Now().Add(f.idleTimeout))
		n, err := session.conn.Read(buf)
		if err != nil {
			if isConnRefused(err) {
				f.markPortRefused(session.key.localPort)
				return
			}
			var ne net.Error
			if errors.As(err, &ne) && ne.Timeout() {
				last := session.lastActive.Load()
				if time.Since(time.Unix(0, last)) < f.idleTimeout {
					continue
				}
			}
			return
		}
		session.touch(time.Now().UnixNano())
		_ = f.bridge.sendUDP(session.key.localPort, session.key.remoteAddr, session.key.remotePort, buf[:n])
	}
}

func (f *inboundUDPForwarder) evictOldestLocked() *inboundUDPSession {
	var oldestKey inboundUDPKey
	var oldest *inboundUDPSession
	var oldestTime int64 = math.MaxInt64
	for k, s := range f.sessions {
		t := s.lastActive.Load()
		if oldest == nil || t < oldestTime {
			oldestKey = k
			oldest = s
			oldestTime = t
		}
	}
	if oldest != nil {
		delete(f.sessions, oldestKey)
	}
	return oldest
}

func (f *inboundUDPForwarder) removeSession(key inboundUDPKey, session *inboundUDPSession) {
	f.mu.Lock()
	if f.sessions[key] == session {
		delete(f.sessions, key)
	}
	f.mu.Unlock()
}

func (f *inboundUDPForwarder) markPortRefused(port uint16) {
	now := time.Now().UnixNano()
	f.mu.Lock()
	if !f.closed {
		if len(f.refused) >= inboundUDPRefusedCacheCapacity {
			for p, until := range f.refused {
				if now >= until {
					delete(f.refused, p)
				}
			}
			if len(f.refused) >= inboundUDPRefusedCacheCapacity {
				clear(f.refused)
			}
		}
		f.refused[port] = now + int64(f.refusedTTL)
	}
	f.mu.Unlock()
}

func (f *inboundUDPForwarder) evictPort(port uint16) {
	var toClose []*inboundUDPSession
	f.mu.Lock()
	delete(f.refused, port)
	for k, s := range f.sessions {
		if k.localPort == port {
			toClose = append(toClose, s)
			delete(f.sessions, k)
		}
	}
	f.mu.Unlock()
	for _, s := range toClose {
		s.close()
	}
}

func (f *inboundUDPForwarder) Close() {
	f.mu.Lock()
	if f.closed {
		f.mu.Unlock()
		return
	}
	f.closed = true
	sessions := make([]*inboundUDPSession, 0, len(f.sessions))
	for k, s := range f.sessions {
		sessions = append(sessions, s)
		delete(f.sessions, k)
	}
	clear(f.refused)
	f.mu.Unlock()

	for _, s := range sessions {
		s.close()
	}
}

func isConnRefused(err error) bool {
	return errors.Is(err, syscall.ECONNREFUSED)
}
