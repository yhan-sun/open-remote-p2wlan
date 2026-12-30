// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package signal

import (
	"net/netip"
	"sync"
	"time"
)

const (
	maxRateBucketEntries = 4096

	authGuardMaxIPs      = 4096
	authGuardMaxPhantoms = 8192

	// Cross-account password spraying breaker per IPv4 or IPv6 /64.
	ipSprayWindow      = 15 * time.Minute
	ipSprayThreshold   = 15
	ipSprayBaseLock    = 5 * time.Minute
	ipSprayMaxLock     = 4 * time.Hour
	ipSprayStrikeReset = 24 * time.Hour
)

// normalizeRateIP canonicalizes an IP for rate limiting and abuse tracking,
// collapsing non-loopback IPv6 addresses to their /64 prefix so rotating host
// bits within one ISP allocation cannot bypass limits or fill the bucket.
// Non-IP keys (such as account emails) are returned unchanged.
func normalizeRateIP(raw string) string {
	ip, err := netip.ParseAddr(raw)
	if err != nil {
		return raw
	}
	ip = ip.WithZone("").Unmap()
	if ip.Is6() && !ip.IsLoopback() {
		prefix, _ := ip.Prefix(64)
		return prefix.String()
	}
	return ip.String()
}

func operationRateLimit(operation string) int {
	switch operation {
	case "credentials":
		return 20
	case "email_code":
		return 15
	case "captcha", "qr":
		return 30
	default:
		return 60
	}
}

// admit enforces a per-operation, per-key 1-minute request budget.
// When a bucket reaches maxRateBucketEntries, it evicts the oldest non-blocked
// entry instead of rejecting all new legitimate keys, while keeping already
// rate-limited offenders pinned until the window rolls over.
func (b *broker) admit(operation, key string) bool {
	key = normalizeRateIP(key)
	limit := operationRateLimit(operation)

	b.mu.Lock()
	defer b.mu.Unlock()
	now := time.Now()
	if !now.Before(b.nextWindow) {
		clear(b.attempts)
		clear(b.attemptMeta)
		b.attemptSeq = 0
		b.nextWindow = now.Add(time.Minute)
	}
	if b.attempts == nil {
		b.attempts = make(map[string]map[string]int)
	}
	if b.attemptMeta == nil {
		b.attemptMeta = make(map[string]map[string]int64)
	}
	bucket := b.attempts[operation]
	if bucket == nil {
		bucket = make(map[string]int)
		b.attempts[operation] = bucket
	}
	meta := b.attemptMeta[operation]
	if meta == nil {
		meta = make(map[string]int64)
		b.attemptMeta[operation] = meta
	}

	count, exists := bucket[key]
	if exists {
		if count >= limit {
			return false
		}
		bucket[key] = count + 1
		b.attemptSeq++
		meta[key] = b.attemptSeq
		return true
	}

	if len(bucket) >= maxRateBucketEntries {
		evictRateBucketEntry(bucket, meta, limit)
	}
	bucket[key] = 1
	b.attemptSeq++
	meta[key] = b.attemptSeq
	return true
}

func evictRateBucketEntry(bucket map[string]int, meta map[string]int64, limit int) {
	var (
		victim         string
		victimSeq      int64
		victimBlocked  bool
		haveVictim     bool
	)
	for k, c := range bucket {
		blocked := c >= limit
		seq := meta[k]
		if !haveVictim ||
			(victimBlocked && !blocked) ||
			(victimBlocked == blocked && seq < victimSeq) {
			victim, victimSeq, victimBlocked, haveVictim = k, seq, blocked, true
		}
	}
	if haveVictim {
		delete(bucket, victim)
		delete(meta, victim)
	}
}

func acquireCheckSlot(slots chan struct{}) (func(), bool) {
	if slots == nil {
		return func() {}, true
	}
	select {
	case slots <- struct{}{}:
		return func() { <-slots }, true
	default:
		return nil, false
	}
}

// acquireLoginCheck bounds unauthenticated login Argon2id concurrency
// separately from authenticated/email-verified operations.
func (b *broker) acquireLoginCheck() (func(), bool) {
	if b.loginChecks != nil {
		return acquireCheckSlot(b.loginChecks)
	}
	return acquireCheckSlot(b.passwordChecks)
}

// acquirePasswordCheck bounds Argon2id concurrency for authenticated or
// email-verified operations (register, reset, 2FA disable, remote assist).
func (b *broker) acquirePasswordCheck() (func(), bool) {
	return acquireCheckSlot(b.passwordChecks)
}

type authFailureState struct {
	count       int
	strikes     int
	windowStart time.Time
	lastFailure time.Time
	lockedUntil time.Time
}

// authGuard provides in-memory anti-brute-force controls layered ahead of
// AccountStore:
//  1. Per-user single-flight check to prevent concurrent login TOCTOU bursts.
//  2. Per-IP(/64) cross-account password-spraying breaker with exponential backoff.
//  3. Per-(IP/64, email) phantom lockout for nonexistent accounts so 5-attempt
//     lockout responses cannot enumerate registered emails or burn Argon2 CPU.
//
// Zero value is ready for use.
type authGuard struct {
	mu       sync.Mutex
	now      func() time.Time
	inFlight map[string]struct{}
	ipState  map[string]*authFailureState
	phantoms map[string]*authFailureState
}

func (g *authGuard) nowTime() time.Time {
	if g.now != nil {
		return g.now()
	}
	return time.Now()
}

func (g *authGuard) tryBeginUserCheck(user string) (func(), bool) {
	user = canonicalUser(user)
	if user == "" {
		return func() {}, true
	}
	g.mu.Lock()
	if g.inFlight == nil {
		g.inFlight = make(map[string]struct{})
	}
	if _, busy := g.inFlight[user]; busy {
		g.mu.Unlock()
		return nil, false
	}
	g.inFlight[user] = struct{}{}
	g.mu.Unlock()
	return func() {
		g.mu.Lock()
		delete(g.inFlight, user)
		g.mu.Unlock()
	}, true
}

func (g *authGuard) ipBlocked(rateIP string, now time.Time) bool {
	if rateIP == "" {
		return false
	}
	g.mu.Lock()
	defer g.mu.Unlock()
	st := g.ipState[rateIP]
	if st == nil {
		return false
	}
	if now.Before(st.lockedUntil) {
		return true
	}
	if now.Sub(st.lastFailure) >= ipSprayStrikeReset {
		delete(g.ipState, rateIP)
	}
	return false
}

// recordIPFailure tracks cross-account failed login/2FA attempts for one
// IPv4 or IPv6 /64 prefix. Successful logins never clear this counter so an
// attacker cannot reset spraying budgets by signing into a burner account.
func (g *authGuard) recordIPFailure(rateIP string, now time.Time) {
	if rateIP == "" {
		return
	}
	g.mu.Lock()
	defer g.mu.Unlock()
	if g.ipState == nil {
		g.ipState = make(map[string]*authFailureState)
	}
	evictAuthFailureState(g.ipState, rateIP, authGuardMaxIPs, now)
	st := g.ipState[rateIP]
	if st == nil {
		st = &authFailureState{windowStart: now}
		g.ipState[rateIP] = st
	}
	if !st.lastFailure.IsZero() && now.Sub(st.lastFailure) >= ipSprayStrikeReset && !now.Before(st.lockedUntil) {
		st.strikes = 0
		st.count = 0
		st.windowStart = now
	} else if now.Sub(st.windowStart) >= ipSprayWindow {
		st.count = 0
		st.windowStart = now
	}
	st.lastFailure = now
	st.count++
	if st.count >= ipSprayThreshold {
		lock := ipSprayLockForStrike(st.strikes)
		st.lockedUntil = now.Add(lock)
		st.count = 0
		st.windowStart = now
		st.strikes++
	}
}

func ipSprayLockForStrike(strikes int) time.Duration {
	switch {
	case strikes <= 0:
		return ipSprayBaseLock
	case strikes == 1:
		return 15 * time.Minute
	case strikes == 2:
		return time.Hour
	default:
		return ipSprayMaxLock
	}
}

func phantomKey(rateIP, user string) string {
	return rateIP + "|" + canonicalUser(user)
}

func (g *authGuard) phantomLocked(rateIP, user string, now time.Time) error {
	key := phantomKey(rateIP, user)
	g.mu.Lock()
	defer g.mu.Unlock()
	st := g.phantoms[key]
	if st == nil {
		return nil
	}
	if now.Before(st.lockedUntil) {
		return lockedError{until: st.lockedUntil}
	}
	if now.Sub(st.lastFailure) >= lockStrikeResetAge {
		delete(g.phantoms, key)
	}
	return nil
}

func (g *authGuard) recordPhantomFailure(rateIP, user string, now time.Time) error {
	key := phantomKey(rateIP, user)
	g.mu.Lock()
	defer g.mu.Unlock()
	if g.phantoms == nil {
		g.phantoms = make(map[string]*authFailureState)
	}
	evictAuthFailureState(g.phantoms, key, authGuardMaxPhantoms, now)
	st := g.phantoms[key]
	if st == nil {
		st = &authFailureState{windowStart: now}
		g.phantoms[key] = st
	}
	if !st.lastFailure.IsZero() && now.Sub(st.lastFailure) >= lockStrikeResetAge && !now.Before(st.lockedUntil) {
		st.strikes = 0
		st.count = 0
	}
	st.lastFailure = now
	st.count++
	if st.count >= maxFailedAttempts {
		lock := lockoutForStrike(st.strikes)
		st.lockedUntil = now.Add(lock)
		st.count = 0
		st.strikes++
		return lockedError{until: st.lockedUntil}
	}
	return nil
}

func (g *authGuard) clearAccount(user string) {
	suffix := "|" + canonicalUser(user)
	if suffix == "|" {
		return
	}
	g.mu.Lock()
	for k := range g.phantoms {
		if len(k) > len(suffix) && k[len(k)-len(suffix):] == suffix {
			delete(g.phantoms, k)
		}
	}
	g.mu.Unlock()
}

// evictAuthFailureState preserves active locks ahead of quiet entries so a
// flood of distinct keys cannot lift existing bans.
func evictAuthFailureState(m map[string]*authFailureState, keep string, limit int, now time.Time) {
	if _, exists := m[keep]; exists || len(m) < limit {
		return
	}
	var (
		victim       string
		victimAt     time.Time
		victimLocked bool
		haveVictim   bool
	)
	for k, st := range m {
		locked := now.Before(st.lockedUntil)
		last := st.lastFailure
		if st.lockedUntil.After(last) {
			last = st.lockedUntil
		}
		if !haveVictim ||
			(victimLocked && !locked) ||
			(victimLocked == locked && last.Before(victimAt)) {
			victim, victimAt, victimLocked, haveVictim = k, last, locked, true
		}
	}
	if haveVictim {
		delete(m, victim)
	}
}
