package engine

import (
	"context"
	"fmt"
	"log/slog"
	"net"
	"net/netip"
	"sync"
	"sync/atomic"

	"sslcon/proto"
	"sslcon/session"
	sslconvpn "sslcon/vpn"

	"gvisor.dev/gvisor/pkg/buffer"
	"gvisor.dev/gvisor/pkg/tcpip"
	"gvisor.dev/gvisor/pkg/tcpip/adapters/gonet"
	"gvisor.dev/gvisor/pkg/tcpip/header"
	"gvisor.dev/gvisor/pkg/tcpip/link/channel"
	"gvisor.dev/gvisor/pkg/tcpip/network/ipv4"
	"gvisor.dev/gvisor/pkg/tcpip/stack"
	"gvisor.dev/gvisor/pkg/tcpip/transport/tcp"
	"gvisor.dev/gvisor/pkg/tcpip/transport/udp"
)

const (
	nicID               = 1
	defaultVPNBridgeMTU = 1399
	maxVPNBridgeMTU     = 65535
)

type anyConnectMTUSubscriber interface {
	XDialWatchMTU(callback func(int)) (int, func())
}

// dynamicMTUEndpoint wraps gVisor's channel.Endpoint so the NIC MTU read by
// gVisor's IPv4 fragmentation and TCP MSS calculations can be updated live as
// DTLS encapsulation overhead or path MTU discovery lowers the effective limit.
type dynamicMTUEndpoint struct {
	*channel.Endpoint
	mtu atomic.Uint32
}

var (
	_ stack.LinkEndpoint = (*dynamicMTUEndpoint)(nil)
	_ stack.GSOEndpoint  = (*dynamicMTUEndpoint)(nil)
)

func newDynamicMTUEndpoint(size int, mtu uint32) *dynamicMTUEndpoint {
	ep := &dynamicMTUEndpoint{
		Endpoint: channel.New(size, mtu, ""),
	}
	ep.mtu.Store(mtu)
	return ep
}

func (e *dynamicMTUEndpoint) MTU() uint32 {
	return e.mtu.Load()
}

func (e *dynamicMTUEndpoint) SetMTU(mtu uint32) uint32 {
	return e.mtu.Swap(mtu)
}

type VPNBridge struct {
	s            *stack.Stack
	ep           *dynamicMTUEndpoint
	addr         netip.Addr
	releaseIn    func(*proto.Payload)
	mtuWatchMu   sync.Mutex
	stopMTUWatch func()
	closed       bool
	upPackets    atomic.Uint64
	upBytes      atomic.Uint64
	downPackets  atomic.Uint64
	downBytes    atomic.Uint64
	inboundAudit *inboundTCPAudit
}

type VPNBridgeStats struct {
	UpPackets   uint64 `json:"up_packets"`
	UpBytes     uint64 `json:"up_bytes"`
	DownPackets uint64 `json:"down_packets"`
	DownBytes   uint64 `json:"down_bytes"`
	MTU         uint32 `json:"mtu,omitempty"`
	// TCP counts recovery work done by the bridge's own TCP endpoints. Loss
	// beyond the AnyConnect gateway is only repaired here, so these counters
	// separate inner-path loss from outer-connection behaviour.
	TCP VPNBridgeTCPStats `json:"tcp"`
}

// VPNBridgeTCPStats is a cumulative snapshot of the bridge netstack's TCP
// counters since the bridge was created.
type VPNBridgeTCPStats struct {
	SegmentsReceived uint64 `json:"segments_received"`
	SegmentsSent     uint64 `json:"segments_sent"`
	Retransmits      uint64 `json:"retransmits"`
	FastRetransmits  uint64 `json:"fast_retransmits"`
	FastRecovery     uint64 `json:"fast_recovery"`
	SACKRecovery     uint64 `json:"sack_recovery"`
	TLPRecovery      uint64 `json:"tlp_recovery"`
	Timeouts         uint64 `json:"timeouts"`
	SpuriousRecovery uint64 `json:"spurious_recovery"`
	DroppedPackets   uint64 `json:"dropped_packets"`
	// InboundAudit is present only when SetInboundTCPAudit enabled it.
	InboundAudit *InboundTCPAuditStats `json:"inbound_audit,omitempty"`
}

func normalizeBridgeMTU(mtu int) uint32 {
	if mtu <= 0 {
		return defaultVPNBridgeMTU
	}
	if mtu < int(header.IPv4MinimumMTU) {
		return header.IPv4MinimumMTU
	}
	if mtu > maxVPNBridgeMTU {
		return maxVPNBridgeMTU
	}
	return uint32(mtu)
}

func NewVPNBridge(vpnAddr string, mtu int) (*VPNBridge, error) {
	addr, err := netip.ParseAddr(vpnAddr)
	if err != nil {
		return nil, fmt.Errorf("parse tunnel address: %w", err)
	}
	if !addr.Is4() {
		return nil, fmt.Errorf("tunnel address must be IPv4")
	}

	s := stack.New(stack.Options{
		NetworkProtocols:   []stack.NetworkProtocolFactory{ipv4.NewProtocol},
		TransportProtocols: []stack.TransportProtocolFactory{tcp.NewProtocol, udp.NewProtocol},
	})
	if err := configureBridgeTCP(s); err != nil {
		s.Close()
		return nil, err
	}

	ep := newDynamicMTUEndpoint(512, normalizeBridgeMTU(mtu))
	if tcpErr := s.CreateNIC(nicID, ep); tcpErr != nil {
		return nil, fmt.Errorf("create nic: %s", tcpErr)
	}

	a4 := addr.As4()
	protoAddr := tcpip.ProtocolAddress{
		Protocol:          ipv4.ProtocolNumber,
		AddressWithPrefix: tcpip.AddrFromSlice(a4[:]).WithPrefix(),
	}
	if tcpErr := s.AddProtocolAddress(nicID, protoAddr, stack.AddressProperties{}); tcpErr != nil {
		return nil, fmt.Errorf("add addr: %s", tcpErr)
	}

	s.AddRoute(tcpip.Route{
		Destination: header.IPv4EmptySubnet,
		NIC:         nicID,
	})

	return &VPNBridge{
		s:            s,
		ep:           ep,
		addr:         addr,
		releaseIn:    sslconvpn.ReleasePayloadBuffer,
		inboundAudit: newInboundTCPAudit(),
	}, nil
}

// configureBridgeTCP sets the TCP behaviour of the netstack that terminates
// every connection carried over the AnyConnect tunnel. Remote servers talk to
// this stack, not to the host kernel, so its defaults decide how they recover
// from loss on the tunnel path.
//
//   - SACK: gVisor leaves it disabled. Without it a sender can repair only one
//     hole per round trip (NewReno), so a lossy burst on a long path stalls a
//     download for seconds. Kernel stacks, and therefore a full-tunnel client
//     whose TCP runs in the kernel, always negotiate SACK.
//   - RACK off: gVisor's RACK mishandles ACK timing and causes spurious
//     retransmissions that shrink the congestion window
//     (tailscale/tailscale#9707); classic SACK recovery is used instead.
//   - reno pinned: avoids a cwnd overflow more likely under cubic
//     (google/gvisor#11632) and keeps behaviour stable across upgrades.
//
// Buffer sizes stay at gVisor's defaults (1 MiB, auto-tuned up to 4 MiB), which
// fit the Network Extension memory budget on iOS / tvOS.
func configureBridgeTCP(s *stack.Stack) error {
	sack := tcpip.TCPSACKEnabled(true)
	if err := s.SetTransportProtocolOption(tcp.ProtocolNumber, &sack); err != nil {
		return fmt.Errorf("enable TCP SACK: %s", err)
	}
	recovery := tcpip.TCPRecovery(0)
	if err := s.SetTransportProtocolOption(tcp.ProtocolNumber, &recovery); err != nil {
		return fmt.Errorf("disable TCP RACK: %s", err)
	}
	cc := tcpip.CongestionControlOption("reno")
	if err := s.SetTransportProtocolOption(tcp.ProtocolNumber, &cc); err != nil {
		return fmt.Errorf("set TCP congestion control: %s", err)
	}
	moderate := tcpip.TCPModerateReceiveBufferOption(true)
	if err := s.SetTransportProtocolOption(tcp.ProtocolNumber, &moderate); err != nil {
		return fmt.Errorf("enable TCP receive buffer moderation: %s", err)
	}
	return nil
}

// Start bridges sslcon packet channels ↔ gVisor netstack and subscribes to
// dynamic MTU updates from the AnyConnect session when supported.
func (b *VPNBridge) Start(cSess *session.ConnSession) {
	if subscriber, ok := any(cSess).(anyConnectMTUSubscriber); ok {
		reader, _ := any(cSess).(anyConnectEffectiveMTUReader)
		b.attachMTUWatcher(subscriber, reader)
	}
	go b.vpnToStack(cSess)
	go b.stackToVPN(cSess)
}

func (b *VPNBridge) attachMTUWatcher(
	subscriber anyConnectMTUSubscriber,
	reader anyConnectEffectiveMTUReader,
) {
	var (
		syncMu       sync.Mutex
		callbackSeen bool
	)
	currentMTU, stop := subscriber.XDialWatchMTU(func(mtu int) {
		syncMu.Lock()
		defer syncMu.Unlock()
		callbackSeen = true
		if reader != nil {
			if latest := reader.XDialEffectiveMTU(); latest > 0 {
				mtu = latest
			}
		}
		b.SetMTU(mtu)
	})
	syncMu.Lock()
	if reader != nil {
		if latest := reader.XDialEffectiveMTU(); latest > 0 {
			b.SetMTU(latest)
		} else if !callbackSeen && currentMTU > 0 {
			b.SetMTU(currentMTU)
		}
	} else if !callbackSeen && currentMTU > 0 {
		b.SetMTU(currentMTU)
	}
	syncMu.Unlock()
	b.bindMTUWatchStop(stop)
}

func (b *VPNBridge) bindMTUWatchStop(stop func()) {
	if stop == nil {
		return
	}
	b.mtuWatchMu.Lock()
	if b.closed {
		b.mtuWatchMu.Unlock()
		stop()
		return
	}
	prev := b.stopMTUWatch
	b.stopMTUWatch = stop
	b.mtuWatchMu.Unlock()
	if prev != nil {
		prev()
	}
}

// MTU returns the active NIC MTU used by the gVisor network stack.
func (b *VPNBridge) MTU() int {
	return int(b.ep.MTU())
}

// SetMTU dynamically updates the gVisor NIC MTU so subsequent TCP MSS
// negotiation and IPv4 fragmentation respect the effective tunnel ceiling.
func (b *VPNBridge) SetMTU(mtu int) bool {
	if mtu < int(header.IPv4MinimumMTU) || mtu > maxVPNBridgeMTU {
		return false
	}
	prev := b.ep.SetMTU(uint32(mtu))
	if int(prev) == mtu {
		return false
	}
	slog.Info("updated VPN bridge MTU", "prev", prev, "mtu", mtu)
	return true
}

// vpnToStack reads decrypted IP packets from sslcon and injects into gVisor.
func (b *VPNBridge) vpnToStack(cSess *session.ConnSession) {
	for {
		select {
		case pl, ok := <-cSess.PayloadIn:
			if !ok {
				return
			}
			if pl == nil {
				continue
			}
			if pl.Type != 0x00 || len(pl.Data) == 0 {
				b.releaseIn(pl)
				continue
			}
			b.downPackets.Add(1)
			b.downBytes.Add(uint64(len(pl.Data)))
			b.inboundAudit.observe(pl.Data)
			pkt := stack.NewPacketBuffer(stack.PacketBufferOptions{
				Payload: buffer.MakeWithData(pl.Data),
			})
			b.ep.InjectInbound(ipv4.ProtocolNumber, pkt)
			pkt.DecRef()
			// buffer.MakeWithData 已复制 pl.Data；注入返回后即可把 sslcon 的
			// 固定大小缓冲归还池，避免 NetworkExtension 每个下行包重新分配。
			b.releaseIn(pl)
		case <-cSess.CloseChan:
			return
		}
	}
}

// stackToVPN reads outgoing IP packets from gVisor and sends to sslcon VPN tunnel.
func (b *VPNBridge) stackToVPN(cSess *session.ConnSession) {
	for {
		pkt := b.ep.ReadContext(context.Background())
		if pkt.IsNil() {
			return
		}
		view := pkt.ToView()
		sz := view.Size()
		data := make([]byte, sz, sz+8)
		copy(data, view.AsSlice())
		pkt.DecRef()

		pl := &proto.Payload{Type: 0x00, Data: data}
		b.upPackets.Add(1)
		b.upBytes.Add(uint64(len(data)))

		if cSess.DtlsConnected.Load() {
			select {
			case cSess.PayloadOutDTLS <- pl:
			case <-cSess.DSess.CloseChan:
			}
		} else {
			select {
			case cSess.PayloadOutTLS <- pl:
			case <-cSess.CloseChan:
				return
			}
		}
	}
}

func (b *VPNBridge) Stats() VPNBridgeStats {
	return VPNBridgeStats{
		UpPackets:   b.upPackets.Load(),
		UpBytes:     b.upBytes.Load(),
		DownPackets: b.downPackets.Load(),
		DownBytes:   b.downBytes.Load(),
		MTU:         b.ep.MTU(),
		TCP:         b.tcpStats(),
	}
}

func (b *VPNBridge) tcpStats() VPNBridgeTCPStats {
	stats := b.s.Stats()
	tcpStats := stats.TCP
	return VPNBridgeTCPStats{
		SegmentsReceived: tcpStats.ValidSegmentsReceived.Value(),
		SegmentsSent:     tcpStats.SegmentsSent.Value(),
		Retransmits:      tcpStats.Retransmits.Value(),
		FastRetransmits:  tcpStats.FastRetransmit.Value(),
		FastRecovery:     tcpStats.FastRecovery.Value(),
		SACKRecovery:     tcpStats.SACKRecovery.Value(),
		TLPRecovery:      tcpStats.TLPRecovery.Value(),
		Timeouts:         tcpStats.Timeouts.Value(),
		SpuriousRecovery: tcpStats.SpuriousRecovery.Value(),
		DroppedPackets:   stats.DroppedPackets.Value(),
		InboundAudit:     b.inboundAudit.stats(),
	}
}

// DialTCP creates a TCP connection through the VPN tunnel.
func (b *VPNBridge) DialTCP(ctx context.Context, addr string) (net.Conn, error) {
	host, port, err := net.SplitHostPort(addr)
	if err != nil {
		return nil, err
	}
	ip, err := netip.ParseAddr(host)
	if err != nil {
		return nil, fmt.Errorf("parse addr %s: %w", host, err)
	}
	if !ip.Is4() {
		return nil, fmt.Errorf("destination address must be IPv4")
	}
	p, err := net.LookupPort("tcp", port)
	if err != nil {
		return nil, err
	}
	a4 := ip.As4()
	fa := tcpip.FullAddress{
		NIC:  nicID,
		Addr: tcpip.AddrFromSlice(a4[:]),
		Port: uint16(p),
	}
	return gonet.DialContextTCP(ctx, b.s, fa, ipv4.ProtocolNumber)
}

// DialUDP creates a UDP connection through the VPN tunnel.
func (b *VPNBridge) DialUDP(laddr, raddr *net.UDPAddr) (net.Conn, error) {
	var la, ra *tcpip.FullAddress
	if laddr != nil {
		la = &tcpip.FullAddress{
			NIC:  nicID,
			Addr: tcpip.AddrFrom4(b.addr.As4()),
			Port: uint16(laddr.Port),
		}
	}
	if raddr != nil {
		ra = &tcpip.FullAddress{
			Addr: tcpip.AddrFromSlice(raddr.IP.To4()),
			Port: uint16(raddr.Port),
		}
	}
	return gonet.DialUDP(b.s, la, ra, ipv4.ProtocolNumber)
}

// ListenUDP creates an unconnected IPv4 UDP PacketConn on the VPN tunnel.
// When laddr specifies a non-zero Port, gVisor binds that exact tunnel source
// port so peer protocols expecting symmetric fixed ports (e.g. macOS Screen
// Sharing High Performance UDP 5900/5901) receive replies on the matching
// 4-tuple. Unmatched inbound UDP packets to unbound ports remain rejected
// directly by gVisor with ICMP Port Unreachable.
func (b *VPNBridge) ListenUDP(laddr *net.UDPAddr) (net.PacketConn, error) {
	var port uint16
	if laddr != nil && laddr.Port > 0 {
		if laddr.Port > 65535 {
			return nil, fmt.Errorf("invalid UDP local port %d", laddr.Port)
		}
		port = uint16(laddr.Port)
	}
	la := &tcpip.FullAddress{
		NIC:  nicID,
		Addr: tcpip.AddrFrom4(b.addr.As4()),
		Port: port,
	}
	conn, err := gonet.DialUDP(b.s, la, nil, ipv4.ProtocolNumber)
	if err != nil {
		return nil, err
	}
	return &bridgeUDPConn{UDPConn: conn}, nil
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

func (b *VPNBridge) Close() {
	b.mtuWatchMu.Lock()
	b.closed = true
	stop := b.stopMTUWatch
	b.stopMTUWatch = nil
	b.mtuWatchMu.Unlock()
	if stop != nil {
		stop()
	}
	b.ep.Close()
	b.s.Close()
}
