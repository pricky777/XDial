package engine

import (
	"encoding/binary"
	"sync/atomic"
)

// inboundTCPAuditEnabled gates the per-flow sequence audit of TCP segments the
// gateway delivers into the bridge. It is off in products; diagnostic tools
// enable it before connecting to measure loss on the path beyond the gateway,
// which the bridge's own sender-side counters cannot see for downloads.
var inboundTCPAuditEnabled atomic.Bool

// SetInboundTCPAudit enables the inbound TCP sequence audit for bridges
// created afterwards.
func SetInboundTCPAudit(enabled bool) {
	inboundTCPAuditEnabled.Store(enabled)
}

// InboundTCPAuditStats counts sequence holes and refills in TCP payload that
// arrives from the tunnel. A hole is a segment that starts beyond the next
// expected byte, so it approximates loss between the far sender and the
// gateway; refills are segments that start before it (retransmissions, or
// reordering that closes an earlier hole).
type InboundTCPAuditStats struct {
	Segments        uint64 `json:"segments"`
	PayloadBytes    uint64 `json:"payload_bytes"`
	Holes           uint64 `json:"holes"`
	HoleBytes       uint64 `json:"hole_bytes"`
	Refills         uint64 `json:"refills"`
	RefillBytes     uint64 `json:"refill_bytes"`
	TrackedFlows    uint64 `json:"tracked_flows"`
	FlowTableResets uint64 `json:"flow_table_resets"`
}

const maxInboundAuditFlows = 4096

type inboundFlowKey struct {
	src, dst     [4]byte
	sport, dport uint16
}

// inboundTCPAudit is written only by the bridge's single inbound goroutine;
// counters are atomic so diagnostics may read them concurrently.
type inboundTCPAudit struct {
	next map[inboundFlowKey]uint32

	segments        atomic.Uint64
	payloadBytes    atomic.Uint64
	holes           atomic.Uint64
	holeBytes       atomic.Uint64
	refills         atomic.Uint64
	refillBytes     atomic.Uint64
	trackedFlows    atomic.Uint64
	flowTableResets atomic.Uint64
}

func newInboundTCPAudit() *inboundTCPAudit {
	if !inboundTCPAuditEnabled.Load() {
		return nil
	}
	return &inboundTCPAudit{next: make(map[inboundFlowKey]uint32)}
}

func (a *inboundTCPAudit) observe(packet []byte) {
	if a == nil || len(packet) < 20 || packet[0]>>4 != 4 || packet[9] != 6 {
		return
	}
	ihl := int(packet[0]&0x0f) * 4
	total := int(binary.BigEndian.Uint16(packet[2:4]))
	if total > len(packet) {
		total = len(packet)
	}
	if ihl < 20 || total < ihl+20 {
		return
	}
	tcp := packet[ihl:total]
	dataOffset := int(tcp[12]>>4) * 4
	if dataOffset < 20 || dataOffset > len(tcp) {
		return
	}
	var key inboundFlowKey
	copy(key.src[:], packet[12:16])
	copy(key.dst[:], packet[16:20])
	key.sport = binary.BigEndian.Uint16(tcp[0:2])
	key.dport = binary.BigEndian.Uint16(tcp[2:4])
	seq := binary.BigEndian.Uint32(tcp[4:8])
	flags := tcp[13]
	payload := uint32(len(tcp) - dataOffset)

	if flags&0x02 != 0 { // SYN consumes one sequence number
		a.remember(key, seq+1)
		return
	}
	if flags&0x05 != 0 { // FIN or RST ends the flow
		delete(a.next, key)
		return
	}
	if payload == 0 {
		return
	}
	a.segments.Add(1)
	a.payloadBytes.Add(uint64(payload))
	end := seq + payload
	expected, known := a.next[key]
	if !known {
		a.remember(key, end)
		return
	}
	switch diff := int32(seq - expected); {
	case diff > 0:
		a.holes.Add(1)
		a.holeBytes.Add(uint64(diff))
		a.next[key] = end
	case diff < 0:
		a.refills.Add(1)
		a.refillBytes.Add(uint64(payload))
		if int32(end-expected) > 0 {
			a.next[key] = end
		}
	default:
		a.next[key] = end
	}
}

func (a *inboundTCPAudit) remember(key inboundFlowKey, next uint32) {
	if _, ok := a.next[key]; !ok {
		if len(a.next) >= maxInboundAuditFlows {
			clear(a.next)
			a.flowTableResets.Add(1)
		}
		a.trackedFlows.Add(1)
	}
	a.next[key] = next
}

func (a *inboundTCPAudit) stats() *InboundTCPAuditStats {
	if a == nil {
		return nil
	}
	return &InboundTCPAuditStats{
		Segments:        a.segments.Load(),
		PayloadBytes:    a.payloadBytes.Load(),
		Holes:           a.holes.Load(),
		HoleBytes:       a.holeBytes.Load(),
		Refills:         a.refills.Load(),
		RefillBytes:     a.refillBytes.Load(),
		TrackedFlows:    a.trackedFlows.Load(),
		FlowTableResets: a.flowTableResets.Load(),
	}
}
