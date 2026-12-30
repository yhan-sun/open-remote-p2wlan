// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package signal

import (
	"fmt"
	"net"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func TestRateLimitCollapsesIPv6AndMappedIPv4(t *testing.T) {
	b := &broker{attempts: make(map[string]map[string]int), nextWindow: time.Now().Add(time.Minute)}

	// Rotating host bits within one /64 must share the same credentials budget (20/min).
	for i := range operationRateLimit("credentials") {
		addr := fmt.Sprintf("2001:db8:abcd:1234::%x", i+1)
		if !b.admit("credentials", addr) {
			t.Fatalf("IPv6 request %d rejected prematurely", i+1)
		}
	}
	if b.admit("credentials", "2001:db8:abcd:1234:ffff:ffff:ffff:ffff") {
		t.Fatal("IPv6 host-bit rotation bypassed /64 credentials limit")
	}
	// A different /64 is unaffected.
	if !b.admit("credentials", "2001:db8:abcd:5678::1") {
		t.Fatal("distinct IPv6 /64 was rejected")
	}

	// IPv4-mapped IPv6 shares the canonical IPv4 bucket.
	for i := range operationRateLimit("credentials") {
		addr := "198.51.100.7"
		if i%2 == 1 {
			addr = "::ffff:198.51.100.7"
		}
		if !b.admit("credentials", addr) {
			t.Fatalf("mapped IPv4 request %d rejected prematurely", i+1)
		}
	}
	if b.admit("credentials", "::ffff:198.51.100.7") {
		t.Fatal("IPv4-mapped IPv6 bypassed IPv4 bucket")
	}
}

func TestAccountLockoutExponentialBackoffAndResetRecovery(t *testing.T) {
	store := accountsForTest(t)
	email := "backoff@example.com"
	if err := store.Register(Credentials{User: email, Password: "good-password"}); err != nil {
		t.Fatal(err)
	}

	expected := []time.Duration{
		15 * time.Minute,
		30 * time.Minute,
		time.Hour,
		2 * time.Hour,
		4 * time.Hour,
		8 * time.Hour,
		16 * time.Hour,
		24 * time.Hour,
		24 * time.Hour,
	}
	for strike, want := range expected {
		var locked lockedError
		for i := range maxFailedAttempts {
			err := store.recordFailure(email, "password", "198.51.100.1")
			if i < maxFailedAttempts-1 && err != nil {
				t.Fatalf("strike %d attempt %d locked early: %v", strike, i+1, err)
			}
			if i == maxFailedAttempts-1 {
				if err == nil {
					t.Fatalf("strike %d did not lock", strike)
				}
				var ok bool
				if locked, ok = err.(lockedError); !ok {
					t.Fatalf("strike %d unexpected err type %T", strike, err)
				}
			}
		}
		got := time.Until(locked.until)
		if got < want-10*time.Second || got > want+10*time.Second {
			t.Fatalf("strike %d: lock duration %v, want ~%v", strike, got, want)
		}
		// Expire the lock in place (keep LockStrikes) for next strike.
		if err := store.updateRecord(email, func(r *credentialRecord) error {
			r.LockedUntil = time.Now().Add(-time.Second).Unix()
			return nil
		}); err != nil {
			t.Fatal(err)
		}
	}

	// Quiet period >= 24h resets LockStrikes back to 15m.
	if err := store.updateRecord(email, func(r *credentialRecord) error {
		r.LockedUntil = 0
		r.LastFailureAt = time.Now().Add(-lockStrikeResetAge - time.Minute).Unix()
		return nil
	}); err != nil {
		t.Fatal(err)
	}
	var err error
	for range maxFailedAttempts {
		err = store.recordFailure(email, "password", "198.51.100.1")
	}
	locked, ok := err.(lockedError)
	if !ok || time.Until(locked.until) > 16*time.Minute {
		t.Fatalf("24h quiet did not reset strikes: %+v", err)
	}

	// Mailbox-verified password reset clears active lockout and strikes immediately.
	if err := store.resetPassword(email, "recovered-pass"); err != nil {
		t.Fatal(err)
	}
	rec, err := store.readRecord(email)
	if err != nil {
		t.Fatal(err)
	}
	if rec.FailedAttempts != 0 || rec.LockedUntil != 0 || rec.LockStrikes != 0 {
		t.Fatalf("resetPassword did not clear lockout state: %+v", rec)
	}
}

func TestNonexistentAccountMatchesLockoutToPreventEnumeration(t *testing.T) {
	store := accountsForTest(t)
	handler, b := newServer(ServerConfig{
		Accounts:     store,
		TrustedProxy: net.ParseIP("127.0.0.1"),
	})
	srv := httptest.NewServer(handler)
	defer srv.Close()

	now := time.Date(2026, 12, 29, 17, 0, 0, 0, time.UTC)
	b.authGuard.now = func() time.Time { return now }

	ghost := "ghost@example.com"
	for range maxFailedAttempts - 1 {
		requestWithRealIP(t, srv.URL, "POST", "/api/accounts/login", "", "203.0.113.40", Credentials{
			User: ghost, Password: "wrong-password",
		}, 401, nil)
	}
	var failure apiError
	requestWithRealIP(t, srv.URL, "POST", "/api/accounts/login", "", "203.0.113.40", Credentials{
		User: ghost, Password: "wrong-password",
	}, 423, &failure)
	if failure.Code != "account_locked" {
		t.Fatalf("5th attempt on nonexistent account: got %+v, want account_locked", failure)
	}
	// Further attempts from same /64 stay 423 without hitting Argon2.
	requestWithRealIP(t, srv.URL, "POST", "/api/accounts/login", "", "203.0.113.40", Credentials{
		User: ghost, Password: "wrong-password",
	}, 423, nil)

	// Once that address legitimately registers, old phantom lock does not block login.
	if err := store.Register(Credentials{User: ghost, Password: "real-password"}); err != nil {
		t.Fatal(err)
	}
	requestWithRealIP(t, srv.URL, "POST", "/api/accounts/login", "", "203.0.113.40", Credentials{
		User: ghost, Password: "real-password",
	}, 200, nil)
}

func TestIPv6SprayingBreakerBlocksCrossAccountAttemptsAndSurvivesBurnerLogin(t *testing.T) {
	store := accountsForTest(t)
	handler, b := newServer(ServerConfig{
		Accounts:     store,
		TrustedProxy: net.ParseIP("127.0.0.1"),
	})
	srv := httptest.NewServer(handler)
	defer srv.Close()

	now := time.Date(2026, 12, 29, 18, 0, 0, 0, time.UTC)
	b.authGuard.now = func() time.Time { return now }

	burner := "burner@example.com"
	if err := store.Register(Credentials{User: burner, Password: "burner-pass-1"}); err != nil {
		t.Fatal(err)
	}

	// Spray 15 distinct nonexistent accounts from rotating host addresses in one IPv6 /64,
	// interleaving a valid burner login halfway through to prove it cannot reset the counter.
	for i := range ipSprayThreshold {
		if i == 7 {
			requestWithRealIP(t, srv.URL, "POST", "/api/accounts/login", "", "2001:db8:feed:beef::999", Credentials{
				User: burner, Password: "burner-pass-1",
			}, 200, nil)
		}
		addr := fmt.Sprintf("2001:db8:feed:beef::%x", i+1)
		requestWithRealIP(t, srv.URL, "POST", "/api/accounts/login", "", addr, Credentials{
			User: fmt.Sprintf("victim%d@example.com", i), Password: "wrong-password",
		}, 401, nil)
	}

	// Next attempt from ANY host in that /64 is rejected with 429 by the spraying breaker
	// (even with valid credentials, and before hitting Argon2).
	requestWithRealIP(t, srv.URL, "POST", "/api/accounts/login", "", "2001:db8:feed:beef::dead", Credentials{
		User: burner, Password: "burner-pass-1",
	}, 429, nil)

	// After 5m first lock expires, the /64 is unblocked again.
	now = now.Add(ipSprayBaseLock + time.Second)
	requestWithRealIP(t, srv.URL, "POST", "/api/accounts/login", "", "2001:db8:feed:beef::dead", Credentials{
		User: burner, Password: "burner-pass-1",
	}, 200, nil)
}

func TestLoginChecksIsolatedFromPasswordChecksAndSingleFlightPerUser(t *testing.T) {
	store := accountsForTest(t)
	handler, b := newServer(ServerConfig{
		Accounts:     store,
		TrustedProxy: net.ParseIP("127.0.0.1"),
	})
	srv := httptest.NewServer(handler)
	defer srv.Close()

	email := "slot@example.com"
	if err := store.Register(Credentials{User: email, Password: "slot-pass-1"}); err != nil {
		t.Fatal(err)
	}

	// Saturating loginChecks blocks unauthenticated login (429) without blocking passwordChecks.
	for range cap(b.loginChecks) {
		b.loginChecks <- struct{}{}
	}
	requestWithRealIP(t, srv.URL, "POST", "/api/accounts/login", "", "198.51.100.60", Credentials{
		User: email, Password: "slot-pass-1",
	}, 429, nil)
	releasePW, ok := b.acquirePasswordCheck()
	if !ok {
		t.Fatal("saturated loginChecks starved passwordChecks")
	}
	releasePW()
	for range cap(b.loginChecks) {
		<-b.loginChecks
	}

	// Per-user single-flight rejects concurrent in-flight login for the same email.
	releaseUser, ok := b.authGuard.tryBeginUserCheck(email)
	if !ok {
		t.Fatal("failed to acquire initial per-user lock")
	}
	requestWithRealIP(t, srv.URL, "POST", "/api/accounts/login", "", "198.51.100.61", Credentials{
		User: strings.ToUpper(email), Password: "slot-pass-1",
	}, 429, nil)
	releaseUser()
	requestWithRealIP(t, srv.URL, "POST", "/api/accounts/login", "", "198.51.100.61", Credentials{
		User: email, Password: "slot-pass-1",
	}, 200, nil)
}
