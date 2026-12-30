// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package signal

import (
	"context"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/coder/websocket"
)

func dialAndRegisterPresence(t *testing.T, ctx context.Context, serverURL, token string, reg Message) (*websocket.Conn, Message) {
	t.Helper()
	conn, err := DialAuthorized(ctx, serverURL, "account/presence", token)
	if err != nil {
		t.Fatalf("dial presence: %v", err)
	}
	t.Cleanup(func() { conn.CloseNow() })
	if err := Write(ctx, conn, reg); err != nil {
		t.Fatalf("write presence register: %v", err)
	}
	for {
		msg, err := Read(ctx, conn)
		if err != nil {
			t.Fatalf("read presence ready: %v", err)
		}
		if msg.Kind == "ready" {
			return conn, msg
		}
		if msg.Kind != "devices" {
			t.Fatalf("unexpected presence reply: %+v", msg)
		}
	}
}

func waitForWake(t *testing.T, ctx context.Context, conn *websocket.Conn) string {
	t.Helper()
	for {
		msg, err := Read(ctx, conn)
		if err != nil {
			t.Fatalf("read wake-service: %v", err)
		}
		if msg.Kind == "wake-service" {
			return msg.Mode
		}
	}
}

func TestOnDemandFilesWakeAndPair(t *testing.T) {
	store := accountsForTest(t)
	handler, b := newServer(ServerConfig{Accounts: store})
	srv := httptest.NewServer(handler)
	t.Cleanup(srv.Close)

	const pass = "ondemand-pass-1"
	hostDev := &LoginDevice{ID: strings.Repeat("a", 32), Name: "Host Mac", Platform: "macos"}
	ctrlDev := &LoginDevice{ID: strings.Repeat("b", 32), Name: "Ctrl Mac", Platform: "macos"}
	hostSess := seedAccountSession(t, store, srv.URL, Credentials{User: "od-files@example.com", Password: pass, Device: hostDev})
	var ctrlSess AccountSession
	accountRequest(t, srv.URL, "POST", "/api/accounts/login", "", Credentials{User: hostSess.User, Password: pass, Device: ctrlDev}, 200, &ctrlSess)

	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()

	// Connect ONLY presence with wakeFiles=true (no #files socket).
	presConn, ready := dialAndRegisterPresence(t, ctx, srv.URL, hostSess.Token, Message{
		Kind:         "register",
		WakeFiles:    true,
		WakeTerminal: true,
		Device:       &Device{ID: hostDev.ID, Name: hostDev.Name, Platform: hostDev.Platform, Accepts: false},
	})
	if !ready.WakeSupported {
		t.Fatal("expected ready.WakeSupported == true")
	}

	// Device list must still report FilesOnline=true despite zero #files sockets.
	var devices []Device
	accountRequest(t, srv.URL, "GET", "/api/account/devices", ctrlSess.Token, nil, 200, &devices)
	var found *Device
	for i := range devices {
		if devices[i].ID == hostDev.ID {
			found = &devices[i]
			break
		}
	}
	if found == nil || !found.Online || !found.FilesOnline {
		t.Fatalf("expected Online && FilesOnline for on-demand device, got %+v", found)
	}
	b.mu.Lock()
	if b.devices[hostSess.User+"/"+hostDev.ID+filesKeySuffix] != nil {
		b.mu.Unlock()
		t.Fatal("unexpected standing #files socket before wake")
	}
	b.mu.Unlock()

	// Controller requests ModeFiles -> server wakes presence -> host dials #files -> pair succeeds.
	ctrlWS, err := DialAuthorized(ctx, srv.URL, "controller", ctrlSess.Token)
	if err != nil {
		t.Fatal(err)
	}
	defer ctrlWS.CloseNow()
	if err := Write(ctx, ctrlWS, Message{Kind: "join", Target: hostDev.ID, Source: ctrlDev.ID, Mode: ModeFiles}); err != nil {
		t.Fatal(err)
	}

	if mode := waitForWake(t, ctx, presConn); mode != ModeFiles {
		t.Fatalf("got wake mode %q, want %q", mode, ModeFiles)
	}

	filesHostWS, err := DialAuthorized(ctx, srv.URL, "account/files", hostSess.Token)
	if err != nil {
		t.Fatal(err)
	}
	defer filesHostWS.CloseNow()
	if err := Write(ctx, filesHostWS, Message{
		Kind:   "register",
		Device: &Device{ID: hostDev.ID, Name: hostDev.Name, Platform: hostDev.Platform, Accepts: true},
	}); err != nil {
		t.Fatal(err)
	}
	if msg, err := Read(ctx, filesHostWS); err != nil || msg.Kind != "ready" {
		t.Fatalf("files host ready: msg=%+v err=%v", msg, err)
	}
	reqMsg, err := Read(ctx, filesHostWS)
	if err != nil || reqMsg.Kind != "request" || reqMsg.Mode != ModeFiles || !reqMsg.Verified {
		t.Fatalf("files host request: msg=%+v err=%v", reqMsg, err)
	}

	// While files host is busy, a second ModeFiles join must fail immediately as busy.
	ctrl2WS, err := DialAuthorized(ctx, srv.URL, "controller", ctrlSess.Token)
	if err != nil {
		t.Fatal(err)
	}
	defer ctrl2WS.CloseNow()
	if err := Write(ctx, ctrl2WS, Message{Kind: "join", Target: hostDev.ID, Source: ctrlDev.ID, Mode: ModeFiles}); err != nil {
		t.Fatal(err)
	}
	busyReply, err := Read(ctx, ctrl2WS)
	if err != nil || busyReply.Kind != "error" || !strings.Contains(busyReply.Error, "已有文件传输会话") {
		t.Fatalf("expected busy error on second files join, got msg=%+v err=%v", busyReply, err)
	}

	// Approve first join and verify controller gets waiting -> accepted.
	if err := Write(ctx, filesHostWS, Message{Kind: "approval", Mode: ModeFiles, Files: true}); err != nil {
		t.Fatal(err)
	}
	for {
		msg, err := Read(ctx, ctrlWS)
		if err != nil {
			t.Fatalf("read ctrl reply: %v", err)
		}
		if msg.Kind == "accepted" {
			if msg.Mode != ModeFiles || !msg.Files {
				t.Fatalf("unexpected accepted message: %+v", msg)
			}
			break
		}
		if msg.Kind != "waiting" {
			t.Fatalf("unexpected ctrl message: %+v", msg)
		}
	}

	// Clean up sockets before TempDir teardown.
	ctrlWS.CloseNow()
	ctrl2WS.CloseNow()
	filesHostWS.CloseNow()
	presConn.CloseNow()
	waitBrokerDrained(t, b)
}

func TestOnDemandTerminalWakeAndPair(t *testing.T) {
	store := accountsForTest(t)
	handler, b := newServer(ServerConfig{Accounts: store})
	srv := httptest.NewServer(handler)
	t.Cleanup(srv.Close)

	const pass = "ondemand-term-1"
	hostDev := &LoginDevice{ID: strings.Repeat("c", 32), Name: "Host Linux", Platform: "linux"}
	ctrlDev := &LoginDevice{ID: strings.Repeat("d", 32), Name: "Ctrl Mac", Platform: "macos"}
	hostSess := seedAccountSession(t, store, srv.URL, Credentials{User: "od-term@example.com", Password: pass, Device: hostDev})
	var ctrlSess AccountSession
	accountRequest(t, srv.URL, "POST", "/api/accounts/login", "", Credentials{User: hostSess.User, Password: pass, Device: ctrlDev}, 200, &ctrlSess)

	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()

	presConn, ready := dialAndRegisterPresence(t, ctx, srv.URL, hostSess.Token, Message{
		Kind:         "register",
		WakeTerminal: true,
		Device:       &Device{ID: hostDev.ID, Name: hostDev.Name, Platform: hostDev.Platform, Accepts: false},
	})
	if !ready.WakeSupported {
		t.Fatal("expected ready.WakeSupported == true")
	}

	ctrlWS, err := DialAuthorized(ctx, srv.URL, "controller", ctrlSess.Token)
	if err != nil {
		t.Fatal(err)
	}
	defer ctrlWS.CloseNow()
	if err := Write(ctx, ctrlWS, Message{Kind: "join", Target: hostDev.ID, Source: ctrlDev.ID, Mode: ModeTerminal}); err != nil {
		t.Fatal(err)
	}

	if mode := waitForWake(t, ctx, presConn); mode != ModeTerminal {
		t.Fatalf("got wake mode %q, want %q", mode, ModeTerminal)
	}

	termHostWS, err := DialAuthorized(ctx, srv.URL, "account/terminal", hostSess.Token)
	if err != nil {
		t.Fatal(err)
	}
	defer termHostWS.CloseNow()
	if err := Write(ctx, termHostWS, Message{
		Kind:   "register",
		Device: &Device{ID: hostDev.ID, Name: hostDev.Name, Platform: hostDev.Platform, Accepts: true},
	}); err != nil {
		t.Fatal(err)
	}
	if msg, err := Read(ctx, termHostWS); err != nil || msg.Kind != "ready" {
		t.Fatalf("terminal host ready: msg=%+v err=%v", msg, err)
	}
	reqMsg, err := Read(ctx, termHostWS)
	if err != nil || reqMsg.Kind != "request" || reqMsg.Mode != ModeTerminal || reqMsg.Source != ctrlDev.ID {
		t.Fatalf("terminal host request: msg=%+v err=%v", reqMsg, err)
	}
	if err := Write(ctx, termHostWS, Message{Kind: "approval", Mode: ModeTerminal}); err != nil {
		t.Fatal(err)
	}
	for {
		msg, err := Read(ctx, ctrlWS)
		if err != nil {
			t.Fatalf("read ctrl terminal reply: %v", err)
		}
		if msg.Kind == "accepted" {
			if msg.Mode != ModeTerminal {
				t.Fatalf("unexpected accepted message: %+v", msg)
			}
			break
		}
		if msg.Kind != "waiting" {
			t.Fatalf("unexpected ctrl message: %+v", msg)
		}
	}

	ctrlWS.CloseNow()
	termHostWS.CloseNow()
	presConn.CloseNow()
	waitBrokerDrained(t, b)
}

func TestOnDemandAssistFilesVerifyBeforeWake(t *testing.T) {
	store := accountsForTest(t)
	handler, b := newServer(ServerConfig{Accounts: store})
	srv := httptest.NewServer(handler)
	t.Cleanup(srv.Close)

	const pass = "ondemand-assist-1"
	hostDev := &LoginDevice{ID: strings.Repeat("e", 32), Name: "Partner Win", Platform: "windows"}
	ctrlDev := &LoginDevice{ID: strings.Repeat("f", 32), Name: "Helper Mac", Platform: "macos"}
	hostSess := seedAccountSession(t, store, srv.URL, Credentials{User: "od-partner@example.com", Password: pass, Device: hostDev})
	ctrlSess := seedAccountSession(t, store, srv.URL, Credentials{User: "od-helper@example.com", Password: pass, Device: ctrlDev})

	// Enable assist with temporary code on partner device.
	var settings AssistSettings
	accountRequest(t, srv.URL, "PUT", "/api/account/devices/"+hostDev.ID+"/assist", hostSess.Token, map[string]any{
		"enabled":    true,
		"verifyMode": AssistVerifyTempOnly,
	}, http.StatusOK, &settings)
	if settings.AssistID == "" || settings.TempCode == "" {
		t.Fatalf("expected assist settings, got %+v", settings)
	}

	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()

	presConn, _ := dialAndRegisterPresence(t, ctx, srv.URL, hostSess.Token, Message{
		Kind:      "register",
		WakeFiles: true,
		Device:    &Device{ID: hostDev.ID, Name: hostDev.Name, Platform: hostDev.Platform, Accepts: false},
	})

	wakeCh := make(chan string, 4)
	go func() {
		for {
			msg, err := Read(ctx, presConn)
			if err != nil {
				return
			}
			if msg.Kind == "wake-service" {
				wakeCh <- msg.Mode
			}
		}
	}()

	// 1. Wrong assist verification code must fail WITHOUT waking files-host.
	badWS, err := DialAuthorized(ctx, srv.URL, "controller", ctrlSess.Token)
	if err != nil {
		t.Fatal(err)
	}
	if err := Write(ctx, badWS, Message{
		Kind:         "join",
		AssistTarget: settings.AssistID,
		VerifyCode:   "WRONGCODE",
		Source:       ctrlDev.ID,
		Mode:         ModeFiles,
	}); err != nil {
		t.Fatal(err)
	}
	badReply, err := Read(ctx, badWS)
	badWS.CloseNow()
	if err != nil || badReply.Kind != "error" {
		t.Fatalf("expected error for wrong assist code, got %+v err=%v", badReply, err)
	}
	select {
	case m := <-wakeCh:
		t.Fatalf("unexpected wake-service %q triggered by wrong assist code", m)
	case <-time.After(150 * time.Millisecond):
	}

	// 2. Valid assist code wakes files-host AFTER verification and pairs cleanly.
	goodWS, err := DialAuthorized(ctx, srv.URL, "controller", ctrlSess.Token)
	if err != nil {
		t.Fatal(err)
	}
	defer goodWS.CloseNow()
	if err := Write(ctx, goodWS, Message{
		Kind:         "join",
		AssistTarget: settings.AssistID,
		VerifyCode:   settings.TempCode,
		Source:       ctrlDev.ID,
		Mode:         ModeFiles,
	}); err != nil {
		t.Fatal(err)
	}

	select {
	case mode := <-wakeCh:
		if mode != ModeFiles {
			t.Fatalf("got wake mode %q, want files", mode)
		}
	case <-time.After(3 * time.Second):
		t.Fatal("timed out waiting for assist files wake-service")
	}

	filesHostWS, err := DialAuthorized(ctx, srv.URL, "account/files", hostSess.Token)
	if err != nil {
		t.Fatal(err)
	}
	defer filesHostWS.CloseNow()
	if err := Write(ctx, filesHostWS, Message{
		Kind:   "register",
		Device: &Device{ID: hostDev.ID, Name: hostDev.Name, Platform: hostDev.Platform, Accepts: true},
	}); err != nil {
		t.Fatal(err)
	}
	if msg, err := Read(ctx, filesHostWS); err != nil || msg.Kind != "ready" {
		t.Fatalf("assist files host ready: msg=%+v err=%v", msg, err)
	}
	reqMsg, err := Read(ctx, filesHostWS)
	if err != nil || reqMsg.Kind != "request" || !reqMsg.Assist || !reqMsg.Verified || reqMsg.Mode != ModeFiles {
		t.Fatalf("assist files host request: msg=%+v err=%v", reqMsg, err)
	}
	if err := Write(ctx, filesHostWS, Message{Kind: "approval", Mode: ModeFiles, Files: true}); err != nil {
		t.Fatal(err)
	}
	for {
		msg, err := Read(ctx, goodWS)
		if err != nil {
			t.Fatalf("read assist ctrl reply: %v", err)
		}
		if msg.Kind == "accepted" {
			break
		}
		if msg.Kind != "waiting" {
			t.Fatalf("unexpected assist ctrl message: %+v", msg)
		}
	}

	goodWS.CloseNow()
	filesHostWS.CloseNow()
	presConn.CloseNow()
	waitBrokerDrained(t, b)
}

func TestOnDemandPresenceDisconnectAndLegacyFallback(t *testing.T) {
	store := accountsForTest(t)
	handler, b := newServer(ServerConfig{Accounts: store})
	srv := httptest.NewServer(handler)
	t.Cleanup(srv.Close)

	const pass = "ondemand-misc-1"
	hostDev := &LoginDevice{ID: strings.Repeat("1", 32), Name: "Host A", Platform: "macos"}
	legacyDev := &LoginDevice{ID: strings.Repeat("2", 32), Name: "Legacy B", Platform: "macos"}
	ctrlDev := &LoginDevice{ID: strings.Repeat("3", 32), Name: "Ctrl C", Platform: "macos"}
	hostSess := seedAccountSession(t, store, srv.URL, Credentials{User: "od-misc@example.com", Password: pass, Device: hostDev})
	var legacySess, ctrlSess AccountSession
	accountRequest(t, srv.URL, "POST", "/api/accounts/login", "", Credentials{User: hostSess.User, Password: pass, Device: legacyDev}, 200, &legacySess)
	accountRequest(t, srv.URL, "POST", "/api/accounts/login", "", Credentials{User: hostSess.User, Password: pass, Device: ctrlDev}, 200, &ctrlSess)

	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()

	// 1. Legacy client (no wake flags): ready.WakeSupported == false, FilesOnline == false, join fails fast.
	legacyPres, legacyReady := dialAndRegisterPresence(t, ctx, srv.URL, legacySess.Token, Message{
		Kind:   "register",
		Device: &Device{ID: legacyDev.ID, Name: legacyDev.Name, Platform: legacyDev.Platform, Accepts: false},
	})
	if legacyReady.WakeSupported {
		t.Fatal("expected WakeSupported == false for legacy presence")
	}
	start := time.Now()
	ctrlWS, err := DialAuthorized(ctx, srv.URL, "controller", ctrlSess.Token)
	if err != nil {
		t.Fatal(err)
	}
	if err := Write(ctx, ctrlWS, Message{Kind: "join", Target: legacyDev.ID, Source: ctrlDev.ID, Mode: ModeFiles}); err != nil {
		t.Fatal(err)
	}
	reply, err := Read(ctx, ctrlWS)
	ctrlWS.CloseNow()
	if err != nil || reply.Kind != "error" || time.Since(start) > 2*time.Second {
		t.Fatalf("expected fast error for legacy device without #files, got msg=%+v err=%v dur=%v", reply, err, time.Since(start))
	}

	// 2. Presence disconnect while waiting for wake aborts immediately (no 8s hang).
	presConn, _ := dialAndRegisterPresence(t, ctx, srv.URL, hostSess.Token, Message{
		Kind:      "register",
		WakeFiles: true,
		Device:    &Device{ID: hostDev.ID, Name: hostDev.Name, Platform: hostDev.Platform, Accepts: false},
	})
	ctrlWS2, err := DialAuthorized(ctx, srv.URL, "controller", ctrlSess.Token)
	if err != nil {
		t.Fatal(err)
	}
	start = time.Now()
	if err := Write(ctx, ctrlWS2, Message{Kind: "join", Target: hostDev.ID, Source: ctrlDev.ID, Mode: ModeFiles}); err != nil {
		t.Fatal(err)
	}
	if mode := waitForWake(t, ctx, presConn); mode != ModeFiles {
		t.Fatalf("unexpected wake mode %q", mode)
	}
	presConn.CloseNow()
	reply2, err := Read(ctx, ctrlWS2)
	ctrlWS2.CloseNow()
	if err != nil || reply2.Kind != "error" || time.Since(start) > 2*time.Second {
		t.Fatalf("expected fast abort on presence disconnect, got msg=%+v err=%v dur=%v", reply2, err, time.Since(start))
	}

	legacyPres.CloseNow()
	waitBrokerDrained(t, b)
}

func waitBrokerDrained(t *testing.T, b *broker) {
	t.Helper()
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		b.mu.Lock()
		n := len(b.devices)
		b.mu.Unlock()
		if n == 0 && len(b.connections) == 0 {
			return
		}
		time.Sleep(15 * time.Millisecond)
	}
}
