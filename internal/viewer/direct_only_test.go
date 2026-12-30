// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package viewer

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/coder/websocket"
	sigclient "github.com/pepedd864/open-remote/internal/signal/client"
	sigproto "github.com/pepedd864/open-remote/internal/signal/proto"
	"github.com/pion/webrtc/v4"
)

func TestDirectOnlyFailureIsNamed(t *testing.T) {
	stun := sigproto.ICEServer{URLs: []string{"stun:example.test:3478"}}
	turn := sigproto.ICEServer{URLs: []string{"turn:example.test:3478?transport=udp"}}
	for _, test := range []struct {
		name      string
		accepted  sigproto.Message
		connected bool
		want      bool
	}{
		{"no relay", sigproto.Message{ICEServers: []sigproto.ICEServer{stun}}, false, true},
		{"relay offered", sigproto.Message{ICEServers: []sigproto.ICEServer{stun, turn}}, false, false},
		{"lan", sigproto.Message{LAN: true}, false, false},
		{"was connected", sigproto.Message{Mode: sigproto.ModeDisplay}, true, false},
	} {
		s := viewerSession{ctx: context.Background(), accepted: test.accepted, startupConnected: test.connected}
		done, err := s.handlePeerState(viewerPeerState{state: webrtc.PeerConnectionStateFailed})
		var e *signalingError
		got := errors.As(err, &e) && e.code == sigproto.ErrRelayDisabled
		if !done || got != test.want {
			t.Errorf("%s: done %v, error %v", test.name, done, err)
		}
	}
}

func TestRelayOnlyWithoutTURNFailsFast(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		ws, err := websocket.Accept(w, r, nil)
		if err != nil {
			return
		}
		defer ws.CloseNow()
		ctx, cancel := context.WithTimeout(r.Context(), 5*time.Second)
		defer cancel()
		join, err := sigclient.Read(ctx, ws)
		if err != nil || join.Kind != "join" || !join.RelayOnly {
			return
		}
		_ = sigclient.Write(ctx, ws, sigproto.Message{Kind: "waiting"})
		_ = sigclient.Write(ctx, ws, sigproto.Message{
			Kind:       "accepted",
			Mode:       sigproto.ModeControl,
			RelayOnly:  true,
			ICEServers: []sigproto.ICEServer{{URLs: []string{"stun:example.test:3478"}}},
		})
	}))
	defer server.Close()

	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	cmd, err := json.Marshal(Command{
		Kind:      "connect",
		Token:     strings.Repeat("t", 64),
		Source:    strings.Repeat("a", 32),
		Target:    strings.Repeat("b", 32),
		Mode:      sigproto.ModeControl,
		Profile:   "balanced",
		RelayOnly: true,
	})
	if err != nil {
		t.Fatal(err)
	}
	var out bytes.Buffer
	err = RunWithCodecs(ctx, server.URL, false, nil, bytes.NewReader(append(cmd, '\n')), &out)
	var sigErr *signalingError
	if !errors.As(err, &sigErr) || sigErr.code != sigproto.ErrRelayDisabled {
		t.Fatalf("err = %v, want ErrRelayDisabled", err)
	}
	if sigErr.message != "服务器未配置可用的 TURN 中转" {
		t.Fatalf("message = %q", sigErr.message)
	}
	if !strings.Contains(out.String(), `"errorCode":"relay_disabled"`) {
		t.Fatalf("events = %s, want relay_disabled error event", out.String())
	}
}
