// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package signal

import (
	"fmt"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func TestRateLimitsAreIsolatedByOperation(t *testing.T) {
	b := &broker{attempts: make(map[string]map[string]int), nextWindow: time.Now().Add(time.Minute)}
	// Saturate one offender key to its per-key cap first; subsequent floods must
	// never evict a blocked offender.
	for range operationRateLimit("wallpaper") {
		if !b.admit("wallpaper", "offender") {
			t.Fatal("premature offender rejection")
		}
	}
	if b.admit("wallpaper", "offender") {
		t.Fatal("offender exceeded its per-key limit")
	}
	for i := 0; i < maxRateBucketEntries; i++ {
		if !b.admit("wallpaper", fmt.Sprintf("%d", i)) {
			t.Fatal("premature wallpaper rejection")
		}
	}
	if len(b.attempts["wallpaper"]) > maxRateBucketEntries {
		t.Fatalf("wallpaper bucket grew to %d > %d", len(b.attempts["wallpaper"]), maxRateBucketEntries)
	}
	if b.admit("wallpaper", "offender") {
		t.Error("flood evicted a blocked offender")
	}
	if !b.admit("wallpaper", "legit-newcomer") {
		t.Error("flood blocked a legitimate new key")
	}
	if !b.admit("credentials", "192.0.2.1") {
		t.Error("wallpaper activity blocked account login")
	}
	if !b.admit("controller", "192.0.2.1") {
		t.Error("wallpaper activity blocked remote connection")
	}
	if !b.admit("qr", "192.0.2.1") {
		t.Error("wallpaper activity blocked QR login")
	}
}

func TestRateLimitStillEnforcesPerKeyAndResets(t *testing.T) {
	b := &broker{attempts: make(map[string]map[string]int)}
	for i := 0; i < 60; i++ {
		if !b.admit("controller", "192.0.2.1") {
			t.Fatalf("rejected request %d", i+1)
		}
	}
	if b.admit("controller", "192.0.2.1") {
		t.Fatal("admitted request over the per-key limit")
	}
	b.nextWindow = time.Now().Add(-time.Second)
	if !b.admit("controller", "192.0.2.1") {
		t.Fatal("limit did not reset")
	}
}

func TestWallpaperRateLimitIsPerAccountAcrossSessions(t *testing.T) {
	store := accountsForTest(t)
	if err := store.setWallpaperUploads(true); err != nil {
		t.Fatal(err)
	}
	const user = "testuser@example.com"
	if err := store.Register(Credentials{User: user, Password: "testpassword"}); err != nil {
		t.Fatal(err)
	}
	b := &broker{config: ServerConfig{Accounts: store}, attempts: make(map[string]map[string]int)}
	record, err := store.readRecord(user)
	if err != nil {
		t.Fatal(err)
	}
	for i := 0; i < 61; i++ {
		session, err := store.createSession(user, nil, record.SessionVersion)
		if err != nil {
			t.Fatal(err)
		}
		req := httptest.NewRequest("PUT", "/api/account/devices/"+strings.Repeat("a", 32)+"/wallpaper", strings.NewReader("invalid"))
		req.Header.Set("Authorization", "Bearer "+session.Token)
		response := httptest.NewRecorder()
		b.putWallpaper(response, req)
		want := 400
		if i == 60 {
			want = 429
		}
		if response.Code != want {
			t.Fatalf("request %d: got %d, want %d", i+1, response.Code, want)
		}
	}
}
