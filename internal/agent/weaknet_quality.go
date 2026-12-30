// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.

package agent

import (
	"time"

	"github.com/pepedd864/open-remote/internal/hostio"
)

const compactVideoCap = 8_000_000

// Reserve at least half the measured wire rate for headers and repairs.
// When a fast direct path has been lightly loaded, allow the existing
// settling frames to spend more bits on detail. Motion keeps its old cap.
func repairVideoLimit(rate int, settling bool) int {
	if settling && rate >= compactVideoCap*5/2 {
		return min(12_000_000, rate/2)
	}
	return max(hostio.MinVideoBitrate, min(compactVideoCap, rate*40/100))
}

// Low demand during clicks and the deliberate cap for FEC are
// not estimates of link capacity. Never relax a real service deficit.
func (a *adaptation) allowRepairBudget(x *pressureSample, codec string, wire int, fps float64) {
	if x.loss < 20 || x.loss > 200 || x.cuts || x.slow || x.burstLimited ||
		x.age >= 50*time.Millisecond || x.encoded <= 0 || x.encoded > x.budget*12/10 {
		return
	}
	need := a.demand(a.index, codec)
	if x.encoded < x.budget/2 && fps < float64(a.levels[a.index].fps)/2 {
		// Hold the current rung while idle. Don't upgrade on silence.
		if wire > 0 && x.encoded <= wire/2 {
			x.budget = max(x.budget, need)
		}
		return
	}
	if wire < compactVideoCap*5/2 || x.budget < compactVideoCap ||
		fps < .85*float64(a.levels[a.index].fps) {
		return
	}
	// The 8 Mbps cap alone would lock out 1440p60 (12.94 Mbps with
	// recovery margin) even after the sender proves 20+ Mbps again.
	// Keep the usual hysteresis and restrict this to nearby formats.
	const maxDemand = compactVideoCap * 5 / 4
	x.budget = max(x.budget, min(wire*videoBandwidthPercent/100, maxDemand*13/10))
	x.repairMotion = true
}
