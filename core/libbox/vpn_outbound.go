package libbox

import (
	"context"
	"errors"
	"math"
	"net"
	"net/netip"
	"strconv"
	"sync"

	mDNS "github.com/miekg/dns"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/adapter/outbound"
	"github.com/sagernet/sing-box/common/dialer"
	C "github.com/sagernet/sing-box/constant"
	"github.com/sagernet/sing-box/log"
	"github.com/sagernet/sing-box/option"
	E "github.com/sagernet/sing/common/exceptions"
	M "github.com/sagernet/sing/common/metadata"
	N "github.com/sagernet/sing/common/network"
	"github.com/sagernet/sing/service"
)

const typeVPN = "vpn"

// dnsQueryTimeout 是单个隧道 DNS 服务器一次 A 查询的超时。
// 取值偏小是为了在隧道 DNS 不通时快速失败，避免查询旁路到物理网络。
const dnsQueryTimeout = mobileDNSQueryTimeout

// vpnOutbound 是替代 macOS 版"本地 SOCKS5 中转"的进程内出口:
// sing-box 路由命中 "vpn" 时直接经 engine.VPNBridge(sslcon + gVisor)拨号,
// 不再经过一次额外的本地 socks 跳转,省一层内存/延迟开销。
//
// TCP 与 UDP 均经隧道出口;FQDN 域名优先经隧道内 DNS 解析(AnyConnect 握手
// 下发的 X-CSTP-DNS)。解析失败必须 fail closed，不能回退系统 DNS 泄露
// 内部域名，或把公共 DNS 的 NXDOMAIN 当作企业域名不存在。
type vpnOutbound struct {
	outbound.Adapter
	line *anyConnectLineRuntime
	diag *runtimeDiagnostics
}

var (
	_ adapter.Outbound                   = (*vpnOutbound)(nil)
	_ N.Dialer                           = (*vpnOutbound)(nil)
	_ dialer.PacketDialerWithDestination = (*vpnOutbound)(nil)
)

func registerVPNOutbound(registry *outbound.Registry) {
	outbound.Register[option.StubOptions](registry, typeVPN, newVPNOutbound)
}

func newVPNOutbound(ctx context.Context, _ adapter.Router, _ log.ContextLogger, tag string, _ option.StubOptions) (adapter.Outbound, error) {
	line := service.FromContext[*anyConnectLineRuntime](ctx)
	if line == nil {
		return nil, E.New("AnyConnect outbound: no active tunnel bridge in context (engine must connect before starting sing-box)")
	}
	return &vpnOutbound{
		Adapter: outbound.NewAdapter(typeVPN, tag, []string{N.NetworkTCP, N.NetworkUDP}, nil),
		line:    line,
		diag:    service.FromContext[*runtimeDiagnostics](ctx),
	}, nil
}

func (o *vpnOutbound) DialContext(ctx context.Context, network string, destination M.Socksaddr) (net.Conn, error) {
	if N.NetworkName(network) != N.NetworkTCP {
		return nil, E.New("AnyConnect outbound: ", network, " not supported for DialContext")
	}

	addr := destination.Addr
	if destination.IsFqdn() {
		resolved, err := o.resolve(ctx, destination.Fqdn)
		if err != nil {
			return nil, err
		}
		addr = resolved
	}
	if !addr.Is4() {
		if !addr.Is4In6() {
			// 抓到 IPv6 后必须在受控出口明确失败，不能让 bridge.As4 panic，
			// 更不能绕过 packetFlow 改走物理网络。
			if o.diag != nil {
				o.diag.vpnIPv6TCPRejected.Add(1)
			}
			return nil, E.New("AnyConnect outbound: IPv6 TCP destination not supported: ", destination)
		}
		addr = netip.AddrFrom4(addr.As4())
	}

	conn, err := o.line.DialTCP(ctx, net.JoinHostPort(addr.String(), strconv.Itoa(int(destination.Port))))
	if err != nil && !errors.Is(ctx.Err(), context.Canceled) && o.diag != nil {
		o.diag.vpnTCPDialErrors.Add(1)
	}
	return conn, err
}

func (o *vpnOutbound) ListenPacketWithDestination(ctx context.Context, destination M.Socksaddr) (net.PacketConn, netip.Addr, error) {
	addr := destination.Addr
	if destination.IsFqdn() {
		resolved, err := o.resolve(ctx, destination.Fqdn)
		if err != nil {
			return nil, netip.Addr{}, err
		}
		addr = resolved
	}
	if !addr.Is4() {
		if !addr.Is4In6() {
			// VPNBridge 是 IPv4-only 的 gVisor 栈,纯 IPv6 目标无法经隧道送达。
			if o.diag != nil {
				o.diag.vpnIPv6UDPRejected.Add(1)
			}
			return nil, netip.Addr{}, E.New("AnyConnect outbound: IPv6 UDP destination not supported: ", destination)
		}
		// 4-in-6 形式归一化到 4 字节。
		addr = netip.AddrFrom4(addr.As4())
	}

	concreteDest := M.SocksaddrFrom(addr, destination.Port)
	preferredPort := vpnPreferredLocalUDPPort(ctx)
	open := func(_ context.Context) (net.PacketConn, error) {
		var (
			raw net.PacketConn
			err error
		)
		if preferredPort != 0 {
			raw, err = o.line.ListenUDP(&net.UDPAddr{Port: int(preferredPort)})
			if err == nil {
				return newVPNPeerFilteredPacketConn(raw), nil
			}
			if errors.Is(err, errAnyConnectLineUnavailable) {
				return nil, err
			}
		}
		raw, err = o.line.ListenUDP(nil)
		if err != nil {
			return nil, err
		}
		return newVPNPeerFilteredPacketConn(raw), nil
	}

	var (
		conn net.PacketConn
		err  error
	)
	if pool := adapter.XDialDirectPacketPoolFromContext(ctx); pool != nil {
		key := adapter.XDialDirectPacketSocketKey{
			Outbound: o.Tag(),
		}
		conn, err = pool.Acquire(ctx, key, concreteDest, open)
	} else {
		conn, err = open(ctx)
	}
	if err != nil {
		if o.diag != nil {
			o.diag.vpnUDPDialErrors.Add(1)
		}
		return nil, netip.Addr{}, E.Cause(err, "AnyConnect outbound: listen packet to ", destination)
	}
	return conn, addr, nil
}

func (o *vpnOutbound) ListenPacket(ctx context.Context, destination M.Socksaddr) (net.PacketConn, error) {
	conn, addr, err := o.ListenPacketWithDestination(ctx, destination)
	if err != nil {
		return nil, err
	}
	if destination.IsFqdn() {
		raddr := &net.UDPAddr{IP: net.IP(addr.AsSlice()), Port: int(destination.Port)}
		return &vpnResolvedPacketConn{PacketConn: conn, remote: raddr}, nil
	}
	return conn, nil
}

func vpnPreferredLocalUDPPort(ctx context.Context) uint16 {
	metadata := adapter.ContextFrom(ctx)
	if metadata == nil {
		return 0
	}
	if metadata.XDialSourcePort != 0 {
		return metadata.XDialSourcePort
	}
	switch metadata.InboundType {
	case C.TypeTun, C.TypeTProxy, "transparent":
		return metadata.Source.Port
	default:
		return 0
	}
}

const vpnMaxContactedUDPPeers = 256

type vpnContactedPeerEntry struct {
	seq       uint64
	confirmed bool
	inflight  int
}

// vpnPeerFilteredPacketConn restricts inbound datagrams on an unconnected
// AnyConnect UDP socket to peers (IP:port) that this UDP association has
// actually sent to (Address-and-Port-Dependent Filtering). Multiple contacted
// destinations still share one local source port (EIM), while unsolicited
// datagrams from uncontacted VPN peers are dropped.
//
// Peers are admitted while a WriteTo is in flight so concurrent fast replies
// are not dropped before WriteTo returns; if the first WriteTo fails with no
// prior or concurrent successful send, the tentative entry is rolled back
// without evicting or deleting previously confirmed peers.
type vpnPeerFilteredPacketConn struct {
	net.PacketConn
	mu             sync.RWMutex
	peers          map[netip.AddrPort]*vpnContactedPeerEntry
	confirmedCount int
	seq            uint64
	maxPeers       int
}

func newVPNPeerFilteredPacketConn(conn net.PacketConn) *vpnPeerFilteredPacketConn {
	return &vpnPeerFilteredPacketConn{
		PacketConn: conn,
		peers:      make(map[netip.AddrPort]*vpnContactedPeerEntry, 4),
		maxPeers:   vpnMaxContactedUDPPeers,
	}
}

func (c *vpnPeerFilteredPacketConn) beginWrite(peer netip.AddrPort) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if entry, exists := c.peers[peer]; exists {
		entry.inflight++
		return
	}
	c.seq++
	c.peers[peer] = &vpnContactedPeerEntry{
		seq:      c.seq,
		inflight: 1,
	}
}

func (c *vpnPeerFilteredPacketConn) endWrite(peer netip.AddrPort, succeeded bool) {
	c.mu.Lock()
	defer c.mu.Unlock()
	entry, exists := c.peers[peer]
	if !exists {
		if !succeeded {
			return
		}
		c.seq++
		c.peers[peer] = &vpnContactedPeerEntry{
			seq:       c.seq,
			confirmed: true,
		}
		c.confirmedCount++
		c.evictOverflowLocked(peer)
		return
	}
	if entry.inflight > 0 {
		entry.inflight--
	}
	if succeeded {
		c.seq++
		entry.seq = c.seq
		if !entry.confirmed {
			entry.confirmed = true
			c.confirmedCount++
		}
		c.evictOverflowLocked(peer)
		return
	}
	if !entry.confirmed && entry.inflight == 0 {
		delete(c.peers, peer)
		return
	}
	if entry.confirmed && entry.inflight == 0 && c.confirmedCount > c.maxPeers {
		c.evictOverflowLocked(netip.AddrPort{})
	}
}

func (c *vpnPeerFilteredPacketConn) evictOverflowLocked(keep netip.AddrPort) {
	for c.confirmedCount > c.maxPeers {
		var oldestPeer netip.AddrPort
		var oldestSeq uint64 = math.MaxUint64
		found := false
		for p, entry := range c.peers {
			if p == keep || !entry.confirmed || entry.inflight > 0 {
				continue
			}
			if !found || entry.seq < oldestSeq {
				oldestSeq = entry.seq
				oldestPeer = p
				found = true
			}
		}
		if !found {
			break
		}
		delete(c.peers, oldestPeer)
		c.confirmedCount--
	}
}

func (c *vpnPeerFilteredPacketConn) allowPeer(peer netip.AddrPort) bool {
	c.mu.RLock()
	entry, ok := c.peers[peer]
	allowed := ok && (entry.confirmed || entry.inflight > 0)
	c.mu.RUnlock()
	return allowed
}

func (c *vpnPeerFilteredPacketConn) WriteTo(p []byte, addr net.Addr) (int, error) {
	peer, hasPeer := adapter.XDialDirectPeerKey(M.SocksaddrFromNet(addr))
	if hasPeer {
		c.beginWrite(peer)
		succeeded := false
		defer func() {
			c.endWrite(peer, succeeded)
		}()
		n, err := c.PacketConn.WriteTo(p, addr)
		succeeded = err == nil
		return n, err
	}
	return c.PacketConn.WriteTo(p, addr)
}

func (c *vpnPeerFilteredPacketConn) ReadFrom(p []byte) (int, net.Addr, error) {
	for {
		n, addr, err := c.PacketConn.ReadFrom(p)
		if err != nil {
			return n, addr, err
		}
		peer, ok := adapter.XDialDirectPeerKey(M.SocksaddrFromNet(addr))
		if !ok || !c.allowPeer(peer) {
			continue
		}
		return n, addr, nil
	}
}

// vpnResolvedPacketConn redirects writes carrying an empty-IP FQDN UDPAddr
// (when ListenPacket is invoked directly with a domain destination) to the
// resolved IPv4 peer while keeping the underlying unconnected PacketConn.
type vpnResolvedPacketConn struct {
	net.PacketConn
	remote *net.UDPAddr
}

func (c *vpnResolvedPacketConn) WriteTo(p []byte, addr net.Addr) (int, error) {
	if ua, ok := addr.(*net.UDPAddr); !ok || ua == nil || ua.IP == nil || ua.IP.IsUnspecified() {
		return c.PacketConn.WriteTo(p, c.remote)
	}
	return c.PacketConn.WriteTo(p, addr)
}

// resolve 只经隧道内 DNS 把 FQDN 解析成 IPv4；失败时 fail closed。
func (o *vpnOutbound) resolve(ctx context.Context, fqdn string) (netip.Addr, error) {
	if !o.line.available() {
		return netip.Addr{}, errAnyConnectLineUnavailable
	}
	request := new(mDNS.Msg).SetQuestion(mDNS.Fqdn(fqdn), mDNS.TypeA)
	response, err := o.line.Exchange(ctx, request)
	if err == nil && response.Rcode == mDNS.RcodeSuccess {
		for _, answer := range response.Answer {
			if a, ok := answer.(*mDNS.A); ok {
				if addr, ok := netip.AddrFromSlice(a.A); ok {
					return addr.Unmap(), nil
				}
			}
		}
	}
	if !o.line.available() {
		return netip.Addr{}, errAnyConnectLineUnavailable
	}
	if errors.Is(ctx.Err(), context.Canceled) {
		return netip.Addr{}, ctx.Err()
	}
	if o.diag != nil {
		o.diag.vpnDNSResolveErrors.Add(1)
	}
	if ctx.Err() != nil {
		err = ctx.Err()
	}
	if err != nil {
		return netip.Addr{}, E.Cause(err, "AnyConnect outbound: tunnel DNS failed to resolve ", fqdn)
	}
	return netip.Addr{}, E.New("AnyConnect outbound: tunnel DNS failed to resolve ", fqdn)
}
