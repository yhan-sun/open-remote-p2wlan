// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package agent

import (
	"encoding/binary"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/pepedd864/open-remote/internal/hostio"
	"github.com/pion/interceptor"
	"github.com/pion/rtp"
	"github.com/pion/webrtc/v4"
)

const (
	// Adaptive FEC activation thresholds:
	// - High-RTT path (>=35 ms, where every NACK stalls >=100 ms): enable at >=0.3% loss.
	// - Low-RTT path (<35 ms, LAN): enable only at >=1.5% loss (protects large IDRs & small frames).
	// - Normal clean network (0% loss): completely OFF -> 0 bytes/s overhead.
	fecHighRTTThreshold  = 35 * time.Millisecond
	fecHighRTTLoss       = 3  // >=0.3% (any non-zero RTCP FractionLost >= 1 on high-RTT paths)
	fecLowRTTLoss        = 15 // 1.5%
	fecHoldDuration      = 15 * time.Second
	fecCongestSuppress   = 2 * time.Second // ignore delayed RTCP RR loss for 2 s after queue tail-drop
	fecLowBitrateCeiling = 2_000_000       // <2 Mbps actual video rate: prioritize small interactive frames
	fecInteractiveCeil   = 1_000_000       // <1 Mbps interactive traffic keeps small-frame parity even if queued
	fecSmallSingleMax    = 900             // single-packet frame payload size eligible for 1:1 parity
	fecSmallFrameMaxPkts = 4               // small frame packet count eligible for per-frame parity
	fecMaxGroupSize      = 16
	fecRSMaxPBlock       = 16
	fecRSMaxIDRBlock     = 20
	fecRSMaxPayload      = 1360     // keep 12B RS hdr + 8B meta + payload + RTP/SRTP/UDP < 1500 MTU
	fecMaxBufferedBytes  = 16 << 10 // drop legacy PR-SCTP parity if buffer >16 KB
)

// fecSender adds adaptive forward error correction to video RTP streams.
// When the viewer advertises a=x-openremote-fec-rtp:rs1, systematic Cauchy
// Reed-Solomon parity packets travel directly over RTP/SRTP on the stream's
// RTX SSRC (PayloadType 122), avoiding SCTP congestion-window collapses under
// heavy random loss and leaving control/input data channels untouched.
// Older viewers advertising only a=x-openremote-fec:xor1 keep the unordered,
// 0-retransmit PR-SCTP data channel ("fec-v1") with single-parity XOR1.
type fecSender struct {
	pacer *senderPacer
	interceptor.NoOp

	// Atomic metrics updated on applyBitrate (~1-10 Hz) so the RTP hot path is lock-free when OFF.
	active          atomic.Bool
	rtpEnabled      atomic.Bool
	rsEnabled       atomic.Bool
	spare           atomic.Bool
	epoch           atomic.Uint64
	lossPerm        atomic.Int32
	rttMs           atomic.Int32
	sentRate        atomic.Int64
	congested       atomic.Bool
	dc              atomic.Pointer[webrtc.DataChannel]
	holdUntilNs     atomic.Int64
	lastCongestedNs atomic.Int64

	mu      sync.Mutex
	peer    *webrtc.PeerConnection
	closed  bool
	streams map[uint32]*fecStream
}

type fecStream struct {
	mu          sync.Mutex
	ssrc        uint32
	rtxSSRC     uint32
	hevc        bool
	h264        bool
	epoch       uint64
	hasMaxSeq   bool
	maxSeq      uint16
	frameTS     uint32
	frameActive bool
	frameIDR    bool
	framePkts   int

	// Legacy XOR1 (v1) accumulator.
	baseSeq uint16
	nextSeq uint16
	count   int
	xorTS   uint32
	xorLen  uint16
	xorMPT  byte
	xorBuf  []byte

	// Systematic Cauchy Reed-Solomon (v2) block accumulator.
	rsBaseSeq    uint16
	rsNextSeq    uint16
	rsCount      int
	rsMaxPayload int
	rsShards     [hostio.RSMaxData][]byte
}

var senderFECs sync.Map // map[*webrtc.PeerConnection]*fecSender

type fecSenderFactory struct{ sender *fecSender }

func (f fecSenderFactory) NewInterceptor(string) (interceptor.Interceptor, error) {
	return f.sender, nil
}

func newFECSender() *fecSender {
	return &fecSender{streams: make(map[uint32]*fecStream)}
}

func (f *fecSender) bind(pc *webrtc.PeerConnection) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if !f.closed {
		f.peer = pc
		senderFECs.Store(pc, f)
	}
}

func (f *fecSender) setChannel(dc *webrtc.DataChannel) {
	f.dc.Store(dc)
}

func (f *fecSender) setRTPEnabled(enabled bool) {
	f.rtpEnabled.Store(enabled)
}

func (f *fecSender) setRSEnabled(enabled bool) {
	f.rsEnabled.Store(enabled)
}

func (f *fecSender) Close() error {
	f.mu.Lock()
	if !f.closed {
		f.closed = true
		if f.peer != nil {
			senderFECs.Delete(f.peer)
		}
		f.dc.Store(nil)
		f.rtpEnabled.Store(false)
		f.rsEnabled.Store(false)
	}
	f.mu.Unlock()
	return nil
}

// updateMetrics adjusts adaptive FEC state from live loss, RTT, sent bitrate,
// congestion state (local pacer or real bottleneck queue/drop-bound pressure),
// and whether the minRTT baseline has warmed up. On a clean network (loss == 0)
// or pure rate-limited congestion (tail-drop only), active stays false -> 0 bytes/s overhead.
func (f *fecSender) updateMetrics(now time.Time, lossPermille int, curRTT time.Duration, sentRate int, congested, rttReady bool) {
	f.lossPerm.Store(int32(lossPermille))
	f.rttMs.Store(int32(curRTT / time.Millisecond))
	if sentRate >= 0 {
		f.sentRate.Store(int64(sentRate))
	}
	f.congested.Store(congested)
	nowNs := now.UnixNano()
	if congested {
		f.lastCongestedNs.Store(nowNs)
	}
	lastCong := f.lastCongestedNs.Load()
	recentCongestion := lastCong > 0 && nowNs-lastCong < int64(fecCongestSuppress)

	// Never trigger FEC from bottleneck queue tail-drop (or delayed RTCP RR reports
	// arriving right after a queue drains), and wait for the 2 s minRTT baseline
	// warmup unless traffic is low-rate interactive (<1 Mbps, cannot saturate a pipe).
	interactive := sentRate < fecInteractiveCeil
	allowTrigger := !congested && !recentCongestion && (rttReady || interactive)
	trigger := allowTrigger && ((lossPermille >= fecHighRTTLoss && curRTT >= fecHighRTTThreshold) || lossPermille >= fecLowRTTLoss)
	if trigger {
		f.holdUntilNs.Store(now.Add(fecHoldDuration).UnixNano())
		if !f.active.Swap(true) {
			f.epoch.Add(1)
		}
		return
	}
	if holdUntil := f.holdUntilNs.Load(); holdUntil > 0 && nowNs < holdUntil {
		if !f.active.Swap(true) {
			f.epoch.Add(1)
		}
		return
	}
	f.active.Store(false)
}

func (f *fecSender) useRTPTransport(rtxSSRC uint32) bool {
	return f.rtpEnabled.Load() && rtxSSRC != 0 && f.pacer != nil
}

func (f *fecSender) useRSCoding() bool {
	return f.rsEnabled.Load() || f.rtpEnabled.Load()
}

func (f *fecSender) BindLocalStream(info *interceptor.StreamInfo, writer interceptor.RTPWriter) interceptor.RTPWriter {
	mime := strings.ToLower(info.MimeType)
	if !strings.HasPrefix(mime, "video/") {
		return writer
	}
	mediaSSRC := info.SSRC
	rtxSSRC := info.SSRCRetransmission
	st := &fecStream{
		ssrc:    mediaSSRC,
		rtxSSRC: rtxSSRC,
		hevc:    strings.Contains(mime, "h265") || strings.Contains(mime, "hevc"),
		h264:    strings.Contains(mime, "h264"),
	}
	f.mu.Lock()
	f.streams[mediaSSRC] = st
	f.mu.Unlock()

	return interceptor.RTPWriterFunc(func(header *rtp.Header, payload []byte, attrs interceptor.Attributes) (int, error) {
		n, err := writer.Write(header, payload, attrs)
		if err != nil || header.SSRC != mediaSSRC || len(payload) == 0 {
			return n, err
		}
		if !f.active.Load() {
			return n, err
		}
		if f.useRTPTransport(rtxSSRC) {
			var msgs [][]byte
			if f.useRSCoding() {
				msgs = f.processPacketRS(st, header, payload)
			} else if msg := f.processPacket(st, header, payload); msg != nil {
				msgs = [][]byte{msg}
			}
			for _, msg := range msgs {
				if f.pacer.reserveFEC(time.Now(), len(msg)) {
					_ = f.pacer.writeFEC(mediaSSRC, &rtp.Header{
						Version:     2,
						PayloadType: hostio.FECRTPPayloadType,
						SSRC:        rtxSSRC,
						Timestamp:   header.Timestamp,
					}, msg)
				}
			}
			return n, err
		}
		dc := f.dc.Load()
		if dc == nil || dc.ReadyState() != webrtc.DataChannelStateOpen {
			return n, err
		}
		if f.useRSCoding() {
			for _, msg := range f.processPacketRS(st, header, payload) {
				if dc.BufferedAmount() < fecMaxBufferedBytes && (f.pacer == nil || f.pacer.reserveFEC(time.Now(), len(msg))) {
					_ = dc.Send(msg)
				}
			}
			return n, err
		}
		if msg := f.processPacket(st, header, payload); msg != nil {
			if dc.BufferedAmount() < fecMaxBufferedBytes && (f.pacer == nil || f.pacer.reserveFEC(time.Now(), len(msg))) {
				_ = dc.Send(msg)
			}
		}
		return n, err
	})
}

func (f *fecSender) UnbindLocalStream(info *interceptor.StreamInfo) {
	f.mu.Lock()
	delete(f.streams, info.SSRC)
	f.mu.Unlock()
}

// groupSize decides the legacy XOR1 protection group size (0 = skip parity for this packet).
func (f *fecSender) groupSize(isIDR bool, framePkts, payloadLen int, marker bool) int {
	loss := int(f.lossPerm.Load())
	rttMs := int(f.rttMs.Load())
	sent := int(f.sentRate.Load())
	congested := f.congested.Load()
	lowRate := sent > 0 && sent < fecLowBitrateCeiling

	// Priority 1: low-bitrate interactive small frames (e.g. 2K120 click/drag at 0.27 Mbps).
	// Single-packet frames get 1:1 immediate parity (0 ms recovery latency); 2-4 packet
	// frames get 1 parity packet at Marker (unless a rate-limited video pipe >1 Mbps is congested).
	if lowRate {
		if framePkts == 1 && marker && payloadLen <= fecSmallSingleMax {
			return 1
		}
		if framePkts <= fecSmallFrameMaxPkts && (!congested || sent < fecInteractiveCeil) {
			return fecSmallFrameMaxPkts
		}
	}

	// Priority 2: IDR keyframes (prevent multi-second PLI/recovery loops).
	if isIDR {
		switch {
		case loss >= 60:
			return 3
		case loss >= 30:
			return 4
		case loss >= 15:
			return 6
		default:
			return 8
		}
	}

	// Priority 3: normal high-bitrate P-frames. Skip when bottleneck queue is congested
	// so parity never amplifies tail-drop on rate-limited links (e.g. weak_bw5).
	if congested {
		return 0
	}
	if loss < 10 && rttMs < int(fecHighRTTThreshold/time.Millisecond) {
		return 0
	}
	switch {
	case loss >= 60:
		return 4
	case loss >= 40:
		return 6
	case loss >= 20:
		return 8
	case loss >= 10:
		return 12
	default:
		if rttMs >= int(fecHighRTTThreshold/time.Millisecond) {
			return 10
		}
		return 0
	}
}

// rsParityCount decides how many Reed-Solomon parity shards m to emit for a
// completed block of k source packets. Returns 0 when parity is skipped.
func (f *fecSender) rsParityCount(isIDR bool, k, framePkts, payloadLen int, marker bool) int {
	if k <= 0 {
		return 0
	}
	loss := int(f.lossPerm.Load())
	rttMs := int(f.rttMs.Load())
	sent := int(f.sentRate.Load())
	congested := f.congested.Load()
	lowRate := sent > 0 && sent < fecLowBitrateCeiling

	// Priority 1: low-bitrate interactive small frames (clicks/drags).
	if lowRate && framePkts <= fecSmallFrameMaxPkts && (!congested || sent < fecInteractiveCeil) {
		if framePkts == 1 && marker && payloadLen <= fecSmallSingleMax {
			if loss >= 60 {
				return 2
			}
			return 1
		}
		if loss >= 60 {
			return min(3, max(2, k))
		}
		return 1
	}

	// Priority 2: IDR keyframes.
	if isIDR {
		switch {
		case loss >= 80:
			return min(12, max(2, (k*45+99)/100+1))
		case loss >= 50:
			return min(10, max(2, (k*35+99)/100+1))
		case loss >= 25:
			return min(8, max(2, (k*25+99)/100))
		default:
			return max(1, (k*15+99)/100)
		}
	}

	// Priority 3: normal P-frames. Never amplify bottleneck tail-drop.
	if congested {
		return 0
	}
	if loss < 10 && rttMs < int(fecHighRTTThreshold/time.Millisecond) {
		return 0
	}
	switch {
	case loss >= 80:
		m := min(10, max(2, (k*35+99)/100+1))
		// At long RTT a residual erasure can stall all dependent pictures
		// for a full round trip. reserveFEC still charges every shard.
		if k >= 2 && m < 10 && f.spare.Load() {
			m++
		}
		return m
	case loss >= 50:
		return min(8, max(2, (k*25+99)/100+1))
	case loss >= 25:
		return min(6, max(1, (k*18+99)/100))
	case loss >= 10:
		return 1
	default:
		if rttMs >= int(fecHighRTTThreshold/time.Millisecond) {
			return 1
		}
		return 0
	}
}

func (f *fecSender) processPacketRS(st *fecStream, header *rtp.Header, payload []byte) [][]byte {
	st.mu.Lock()
	defer st.mu.Unlock()

	if curEpoch := f.epoch.Load(); st.epoch != curEpoch {
		st.epoch = curEpoch
		st.hasMaxSeq = false
		st.frameActive = false
		st.resetGroup()
		st.resetRS()
	}
	if st.hasMaxSeq && int16(header.SequenceNumber-st.maxSeq) <= 0 {
		return nil
	}
	st.maxSeq = header.SequenceNumber
	st.hasMaxSeq = true

	if !st.frameActive || st.frameTS != header.Timestamp {
		st.frameActive = true
		st.frameTS = header.Timestamp
		st.frameIDR = isRTPKeyframePayload(payload, st.hevc, st.h264)
		st.framePkts = 0
		if st.rsCount > 0 {
			st.resetRS()
		}
	}
	st.framePkts++
	if !st.frameIDR && st.framePkts <= 4 && isRTPKeyframePayload(payload, st.hevc, st.h264) {
		st.frameIDR = true
	}

	if len(payload) > fecRSMaxPayload {
		st.resetRS()
		if header.Marker {
			st.frameActive = false
		}
		return nil
	}

	if st.rsCount > 0 && header.SequenceNumber != st.rsNextSeq {
		st.resetRS()
	}
	if st.rsCount == 0 {
		st.rsBaseSeq = header.SequenceNumber
		st.rsNextSeq = header.SequenceNumber
	}

	idx := st.rsCount
	needLen := hostio.FECRSMetaLen + len(payload)
	buf := st.rsShards[idx]
	if cap(buf) < needLen || cap(buf) > hostio.FECRSMetaLen+fecRSMaxPayload {
		buf = make([]byte, needLen)
	} else {
		buf = buf[:needLen]
	}
	binary.BigEndian.PutUint32(buf[0:4], header.Timestamp)
	binary.BigEndian.PutUint16(buf[4:6], uint16(len(payload)))
	mpt := header.PayloadType & 0x7F
	if header.Marker {
		mpt |= 0x80
	}
	buf[6] = mpt
	buf[7] = 0
	copy(buf[hostio.FECRSMetaLen:], payload)
	st.rsShards[idx] = buf
	st.rsCount++
	st.rsNextSeq = header.SequenceNumber + 1
	if len(payload) > st.rsMaxPayload {
		st.rsMaxPayload = len(payload)
	}

	kMax := fecRSMaxPBlock
	if st.frameIDR {
		kMax = fecRSMaxIDRBlock
	}
	flush := st.rsCount >= kMax || header.Marker
	if header.Marker {
		st.frameActive = false
	}
	if !flush {
		return nil
	}
	m := f.rsParityCount(st.frameIDR, st.rsCount, st.framePkts, len(payload), header.Marker)
	if m <= 0 {
		st.resetRS()
		return nil
	}
	msgs := st.marshalRS(m)
	st.resetRS()
	return msgs
}

func (st *fecStream) marshalRS(m int) [][]byte {
	k := st.rsCount
	if k <= 0 || k > hostio.RSMaxData || m <= 0 || m > hostio.RSMaxParity || st.rsMaxPayload <= 0 {
		return nil
	}
	shardLen := hostio.FECRSMetaLen + st.rsMaxPayload
	shards := st.rsShards[:k]
	out := make([][]byte, m)
	for p := 0; p < m; p++ {
		msg := make([]byte, hostio.FECRSHeaderLen+shardLen)
		msg[0] = hostio.FECVersionRS
		msg[1] = byte(k)
		msg[2] = byte(m)
		msg[3] = byte(p)
		binary.BigEndian.PutUint16(msg[4:6], st.rsBaseSeq)
		binary.BigEndian.PutUint32(msg[6:10], st.ssrc)
		binary.BigEndian.PutUint16(msg[10:12], uint16(st.rsMaxPayload))
		hostio.RSEncodeParity(msg[hostio.FECRSHeaderLen:], shards, p)
		out[p] = msg
	}
	return out
}

func (st *fecStream) resetRS() {
	st.rsCount = 0
	st.rsMaxPayload = 0
}

func (f *fecSender) processPacket(st *fecStream, header *rtp.Header, payload []byte) []byte {
	st.mu.Lock()
	defer st.mu.Unlock()

	if curEpoch := f.epoch.Load(); st.epoch != curEpoch {
		st.epoch = curEpoch
		st.hasMaxSeq = false
		st.frameActive = false
		st.resetGroup()
		st.resetRS()
	}
	// Ignore NACK retransmissions on the same media SSRC (older sequence numbers)
	// so they never disrupt an in-progress XOR group.
	if st.hasMaxSeq && int16(header.SequenceNumber-st.maxSeq) <= 0 {
		return nil
	}
	st.maxSeq = header.SequenceNumber
	st.hasMaxSeq = true

	if !st.frameActive || st.frameTS != header.Timestamp {
		st.frameActive = true
		st.frameTS = header.Timestamp
		st.frameIDR = isRTPKeyframePayload(payload, st.hevc, st.h264)
		st.framePkts = 0
		// Start a clean group at frame boundary if previous frame left a non-contiguous state.
		if st.count > 0 && header.SequenceNumber != st.nextSeq {
			st.resetGroup()
		}
	}
	st.framePkts++
	if !st.frameIDR && st.framePkts <= 4 && isRTPKeyframePayload(payload, st.hevc, st.h264) {
		st.frameIDR = true
	}

	g := f.groupSize(st.frameIDR, st.framePkts, len(payload), header.Marker)
	if g <= 0 {
		st.resetGroup()
		if header.Marker {
			st.frameActive = false
		}
		return nil
	}
	if g > fecMaxGroupSize {
		g = fecMaxGroupSize
	}

	if st.count > 0 && header.SequenceNumber != st.nextSeq {
		st.resetGroup()
	}
	if st.count == 0 {
		st.baseSeq = header.SequenceNumber
		st.nextSeq = header.SequenceNumber
	}
	st.addPacket(header, payload)

	flush := st.count >= g || (header.Marker && st.count > 0)
	if header.Marker {
		st.frameActive = false
	}
	if !flush {
		return nil
	}
	msg := st.marshal()
	st.resetGroup()
	return msg
}

func (st *fecStream) addPacket(header *rtp.Header, payload []byte) {
	st.nextSeq = header.SequenceNumber + 1
	st.count++
	st.xorTS ^= header.Timestamp
	st.xorLen ^= uint16(len(payload))
	mpt := header.PayloadType & 0x7F
	if header.Marker {
		mpt |= 0x80
	}
	st.xorMPT ^= mpt
	if len(payload) > len(st.xorBuf) {
		// resetGroup zeroes the used prefix. Never retain oversized
		// payloads across groups, even for a malformed local input.
		if len(payload) > cap(st.xorBuf) {
			grown := make([]byte, len(payload))
			copy(grown, st.xorBuf)
			st.xorBuf = grown
		} else {
			st.xorBuf = st.xorBuf[:len(payload)]
		}
	}
	for i, b := range payload {
		st.xorBuf[i] ^= b
	}
}

func (st *fecStream) marshal() []byte {
	if st.count <= 0 || st.count > 255 || len(st.xorBuf) == 0 {
		return nil
	}
	msg := make([]byte, hostio.FECHeaderLen+len(st.xorBuf))
	msg[0] = hostio.FECVersion
	msg[1] = byte(st.count)
	binary.BigEndian.PutUint16(msg[2:4], st.baseSeq)
	binary.BigEndian.PutUint32(msg[4:8], st.ssrc)
	binary.BigEndian.PutUint32(msg[8:12], st.xorTS)
	binary.BigEndian.PutUint16(msg[12:14], st.xorLen)
	msg[14] = st.xorMPT
	msg[15] = 0
	copy(msg[hostio.FECHeaderLen:], st.xorBuf)
	return msg
}

func (st *fecStream) resetGroup() {
	st.count = 0
	st.xorTS = 0
	st.xorLen = 0
	st.xorMPT = 0
	if cap(st.xorBuf) > 1500 {
		st.xorBuf = nil
	} else {
		clear(st.xorBuf)
		st.xorBuf = st.xorBuf[:0]
	}
}

// isRTPKeyframePayload inspects an RTP H.264/H.265 packet payload (single NAL,
// FU/FU-A, or STAP-A/AP) for IDR / VPS / SPS NAL units.
func isRTPKeyframePayload(payload []byte, hevc, h264 bool) bool {
	if len(payload) < 2 {
		return false
	}
	if hevc {
		nalType := (payload[0] >> 1) & 0x3F
		switch {
		case nalType >= 16 && nalType <= 21, nalType == 32, nalType == 33:
			return true // BLA/IDR/CRA/VPS/SPS
		case nalType == 49 && len(payload) >= 3: // H.265 FU
			inner := payload[2] & 0x3F
			return inner >= 16 && inner <= 21
		case nalType == 48 && len(payload) >= 6: // H.265 AP (first aggregated NAL)
			inner := (payload[4] >> 1) & 0x3F
			return (inner >= 16 && inner <= 21) || inner == 32 || inner == 33
		}
		return false
	}
	if h264 {
		nalType := payload[0] & 0x1F
		switch {
		case nalType == 5 || nalType == 7:
			return true // IDR or SPS
		case nalType == 28 && len(payload) >= 2: // FU-A
			return payload[1]&0x1F == 5
		case nalType == 24 && len(payload) >= 4: // STAP-A (first NAL)
			inner := payload[3] & 0x1F
			return inner == 5 || inner == 7
		}
	}
	return false
}
