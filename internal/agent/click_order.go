// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.

package agent

import (
	"bytes"
	"encoding/binary"
	"sync"

	"github.com/pepedd864/open-remote/internal/hostio"
	"github.com/pion/webrtc/v4"
)

// Each reliable stream starts at position one. An early click may consume
// exactly the next position, never pass a missing key, release or button.
// Serialize through the original authorization, rate and display gates.
type clickOrder struct {
	mu               sync.Mutex
	originals        uint64
	ahead            [][]byte
	closed, disabled bool
}

func (c *clickOrder) original(msg webrtc.DataChannelMessage, handle func(webrtc.DataChannelMessage)) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.closed {
		return
	}
	c.originals++
	if len(c.ahead) != 0 {
		match := msg.IsString && bytes.Equal(msg.Data, c.ahead[0])
		c.ahead = c.ahead[1:]
		if match {
			return
		}
		// A mismatched sender must never suppress a reliable release.
		c.disabled = true
	}
	handle(msg)
}

func (c *clickOrder) repair(packet []byte, handle func(webrtc.DataChannelMessage)) {
	if len(packet) <= 8 || len(packet) > 8+384 {
		return
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.closed || c.disabled || len(c.ahead) >= 4 ||
		binary.BigEndian.Uint64(packet) != c.originals+uint64(len(c.ahead))+1 {
		return
	}
	body := packet[8:]
	if op, ok := hostio.ParseInput(body); !ok || !op.RepairableClick() {
		return
	}
	c.ahead = append(c.ahead, bytes.Clone(body))
	handle(webrtc.DataChannelMessage{IsString: true, Data: body})
}

func (c *clickOrder) close() {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.closed, c.ahead = true, nil
}
