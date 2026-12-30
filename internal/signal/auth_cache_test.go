// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package signal

import (
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/coder/websocket"
)

func TestAliveUsesAuthAndSessionCache(t *testing.T) {
	store := accountsForTest(t)
	user := "cache-hit@example.com"
	password := strings.Repeat("pass", 3)
	if err := store.register(Credentials{User: user, Password: password}); err != nil {
		t.Fatal(err)
	}
	res, err := store.login(Credentials{User: user, Password: password}, "127.0.0.1")
	if err != nil || res.Session == nil {
		t.Fatalf("login failed: %v", err)
	}
	id, ok := store.authenticate("Bearer " + res.Session.Token)
	if !ok {
		t.Fatal("authenticate failed")
	}
	if !store.alive(id) {
		t.Fatal("alive returned false for active session")
	}
	// Warm cache path should not allocate or touch disk.
	allocs := testing.AllocsPerRun(200, func() {
		if !store.alive(id) {
			t.Fatal("cached alive returned false")
		}
	})
	if allocs != 0 {
		t.Fatalf("cached alive() allocated %.2f times/op, want 0", allocs)
	}

	// Out-of-band file deletion is picked up once TTL expires.
	if err := os.Remove(filepath.Join(store.directory, "sessions", id.key+".json")); err != nil {
		t.Fatal(err)
	}
	// Still cached within TTL:
	if !store.alive(id) {
		t.Fatal("expected cache hit before TTL expiry")
	}
	store.authCacheMu.Lock()
	entry := store.sessionCache[id.key]
	entry.checkedAt = time.Now().Add(-authCacheTTL - time.Second)
	store.sessionCache[id.key] = entry
	store.authCacheMu.Unlock()
	if store.alive(id) {
		t.Fatal("expected alive=false after session cache TTL expired")
	}
}

func TestAuthCacheInvalidatesImmediatelyOnMutations(t *testing.T) {
	store := accountsForTest(t)
	user := "cache-inv@example.com"
	password := strings.Repeat("pass", 3)
	devA := &LoginDevice{ID: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", Name: "Mac A", Platform: "macos"}
	devB := &LoginDevice{ID: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", Name: "Win B", Platform: "windows"}

	if err := store.register(Credentials{User: user, Password: password}); err != nil {
		t.Fatal(err)
	}
	loginAs := func(dev *LoginDevice) identity {
		t.Helper()
		res, err := store.login(Credentials{User: user, Password: password, Device: dev}, "127.0.0.1")
		if err != nil || res.Session == nil {
			t.Fatalf("login failed: %v", err)
		}
		id, ok := store.authenticate("Bearer " + res.Session.Token)
		if !ok {
			t.Fatal("authenticate failed")
		}
		if !store.alive(id) {
			t.Fatal("fresh session should be alive")
		}
		return id
	}

	// 1. Logout (removeSession) immediately invalidates only that session.
	idA := loginAs(devA)
	idB := loginAs(devB)
	if err := store.removeSession(idA.key); err != nil {
		t.Fatal(err)
	}
	if store.alive(idA) {
		t.Fatal("logged-out session still alive in cache")
	}
	if !store.alive(idB) {
		t.Fatal("other device session should remain alive")
	}

	// 2. removeDevice immediately invalidates sessions bound to that device only.
	idA = loginAs(devA)
	if err := store.removeDevice(user, devA.ID); err != nil {
		t.Fatal(err)
	}
	if store.alive(idA) {
		t.Fatal("removed device session still alive in cache")
	}
	if !store.alive(idB) {
		t.Fatal("unrelated device session should remain alive after removeDevice")
	}

	// 3. setDisabled immediately invalidates and re-enables.
	if err := store.setDisabled(user, true); err != nil {
		t.Fatal(err)
	}
	if store.alive(idB) {
		t.Fatal("disabled account session still alive in cache")
	}
	if err := store.setDisabled(user, false); err != nil {
		t.Fatal(err)
	}
	if !store.alive(idB) {
		t.Fatal("re-enabled account session should be alive again")
	}

	// 4. revokeSessions immediately invalidates existing sessions.
	if err := store.revokeSessions(user); err != nil {
		t.Fatal(err)
	}
	if store.alive(idB) {
		t.Fatal("revoked session still alive in cache")
	}

	// 5. resetPassword immediately invalidates existing sessions.
	idB = loginAs(devB)
	newPassword := strings.Repeat("newp", 3)
	if err := store.resetPassword(user, newPassword); err != nil {
		t.Fatal(err)
	}
	if store.alive(idB) {
		t.Fatal("session still alive after resetPassword")
	}
	password = newPassword

	// 6. resetTwoFactor immediately invalidates existing sessions.
	idB = loginAs(devB)
	if err := store.resetTwoFactor(user); err != nil {
		t.Fatal(err)
	}
	if store.alive(idB) {
		t.Fatal("session still alive after resetTwoFactor")
	}

	// 7. Expired identity is rejected immediately and evicted.
	idB = loginAs(devB)
	expired := idB
	expired.Expires = time.Now().Add(-time.Second).Unix()
	if store.alive(expired) {
		t.Fatal("expired session returned alive=true")
	}

	// 8. purgeAccount immediately invalidates user & sessions.
	idB = loginAs(devB)
	if err := store.purgeAccount(user); err != nil {
		t.Fatal(err)
	}
	if store.alive(idB) {
		t.Fatal("purged account session still alive in cache")
	}
}

func TestAuthCacheBareStoreSafe(t *testing.T) {
	store := &AccountStore{directory: t.TempDir()}
	if store.alive(identity{User: "nobody@example.com", key: "missing", Expires: time.Now().Add(time.Hour).Unix()}) {
		t.Fatal("bare store should return false for missing session")
	}
	if store.alive(identity{User: "nobody@example.com", key: "", Expires: time.Now().Add(time.Hour).Unix()}) {
		t.Fatal("empty key should return false")
	}
}

func TestAuthCacheConcurrentRace(t *testing.T) {
	store := accountsForTest(t)
	user := "cache-race@example.com"
	password := strings.Repeat("race", 3)
	if err := store.register(Credentials{User: user, Password: password}); err != nil {
		t.Fatal(err)
	}
	res, err := store.login(Credentials{User: user, Password: password}, "127.0.0.1")
	if err != nil || res.Session == nil {
		t.Fatalf("login failed: %v", err)
	}
	id, ok := store.authenticate("Bearer " + res.Session.Token)
	if !ok {
		t.Fatal("authenticate failed")
	}

	var wg sync.WaitGroup
	stop := make(chan struct{})
	for range 4 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for {
				select {
				case <-stop:
					return
				default:
					_ = store.alive(id)
					_, _ = store.authenticate("Bearer " + res.Session.Token)
				}
			}
		}()
	}
	for i := range 20 {
		if err := store.setDisabled(user, i%2 == 0); err != nil {
			t.Fatal(err)
		}
	}
	if err := store.setDisabled(user, false); err != nil {
		t.Fatal(err)
	}
	close(stop)
	wg.Wait()
	if !store.alive(id) {
		t.Fatal("session should be alive after re-enabling")
	}
}

func TestLiveDeviceRoleScopedChannels(t *testing.T) {
	store := accountsForTest(t)
	handler, b := newServer(ServerConfig{Accounts: store})
	srv := httptest.NewServer(handler)
	defer srv.Close()

	dev := &LoginDevice{ID: "cccccccccccccccccccccccccccccccc", Name: "Dev Host", Platform: "macos"}
	creds := Credentials{User: "roles@example.com", Password: strings.Repeat("role", 3), Device: dev}
	sess := seedAccountSession(t, store, srv.URL, creds)

	ctx := t.Context()
	dial := func(path string, reg Message) *websocket.Conn {
		t.Helper()
		wsURL := "ws" + strings.TrimPrefix(srv.URL, "http") + path
		conn, _, err := websocket.Dial(ctx, wsURL, &websocket.DialOptions{
			HTTPHeader: http.Header{"Authorization": []string{"Bearer " + sess.Token}},
		})
		if err != nil {
			t.Fatalf("dial %s: %v", path, err)
		}
		if err := Write(ctx, conn, reg); err != nil {
			t.Fatalf("write register %s: %v", path, err)
		}
		msg, err := Read(ctx, conn)
		if err != nil || msg.Kind != "ready" {
			t.Fatalf("read ready %s: msg=%+v err=%v", path, msg, err)
		}
		return conn
	}

	cPres := dial("/api/account/presence", Message{
		Kind:   "register",
		Device: &Device{ID: dev.ID, Name: dev.Name, Platform: dev.Platform, Accepts: false, Tools: false, CanUpdate: false},
	})
	cHost := dial("/api/account/host", Message{
		Kind:   "register",
		Device: &Device{ID: dev.ID, Name: dev.Name, Platform: dev.Platform, Accepts: true},
	})
	cFiles := dial("/api/account/files", Message{
		Kind:   "register",
		Device: &Device{ID: dev.ID, Name: dev.Name, Platform: dev.Platform, Accepts: true},
	})
	cTerm := dial("/api/account/terminal", Message{
		Kind:   "register",
		Device: &Device{ID: dev.ID, Name: dev.Name, Platform: dev.Platform, Accepts: true},
	})
	defer func() {
		cPres.CloseNow()
		cHost.CloseNow()
		cFiles.CloseNow()
		cTerm.CloseNow()
		deadline := time.Now().Add(2 * time.Second)
		for time.Now().Before(deadline) {
			b.mu.Lock()
			n := len(b.devices)
			b.mu.Unlock()
			if n == 0 {
				break
			}
			time.Sleep(10 * time.Millisecond)
		}
	}()

	baseKey := sess.User + "/" + dev.ID
	b.mu.Lock()
	pres := b.devices[baseKey]
	host := b.devices[baseKey+hostKeySuffix]
	files := b.devices[baseKey+filesKeySuffix]
	term := b.devices[baseKey+terminalKeySuffix]
	b.mu.Unlock()

	if pres == nil || host == nil || files == nil || term == nil {
		t.Fatalf("missing live devices: pres=%v host=%v files=%v term=%v", pres != nil, host != nil, files != nil, term != nil)
	}
	if pres.requests != nil || pres.tools != nil || pres.updates != nil || pres.takeoverMessages != nil || pres.displayInvites != nil || pres.wakeServices != nil {
		t.Fatalf("presence allocated unused channels: requests=%v tools=%v updates=%v takeover=%v display=%v wake=%v",
			pres.requests != nil, pres.tools != nil, pres.updates != nil, pres.takeoverMessages != nil, pres.displayInvites != nil, pres.wakeServices != nil)
	}
	if pres.changed == nil || pres.notifications == nil || pres.listApps == nil {
		t.Fatalf("presence missing required channels")
	}
	for name, d := range map[string]*liveDevice{"host": host, "files": files, "terminal": term} {
		if d.requests == nil {
			t.Fatalf("%s missing requests channel", name)
		}
		if d.changed != nil || d.notifications != nil || d.listApps != nil || d.tools != nil || d.updates != nil || d.takeoverMessages != nil || d.displayInvites != nil || d.wakeServices != nil {
			t.Fatalf("%s allocated presence-only channels", name)
		}
	}
}
