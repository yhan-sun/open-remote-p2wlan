// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package agent

import (
	"github.com/pepedd864/open-remote/internal/hostio"
	"time"
)

// The media clock funds both kinds of repair. The second bucket prevents
// repeated NACKs and parity from starving fresh pictures on a damaged path.
func (p *senderPacer) repairFraction() float64 {
	if p.repairShare > 0 {
		return p.repairShare
	}
	return senderRTXShare
}

func (p *senderPacer) reserveFEC(now time.Time, bytes int) bool {
	p.mu.Lock()
	defer p.mu.Unlock()
	p.accrue(now)
	cost := float64(bytes + 96) // SCTP DATA, DTLS and UDP/IP allowance
	if p.closed || p.audio.Len() > 0 || p.repairCredit < cost || !p.videoLimit.take(now, cost) {
		p.fecSkipped++
		return false
	}
	p.credit = max(-cost, p.credit-cost)
	p.repairCredit -= cost
	p.fecBytes += int64(cost)
	return true
}

// Use one clock for local reference loss and remote PLI/FIR requests.
func (p *senderPacer) allowKey(now time.Time) bool {
	p.mu.Lock()
	defer p.mu.Unlock()
	// Expire a stranded keyRequested flag if the encoder dropped a ForceKeyFrame.
	if p.keyRequested && now.Sub(p.lastKeyRequest) >= 2*time.Second {
		p.keyRequested = false
	}
	// Do not reset the encoder for duplicate FIR/PLI, an already queued
	// random-access picture or an outstanding retransmission.
	if p.keyRequested || p.keyCost() > 0 {
		return false
	}
	// Keep the cooldown below the viewer's 500 ms PLI retry cadence so 1 ms
	// jitter or a transient Wi-Fi RTT spike does not drop every second PLI.
	interval := max(350*time.Millisecond, min(600*time.Millisecond, 3*time.Duration(p.rtt.Load())/2))
	if p.recovering() || now.Sub(p.lastKeyRequest) < interval {
		return false
	}
	if !p.needIDR[0] && p.repairs.Len() > 0 {
		// A viewer that lost its reference retries after 500 ms. Keep
		// one request until repairs drain, short of that next retry.
		if p.direct && !now.Before(p.deferredKeyUntil) {
			p.deferredKeyUntil = now.Add(450 * time.Millisecond)
		}
		return false
	}
	p.deferredKeyUntil = time.Time{}
	p.lastKeyRequest = now
	p.keyRequested = true
	return true
}

func (p *measuredPacer) resetEvidence(now time.Time) {
	p.settling.Store(false)
	p.rttMu.Lock()
	p.srtt, p.peakRTT, p.lastRTTAt = 0, 0, time.Time{}
	p.rttMu.Unlock()
	if q := p.bounded; q != nil {
		q.mu.Lock()
		q.rtt.Store(0)
		q.firstMediaAck, q.lastMediaAck, q.cleanUntil, q.lastClean, q.unackedSince = time.Time{}, time.Time{}, time.Time{}, time.Time{}, time.Time{}
		q.lastPressure, q.lastCongested = time.Time{}, time.Time{}
		q.queueRise, q.relayProof, q.trialAck = time.Time{}, time.Time{}, time.Time{}
		q.relayRecovery, q.keyRequested = false, false
		q.rejectedKeyCost = 0
		q.burstLimited = false
		q.ackBps = 0
		q.padding.count = 0
		q.padding.last = time.Time{}
		q.lastKeyRequest, q.deferredKeyUntil = time.Time{}, time.Time{}
		q.credit, q.repairCredit, q.repairShare, q.keyCredit = 0, 0, 0, 0
		q.lossPermille, q.lossBP = 0, 0
		q.lastTick = now
		for e := q.repairs.Front(); e != nil; e = q.repairs.Front() {
			q.removePacket(&q.repairs, e)
			q.stats.RTXDropped++
		}
		q.mu.Unlock()
	}
}

// Use one extra parity shard only if both loss windows show damage and the
// direct path still has headroom. Never increase the repair or wire allowance.
// A delayed receiver report alone can describe an earlier queue drop.
func (s *hostSession) spareParity(cur, age, ackAge time.Duration, loss, twcc, wire int) bool {
	return cur >= 60*time.Millisecond && age < 50*time.Millisecond &&
		ackAge >= 0 && ackAge <= 250*time.Millisecond &&
		min(loss, twcc) >= 60 && max(loss, twcc) >= 80 && max(loss, twcc) <= 150 &&
		!s.customBitrate && s.pathName == "direct" && !s.multiScreen.started && !s.windowRemote.hasActive() &&
		s.estimateReceived && !s.estimateStale && s.sentRate >= fecLowBitrateCeiling &&
		s.sentRate <= min(wire, s.lastEstimate)/2
}

func (s *hostSession) updateProtection(now time.Time, p *measuredPacer, loss int, cur, peak time.Duration) {
	q := p.bounded
	s.rttWin.observe(now, cur)
	ready := s.rttWin.baselineReady(now)
	age, _, _ := q.state(now)
	q.mu.Lock()
	congestedPath := !q.lastCongested.IsZero() && now.Sub(q.lastCongested) <= 500*time.Millisecond
	lossBP, lastAck := q.lossBP, q.lastMediaAck
	q.mu.Unlock()
	// Combine 1 s RTCP RR loss with fast (~100 ms) TWCC media loss so RTX
	// share and FEC react immediately to Wi-Fi loss bursts.
	effectiveLoss := max(loss, lossBP/10)
	// Heavily application-limited direct LAN links with an empty pacer queue
	// see transient Wi-Fi loss bursts without bottleneck tail-drop; do not
	// slash RTX share to 5% or suppress FEC for 2 s in that state.
	appLimitedDirect := p.direct && age == 0 && s.sentRate > 0 && int64(s.sentRate) < p.rate.Load()/4
	congested := age >= 100*time.Millisecond || (congestedPath && !appLimitedDirect)
	p.congested.Store(congested)
	// Use the previous full second of wire service, not a single small frame.
	p.settling.Store(appLimitedDirect && !congestedPath && !s.customBitrate &&
		s.sentRate < compactVideoCap/2 && effectiveLoss <= 200)
	share := 0.10
	switch {
	case congested:
		share = 0.05
	case p.direct && effectiveLoss >= 80:
		share = 0.45
	case effectiveLoss >= 60:
		share = 0.35
	case effectiveLoss >= 25:
		share = 0.25
	case effectiveLoss >= 15 || cur >= fecHighRTTThreshold:
		share = senderRTXShare
	}
	q.mu.Lock()
	q.repairShare = share
	q.lossPermille = effectiveLoss
	q.mu.Unlock()
	if entry, ok := senderFECs.Load(s.activePeer.Load()); ok {
		f := entry.(*fecSender)
		f.spare.Store(p.direct && !congested && !congestedPath && f.rtpEnabled.Load() &&
			s.spareParity(cur, age, now.Sub(lastAck), loss, lossBP/10, int(p.rate.Load())))
		f.updateMetrics(now, effectiveLoss, cur, s.sentRate, congested, ready)
		// Do not let the normal hold period outlive a congestion transition.
		if congested || p.rate.Load() < int64(hostio.MinVideoBitrate*2) {
			f.holdUntilNs.Store(0)
			f.active.Store(false)
		}
	}
}
