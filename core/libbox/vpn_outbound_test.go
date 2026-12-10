//go:build !windows

package libbox

import (
	"context"
	"errors"
	"net/netip"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/kafeifei/xdial/core/engine"
	M "github.com/sagernet/sing/common/metadata"
)

func TestVPNOutboundRejectsIPv6WithoutBridgePanic(t *testing.T) {
	outbound := &vpnOutbound{line: &anyConnectLineRuntime{}}
	destination := M.SocksaddrFrom(netip.MustParseAddr("2001:db8::1"), 443)
	_, err := outbound.DialContext(context.Background(), "tcp", destination)
	if err == nil || !strings.Contains(err.Error(), "IPv6") {
		t.Fatalf("expected controlled IPv6 rejection, got %v", err)
	}
}

func TestVPNOutboundDoesNotFallBackWhenTunnelDNSUnavailable(t *testing.T) {
	bridge, err := engine.NewVPNBridge("10.0.0.2", 1400)
	if err != nil {
		t.Fatalf("NewVPNBridge: %v", err)
	}
	defer bridge.Close()

	diag := &runtimeDiagnostics{}
	outbound := &vpnOutbound{
		line: newAnyConnectLineRuntime(bridge, nil),
		diag: diag,
	}
	_, err = outbound.resolve(context.Background(), "internal.example")
	if err == nil || !strings.Contains(err.Error(), "tunnel DNS") {
		t.Fatalf("expected fail-closed tunnel DNS error, got %v", err)
	}
	if got := diag.snapshot().AnyConnectOutbound.DNSResolveErrors; got != 1 {
		t.Fatalf("dns_resolve_errors = %d, want 1", got)
	}
}

func TestVPNOutboundReportsReconnectingWhenBridgeUnavailable(t *testing.T) {
	diag := &runtimeDiagnostics{}
	outbound := &vpnOutbound{
		line: &anyConnectLineRuntime{},
		diag: diag,
	}
	_, err := outbound.resolve(context.Background(), "checkip.amazonaws.com")
	if !errors.Is(err, errAnyConnectLineUnavailable) {
		t.Fatalf("resolve without bridge = %v, want %v", err, errAnyConnectLineUnavailable)
	}
	if got := diag.snapshot().AnyConnectOutbound.DNSResolveErrors; got != 0 {
		t.Fatalf("dns_resolve_errors = %d, want 0 while line is reconnecting", got)
	}
}

func TestVPNOutboundResolveUnblocksOnContextCancellation(t *testing.T) {
	bridge, err := engine.NewVPNBridge("10.0.0.2", 1400)
	if err != nil {
		t.Fatalf("NewVPNBridge: %v", err)
	}
	defer bridge.Close()

	diag := &runtimeDiagnostics{}
	outbound := &vpnOutbound{
		line: newAnyConnectLineRuntime(bridge, []netip.Addr{netip.MustParseAddr("10.0.0.53")}),
		diag: diag,
	}
	ctx, cancel := context.WithCancel(context.Background())
	go func() {
		time.Sleep(40 * time.Millisecond)
		cancel()
	}()
	start := time.Now()
	_, err = outbound.resolve(ctx, "internal.example")
	elapsed := time.Since(start)
	if !errors.Is(err, context.Canceled) {
		t.Fatalf("resolve after cancel = %v, want context.Canceled", err)
	}
	if elapsed >= dnsQueryTimeout-500*time.Millisecond {
		t.Fatalf("resolve took %v to abort after cancellation, want well under %v", elapsed, dnsQueryTimeout)
	}
	if got := diag.snapshot().AnyConnectOutbound.DNSResolveErrors; got != 0 {
		t.Fatalf("dns_resolve_errors = %d, want 0 on caller cancel", got)
	}
}

func TestVPNOutboundResolveReportsReconnectingWhenBridgeDeactivatesMidQuery(t *testing.T) {
	bridge, err := engine.NewVPNBridge("10.0.0.2", 1400)
	if err != nil {
		t.Fatalf("NewVPNBridge: %v", err)
	}
	var closeOnce sync.Once
	closeBridge := func() { closeOnce.Do(bridge.Close) }
	defer closeBridge()

	line := newAnyConnectLineRuntime(
		bridge,
		[]netip.Addr{netip.MustParseAddr("10.0.0.53"), netip.MustParseAddr("10.0.0.54")},
	)
	diag := &runtimeDiagnostics{}
	outbound := &vpnOutbound{line: line, diag: diag}

	go func() {
		time.Sleep(40 * time.Millisecond)
		line.deactivate(bridge)
		closeBridge()
	}()
	start := time.Now()
	_, err = outbound.resolve(context.Background(), "internal.example")
	elapsed := time.Since(start)
	if !errors.Is(err, errAnyConnectLineUnavailable) {
		t.Fatalf("resolve after mid-query deactivate = %v, want %v", err, errAnyConnectLineUnavailable)
	}
	if elapsed >= dnsQueryTimeout-500*time.Millisecond {
		t.Fatalf("resolve took %v after bridge close, want well under %v", elapsed, dnsQueryTimeout)
	}
	if got := diag.snapshot().AnyConnectOutbound.DNSResolveErrors; got != 0 {
		t.Fatalf("dns_resolve_errors = %d, want 0 when bridge deactivates mid-query", got)
	}
}

func TestVPNOutboundResolveCountsTimeoutAndStopsRemainingServers(t *testing.T) {
	bridge, err := engine.NewVPNBridge("10.0.0.2", 1400)
	if err != nil {
		t.Fatalf("NewVPNBridge: %v", err)
	}
	defer bridge.Close()

	diag := &runtimeDiagnostics{}
	outbound := &vpnOutbound{
		line: newAnyConnectLineRuntime(
			bridge,
			[]netip.Addr{netip.MustParseAddr("10.0.0.53"), netip.MustParseAddr("10.0.0.54")},
		),
		diag: diag,
	}
	ctx, cancel := context.WithTimeout(context.Background(), 60*time.Millisecond)
	defer cancel()
	_, err = outbound.resolve(ctx, "internal.example")
	if !errors.Is(err, context.DeadlineExceeded) || !strings.Contains(err.Error(), "tunnel DNS") {
		t.Fatalf("resolve on deadline = %v, want deadline wrapped with tunnel DNS", err)
	}
	if got := diag.snapshot().AnyConnectOutbound.DNSResolveErrors; got != 1 {
		t.Fatalf("dns_resolve_errors = %d, want 1", got)
	}
}

func TestVPNOutboundDialContextCancelDoesNotCountTCPDialError(t *testing.T) {
	bridge, err := engine.NewVPNBridge("10.0.0.2", 1400)
	if err != nil {
		t.Fatalf("NewVPNBridge: %v", err)
	}
	defer bridge.Close()

	diag := &runtimeDiagnostics{}
	outbound := &vpnOutbound{
		line: newAnyConnectLineRuntime(bridge, nil),
		diag: diag,
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	_, err = outbound.DialContext(ctx, "tcp", M.SocksaddrFrom(netip.MustParseAddr("1.1.1.1"), 443))
	if err == nil {
		t.Fatal("expected cancelled dial to fail")
	}
	if got := diag.snapshot().AnyConnectOutbound.TCPDialErrors; got != 0 {
		t.Fatalf("tcp_dial_errors = %d, want 0 on caller cancel", got)
	}
}
