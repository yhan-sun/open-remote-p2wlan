// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.

package viewer

import (
	"encoding/binary"
	"time"

	"github.com/pepedd864/open-remote/internal/hostio"
	"github.com/pion/webrtc/v4"
)

// The original is always sent first and remains reliable. A capable host
// can process an in-order copy before SCTP retransmission. Only the viewer
// event loop owns this state. Keep sequence across ICE restarts, and reset
// it only when the primary data channel is replaced.
type clickFeedback struct {
	timer          *time.Timer
	due            <-chan time.Time
	until, started time.Time
	left           int
	sequence       uint64
	pending        [][]byte
}

const (
	clickFeedbackSpacing = 8 * time.Millisecond
	// Pion counts unacknowledged SCTP data here, including the previous
	// copy. Allow the two short bursts to overlap without building a queue.
	clickFeedbackBudget = 4 << 10
)

func (f *clickFeedback) stop() {
	if f.timer != nil {
		f.timer.Stop()
	}
	f.due, f.left, f.pending = nil, 0, nil
}

func (f *clickFeedback) reset() {
	f.stop()
	f.until, f.started = time.Time{}, time.Time{}
}

func (f *clickFeedback) observe(now time.Time, sample Event) {
	if sample.Route != "direct" || sample.RouteProtocol != "udp" {
		f.stop()
		f.until = time.Time{}
		return
	}
	if sample.Loss != nil && *sample.Loss >= 2 {
		// Allow one sparse or empty 1.5 s sample between desktop changes.
		f.until = now.Add(3 * time.Second)
	}
}

func (f *clickFeedback) arm(now time.Time, body []byte) {
	if !now.Before(f.until) || len(f.pending) >= 4 || len(body) == 0 || len(body) > 384 {
		return
	}
	if f.due == nil && now.Sub(f.started) < 125*time.Millisecond {
		return
	}
	packet := binary.BigEndian.AppendUint64(nil, f.sequence)
	f.pending = append(f.pending, append(packet, body...))
	if f.due != nil {
		return
	}
	f.started, f.left = now, 2
	if f.timer == nil {
		f.timer = time.NewTimer(clickFeedbackSpacing)
	} else {
		f.timer.Reset(clickFeedbackSpacing)
	}
	f.due = f.timer.C
}

func (s *viewerSession) sendClickFeedback(now time.Time) {
	dc := s.channels[hostio.ClickRepairChannel]
	if !s.isConnected || dc == nil || dc.ReadyState() != webrtc.DataChannelStateOpen {
		s.clickFeedback.stop()
		return
	}
	s.clickFeedback.tick(now, dc.BufferedAmount(), dc.Send)
}

func (f *clickFeedback) tick(now time.Time, buffered uint64, send func([]byte) error) {
	if f.left == 0 || !now.Before(f.until) || now.Sub(f.started) > 80*time.Millisecond {
		f.stop()
		return
	}
	for _, packet := range f.pending {
		if buffered > clickFeedbackBudget-uint64(len(packet)) || send(packet) != nil {
			f.stop()
			return
		}
		buffered += uint64(len(packet))
	}
	f.left--
	if f.left == 0 {
		f.stop()
		return
	}
	f.timer.Reset(clickFeedbackSpacing)
}
