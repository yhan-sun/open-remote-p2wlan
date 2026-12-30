// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.

package viewer

import (
	"sync"

	"github.com/pion/interceptor"
	"github.com/pion/rtcp"
)

// Pion sets TWCC MediaSSRC from the last transport packet it records.
// A batch ending in RTX or parity then targets the repair SSRC, but the
// remote RTPSender reads RTCP only from its primary SSRC. Keep the batch
// intact and change just its destination for active negotiated pairs.
type feedbackRoutes struct {
	interceptor.NoOp
	video sync.Map // repair SSRC -> *feedbackTarget, scoped to this peer
}

type feedbackTarget struct{ primary uint32 }

func (r *feedbackRoutes) NewInterceptor(string) (interceptor.Interceptor, error) {
	return r, nil
}

func (r *feedbackRoutes) bind(repair, primary uint32) func() {
	target := &feedbackTarget{primary}
	r.video.Store(repair, target)
	return func() { r.video.CompareAndDelete(repair, target) }
}

func (r *feedbackRoutes) BindRTCPWriter(writer interceptor.RTCPWriter) interceptor.RTCPWriter {
	return interceptor.RTCPWriterFunc(func(pkts []rtcp.Packet, attr interceptor.Attributes) (int, error) {
		var out []rtcp.Packet
		for i, pkt := range pkts {
			fb, ok := pkt.(*rtcp.TransportLayerCC)
			if !ok {
				continue
			}
			target, ok := r.video.Load(fb.MediaSSRC)
			if !ok {
				continue
			}
			if out == nil {
				out = append([]rtcp.Packet(nil), pkts...)
			}
			routed := *fb
			routed.MediaSSRC = target.(*feedbackTarget).primary
			out[i] = &routed
		}
		if out == nil {
			out = pkts
		}
		return writer.Write(out, attr)
	})
}
