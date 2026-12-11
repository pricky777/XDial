//go:build !windows

package main

import (
	"net"
	"strings"
	"testing"
)

func freeLoopbackPort(t *testing.T) int {
	t.Helper()
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen: %v", err)
	}
	defer listener.Close()
	return listener.Addr().(*net.TCPAddr).Port
}

// TestSelfTestReachesTunnel covers the startup path that a real run needs
// before it can reach the gateway: Underlay setup, AnyConnect handshake, the
// sing-box SOCKS inbound and the vpn outbound through the bridge.
func TestSelfTestReachesTunnel(t *testing.T) {
	if _, err := routedInterface("1.1.1.1:53"); err != nil {
		t.Skipf("no routed IPv4 interface: %v", err)
	}
	report, err := runSelfTest(freeLoopbackPort(t), "")
	if err != nil {
		t.Fatalf("self test: %v", err)
	}
	if !strings.Contains(report, "tunnel-syn=ok") {
		t.Fatalf("unexpected report %q", report)
	}
}
