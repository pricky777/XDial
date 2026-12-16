package libbox

import (
	"context"
	"errors"
	"net"
	"net/netip"
	"sync"

	"github.com/kafeifei/xdial/core/engine"

	mDNS "github.com/miekg/dns"
)

var errAnyConnectLineUnavailable = errors.New("AnyConnect line is reconnecting")

// anyConnectLineRuntime is the stable data-plane handle owned by one sing-box
// generation. The concrete AnyConnect bridge behind it may be replaced after a
// line-only reconnect without rebuilding unrelated endpoints such as
// Tailscale.
//
// An empty slot is deliberate fail-closed state: new TCP/UDP dials fail
// immediately and the DNS transport returns an error, which sing-box exposes
// to the client as SERVFAIL. It never falls back to direct or another resolver.
type anyConnectLineRuntime struct {
	mu        sync.RWMutex
	bridge    *engine.VPNBridge
	dnsServer []netip.Addr
	dns       *enterpriseResolver
	health    lineHealth
}

func newAnyConnectLineRuntime(
	bridge *engine.VPNBridge,
	dnsServer []netip.Addr,
) *anyConnectLineRuntime {
	line := &anyConnectLineRuntime{}
	line.activate(bridge, dnsServer)
	return line
}

func anyConnectDNSServers(raw []string) []netip.Addr {
	servers := make([]netip.Addr, 0, len(raw))
	for _, value := range raw {
		addr, err := netip.ParseAddr(value)
		if err == nil && addr.Is4() {
			servers = append(servers, addr)
		}
	}
	return servers
}

func (l *anyConnectLineRuntime) activate(
	bridge *engine.VPNBridge,
	dnsServer []netip.Addr,
) {
	l.mu.Lock()
	l.bridge = bridge
	l.dnsServer = append([]netip.Addr(nil), dnsServer...)
	l.resetDNSLocked()
	l.health.failures, l.health.successes = 0, 0
	if l.health.state != "recovering" {
		l.health.state = ""
	}
	l.mu.Unlock()
}

func (l *anyConnectLineRuntime) deactivate(
	expected *engine.VPNBridge,
) bool {
	l.mu.Lock()
	defer l.mu.Unlock()
	if l.bridge != expected {
		return false
	}
	l.bridge = nil
	l.dnsServer = nil
	l.dns = nil
	return true
}

func (l *anyConnectLineRuntime) snapshot() (
	*engine.VPNBridge,
	[]netip.Addr,
) {
	l.mu.RLock()
	bridge := l.bridge
	servers := append([]netip.Addr(nil), l.dnsServer...)
	l.mu.RUnlock()
	return bridge, servers
}

func (l *anyConnectLineRuntime) available() bool {
	bridge, _ := l.snapshot()
	return bridge != nil
}

func (l *anyConnectLineRuntime) DialTCP(
	ctx context.Context,
	address string,
) (net.Conn, error) {
	bridge, _ := l.snapshot()
	if bridge == nil {
		return nil, errAnyConnectLineUnavailable
	}
	return bridge.DialTCP(ctx, address)
}

func (l *anyConnectLineRuntime) DialUDP(
	local,
	remote *net.UDPAddr,
) (net.Conn, error) {
	bridge, _ := l.snapshot()
	if bridge == nil {
		return nil, errAnyConnectLineUnavailable
	}
	return bridge.DialUDP(local, remote)
}

func (l *anyConnectLineRuntime) ListenUDP(
	local *net.UDPAddr,
) (net.PacketConn, error) {
	bridge, _ := l.snapshot()
	if bridge == nil {
		return nil, errAnyConnectLineUnavailable
	}
	return bridge.ListenUDP(local)
}

func configureVPNBridgeInboundUDP(bridge *engine.VPNBridge) {
	if bridge == nil {
		return
	}
	bridge.EnableInboundUDP(engine.InboundUDPConfig{})
}

func (l *anyConnectLineRuntime) Exchange(
	ctx context.Context,
	message *mDNS.Msg,
) (*mDNS.Msg, error) {
	l.mu.RLock()
	resolver := l.dns
	l.mu.RUnlock()
	if resolver == nil {
		return nil, errMobileDNSFailed
	}
	answer, err := resolver.Exchange(ctx, message)
	l.mu.RLock()
	current := l.dns == resolver
	l.mu.RUnlock()
	if !current {
		return nil, errMobileDNSFailed
	}
	return answer, err
}

func (l *anyConnectLineRuntime) resetDNSLocked() {
	if l.bridge == nil || len(l.dnsServer) == 0 {
		l.dns = nil
		return
	}
	exchange := &bridgeDNSExchanger{bridge: l.bridge}
	l.dns = newEnterpriseResolver(l.dnsServer, exchange.queryServer)
	l.dns.observe = l.observeDNS
}
