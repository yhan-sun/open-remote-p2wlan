// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package loginscreen

import (
	"context"
	"errors"
	"github.com/pepedd864/open-remote/internal/agent"
	"github.com/pepedd864/open-remote/internal/hostio"
	"github.com/pepedd864/open-remote/internal/lan"
	"io"
	"testing"
)

type loggedIn struct{}

func (loggedIn) Current() bool { return false }
func (loggedIn) Open(context.Context, bool) (io.ReadWriteCloser, error) {
	panic("capture started after login")
}
func TestNoUserDesktop(t *testing.T) {
	if e := Serve(t.Context(), lan.LoginGrant{}, loggedIn{}); e == nil || errors.Is(e, context.Canceled) {
		t.Fatal("unexpected admission")
	}
}
func TestConsoleCapabilities(t *testing.T) {
	for _, k := range []string{"key", "text", "click", "move", "move-relative", "release", "wheel"} {
		e := agent.Event{Kind: "input", Input: &hostio.Input{Kind: k}}
		if forward(e, false) != nil || forward(e, true) == nil {
			t.Fatal(k)
		}
		e.Input.TargetWindow = 1
		if forward(e, true) != nil {
			t.Fatal("window input")
		}
	}
	for _, k := range []string{"unlock-request", "terminal", "files", "clipboard", "launch-app", "session-set", "lock-now", "sas", "touch", "gamepad", "microphone", "switch-display", "control", "unknown"} {
		if forward(agent.Event{Kind: k}, true) != nil || forward(agent.Event{Kind: "input", Input: &hostio.Input{Kind: k}}, true) != nil {
			t.Fatal(k)
		}
	}
}
