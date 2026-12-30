// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package viewer

import (
	"encoding/binary"
	"sync"
	"sync/atomic"
	"time"

	"github.com/pepedd864/open-remote/internal/hostio"
	"github.com/pion/rtp"
)

const (
	fecRingSize       = 256
	fecMaxPending     = 64
	fecRecoveredQueue = 128
)

type fecMediaCopy struct {
	seq     int64
	ts      uint32
	valid   bool
	marker  bool
	pt      uint8
	payload []byte
}

type fecParityGroup struct {
	end     int64 // extended sequence when queued, not when replayed
	ssrc    uint32
	baseSeq uint16
	count   int
	xorTS   uint32
	xorLen  uint16
	xorMPT  byte
	xorBuf  []byte
}

type fecRSBlock struct {
	base        int64
	end         int64
	ssrc        uint32
	baseSeq     uint16
	k           int
	m           int
	maxPayload  int
	shardLen    int
	parities    [hostio.RSMaxParity][]byte
	parityCount int
}

type fecStreamReceiver struct {
	latest    int64
	ssrc      uint32
	ring      [fecRingSize]fecMediaCopy
	pending   []fecParityGroup
	rsPending []fecRSBlock
	out       chan *rtp.Packet
}

// fecReceiver reconstructs missing video RTP packets from either RTP-carried
// Reed-Solomon v2 blocks or legacy "fec-v1" XOR1 parity messages and injects
// recovered packets immediately (0 ms NACK wait) into receiveVideoFrames.
// Shared by all native Go viewers (macOS/Windows/Android/iOS); completely inert
// when connected to legacy hosts without FEC.
type fecReceiver struct {
	feedback feedbackRoutes
	mu       sync.Mutex
	streams  map[uint32]*fecStreamReceiver
	lastRSNs atomic.Int64
}

func (r *fecReceiver) rsActive(now time.Time) bool {
	if r == nil {
		return false
	}
	ns := r.lastRSNs.Load()
	return ns > 0 && now.Sub(time.Unix(0, ns)) < 2*time.Second
}

var viewerFECs sync.Map // map[*webrtc.PeerConnection]*fecReceiver

func newFECReceiver() *fecReceiver {
	return &fecReceiver{streams: make(map[uint32]*fecStreamReceiver)}
}

func (r *fecReceiver) getOrCreateLocked(ssrc uint32) *fecStreamReceiver {
	st := r.streams[ssrc]
	if st == nil {
		st = &fecStreamReceiver{ssrc: ssrc}
		r.streams[ssrc] = st
	}
	return st
}

// attach registers the live recovery channel for a video track's SSRC.
func (r *fecReceiver) attach(ssrc uint32) <-chan *rtp.Packet {
	r.mu.Lock()
	defer r.mu.Unlock()
	st := r.getOrCreateLocked(ssrc)
	st.out = make(chan *rtp.Packet, fecRecoveredQueue)
	return st.out
}

func (r *fecReceiver) detach(ssrc uint32) {
	r.mu.Lock()
	defer r.mu.Unlock()
	delete(r.streams, ssrc)
}

func (r *fecReceiver) onMedia(pkt *rtp.Packet) {
	if r == nil || pkt == nil || len(pkt.Payload) == 0 {
		return
	}
	r.mu.Lock()
	st := r.getOrCreateLocked(pkt.SSRC)
	if !st.store(pkt) || !st.mayComplete(pkt.SequenceNumber) {
		r.mu.Unlock()
		return
	}
	recovered := st.tryRecoverPending()
	out := st.out
	r.mu.Unlock()

	if out != nil {
		for _, rec := range recovered {
			select {
			case out <- rec:
			default:
			}
		}
	}
}

func (r *fecReceiver) onFEC(raw []byte) {
	if r == nil || len(raw) == 0 {
		return
	}
	if raw[0] == hostio.FECVersionRS {
		r.onFECRS(raw)
		return
	}
	if len(raw) <= hostio.FECHeaderLen || raw[0] != hostio.FECVersion {
		return
	}
	count := int(raw[1])
	if count <= 0 || count > 32 {
		return
	}
	g := fecParityGroup{
		baseSeq: binary.BigEndian.Uint16(raw[2:4]),
		ssrc:    binary.BigEndian.Uint32(raw[4:8]),
		count:   count,
		xorTS:   binary.BigEndian.Uint32(raw[8:12]),
		xorLen:  binary.BigEndian.Uint16(raw[12:14]),
		xorMPT:  raw[14],
		xorBuf:  raw[hostio.FECHeaderLen:], // borrowed only until onFEC returns
	}

	r.mu.Lock()
	st := r.getOrCreateLocked(g.ssrc)
	g.end = st.sequence(g.baseSeq) + int64(g.count-1)
	var recovered []*rtp.Packet
	if pkt, state := st.evaluate(g); state == fecRecovered {
		st.store(pkt)
		recovered = append(recovered, pkt)
		recovered = append(recovered, st.tryRecoverPending()...)
	} else if state == fecNeedMore {
		// Only an incomplete group outlives the DataChannel callback.
		g.xorBuf = append([]byte(nil), g.xorBuf...)
		st.pending = append(st.pending, g)
		if len(st.pending) > fecMaxPending {
			st.pending[0] = fecParityGroup{}
			st.pending = st.pending[1:]
		}
	}
	out := st.out
	r.mu.Unlock()

	if out != nil {
		for _, rec := range recovered {
			select {
			case out <- rec:
			default:
			}
		}
	}
}

func (r *fecReceiver) onFECRS(raw []byte) {
	if len(raw) <= hostio.FECRSHeaderLen+hostio.FECRSMetaLen {
		return
	}
	k := int(raw[1])
	m := int(raw[2])
	pIdx := int(raw[3])
	if k <= 0 || k > hostio.RSMaxData || m <= 0 || m > hostio.RSMaxParity || pIdx < 0 || pIdx >= m {
		return
	}
	baseSeq := binary.BigEndian.Uint16(raw[4:6])
	ssrc := binary.BigEndian.Uint32(raw[6:10])
	maxPayload := int(binary.BigEndian.Uint16(raw[10:12]))
	shardLen := hostio.FECRSMetaLen + maxPayload
	if maxPayload <= 0 || maxPayload > videoReceiveMTU || len(raw) != hostio.FECRSHeaderLen+shardLen {
		return
	}
	parityPayload := raw[hostio.FECRSHeaderLen:]
	r.lastRSNs.Store(time.Now().UnixNano())

	r.mu.Lock()
	st := r.getOrCreateLocked(ssrc)
	base := st.sequence(baseSeq)
	end := base + int64(k-1)
	if st.obsolete(end) {
		r.mu.Unlock()
		return
	}
	missing := st.countMissingRS(baseSeq, k)
	if missing == 0 {
		// Block already complete; remove any stale pending entry and skip copying.
		st.dropRSBlock(base, k)
		r.mu.Unlock()
		return
	}

	var recovered []*rtp.Packet
	// Fast path: 1 missing packet in block can be recovered immediately from
	// this single borrowed parity shard without touching rsPending.
	if missing == 1 {
		var tmp fecRSBlock
		tmp.base, tmp.end, tmp.ssrc, tmp.baseSeq = base, end, ssrc, baseSeq
		tmp.k, tmp.m, tmp.maxPayload, tmp.shardLen = k, m, maxPayload, shardLen
		tmp.parities[pIdx] = parityPayload
		tmp.parityCount = 1
		if pkts, state := st.evaluateRS(&tmp); state == fecRecovered {
			for _, pkt := range pkts {
				st.store(pkt)
				recovered = append(recovered, pkt)
			}
			st.dropRSBlock(base, k)
			recovered = append(recovered, st.tryRecoverPending()...)
		}
		out := st.out
		r.mu.Unlock()
		if out != nil {
			for _, rec := range recovered {
				select {
				case out <- rec:
				default:
				}
			}
		}
		return
	}

	// Find or create pending RS block.
	idx := -1
	for i := range st.rsPending {
		b := &st.rsPending[i]
		if b.base == base && b.k == k && b.m == m && b.shardLen == shardLen {
			idx = i
			break
		}
	}
	if idx < 0 {
		st.rsPending = append(st.rsPending, fecRSBlock{
			base:       base,
			end:        end,
			ssrc:       ssrc,
			baseSeq:    baseSeq,
			k:          k,
			m:          m,
			maxPayload: maxPayload,
			shardLen:   shardLen,
		})
		if len(st.rsPending) > fecMaxPending {
			st.rsPending[0] = fecRSBlock{}
			st.rsPending = st.rsPending[1:]
		}
		idx = len(st.rsPending) - 1
	}
	b := &st.rsPending[idx]
	if b.parities[pIdx] == nil {
		b.parities[pIdx] = append([]byte(nil), parityPayload...)
		b.parityCount++
	}
	if b.parityCount >= missing {
		if pkts, state := st.evaluateRS(b); state == fecRecovered {
			for _, pkt := range pkts {
				st.store(pkt)
				recovered = append(recovered, pkt)
			}
			st.rsPending[idx] = st.rsPending[len(st.rsPending)-1]
			st.rsPending[len(st.rsPending)-1] = fecRSBlock{}
			st.rsPending = st.rsPending[:len(st.rsPending)-1]
			recovered = append(recovered, st.tryRecoverPending()...)
		} else if state != fecNeedMore {
			st.rsPending[idx] = st.rsPending[len(st.rsPending)-1]
			st.rsPending[len(st.rsPending)-1] = fecRSBlock{}
			st.rsPending = st.rsPending[:len(st.rsPending)-1]
		}
	}
	out := st.out
	r.mu.Unlock()

	if out != nil {
		for _, rec := range recovered {
			select {
			case out <- rec:
			default:
			}
		}
	}
}

type fecEvalState int

const (
	fecComplete fecEvalState = iota
	fecRecovered
	fecNeedMore
	fecInvalid
)

// Map a 16-bit RTP sequence to the cycle nearest the media frontier.
// The first observation can be parity arriving ahead of the media.
// Only media advances the frontier. Reordered packets must not rewind it.
func (st *fecStreamReceiver) sequence(seq uint16) int64 {
	if st.latest == 0 {
		st.latest = 1<<16 + int64(seq)
	}
	return st.latest + int64(int16(seq-uint16(st.latest)))
}

// A pending group must not become valid again one full cycle later.
// V2 cannot use a repair that far behind even at its largest window.
func (st *fecStreamReceiver) obsolete(end int64) bool {
	return st.latest-end > maxHighRateReorder
}

func (st *fecStreamReceiver) store(pkt *rtp.Packet) bool {
	seq := st.sequence(pkt.SequenceNumber)
	st.latest = max(st.latest, seq)
	slot := &st.ring[pkt.SequenceNumber%fecRingSize]
	if slot.valid && slot.seq == seq {
		return false
	}
	// Only the locked FEC receiver reads this slot. Media and recovered
	// packets can both outlive a ring wrap, so never retain their buffers.
	cp := slot.payload
	if cap(cp) < len(pkt.Payload) || cap(cp) > videoReceiveMTU {
		cp = make([]byte, len(pkt.Payload))
	} else {
		cp = cp[:len(pkt.Payload)]
	}
	copy(cp, pkt.Payload)
	*slot = fecMediaCopy{
		valid:   true,
		seq:     seq,
		ts:      pkt.Timestamp,
		marker:  pkt.Marker,
		pt:      pkt.PayloadType,
		payload: cp,
	}
	return true
}

func (st *fecStreamReceiver) lookup(seq uint16) *fecMediaCopy {
	slot := &st.ring[seq%fecRingSize]
	if slot.valid && slot.seq == st.sequence(seq) {
		return slot
	}
	return nil
}

func (st *fecStreamReceiver) countMissingRS(baseSeq uint16, k int) int {
	missing := 0
	for i := 0; i < k; i++ {
		if st.lookup(baseSeq+uint16(i)) == nil {
			missing++
		}
	}
	return missing
}

func (st *fecStreamReceiver) dropRSBlock(base int64, k int) {
	keep := st.rsPending[:0]
	for _, b := range st.rsPending {
		if b.base == base && b.k == k {
			continue
		}
		keep = append(keep, b)
	}
	clear(st.rsPending[len(keep):])
	st.rsPending = keep
}

func (st *fecStreamReceiver) evaluateRS(b *fecRSBlock) ([]*rtp.Packet, fecEvalState) {
	if st.obsolete(b.end) {
		return nil, fecInvalid
	}
	var data [hostio.RSMaxData][]byte
	missing := 0
	for i := 0; i < b.k; i++ {
		m := st.lookup(b.baseSeq + uint16(i))
		if m == nil {
			missing++
			continue
		}
		if len(m.payload) > b.maxPayload {
			return nil, fecInvalid
		}
		shard := make([]byte, hostio.FECRSMetaLen+len(m.payload))
		binary.BigEndian.PutUint32(shard[0:4], m.ts)
		binary.BigEndian.PutUint16(shard[4:6], uint16(len(m.payload)))
		mpt := m.pt & 0x7F
		if m.marker {
			mpt |= 0x80
		}
		shard[6] = mpt
		copy(shard[hostio.FECRSMetaLen:], m.payload)
		data[i] = shard
	}
	if missing == 0 {
		return nil, fecComplete
	}
	if b.parityCount < missing {
		return nil, fecNeedMore
	}
	var pIdx [hostio.RSMaxParity]int
	var pData [hostio.RSMaxParity][]byte
	np := 0
	for p := 0; p < b.m; p++ {
		if b.parities[p] != nil {
			pIdx[np] = p
			pData[np] = b.parities[p]
			np++
		}
	}
	mIdx, recShards, ok := hostio.RSReconstruct(data[:b.k], pIdx[:np], pData[:np], b.shardLen)
	if !ok || len(mIdx) != len(recShards) {
		return nil, fecInvalid
	}
	pkts := make([]*rtp.Packet, 0, len(mIdx))
	for i, d := range mIdx {
		shard := recShards[i]
		ts := binary.BigEndian.Uint32(shard[0:4])
		plen := int(binary.BigEndian.Uint16(shard[4:6]))
		mpt := shard[6]
		if plen <= 0 || plen > b.maxPayload || hostio.FECRSMetaLen+plen > len(shard) {
			return nil, fecInvalid
		}
		payload := append([]byte(nil), shard[hostio.FECRSMetaLen:hostio.FECRSMetaLen+plen]...)
		pkts = append(pkts, &rtp.Packet{
			Header: rtp.Header{
				Version:        2,
				Marker:         mpt&0x80 != 0,
				PayloadType:    mpt & 0x7F,
				SequenceNumber: b.baseSeq + uint16(d),
				Timestamp:      ts,
				SSRC:           b.ssrc,
			},
			Payload: payload,
		})
	}
	return pkts, fecRecovered
}

func (st *fecStreamReceiver) evaluate(g fecParityGroup) (*rtp.Packet, fecEvalState) {
	if st.obsolete(g.end) {
		return nil, fecInvalid
	}
	missingCount := 0
	var missingSeq uint16
	for i := 0; i < g.count; i++ {
		seq := g.baseSeq + uint16(i)
		if st.lookup(seq) == nil {
			missingCount++
			missingSeq = seq
			if missingCount > 1 {
				return nil, fecNeedMore
			}
		}
	}
	if missingCount == 0 {
		return nil, fecComplete
	}
	ts := g.xorTS
	plen := g.xorLen
	mpt := g.xorMPT
	buf := make([]byte, len(g.xorBuf))
	copy(buf, g.xorBuf)
	for i := 0; i < g.count; i++ {
		seq := g.baseSeq + uint16(i)
		if seq == missingSeq {
			continue
		}
		m := st.lookup(seq)
		ts ^= m.ts
		plen ^= uint16(len(m.payload))
		mmpt := m.pt & 0x7F
		if m.marker {
			mmpt |= 0x80
		}
		mpt ^= mmpt
		limit := min(len(buf), len(m.payload))
		for j := 0; j < limit; j++ {
			buf[j] ^= m.payload[j]
		}
	}
	if int(plen) == 0 || int(plen) > len(buf) {
		return nil, fecInvalid
	}
	// The private scratch is now the recovered payload. Cap the slice
	// and avoid retaining oversized parity for a small packet.
	payload := buf[:plen:plen]
	if len(buf) > videoReceiveMTU {
		payload = append([]byte(nil), payload...)
	}
	return &rtp.Packet{
		Header: rtp.Header{
			Version:        2,
			Marker:         mpt&0x80 != 0,
			PayloadType:    mpt & 0x7F,
			SequenceNumber: missingSeq,
			Timestamp:      ts,
			SSRC:           g.ssrc,
		},
		Payload: payload,
	}, fecRecovered
}

// A pending group needs at least two packets. Only a newly stored
// member can change that. Once a recovery starts, keep the full cascade
// for overlapping groups. The uint16 difference handles sequence wrap.
func (st *fecStreamReceiver) mayComplete(seq uint16) bool {
	for i := range st.pending {
		g := &st.pending[i]
		if st.obsolete(g.end) || int(seq-g.baseSeq) < g.count {
			return true
		}
	}
	for i := range st.rsPending {
		b := &st.rsPending[i]
		if st.obsolete(b.end) || int(seq-b.baseSeq) < b.k {
			return true
		}
	}
	return false
}

func (st *fecStreamReceiver) tryRecoverPending() []*rtp.Packet {
	var all []*rtp.Packet
	for {
		progressed := false
		keep := st.pending[:0]
		for _, g := range st.pending {
			pkt, state := st.evaluate(g)
			switch state {
			case fecRecovered:
				st.store(pkt)
				all = append(all, pkt)
				progressed = true
			case fecNeedMore:
				keep = append(keep, g)
			}
		}
		clear(st.pending[len(keep):])
		st.pending = keep

		keepRS := st.rsPending[:0]
		for i := range st.rsPending {
			b := st.rsPending[i]
			pkts, state := st.evaluateRS(&b)
			switch state {
			case fecRecovered:
				for _, pkt := range pkts {
					st.store(pkt)
					all = append(all, pkt)
				}
				progressed = true
			case fecNeedMore:
				keepRS = append(keepRS, b)
			}
		}
		clear(st.rsPending[len(keepRS):])
		st.rsPending = keepRS

		if !progressed {
			break
		}
	}
	return all
}
