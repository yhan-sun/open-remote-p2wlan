// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package signal

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestSweepSessionsRemovesStaleAndPreservesActiveAndDisabled(t *testing.T) {
	store := accountsForTest(t)
	now := time.Now()

	alice := "alice@example.com"
	bob := "bob@example.com"
	disabledUser := "disabled@example.com"
	devA := &LoginDevice{ID: strings.Repeat("a", 32), Name: "Alice Mac", Platform: "macos"}
	devB := &LoginDevice{ID: strings.Repeat("b", 32), Name: "Alice Old", Platform: "windows"}

	for _, u := range []string{alice, bob, disabledUser} {
		if err := store.Register(Credentials{User: u, Password: "password-123"}); err != nil {
			t.Fatal(err)
		}
	}
	aliceRec, _ := store.readRecord(alice)
	bobRec, _ := store.readRecord(bob)
	disabledRec, _ := store.readRecord(disabledUser)

	// Active bound device session + active web session.
	activeDev, err := store.createSessionFrom(alice, devA, aliceRec.SessionVersion, "198.51.100.1", sessionPassword)
	if err != nil {
		t.Fatal(err)
	}
	activeWeb, err := store.createSessionFrom(bob, nil, bobRec.SessionVersion, "198.51.100.2", sessionPassword)
	if err != nil {
		t.Fatal(err)
	}
	// Disabled user's unexpired session must stay so re-enabling works.
	disabledSess, err := store.createSessionFrom(disabledUser, nil, disabledRec.SessionVersion, "198.51.100.3", sessionPassword)
	if err != nil {
		t.Fatal(err)
	}
	if err := store.setDisabled(disabledUser, true); err != nil {
		t.Fatal(err)
	}

	// Stale sessions to be swept:
	// 1. Expired session.
	expiredKey := strings.Repeat("1", 64)
	if err := atomicJSON(filepath.Join(store.directory, "sessions", expiredKey+".json"), identity{
		User: alice, Expires: now.Add(-time.Minute).Unix(), Version: aliceRec.SessionVersion,
	}); err != nil {
		t.Fatal(err)
	}
	// 2. Old SessionVersion (from before password reset / logout-everywhere).
	staleVerKey := strings.Repeat("2", 64)
	if err := atomicJSON(filepath.Join(store.directory, "sessions", staleVerKey+".json"), identity{
		User: alice, Expires: now.Add(time.Hour).Unix(), Version: "old-version",
	}); err != nil {
		t.Fatal(err)
	}
	// 3. Deleted/nonexistent user.
	orphanUserKey := strings.Repeat("3", 64)
	if err := atomicJSON(filepath.Join(store.directory, "sessions", orphanUserKey+".json"), identity{
		User: "gone@example.com", Expires: now.Add(time.Hour).Unix(), Version: "v1",
	}); err != nil {
		t.Fatal(err)
	}
	// 4. Removed bound device.
	orphanDevKey := strings.Repeat("4", 64)
	if err := atomicJSON(filepath.Join(store.directory, "sessions", orphanDevKey+".json"), identity{
		User: alice, Device: devB.ID, Expires: now.Add(time.Hour).Unix(), Version: aliceRec.SessionVersion,
	}); err != nil {
		t.Fatal(err)
	}
	// 5. Corrupt session JSON.
	corruptKey := strings.Repeat("5", 64)
	if err := os.WriteFile(filepath.Join(store.directory, "sessions", corruptKey+".json"), []byte("{bad"), 0600); err != nil {
		t.Fatal(err)
	}

	// Reopen store to simulate cold boot before sweep builds the index.
	reopened, err := OpenAccounts(store.directory)
	if err != nil {
		t.Fatal(err)
	}
	// An in-flight atomicWrite temp file created after OpenAccounts must not be removed by sweepSessions.
	pendingPath := filepath.Join(store.directory, "sessions", pendingPrefix+"in-flight")
	if err := os.WriteFile(pendingPath, []byte("{}"), 0600); err != nil {
		t.Fatal(err)
	}
	removed, err := reopened.sweepSessions(now)
	if err != nil {
		t.Fatal(err)
	}
	if removed != 5 {
		t.Fatalf("sweepSessions removed %d files, want 5", removed)
	}
	for _, gone := range []string{expiredKey, staleVerKey, orphanUserKey, orphanDevKey, corruptKey} {
		if _, err := os.Stat(filepath.Join(store.directory, "sessions", gone+".json")); !os.IsNotExist(err) {
			t.Errorf("stale session %s still exists (%v)", gone, err)
		}
	}
	if _, err := os.Stat(pendingPath); err != nil {
		t.Errorf("pending file should not be removed during sweep: %v", err)
	}
	for _, kept := range []string{tokenKey(activeDev.Token), tokenKey(activeWeb.Token), tokenKey(disabledSess.Token)} {
		if _, err := os.Stat(filepath.Join(store.directory, "sessions", kept+".json")); err != nil {
			t.Errorf("active session %s was unexpectedly removed: %v", kept, err)
		}
	}

	// Index is now ready: verify removeDevice removes Alice's session via index without touching Bob's.
	reopened.sessionIndexMu.Lock()
	ready := reopened.sessionIndexReady
	reopened.sessionIndexMu.Unlock()
	if !ready {
		t.Fatal("expected sessionIndexReady=true after sweep")
	}
	if err := reopened.removeDevice(alice, devA.ID); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(store.directory, "sessions", tokenKey(activeDev.Token)+".json")); !os.IsNotExist(err) {
		t.Fatalf("removed device session file still exists: %v", err)
	}
	if _, ok := reopened.authenticate("Bearer " + activeWeb.Token); !ok {
		t.Fatal("bob's session broke after alice removed device")
	}

	// Re-enabling disabled user keeps its preserved session working.
	if err := reopened.setDisabled(disabledUser, false); err != nil {
		t.Fatal(err)
	}
	if _, ok := reopened.authenticate("Bearer " + disabledSess.Token); !ok {
		t.Fatal("disabled user session did not survive sweep + re-enable")
	}
}

func TestAuthenticateLazilyDeletesExpiredSessionFile(t *testing.T) {
	store := accountsForTest(t)
	user := "lazy@example.com"
	if err := store.Register(Credentials{User: user, Password: "password-123"}); err != nil {
		t.Fatal(err)
	}
	rec, _ := store.readRecord(user)
	sess, err := store.createSessionFrom(user, nil, rec.SessionVersion, "198.51.100.9", sessionPassword)
	if err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(store.directory, "sessions", tokenKey(sess.Token)+".json")
	if err := atomicJSON(path, identity{User: user, Expires: time.Now().Add(-time.Second).Unix(), Version: rec.SessionVersion}); err != nil {
		t.Fatal(err)
	}
	if _, ok := store.authenticate("Bearer " + sess.Token); ok {
		t.Fatal("expired session authenticated")
	}
	if _, err := os.Stat(path); !os.IsNotExist(err) {
		t.Fatalf("expired session file was not deleted lazily: %v", err)
	}
}

func TestPurgeAccountRemovesAssistIndexesWithoutFullScanAndTracksAccountCount(t *testing.T) {
	store := accountsForTest(t)
	store.SetMaxAccounts(2)
	alice := "alice@example.com"
	bob := "bob@example.com"
	devA := &LoginDevice{ID: strings.Repeat("a", 32), Name: "Alice PC", Platform: "windows"}
	devB := &LoginDevice{ID: strings.Repeat("b", 32), Name: "Bob PC", Platform: "windows"}

	if err := store.Register(Credentials{User: alice, Password: "password-123"}); err != nil {
		t.Fatal(err)
	}
	if err := store.Register(Credentials{User: bob, Password: "password-123"}); err != nil {
		t.Fatal(err)
	}
	if n, err := store.countAccounts(); err != nil || n != 2 {
		t.Fatalf("countAccounts = %d, %v; want 2", n, err)
	}
	if err := store.Register(Credentials{User: "third@example.com", Password: "password-123"}); err != errAccountsFull {
		t.Fatalf("expected errAccountsFull, got %v", err)
	}

	aliceRec, _ := store.readRecord(alice)
	bobRec, _ := store.readRecord(bob)
	if _, err := store.createSessionFrom(alice, devA, aliceRec.SessionVersion, "198.51.100.1", sessionPassword); err != nil {
		t.Fatal(err)
	}
	if _, err := store.createSessionFrom(bob, devB, bobRec.SessionVersion, "198.51.100.2", sessionPassword); err != nil {
		t.Fatal(err)
	}
	aliceAssist, err := store.getAssistSettings(alice, devA.ID, time.Now())
	if err != nil {
		t.Fatal(err)
	}
	bobAssist, err := store.getAssistSettings(bob, devB.ID, time.Now())
	if err != nil {
		t.Fatal(err)
	}

	// Mark index ready via sweep so purgeAccount takes the fast indexed path.
	if _, err := store.sweepSessions(time.Now()); err != nil {
		t.Fatal(err)
	}
	if err := store.purgeAccount(alice); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(store.assistIndexPath(aliceAssist.AssistID)); !os.IsNotExist(err) {
		t.Fatalf("alice assist index still exists: %v", err)
	}
	if _, err := os.Stat(store.assistIndexPath(bobAssist.AssistID)); err != nil {
		t.Fatalf("bob assist index missing: %v", err)
	}
	if n, err := store.countAccounts(); err != nil || n != 1 {
		t.Fatalf("countAccounts after purge = %d, %v; want 1", n, err)
	}
	// Slot freed immediately so a third account can register without waiting for cache TTL.
	if err := store.Register(Credentials{User: "third@example.com", Password: "password-123"}); err != nil {
		t.Fatalf("register after purge failed: %v", err)
	}
}
