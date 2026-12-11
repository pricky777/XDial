package engine

import (
	"encoding/binary"
	"testing"
)

func auditSegment(seq uint32, flags byte, payload int) []byte {
	packet := make([]byte, 40+payload)
	packet[0] = 0x45
	binary.BigEndian.PutUint16(packet[2:4], uint16(len(packet)))
	packet[9] = 6
	copy(packet[12:16], []byte{203, 0, 113, 1})
	copy(packet[16:20], []byte{10, 0, 0, 2})
	binary.BigEndian.PutUint16(packet[20:22], 443)
	binary.BigEndian.PutUint16(packet[22:24], 50000)
	binary.BigEndian.PutUint32(packet[24:28], seq)
	packet[32] = 5 << 4
	packet[33] = flags
	return packet
}

func TestInboundTCPAuditCountsHolesAndRefills(t *testing.T) {
	SetInboundTCPAudit(true)
	defer SetInboundTCPAudit(false)
	audit := newInboundTCPAudit()

	const ack = 0x10
	audit.observe(auditSegment(0xfffffa00, 0x12, 0)) // SYN-ACK near wrap
	seq := uint32(0xfffffa01)
	audit.observe(auditSegment(seq, ack, 1000)) // in order across the wrap
	seq += 1000
	audit.observe(auditSegment(seq+2000, ack, 1000)) // two segments lost
	audit.observe(auditSegment(seq, ack, 1000))      // first refill
	audit.observe(auditSegment(seq+1000, ack, 1000)) // second refill
	audit.observe(auditSegment(seq+3000, ack, 1000)) // in order after recovery
	audit.observe(auditSegment(seq+4000, ack, 0))    // pure ACK ignored

	got := audit.stats()
	want := InboundTCPAuditStats{
		Segments: 5, PayloadBytes: 5000,
		Holes: 1, HoleBytes: 2000,
		Refills: 2, RefillBytes: 2000,
		TrackedFlows: 1,
	}
	if *got != want {
		t.Fatalf("audit = %+v, want %+v", *got, want)
	}
}

func TestInboundTCPAuditDisabledByDefault(t *testing.T) {
	if audit := newInboundTCPAudit(); audit != nil {
		t.Fatal("audit enabled without SetInboundTCPAudit")
	}
	var audit *inboundTCPAudit
	audit.observe(auditSegment(1, 0x10, 100))
	if audit.stats() != nil {
		t.Fatal("nil audit reported stats")
	}
}
