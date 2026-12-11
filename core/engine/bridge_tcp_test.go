package engine

import (
	"context"
	"io"
	"math/rand"
	"os"
	"testing"
	"time"

	"gvisor.dev/gvisor/pkg/buffer"
	"gvisor.dev/gvisor/pkg/tcpip"
	"gvisor.dev/gvisor/pkg/tcpip/adapters/gonet"
	"gvisor.dev/gvisor/pkg/tcpip/header"
	"gvisor.dev/gvisor/pkg/tcpip/link/channel"
	"gvisor.dev/gvisor/pkg/tcpip/network/ipv4"
	"gvisor.dev/gvisor/pkg/tcpip/stack"
	"gvisor.dev/gvisor/pkg/tcpip/transport/tcp"
)

func TestVPNBridgeTCPUsesSACKRecovery(t *testing.T) {
	bridge, err := NewVPNBridge("10.0.0.2", 1400)
	if err != nil {
		t.Fatalf("NewVPNBridge: %v", err)
	}
	defer bridge.Close()

	var sack tcpip.TCPSACKEnabled
	if err := bridge.s.TransportProtocolOption(tcp.ProtocolNumber, &sack); err != nil || !bool(sack) {
		t.Fatalf("SACK enabled = %v, err = %v; want true", sack, err)
	}
	var recovery tcpip.TCPRecovery
	if err := bridge.s.TransportProtocolOption(tcp.ProtocolNumber, &recovery); err != nil || recovery != 0 {
		t.Fatalf("TCP recovery = %v, err = %v; want 0 (RACK off)", recovery, err)
	}
	var cc tcpip.CongestionControlOption
	if err := bridge.s.TransportProtocolOption(tcp.ProtocolNumber, &cc); err != nil || cc != "reno" {
		t.Fatalf("congestion control = %q, err = %v; want reno", cc, err)
	}
}

// The remote server only uses SACK when the tunnel-side SYN offers it.
func TestVPNBridgeSYNOffersSACK(t *testing.T) {
	bridge, err := NewVPNBridge("10.0.0.2", 1400)
	if err != nil {
		t.Fatalf("NewVPNBridge: %v", err)
	}
	defer bridge.Close()

	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	go func() { _, _ = bridge.DialTCP(ctx, "198.51.100.1:443") }()

	pkt := bridge.ep.ReadContext(ctx)
	if pkt == nil {
		t.Fatal("no SYN written to the tunnel")
	}
	defer pkt.DecRef()
	ip := header.IPv4(pkt.ToView().AsSlice())
	seg := header.TCP(ip.Payload())
	if seg.Flags()&header.TCPFlagSyn == 0 {
		t.Fatalf("first packet flags = %v; want SYN", seg.Flags())
	}
	if opts := header.ParseSynOptions(seg.Options(), false); !opts.SACKPermitted {
		t.Fatal("SYN does not offer SACK-permitted")
	}
}

// lossyLink carries one direction between two channel endpoints with one-way
// delay and random loss. Delivery is FIFO, like a single tunnel, so loss is
// never confused with reordering. Its RNG and burst counter are not
// goroutine-safe: each direction needs its own link, so a burst started by a
// data packet only drops data packets and never reverse-direction ACKs.
type lossyLink struct {
	delay   time.Duration
	loss    float64 // probability that a loss burst starts at a packet
	burst   int     // packets dropped per loss event
	rng     *rand.Rand
	pending int
}

type delayedPacket struct {
	due  time.Time
	data []byte
}

func (l *lossyLink) pump(ctx context.Context, from *channel.Endpoint, to *channel.Endpoint) {
	queue := make(chan delayedPacket, 1<<16)
	go func() {
		for {
			select {
			case <-ctx.Done():
				return
			case p := <-queue:
				if wait := time.Until(p.due); wait > 0 {
					time.Sleep(wait)
				}
				in := stack.NewPacketBuffer(stack.PacketBufferOptions{Payload: buffer.MakeWithData(p.data)})
				to.InjectInbound(ipv4.ProtocolNumber, in)
				in.DecRef()
			}
		}
	}()
	for {
		pkt := from.ReadContext(ctx)
		if pkt == nil {
			return
		}
		data := append([]byte(nil), pkt.ToView().AsSlice()...)
		pkt.DecRef()
		if l.pending == 0 && l.rng.Float64() < l.loss {
			l.pending = max(l.burst, 1)
		}
		if l.pending > 0 {
			l.pending--
			continue
		}
		select {
		case queue <- delayedPacket{due: time.Now().Add(l.delay), data: data}:
		case <-ctx.Done():
			return
		}
	}
}

func newLossServerStack(t *testing.T, addr tcpip.Address, senderCC string) (*stack.Stack, *channel.Endpoint) {
	t.Helper()
	s := stack.New(stack.Options{
		NetworkProtocols:   []stack.NetworkProtocolFactory{ipv4.NewProtocol},
		TransportProtocols: []stack.TransportProtocolFactory{tcp.NewProtocol},
	})
	// Model a kernel/CDN sender: SACK on, as every mainstream server offers.
	if err := configureBridgeTCP(s); err != nil {
		t.Fatal(err)
	}
	cc := tcpip.CongestionControlOption(senderCC)
	if err := s.SetTransportProtocolOption(tcp.ProtocolNumber, &cc); err != nil {
		t.Fatalf("sender congestion control: %s", err)
	}
	// Linux servers detect loss with RACK, which needs the receiver's SACK.
	rack := tcpip.TCPRACKLossDetection
	if err := s.SetTransportProtocolOption(tcp.ProtocolNumber, &rack); err != nil {
		t.Fatalf("sender RACK: %s", err)
	}
	ep := channel.New(1024, 1400, "")
	if err := s.CreateNIC(1, ep); err != nil {
		t.Fatalf("create nic: %s", err)
	}
	if err := s.AddProtocolAddress(1, tcpip.ProtocolAddress{
		Protocol:          ipv4.ProtocolNumber,
		AddressWithPrefix: addr.WithPrefix(),
	}, stack.AddressProperties{}); err != nil {
		t.Fatalf("add addr: %s", err)
	}
	s.AddRoute(tcpip.Route{Destination: header.IPv4EmptySubnet, NIC: 1})
	return s, ep
}

// measureLossyDownload returns the goodput of a download from a SACK-capable
// server to the bridge over an emulated lossy, long-RTT tunnel.
func measureLossyDownload(t *testing.T, bridgeSACK bool, senderCC string, rtt time.Duration, loss float64, burst int, size int, seed int64) float64 {
	t.Helper()
	bridge, err := NewVPNBridge("10.0.0.2", 1400)
	if err != nil {
		t.Fatalf("NewVPNBridge: %v", err)
	}
	defer bridge.Close()
	if !bridgeSACK {
		off := tcpip.TCPSACKEnabled(false)
		bridge.s.SetTransportProtocolOption(tcp.ProtocolNumber, &off)
	}

	serverAddr := tcpip.AddrFrom4([4]byte{198, 51, 100, 1})
	server, serverEP := newLossServerStack(t, serverAddr, senderCC)
	defer server.Close()

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	uplink := &lossyLink{delay: rtt / 2, loss: loss, burst: burst, rng: rand.New(rand.NewSource(seed))}
	downlink := &lossyLink{delay: rtt / 2, loss: loss, burst: burst, rng: rand.New(rand.NewSource(seed + 1))}
	go uplink.pump(ctx, bridge.ep.Endpoint, serverEP)
	go downlink.pump(ctx, serverEP, bridge.ep.Endpoint)

	ln, err := gonet.ListenTCP(server, tcpip.FullAddress{NIC: 1, Addr: serverAddr, Port: 443}, ipv4.ProtocolNumber)
	if err != nil {
		t.Fatalf("listen: %v", err)
	}
	defer ln.Close()
	go func() {
		c, err := ln.Accept()
		if err != nil {
			return
		}
		defer c.Close()
		buf := make([]byte, 32<<10)
		for sent := 0; sent < size; sent += len(buf) {
			if _, err := c.Write(buf); err != nil {
				return
			}
		}
	}()

	dialCtx, dialCancel := context.WithTimeout(ctx, 10*time.Second)
	defer dialCancel()
	conn, err := bridge.DialTCP(dialCtx, "198.51.100.1:443")
	if err != nil {
		t.Fatalf("dial: %v", err)
	}
	defer conn.Close()
	start := time.Now()
	_ = conn.SetReadDeadline(start.Add(20 * time.Second))
	n, _ := io.CopyN(io.Discard, conn, int64(size))
	return float64(n) * 8 / time.Since(start).Seconds() / 1e6
}

// TestVPNBridgeLossyDownloadBenchmark compares download goodput into the bridge
// with and without SACK over an emulated lossy tunnel. The sender is gVisor with
// RACK and cubic, approximating but not equal to a production server stack, so
// treat the numbers as relative only. Opt in with XDIAL_BRIDGE_LOSS_BENCH=1; it
// takes about six minutes.
func TestVPNBridgeLossyDownloadBenchmark(t *testing.T) {
	if os.Getenv("XDIAL_BRIDGE_LOSS_BENCH") == "" {
		t.Skip("set XDIAL_BRIDGE_LOSS_BENCH=1 to run the lossy tunnel benchmark")
	}
	const (
		rtt  = 80 * time.Millisecond
		size = 8 << 20
	)
	cases := []struct {
		cc    string
		loss  float64
		burst int
	}{
		{"cubic", 0.002, 4},
		{"cubic", 0.005, 4},
		{"cubic", 0.005, 1},
	}
	for _, c := range cases {
		for _, sack := range []bool{false, true} {
			var results []float64
			for seed := int64(1); seed <= 3; seed++ {
				results = append(results, measureLossyDownload(t, sack, c.cc, rtt, c.loss, c.burst, size, seed))
			}
			t.Logf("sender=%s rtt=%v loss-events=%.1f%% burst=%d bridgeSACK=%v Mbps=%.1f / %.1f / %.1f",
				c.cc, rtt, c.loss*100, c.burst, sack, results[0], results[1], results[2])
		}
	}
}
