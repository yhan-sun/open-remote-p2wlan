// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package signal

import (
	"bufio"
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"mime"
	"net"
	"net/http"
	"net/http/httptest"
	"net/mail"
	"strings"
	"sync"
	"testing"
	"time"
)

type recordingAlertMailer struct {
	mu      sync.Mutex
	codes   []string
	alerts  []SecurityAlert
	sendErr error
	onAlert func(context.Context, SecurityAlert) error
}

func (m *recordingAlertMailer) SendVerificationCode(_ context.Context, _, code string, _ time.Duration) error {
	m.mu.Lock()
	m.codes = append(m.codes, code)
	m.mu.Unlock()
	return nil
}

func (m *recordingAlertMailer) SendAccountExists(_ context.Context, _ string) error { return nil }

func (m *recordingAlertMailer) SendPasswordResetCode(_ context.Context, _, code string, _ time.Duration) error {
	m.mu.Lock()
	m.codes = append(m.codes, code)
	m.mu.Unlock()
	return nil
}

func (m *recordingAlertMailer) SendSecurityAlert(ctx context.Context, alert SecurityAlert) error {
	if m.onAlert != nil {
		return m.onAlert(ctx, alert)
	}
	m.mu.Lock()
	m.alerts = append(m.alerts, alert)
	err := m.sendErr
	m.mu.Unlock()
	return err
}

func (m *recordingAlertMailer) takeAlerts(b *broker) []SecurityAlert {
	b.alerts.wait()
	m.mu.Lock()
	defer m.mu.Unlock()
	out := make([]SecurityAlert, len(m.alerts))
	copy(out, m.alerts)
	m.alerts = nil
	return out
}

func (m *recordingAlertMailer) lastCode() string {
	m.mu.Lock()
	defer m.mu.Unlock()
	if len(m.codes) == 0 {
		return ""
	}
	return m.codes[len(m.codes)-1]
}

func newAlertTestServer(t *testing.T, mailer MailSender, admins ...string) (*AccountStore, *broker, string) {
	t.Helper()
	store := accountsForTest(t)
	handler, b := newServer(ServerConfig{
		Accounts:        store,
		Mailer:          mailer,
		AdminEmails:     admins,
		AdminWithout2FA: true,
		TrustedProxy:    net.ParseIP("127.0.0.1"),
	})
	srv := httptest.NewServer(handler)
	t.Cleanup(func() {
		srv.Close()
		b.alerts.wait()
	})
	return store, b, srv.URL
}

func requestWithRealIP(t *testing.T, serverURL, method, path, token, realIP string, body any, want int, out any) {
	t.Helper()
	var reqBody *bytes.Reader
	if body != nil {
		raw, err := json.Marshal(body)
		if err != nil {
			t.Fatal(err)
		}
		reqBody = bytes.NewReader(raw)
	} else {
		reqBody = bytes.NewReader(nil)
	}
	req, err := http.NewRequest(method, serverURL+path, reqBody)
	if err != nil {
		t.Fatal(err)
	}
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	if realIP != "" {
		req.Header.Set("X-Real-IP", realIP)
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != want {
		t.Fatalf("%s %s: got HTTP %d, want %d", method, path, resp.StatusCode, want)
	}
	if out != nil {
		if err := json.NewDecoder(resp.Body).Decode(out); err != nil {
			t.Fatal(err)
		}
	}
}

func TestSecurityAlertLoginNewDeviceExistingAndWeb(t *testing.T) {
	mailer := &recordingAlertMailer{}
	store, b, url := newAlertTestServer(t, mailer)
	now := time.Date(2026, 12, 29, 14, 0, 0, 0, time.UTC)
	b.alerts.now = func() time.Time { return now }

	email := "alice@example.com"
	pass := "strong-pass-1"
	devA := &LoginDevice{ID: strings.Repeat("a", 32), Name: "Alice Mac", Platform: "macos"}
	devB := &LoginDevice{ID: strings.Repeat("b", 32), Name: "Alice Win", Platform: "windows"}
	webDev := &LoginDevice{ID: strings.Repeat("c", 32), Name: "Chrome", Platform: "web"}

	// Register via HTTP: user just verified email code, so no new-login alert.
	ch, answer, err := b.captchas.create(time.Now())
	if err != nil {
		t.Fatal(err)
	}
	requestWithRealIP(t, url, "POST", "/api/accounts/register/code", "", "198.51.100.1", map[string]string{
		"email": email, "captchaId": ch.ID, "captchaCode": answer,
	}, 200, nil)
	requestWithRealIP(t, url, "POST", "/api/accounts/register", "", "198.51.100.1", Credentials{
		User: email, Password: pass, Code: mailer.lastCode(), Device: devA,
	}, 201, nil)
	if got := mailer.takeAlerts(b); len(got) != 0 {
		t.Fatalf("registration should not send login alert, got %+v", got)
	}

	// Re-signing in on already-bound device A produces no alert.
	requestWithRealIP(t, url, "POST", "/api/accounts/login", "", "198.51.100.2", Credentials{
		User: email, Password: pass, Device: devA,
	}, 200, nil)
	if got := mailer.takeAlerts(b); len(got) != 0 {
		t.Fatalf("existing device login should not send alert, got %+v", got)
	}

	// Signing in on a brand-new device B sends a new_login alert.
	requestWithRealIP(t, url, "POST", "/api/accounts/login", "", "198.51.100.10", Credentials{
		User: email, Password: pass, Device: devB,
	}, 200, nil)
	alerts := mailer.takeAlerts(b)
	if len(alerts) != 1 {
		t.Fatalf("new device login: got %d alerts, want 1", len(alerts))
	}
	if alerts[0].Kind != alertKindNewLogin || alerts[0].DeviceID != devB.ID || alerts[0].DeviceName != devB.Name ||
		alerts[0].Platform != "windows" || alerts[0].IP != "198.51.100.10" || alerts[0].Method != "密码" {
		t.Fatalf("unexpected new device alert: %+v", alerts[0])
	}

	// Headless / unbound login (device: nil) triggers alert; repeat from same IP within 10m is coalesced.
	requestWithRealIP(t, url, "POST", "/api/accounts/login", "", "198.51.100.20", Credentials{
		User: email, Password: pass,
	}, 200, nil)
	requestWithRealIP(t, url, "POST", "/api/accounts/login", "", "198.51.100.20", Credentials{
		User: email, Password: pass,
	}, 200, nil)
	alerts = mailer.takeAlerts(b)
	if len(alerts) != 1 || alerts[0].DeviceID != "" || alerts[0].IP != "198.51.100.20" {
		t.Fatalf("expected 1 coalesced unbound login alert, got %+v", alerts)
	}

	// Web platform login from a different IP triggers alert #3 (hits per-window cap of 3).
	requestWithRealIP(t, url, "POST", "/api/accounts/login", "", "198.51.100.21", Credentials{
		User: email, Password: pass, Device: webDev,
	}, 200, nil)
	alerts = mailer.takeAlerts(b)
	if len(alerts) != 1 || alerts[0].Platform != "web" || alerts[0].DeviceID != "" {
		t.Fatalf("expected web login alert, got %+v", alerts)
	}

	// A 4th distinct login within 15 minutes is throttled by alertMaxLoginsPerWindow.
	requestWithRealIP(t, url, "POST", "/api/accounts/login", "", "198.51.100.22", Credentials{
		User: email, Password: pass,
	}, 200, nil)
	if got := mailer.takeAlerts(b); len(got) != 0 {
		t.Fatalf("expected 4th login alert within window to be suppressed, got %+v", got)
	}

	// After 15 minutes the window resets and alerts flow again.
	now = now.Add(16 * time.Minute)
	requestWithRealIP(t, url, "POST", "/api/accounts/login", "", "198.51.100.22", Credentials{
		User: email, Password: pass,
	}, 200, nil)
	if got := mailer.takeAlerts(b); len(got) != 1 {
		t.Fatalf("expected alert after window expiry, got %d", len(got))
	}
	_ = store
}

func TestSecurityAlertAccountLockedAndDedup(t *testing.T) {
	mailer := &recordingAlertMailer{}
	store, b, url := newAlertTestServer(t, mailer)
	now := time.Date(2026, 12, 29, 15, 0, 0, 0, time.UTC)
	b.alerts.now = func() time.Time { return now }

	email := "bob@example.com"
	if err := store.Register(Credentials{User: email, Password: "bob-password-1"}); err != nil {
		t.Fatal(err)
	}

	// 4 wrong passwords should not send a lock alert.
	wrong := Credentials{User: email, Password: "wrong-password"}
	for range maxFailedAttempts - 1 {
		requestWithRealIP(t, url, "POST", "/api/accounts/login", "", "203.0.113.5", wrong, 401, nil)
	}
	if got := mailer.takeAlerts(b); len(got) != 0 {
		t.Fatalf("unexpected alert before lockout: %+v", got)
	}

	// 5th wrong password triggers lockout and sends exactly one account_locked alert.
	requestWithRealIP(t, url, "POST", "/api/accounts/login", "", "203.0.113.5", wrong, 423, nil)
	alerts := mailer.takeAlerts(b)
	if len(alerts) != 1 || alerts[0].Kind != alertKindAccountLocked || alerts[0].Detail != "password" || alerts[0].IP != "203.0.113.5" || alerts[0].LockedUntil.IsZero() {
		t.Fatalf("unexpected lock alert: %+v", alerts)
	}

	// Further hits while already locked do not trigger additional alerts.
	for range 3 {
		requestWithRealIP(t, url, "POST", "/api/accounts/login", "", "203.0.113.6", wrong, 423, nil)
	}
	if got := mailer.takeAlerts(b); len(got) != 0 {
		t.Fatalf("already-locked attempts should not send alerts: %+v", got)
	}

	// Even if unlocked immediately and re-locked within 15 min, cooldown prevents mail bombing.
	if err := store.updateRecord(email, func(r *credentialRecord) error {
		r.FailedAttempts, r.LockedUntil = 0, 0
		return nil
	}); err != nil {
		t.Fatal(err)
	}
	for range maxFailedAttempts - 1 {
		requestWithRealIP(t, url, "POST", "/api/accounts/login", "", "203.0.113.7", wrong, 401, nil)
	}
	requestWithRealIP(t, url, "POST", "/api/accounts/login", "", "203.0.113.7", wrong, 423, nil)
	if got := mailer.takeAlerts(b); len(got) != 0 {
		t.Fatalf("expected cooldown to suppress rapid repeat lock alert, got %+v", got)
	}

	// After 15 minutes, a fresh lockout sends a new alert.
	now = now.Add(lockoutDuration + time.Second)
	if err := store.updateRecord(email, func(r *credentialRecord) error {
		r.FailedAttempts, r.LockedUntil = 0, 0
		return nil
	}); err != nil {
		t.Fatal(err)
	}
	for range maxFailedAttempts - 1 {
		requestWithRealIP(t, url, "POST", "/api/accounts/login", "", "203.0.113.8", wrong, 401, nil)
	}
	requestWithRealIP(t, url, "POST", "/api/accounts/login", "", "203.0.113.8", wrong, 423, nil)
	if got := mailer.takeAlerts(b); len(got) != 1 || got[0].IP != "203.0.113.8" {
		t.Fatalf("expected new lock alert after cooldown, got %+v", got)
	}
}

func TestSecurityAlertTwoFactorQRAndPasswordReset(t *testing.T) {
	mailer := &recordingAlertMailer{}
	adminEmail := "admin@example.com"
	store, b, url := newAlertTestServer(t, mailer, adminEmail)
	now := time.Date(2026, 12, 29, 16, 0, 0, 0, time.UTC)
	b.alerts.now = func() time.Time { return now }

	userEmail := "carol@example.com"
	pass := "carol-pass-1"
	devA := &LoginDevice{ID: strings.Repeat("1", 32), Name: "Carol Mac", Platform: "macos"}
	devB := &LoginDevice{ID: strings.Repeat("2", 32), Name: "Carol Linux", Platform: "linux"}
	devQR := &LoginDevice{ID: strings.Repeat("3", 32), Name: "Carol Win", Platform: "windows"}

	if err := store.Register(Credentials{User: adminEmail, Password: "admin-pass-1"}); err != nil {
		t.Fatal(err)
	}
	if err := store.Register(Credentials{User: userEmail, Password: pass}); err != nil {
		t.Fatal(err)
	}

	// Initial login on devA binds devA and sends 1 new_login alert.
	var sess AccountSession
	requestWithRealIP(t, url, "POST", "/api/accounts/login", "", "198.51.100.30", Credentials{
		User: userEmail, Password: pass, Device: devA,
	}, 200, &sess)
	if got := mailer.takeAlerts(b); len(got) != 1 || got[0].Kind != alertKindNewLogin {
		t.Fatalf("expected initial new device alert, got %+v", got)
	}

	// Enable 2FA -> sends 2fa_enabled.
	secret, recoveryCodes, sess := enableTwoFactorForTest(t, url, sess.Token)
	alerts := mailer.takeAlerts(b)
	if len(alerts) != 1 || alerts[0].Kind != alertKind2FAEnabled {
		t.Fatalf("expected 2fa_enabled alert, got %+v", alerts)
	}

	// 5 wrong 2FA codes during login -> sends account_locked (detail=two_factor).
	var challenge loginReply
	requestWithRealIP(t, url, "POST", "/api/accounts/login", "", "198.51.100.31", Credentials{
		User: userEmail, Password: pass, Device: devB,
	}, 200, &challenge)
	if got := mailer.takeAlerts(b); len(got) != 0 {
		t.Fatalf("pending 2FA challenge should not send login alert yet: %+v", got)
	}
	for range maxFailedAttempts - 1 {
		requestWithRealIP(t, url, "POST", "/api/accounts/login/2fa", "", "198.51.100.31", map[string]string{
			"ticket": challenge.Ticket, "code": "000000",
		}, 401, nil)
	}
	requestWithRealIP(t, url, "POST", "/api/accounts/login/2fa", "", "198.51.100.31", map[string]string{
		"ticket": challenge.Ticket, "code": "000000",
	}, 423, nil)
	alerts = mailer.takeAlerts(b)
	if len(alerts) != 1 || alerts[0].Kind != alertKindAccountLocked || alerts[0].Detail != "two_factor" {
		t.Fatalf("expected 2FA lock alert, got %+v", alerts)
	}

	// Unlock and complete 2FA on already-bound devA with recovery code -> still alerts because recovery code was used!
	if err := store.updateRecord(userEmail, func(r *credentialRecord) error {
		r.FailedAttempts, r.LockedUntil = 0, 0
		return nil
	}); err != nil {
		t.Fatal(err)
	}
	requestWithRealIP(t, url, "POST", "/api/accounts/login", "", "198.51.100.32", Credentials{
		User: userEmail, Password: pass, Device: devA,
	}, 200, &challenge)
	requestWithRealIP(t, url, "POST", "/api/accounts/login/2fa", "", "198.51.100.32", map[string]string{
		"ticket": challenge.Ticket, "code": recoveryCodes[0],
	}, 200, &sess)
	alerts = mailer.takeAlerts(b)
	if len(alerts) != 1 || alerts[0].Kind != alertKindNewLogin || alerts[0].Method != "密码 + 恢复码" {
		t.Fatalf("expected recovery code login alert, got %+v", alerts)
	}

	// Complete 2FA on already-bound devA with regular TOTP -> no login alert.
	requestWithRealIP(t, url, "POST", "/api/accounts/login", "", "198.51.100.33", Credentials{
		User: userEmail, Password: pass, Device: devA,
	}, 200, &challenge)
	requestWithRealIP(t, url, "POST", "/api/accounts/login/2fa", "", "198.51.100.33", map[string]string{
		"ticket": challenge.Ticket, "code": codeAt(t, secret, 1),
	}, 200, &sess)
	if got := mailer.takeAlerts(b); len(got) != 0 {
		t.Fatalf("existing device TOTP login should not alert, got %+v", got)
	}

	// Regenerate recovery codes -> sends 2fa_recovery_regenerated.
	var regen struct {
		RecoveryCodes []string `json:"recoveryCodes"`
	}
	requestWithRealIP(t, url, "POST", "/api/account/2fa/recovery", sess.Token, "198.51.100.33", map[string]string{
		"code": recoveryCodes[1],
	}, 200, &regen)
	alerts = mailer.takeAlerts(b)
	if len(alerts) != 1 || alerts[0].Kind != alertKind2FARecovery {
		t.Fatalf("expected 2fa_recovery_regenerated alert, got %+v", alerts)
	}

	// QR login for brand-new device -> sends new_login (method=扫码).
	var qr struct {
		Code string `json:"code"`
		Poll string `json:"poll"`
	}
	requestWithRealIP(t, url, "POST", "/api/accounts/qr/start", "", "198.51.100.34", qrDevice{
		ID: devQR.ID, Name: devQR.Name, Platform: devQR.Platform,
	}, 201, &qr)
	requestWithRealIP(t, url, "POST", "/api/accounts/qr/approve", sess.Token, "198.51.100.33", qrCredentials{Code: qr.Code}, 204, nil)
	requestWithRealIP(t, url, "POST", "/api/accounts/qr/claim", "", "198.51.100.34", qrCredentials{Code: qr.Code, Poll: qr.Poll}, 200, nil)
	alerts = mailer.takeAlerts(b)
	if len(alerts) != 1 || alerts[0].Kind != alertKindNewLogin || alerts[0].Method != "扫码" || alerts[0].DeviceID != devQR.ID {
		t.Fatalf("expected QR new device alert, got %+v", alerts)
	}

	// QR login for already-bound device -> no alert.
	requestWithRealIP(t, url, "POST", "/api/accounts/qr/start", "", "198.51.100.34", qrDevice{
		ID: devQR.ID, Name: devQR.Name, Platform: devQR.Platform,
	}, 201, &qr)
	requestWithRealIP(t, url, "POST", "/api/accounts/qr/approve", sess.Token, "198.51.100.33", qrCredentials{Code: qr.Code}, 204, nil)
	requestWithRealIP(t, url, "POST", "/api/accounts/qr/claim", "", "198.51.100.34", qrCredentials{Code: qr.Code, Poll: qr.Poll}, 200, nil)
	if got := mailer.takeAlerts(b); len(got) != 0 {
		t.Fatalf("QR login on existing device should not alert, got %+v", got)
	}

	// Admin resets 2FA -> sends 2fa_reset without leaking admin's IP.
	var adminSess AccountSession
	requestWithRealIP(t, url, "POST", "/api/accounts/login", "", "192.0.2.99", Credentials{
		User: adminEmail, Password: "admin-pass-1",
	}, 200, &adminSess)
	_ = mailer.takeAlerts(b) // discard admin's own unbound login alert
	requestWithRealIP(t, url, "POST", "/admin/api/accounts/"+userEmail+"/reset-2fa", adminSess.Token, "192.0.2.99", nil, 204, nil)
	alerts = mailer.takeAlerts(b)
	if len(alerts) != 1 || alerts[0].Kind != alertKind2FAReset || alerts[0].User != userEmail || alerts[0].IP != "" {
		t.Fatalf("expected 2fa_reset alert without admin IP, got %+v", alerts)
	}

	// Re-login, enable then disable 2FA -> sends 2fa_disabled.
	requestWithRealIP(t, url, "POST", "/api/accounts/login", "", "198.51.100.35", Credentials{
		User: userEmail, Password: pass, Device: devA,
	}, 200, &sess)
	_, newRecovery, sess := enableTwoFactorForTest(t, url, sess.Token)
	_ = mailer.takeAlerts(b)
	requestWithRealIP(t, url, "POST", "/api/account/2fa/disable", sess.Token, "198.51.100.35", map[string]string{
		"password": pass, "code": newRecovery[0],
	}, 204, nil)
	alerts = mailer.takeAlerts(b)
	if len(alerts) != 1 || alerts[0].Kind != alertKind2FADisabled {
		t.Fatalf("expected 2fa_disabled alert, got %+v", alerts)
	}

	// Password reset -> sends password_reset alert.
	ch, answer, err := b.captchas.create(time.Now())
	if err != nil {
		t.Fatal(err)
	}
	requestWithRealIP(t, url, "POST", "/api/accounts/password/reset/code", "", "198.51.100.36", map[string]string{
		"email": userEmail, "captchaId": ch.ID, "captchaCode": answer,
	}, 200, nil)
	deadline := time.Now().Add(2 * time.Second)
	for len(b.resetMailSlots) > 0 && time.Now().Before(deadline) {
		time.Sleep(time.Millisecond)
	}
	requestWithRealIP(t, url, "POST", "/api/accounts/password/reset", "", "198.51.100.36", map[string]string{
		"email": userEmail, "code": mailer.lastCode(), "password": "carol-pass-2",
	}, 204, nil)
	alerts = mailer.takeAlerts(b)
	if len(alerts) != 1 || alerts[0].Kind != alertKindPasswordReset || alerts[0].IP != "198.51.100.36" {
		t.Fatalf("expected password_reset alert, got %+v", alerts)
	}
}

func TestSecurityAlertAsyncFailureDoesNotBlockLogin(t *testing.T) {
	started := make(chan struct{}, 1)
	release := make(chan struct{})
	released := false
	defer func() {
		if !released {
			close(release)
		}
	}()
	mailer := &recordingAlertMailer{
		onAlert: func(_ context.Context, _ SecurityAlert) error {
			select {
			case started <- struct{}{}:
			default:
			}
			<-release
			return errors.New("smtp temporarily unavailable")
		},
	}
	store, b, url := newAlertTestServer(t, mailer)
	if err := store.Register(Credentials{User: "dave@example.com", Password: "dave-password"}); err != nil {
		t.Fatal(err)
	}
	// Login must return HTTP 200 while SendSecurityAlert is still blocked on release.
	done := make(chan struct{})
	go func() {
		defer close(done)
		requestWithRealIP(t, url, "POST", "/api/accounts/login", "", "198.51.100.40", Credentials{
			User: "dave@example.com", Password: "dave-password",
		}, 200, nil)
	}()
	select {
	case <-done:
	case <-time.After(15 * time.Second):
		t.Fatal("login blocked waiting for slow alert mail")
	}
	select {
	case <-started:
	case <-time.After(5 * time.Second):
		t.Fatal("security alert goroutine did not start")
	}
	released = true
	close(release)
	b.alerts.wait()
}

func TestSMTPMailerDeliversSecurityAlerts(t *testing.T) {
	cases := []struct {
		name        string
		alert       SecurityAlert
		wantSubject string
		wantBody    []string
	}{
		{
			name: "account_locked",
			alert: SecurityAlert{
				Kind:        alertKindAccountLocked,
				User:        "alice@example.com",
				IP:          "203.0.113.10",
				Time:        time.Date(2026, 12, 29, 13, 45, 0, 0, time.FixedZone("CST", 8*3600)),
				Detail:      "password",
				LockedUntil: time.Date(2026, 12, 29, 14, 0, 0, 0, time.FixedZone("CST", 8*3600)),
			},
			wantSubject: "Open Remote 安全提醒：账号已临时锁定",
			wantBody:    []string{"连续 5 次密码错误", "203.0.113.10", "2026-12-29 14:00:00 +08:00", "两步验证"},
		},
		{
			name: "new_login_device_sanitized",
			alert: SecurityAlert{
				Kind:       alertKindNewLogin,
				User:       "alice@example.com",
				IP:         "198.51.100.9",
				Time:       time.Date(2026, 12, 29, 13, 45, 0, 0, time.UTC),
				DeviceID:   strings.Repeat("d", 32),
				DeviceName: "My\r\nMac",
				Platform:   "macos",
				Method:     "密码",
			},
			wantSubject: "Open Remote 安全提醒：新设备登录通知",
			wantBody:    []string{"MyMac · macOS", "198.51.100.9", "忘记密码"},
		},
		{
			name: "2fa_reset_no_ip",
			alert: SecurityAlert{
				Kind: alertKind2FAReset,
				User: "alice@example.com",
				Time: time.Date(2026, 12, 29, 13, 45, 0, 0, time.UTC),
			},
			wantSubject: "Open Remote 安全提醒：管理员已重置两步验证",
			wantBody:    []string{"服务器管理员已重置", "2026-12-29 13:45:00 +00:00"},
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			ln, err := net.Listen("tcp", "127.0.0.1:0")
			if err != nil {
				t.Fatal(err)
			}
			defer ln.Close()

			var (
				mu      sync.Mutex
				gotData string
			)
			done := make(chan struct{})
			go func() {
				defer close(done)
				conn, err := ln.Accept()
				if err != nil {
					return
				}
				defer conn.Close()
				r := bufio.NewReader(conn)
				write := func(line string) { _, _ = fmt.Fprintf(conn, "%s\r\n", line) }
				write("220 127.0.0.1 ESMTP ready")
				inData := false
				var buf strings.Builder
				for {
					line, err := r.ReadString('\n')
					if err != nil {
						return
					}
					line = strings.TrimRight(line, "\r\n")
					if inData {
						if line == "." {
							inData = false
							mu.Lock()
							gotData = buf.String()
							mu.Unlock()
							write("250 2.0.0 Ok")
							continue
						}
						buf.WriteString(line)
						buf.WriteString("\r\n")
						continue
					}
					upper := strings.ToUpper(line)
					switch {
					case strings.HasPrefix(upper, "EHLO"):
						write("250 127.0.0.1")
					case strings.HasPrefix(upper, "MAIL FROM:"):
						write("250 Ok")
					case strings.HasPrefix(upper, "RCPT TO:"):
						write("250 Ok")
					case upper == "DATA":
						inData = true
						write("354 End data")
					case upper == "QUIT":
						write("221 Bye")
						return
					default:
						write("502 Unrecognized")
					}
				}
			}()

			host, portStr, _ := net.SplitHostPort(ln.Addr().String())
			var port int
			_, _ = fmt.Sscanf(portStr, "%d", &port)
			mailer, err := NewSMTPMailer(SMTPConfig{
				Host:    host,
				Port:    port,
				From:    "Open Remote <noreply@example.com>",
				TLSMode: "none",
			})
			if err != nil {
				t.Fatal(err)
			}
			if err := mailer.SendSecurityAlert(context.Background(), tc.alert); err != nil {
				t.Fatalf("SendSecurityAlert: %v", err)
			}
			<-done
			mu.Lock()
			raw := gotData
			mu.Unlock()
			msg, err := mail.ReadMessage(strings.NewReader(raw))
			if err != nil {
				t.Fatalf("ReadMessage: %v", err)
			}
			subject, err := new(mime.WordDecoder).DecodeHeader(msg.Header.Get("Subject"))
			if err != nil {
				t.Fatalf("decode subject: %v", err)
			}
			if subject != tc.wantSubject {
				t.Fatalf("subject = %q, want %q", subject, tc.wantSubject)
			}
			_, bodyPart, ok := strings.Cut(raw, "\r\n\r\n")
			if !ok {
				t.Fatalf("missing body separator")
			}
			decoded, err := base64.StdEncoding.DecodeString(strings.ReplaceAll(bodyPart, "\r\n", ""))
			if err != nil {
				t.Fatalf("decode body: %v", err)
			}
			text := string(decoded)
			for _, sub := range tc.wantBody {
				if !strings.Contains(text, sub) {
					t.Fatalf("body missing %q:\n%s", sub, text)
				}
			}
		})
	}

	// Dev logMailer also implements securityAlertMailer cleanly.
	var logged string
	logM := NewLogMailer(func(format string, args ...any) {
		logged = fmt.Sprintf(format, args...)
	})
	am, ok := logM.(securityAlertMailer)
	if !ok {
		t.Fatal("logMailer does not implement securityAlertMailer")
	}
	if err := am.SendSecurityAlert(context.Background(), SecurityAlert{Kind: alertKindAccountLocked, User: "dev@example.com", IP: "127.0.0.1"}); err != nil {
		t.Fatalf("logMailer SendSecurityAlert: %v", err)
	}
	if !strings.Contains(logged, "account_locked") || !strings.Contains(logged, "dev@example.com") {
		t.Fatalf("unexpected dev log line: %q", logged)
	}
}

func TestSecurityAlertGateBoundsConcurrencyAndMaps(t *testing.T) {
	var gate securityAlertGate
	now := time.Unix(1_700_000_000, 0)

	// Saturate in-flight slots; excess attempts fail without consuming cooldown.
	for i := range maxInFlightAlertMails {
		if !gate.tryBegin(SecurityAlert{
			Kind: alertKindAccountLocked,
			User: fmt.Sprintf("u%d@example.com", i),
		}, now) {
			t.Fatalf("slot %d rejected prematurely", i)
		}
	}
	overflow := SecurityAlert{Kind: alertKindAccountLocked, User: "overflow@example.com"}
	if gate.tryBegin(overflow, now) {
		t.Fatal("accepted alert above maxInFlightAlertMails")
	}
	for range maxInFlightAlertMails {
		gate.finish()
	}
	if !gate.tryBegin(overflow, now) {
		t.Fatal("overflow alert cooldown was poisoned while slots were full")
	}
	gate.finish()

	// Bounded cooldown and window maps never grow past their limits.
	for i := range alertCooldownMaxEntries + 128 {
		alert := SecurityAlert{
			Kind: alertKindNewLogin,
			User: fmt.Sprintf("flood%d@example.com", i),
			IP:   "198.51.100.1",
		}
		if !gate.tryBegin(alert, now.Add(time.Duration(i)*time.Millisecond)) {
			t.Fatalf("flood alert %d rejected", i)
		}
		gate.finish()
	}
	if len(gate.cooldowns) > alertCooldownMaxEntries || len(gate.windows) > alertWindowMaxEntries {
		t.Fatalf("gate maps exceeded caps: cooldowns=%d windows=%d", len(gate.cooldowns), len(gate.windows))
	}
}
