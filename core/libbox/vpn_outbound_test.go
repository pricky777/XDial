//go:build !windows

package libbox

import (
	"context"
	"errors"
	"net"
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

type fakePeerPacket struct {
	data []byte
	from net.Addr
}

type fakeVPNPacketConn struct {
	incoming chan fakePeerPacket
	writeFn  func(p []byte, addr net.Addr) (int, error)
}

func newFakeVPNPacketConn(writeFn func(p []byte, addr net.Addr) (int, error)) *fakeVPNPacketConn {
	return &fakeVPNPacketConn{
		incoming: make(chan fakePeerPacket, 16),
		writeFn:  writeFn,
	}
}

func (f *fakeVPNPacketConn) ReadFrom(p []byte) (int, net.Addr, error) {
	pkt, ok := <-f.incoming
	if !ok {
		return 0, nil, net.ErrClosed
	}
	n := copy(p, pkt.data)
	return n, pkt.from, nil
}

func (f *fakeVPNPacketConn) WriteTo(p []byte, addr net.Addr) (int, error) {
	if f.writeFn != nil {
		return f.writeFn(p, addr)
	}
	return len(p), nil
}

func (f *fakeVPNPacketConn) Close() error { return nil }
func (f *fakeVPNPacketConn) LocalAddr() net.Addr {
	return &net.UDPAddr{IP: net.IPv4(10, 0, 0, 2), Port: 5901}
}
func (f *fakeVPNPacketConn) SetDeadline(time.Time) error      { return nil }
func (f *fakeVPNPacketConn) SetReadDeadline(time.Time) error  { return nil }
func (f *fakeVPNPacketConn) SetWriteDeadline(time.Time) error { return nil }

func TestVPNPeerFilteredPacketConnRollsBackFirstWriteFailureAndPreservesConfirmedPeers(t *testing.T) {
	peerA := &net.UDPAddr{IP: net.IPv4(192, 0, 2, 10), Port: 5901}
	peerB := &net.UDPAddr{IP: net.IPv4(192, 0, 2, 20), Port: 5901}
	peerC := &net.UDPAddr{IP: net.IPv4(192, 0, 2, 30), Port: 5901}
	peerD := &net.UDPAddr{IP: net.IPv4(192, 0, 2, 40), Port: 5901}

	var mu sync.Mutex
	failNext := map[string]error{
		peerA.String(): errors.New("send failed"),
		peerD.String(): errors.New("send failed"),
	}
	raw := newFakeVPNPacketConn(func(p []byte, addr net.Addr) (int, error) {
		mu.Lock()
		err := failNext[addr.String()]
		delete(failNext, addr.String())
		mu.Unlock()
		if err != nil {
			return 0, err
		}
		return len(p), nil
	})

	conn := newVPNPeerFilteredPacketConn(raw)
	conn.maxPeers = 2

	// 1. First WriteTo(peerA) fails -> peerA must be rolled back (not admitted).
	if _, err := conn.WriteTo([]byte("probe-a"), peerA); err == nil {
		t.Fatal("first WriteTo(peerA) unexpectedly succeeded")
	}

	// 2. Confirm peerB and peerC (filling maxPeers = 2).
	if _, err := conn.WriteTo([]byte("hello-b"), peerB); err != nil {
		t.Fatalf("WriteTo(peerB): %v", err)
	}
	if _, err := conn.WriteTo([]byte("hello-c"), peerC); err != nil {
		t.Fatalf("WriteTo(peerC): %v", err)
	}

	// 3. A subsequent failed WriteTo(peerB) must NOT remove previously confirmed peerB.
	mu.Lock()
	failNext[peerB.String()] = errors.New("transient write error")
	mu.Unlock()
	if _, err := conn.WriteTo([]byte("retry-b"), peerB); err == nil {
		t.Fatal("second WriteTo(peerB) unexpectedly succeeded")
	}

	// 4. A failed first WriteTo(peerD) when table is full must roll back peerD
	//    without evicting confirmed peerB or peerC.
	if _, err := conn.WriteTo([]byte("probe-d"), peerD); err == nil {
		t.Fatal("first WriteTo(peerD) unexpectedly succeeded")
	}

	// Inject packets from failed peers (peerA, peerD) followed by confirmed peers (peerB, peerC).
	raw.incoming <- fakePeerPacket{data: []byte("drop-a"), from: peerA}
	raw.incoming <- fakePeerPacket{data: []byte("drop-d"), from: peerD}
	raw.incoming <- fakePeerPacket{data: []byte("ok-b"), from: peerB}
	raw.incoming <- fakePeerPacket{data: []byte("ok-c"), from: peerC}

	buf := make([]byte, 64)
	n, from, err := conn.ReadFrom(buf)
	if err != nil {
		t.Fatalf("ReadFrom #1: %v", err)
	}
	if string(buf[:n]) != "ok-b" || from.String() != peerB.String() {
		t.Fatalf("ReadFrom #1 = %q from %v, want ok-b from %v", buf[:n], from, peerB)
	}

	n, from, err = conn.ReadFrom(buf)
	if err != nil {
		t.Fatalf("ReadFrom #2: %v", err)
	}
	if string(buf[:n]) != "ok-c" || from.String() != peerC.String() {
		t.Fatalf("ReadFrom #2 = %q from %v, want ok-c from %v", buf[:n], from, peerC)
	}
}

func TestVPNPeerFilteredPacketConnAllowsConcurrentFastReplyAndHandlesConcurrentWriteRace(t *testing.T) {
	peerA := &net.UDPAddr{IP: net.IPv4(192, 0, 2, 11), Port: 5901}
	peerB := &net.UDPAddr{IP: net.IPv4(192, 0, 2, 22), Port: 5901}

	// Case 1: fast reply arrives while first WriteTo(peerA) is still in flight.
	enteredA := make(chan struct{})
	releaseA := make(chan struct{})

	// Case 2: two concurrent first writes to peerB; #1 fails while #2 is in flight and succeeds.
	var mu sync.Mutex
	callsB := 0
	enteredB1 := make(chan struct{})
	enteredB2 := make(chan struct{})
	releaseB1 := make(chan struct{})
	releaseB2 := make(chan struct{})

	raw := newFakeVPNPacketConn(func(p []byte, addr net.Addr) (int, error) {
		switch addr.String() {
		case peerA.String():
			close(enteredA)
			<-releaseA
			return len(p), nil
		case peerB.String():
			mu.Lock()
			callsB++
			call := callsB
			mu.Unlock()
			if call == 1 {
				close(enteredB1)
				<-releaseB1
				return 0, errors.New("write 1 failed")
			}
			close(enteredB2)
			<-releaseB2
			return len(p), nil
		default:
			return len(p), nil
		}
	})

	conn := newVPNPeerFilteredPacketConn(raw)

	writeADone := make(chan error, 1)
	go func() {
		_, err := conn.WriteTo([]byte("hello-a"), peerA)
		writeADone <- err
	}()
	<-enteredA

	// Fast reply arrives before WriteTo(peerA) returns.
	raw.incoming <- fakePeerPacket{data: []byte("fast-reply-a"), from: peerA}
	buf := make([]byte, 64)
	n, from, err := conn.ReadFrom(buf)
	if err != nil {
		t.Fatalf("ReadFrom fast reply: %v", err)
	}
	if string(buf[:n]) != "fast-reply-a" || from.String() != peerA.String() {
		t.Fatalf("fast reply = %q from %v, want fast-reply-a from %v", buf[:n], from, peerA)
	}
	close(releaseA)
	if err := <-writeADone; err != nil {
		t.Fatalf("WriteTo(peerA): %v", err)
	}

	// Concurrent first writes to peerB: write #1 fails while write #2 is still in flight.
	writeB1Done := make(chan error, 1)
	writeB2Done := make(chan error, 1)
	go func() {
		_, err := conn.WriteTo([]byte("b-1"), peerB)
		writeB1Done <- err
	}()
	<-enteredB1
	go func() {
		_, err := conn.WriteTo([]byte("b-2"), peerB)
		writeB2Done <- err
	}()
	<-enteredB2

	close(releaseB1)
	if err := <-writeB1Done; err == nil {
		t.Fatal("WriteTo(peerB) #1 unexpectedly succeeded")
	}

	// While write #2 is still in flight, peerB must remain admitted; after write #2 succeeds, it stays confirmed.
	raw.incoming <- fakePeerPacket{data: []byte("during-b2"), from: peerB}
	n, from, err = conn.ReadFrom(buf)
	if err != nil {
		t.Fatalf("ReadFrom during b2: %v", err)
	}
	if string(buf[:n]) != "during-b2" || from.String() != peerB.String() {
		t.Fatalf("during-b2 = %q from %v, want during-b2 from %v", buf[:n], from, peerB)
	}

	close(releaseB2)
	if err := <-writeB2Done; err != nil {
		t.Fatalf("WriteTo(peerB) #2: %v", err)
	}

	raw.incoming <- fakePeerPacket{data: []byte("after-b2"), from: peerB}
	n, from, err = conn.ReadFrom(buf)
	if err != nil {
		t.Fatalf("ReadFrom after b2: %v", err)
	}
	if string(buf[:n]) != "after-b2" || from.String() != peerB.String() {
		t.Fatalf("after-b2 = %q from %v, want after-b2 from %v", buf[:n], from, peerB)
	}
}

func TestVPNPeerFilteredPacketConnFullTableConcurrentResendDoesNotEvictForTentativePeer(t *testing.T) {
	peerA := &net.UDPAddr{IP: net.IPv4(192, 0, 2, 101), Port: 5901}
	peerB := &net.UDPAddr{IP: net.IPv4(192, 0, 2, 102), Port: 5901}
	peerC := &net.UDPAddr{IP: net.IPv4(192, 0, 2, 103), Port: 5901}
	peerD := &net.UDPAddr{IP: net.IPv4(192, 0, 2, 104), Port: 5901}

	enteredC := make(chan struct{})
	releaseC := make(chan struct{})

	raw := newFakeVPNPacketConn(func(p []byte, addr net.Addr) (int, error) {
		if addr.String() == peerC.String() {
			close(enteredC)
			<-releaseC
			return 0, errors.New("peerC first send failed")
		}
		return len(p), nil
	})

	conn := newVPNPeerFilteredPacketConn(raw)
	conn.maxPeers = 2

	// 1. Fill the table with two confirmed peers: peerA (oldest) and peerB.
	if _, err := conn.WriteTo([]byte("a-1"), peerA); err != nil {
		t.Fatalf("WriteTo(peerA): %v", err)
	}
	if _, err := conn.WriteTo([]byte("b-1"), peerB); err != nil {
		t.Fatalf("WriteTo(peerB): %v", err)
	}

	// 2. Start a first send to a new target peerC (tentative entry in flight).
	writeCDone := make(chan error, 1)
	go func() {
		_, err := conn.WriteTo([]byte("c-1"), peerC)
		writeCDone <- err
	}()
	<-enteredC

	// 3. While peerC is still in flight, resend to existing confirmed peerB.
	//    Eviction must count confirmed peers only, so peerA must NOT be evicted.
	if _, err := conn.WriteTo([]byte("b-2"), peerB); err != nil {
		t.Fatalf("resend WriteTo(peerB): %v", err)
	}

	// 4. Now peerC's first send fails and rolls back.
	close(releaseC)
	if err := <-writeCDone; err == nil {
		t.Fatal("WriteTo(peerC) unexpectedly succeeded")
	}

	// 5. Verify peerC is dropped while both confirmed peerA and peerB still receive replies.
	raw.incoming <- fakePeerPacket{data: []byte("drop-c"), from: peerC}
	raw.incoming <- fakePeerPacket{data: []byte("ok-a"), from: peerA}
	raw.incoming <- fakePeerPacket{data: []byte("ok-b"), from: peerB}

	buf := make([]byte, 64)
	n, from, err := conn.ReadFrom(buf)
	if err != nil {
		t.Fatalf("ReadFrom #1: %v", err)
	}
	if string(buf[:n]) != "ok-a" || from.String() != peerA.String() {
		t.Fatalf("ReadFrom #1 = %q from %v, want ok-a from %v", buf[:n], from, peerA)
	}

	n, from, err = conn.ReadFrom(buf)
	if err != nil {
		t.Fatalf("ReadFrom #2: %v", err)
	}
	if string(buf[:n]) != "ok-b" || from.String() != peerB.String() {
		t.Fatalf("ReadFrom #2 = %q from %v, want ok-b from %v", buf[:n], from, peerB)
	}

	// 6. Confirming a genuinely new peerD (3rd confirmed peer > maxPeers=2) must evict the oldest confirmed peer (peerA).
	if _, err := conn.WriteTo([]byte("d-1"), peerD); err != nil {
		t.Fatalf("WriteTo(peerD): %v", err)
	}
	raw.incoming <- fakePeerPacket{data: []byte("drop-evicted-a"), from: peerA}
	raw.incoming <- fakePeerPacket{data: []byte("ok-d"), from: peerD}
	n, from, err = conn.ReadFrom(buf)
	if err != nil {
		t.Fatalf("ReadFrom #3: %v", err)
	}
	if string(buf[:n]) != "ok-d" || from.String() != peerD.String() {
		t.Fatalf("ReadFrom #3 = %q from %v, want ok-d from %v", buf[:n], from, peerD)
	}
}
