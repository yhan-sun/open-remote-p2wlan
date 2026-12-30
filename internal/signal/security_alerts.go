// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package signal

import (
	"context"
	"errors"
	"fmt"
	"log"
	"strings"
	"sync"
	"time"
	"unicode"
)

const (
	alertKindAccountLocked = "account_locked"
	alertKindNewLogin      = "new_login"
	alertKindPasswordReset = "password_reset"
	alertKind2FAEnabled    = "2fa_enabled"
	alertKind2FADisabled   = "2fa_disabled"
	alertKind2FARecovery   = "2fa_recovery_regenerated"
	alertKind2FAReset      = "2fa_reset"

	maxInFlightAlertMails    = 8
	alertMailTimeout         = 15 * time.Second
	alertCooldownMaxEntries  = 4096
	alertWindowMaxEntries    = 4096
	alertWebLoginCooldown    = 10 * time.Minute
	alertDeviceLoginCooldown = 15 * time.Minute
	alertRateWindowDuration  = 15 * time.Minute
	alertMaxLoginsPerWindow  = 3
	alertMaxChangesPerWindow = 5
)

// SecurityAlert describes a high-signal account security event delivered
// asynchronously via SMTP when configured.
type SecurityAlert struct {
	Kind        string
	User        string
	IP          string
	Time        time.Time
	DeviceID    string
	DeviceName  string
	Platform    string
	Method      string
	Detail      string
	LockedUntil time.Time
}

type securityAlertMailer interface {
	SendSecurityAlert(ctx context.Context, alert SecurityAlert) error
}

type alertRateWindow struct {
	start time.Time
	count int
}

// securityAlertGate bounds in-flight alert deliveries and coalesces repeated
// notifications per account so scripted abuse or reconnect storms cannot
// mail-bomb a user or exhaust SMTP capacity. Zero value is ready for use.
type securityAlertGate struct {
	mu        sync.Mutex
	wg        sync.WaitGroup
	now       func() time.Time
	inFlight  int
	cooldowns map[string]time.Time
	windows   map[string]*alertRateWindow
}

func (g *securityAlertGate) nowTime() time.Time {
	if g.now != nil {
		return g.now()
	}
	return time.Now()
}

func (g *securityAlertGate) wait() {
	g.wg.Wait()
}

func (g *securityAlertGate) tryBegin(alert SecurityAlert, now time.Time) bool {
	g.mu.Lock()
	defer g.mu.Unlock()
	if g.inFlight >= maxInFlightAlertMails {
		return false
	}

	var cooldownKey string
	var cooldownTTL time.Duration
	var windowKey string
	var windowLimit int

	switch alert.Kind {
	case alertKindAccountLocked:
		cooldownKey = alert.User + "|locked"
		cooldownTTL = lockoutDuration
	case alertKindNewLogin:
		windowKey = alert.User + "|login"
		windowLimit = alertMaxLoginsPerWindow
		if alert.Method != "密码 + 恢复码" {
			if alert.DeviceID != "" {
				cooldownKey = alert.User + "|dev|" + alert.DeviceID
				cooldownTTL = alertDeviceLoginCooldown
			} else {
				cooldownKey = alert.User + "|web|" + alert.IP
				cooldownTTL = alertWebLoginCooldown
			}
		}
	case alertKindPasswordReset:
		windowKey = alert.User + "|password_reset"
		windowLimit = alertMaxChangesPerWindow
	case alertKind2FAEnabled, alertKind2FADisabled, alertKind2FARecovery, alertKind2FAReset:
		windowKey = alert.User + "|2fa"
		windowLimit = alertMaxChangesPerWindow
	default:
		return false
	}

	if cooldownKey != "" {
		if until, ok := g.cooldowns[cooldownKey]; ok && now.Before(until) {
			return false
		}
	}
	if windowKey != "" {
		if w := g.windows[windowKey]; w != nil && now.Sub(w.start) < alertRateWindowDuration && w.count >= windowLimit {
			return false
		}
	}

	if cooldownKey != "" {
		if g.cooldowns == nil {
			g.cooldowns = make(map[string]time.Time)
		}
		evictExpiredAndOldestCooldowns(g.cooldowns, cooldownKey, now)
		g.cooldowns[cooldownKey] = now.Add(cooldownTTL)
	}
	if windowKey != "" {
		if g.windows == nil {
			g.windows = make(map[string]*alertRateWindow)
		}
		evictExpiredAndOldestWindows(g.windows, windowKey, now)
		w := g.windows[windowKey]
		if w == nil || now.Sub(w.start) >= alertRateWindowDuration {
			w = &alertRateWindow{start: now}
			g.windows[windowKey] = w
		}
		w.count++
	}

	g.inFlight++
	g.wg.Add(1)
	return true
}

func (g *securityAlertGate) finish() {
	g.mu.Lock()
	g.inFlight--
	g.mu.Unlock()
	g.wg.Done()
}

func evictExpiredAndOldestCooldowns(m map[string]time.Time, keep string, now time.Time) {
	if _, exists := m[keep]; exists || len(m) < alertCooldownMaxEntries {
		return
	}
	for k, until := range m {
		if !now.Before(until) {
			delete(m, k)
		}
	}
	if len(m) < alertCooldownMaxEntries {
		return
	}
	var oldest string
	var earliest time.Time
	for k, until := range m {
		if oldest == "" || until.Before(earliest) {
			oldest, earliest = k, until
		}
	}
	if oldest != "" {
		delete(m, oldest)
	}
}

func evictExpiredAndOldestWindows(m map[string]*alertRateWindow, keep string, now time.Time) {
	if _, exists := m[keep]; exists || len(m) < alertWindowMaxEntries {
		return
	}
	for k, w := range m {
		if now.Sub(w.start) >= alertRateWindowDuration {
			delete(m, k)
		}
	}
	if len(m) < alertWindowMaxEntries {
		return
	}
	var oldest string
	var earliest time.Time
	for k, w := range m {
		if oldest == "" || w.start.Before(earliest) {
			oldest, earliest = k, w.start
		}
	}
	if oldest != "" {
		delete(m, oldest)
	}
}

func (b *broker) sendSecurityAlert(alert SecurityAlert) {
	if b == nil || b.config.Mailer == nil {
		return
	}
	mailer, ok := b.config.Mailer.(securityAlertMailer)
	if !ok {
		return
	}
	alert.User = canonicalUser(alert.User)
	if !validEmail(alert.User) {
		return
	}
	now := b.alerts.nowTime()
	if alert.Time.IsZero() {
		alert.Time = now
	}
	if !b.alerts.tryBegin(alert, now) {
		return
	}
	go func() {
		defer b.alerts.finish()
		ctx, cancel := context.WithTimeout(context.Background(), alertMailTimeout)
		defer cancel()
		if err := mailer.SendSecurityAlert(ctx, alert); err != nil {
			log.Printf("security alert email (%s) could not be sent: %v", alert.Kind, err)
		}
	}()
}

func (b *broker) notifyLockAlert(user, ip string, err error) {
	var locked lockedError
	if errors.As(err, &locked) && locked.triggered {
		b.sendSecurityAlert(SecurityAlert{
			Kind:        alertKindAccountLocked,
			User:        user,
			IP:          ip,
			Detail:      locked.kind,
			LockedUntil: locked.until,
		})
	}
}

func (b *broker) notifyLoginAlert(user, ip, method string, device *LoginDevice, boundNewDevice, forceAlert bool) {
	isWebOrUnbound := device == nil || device.ID == "" || device.Platform == "web"
	if !isWebOrUnbound && !boundNewDevice && !forceAlert {
		return
	}
	alert := SecurityAlert{
		Kind:   alertKindNewLogin,
		User:   user,
		IP:     ip,
		Method: method,
	}
	if device != nil {
		if device.Platform != "web" {
			alert.DeviceID = device.ID
		}
		alert.DeviceName = device.Name
		alert.Platform = device.Platform
	}
	b.sendSecurityAlert(alert)
}

func sanitizeAlertField(raw string) string {
	var b strings.Builder
	b.Grow(len(raw))
	for _, r := range strings.TrimSpace(raw) {
		if unicode.IsControl(r) {
			continue
		}
		b.WriteRune(r)
	}
	return strings.TrimSpace(b.String())
}

func formatAlertIP(ip string) string {
	cleaned := sanitizeAlertField(ip)
	if cleaned == "" {
		return "未知"
	}
	return cleaned
}

func formatAlertTime(t time.Time) string {
	if t.IsZero() {
		t = time.Now()
	}
	return t.Format("2006-01-02 15:04:05 -07:00")
}

func formatAlertPlatform(platform string) string {
	switch strings.ToLower(strings.TrimSpace(platform)) {
	case "macos":
		return "macOS"
	case "windows":
		return "Windows"
	case "android":
		return "Android"
	case "ios":
		return "iOS"
	case "linux":
		return "Linux"
	case "web":
		return "网页端"
	default:
		return ""
	}
}

func formatAlertDevice(name, platform string) string {
	cleanName := sanitizeAlertField(name)
	cleanPlatform := formatAlertPlatform(platform)
	switch {
	case cleanName != "" && cleanPlatform != "":
		return cleanName + " · " + cleanPlatform
	case cleanName != "":
		return cleanName
	case cleanPlatform != "":
		return cleanPlatform
	default:
		return "网页端 / 未绑定设备"
	}
}

func formatSecurityAlert(alert SecurityAlert) (subject, body string, ok bool) {
	when := formatAlertTime(alert.Time)
	ip := formatAlertIP(alert.IP)

	switch alert.Kind {
	case alertKindAccountLocked:
		reason := "多次登录验证失败"
		switch alert.Detail {
		case "password":
			reason = fmt.Sprintf("连续 %d 次密码错误", maxFailedAttempts)
		case "two_factor":
			reason = fmt.Sprintf("连续 %d 次两步验证失败", maxFailedAttempts)
		}
		unlockLine := fmt.Sprintf("锁定时长：%d 分钟", int(lockoutDuration/time.Minute))
		if !alert.LockedUntil.IsZero() {
			unlockLine = fmt.Sprintf("预计解锁时间：%s", formatAlertTime(alert.LockedUntil))
		}
		subject = "Open Remote 安全提醒：账号已临时锁定"
		body = fmt.Sprintf(
			"你好：\r\n\r\n你的 Open Remote 账号因%s，已被系统临时锁定。\r\n\r\n时间：%s\r\n来源 IP：%s\r\n%s\r\n\r\n如为本人误输，等待解锁后重试即可。如非本人操作，说明可能有人正在尝试登录你的账号，建议尽快修改为更复杂的密码，并在客户端「账号与安全」中开启两步验证。\r\n",
			reason, when, ip, unlockLine,
		)
		return subject, body, true

	case alertKindNewLogin:
		deviceLabel := formatAlertDevice(alert.DeviceName, alert.Platform)
		method := sanitizeAlertField(alert.Method)
		if method == "" {
			method = "密码"
		}
		subject = "Open Remote 安全提醒：新会话登录通知"
		if alert.DeviceID != "" {
			subject = "Open Remote 安全提醒：新设备登录通知"
		}
		body = fmt.Sprintf(
			"你好：\r\n\r\n你的 Open Remote 账号刚刚完成了登录。\r\n\r\n时间：%s\r\n来源 IP：%s\r\n登录设备：%s\r\n登录方式：%s\r\n\r\n如为本人操作，请忽略此邮件。如非本人操作，请立即在 Open Remote 登录页点击「忘记密码」重置密码（重置后会立即退出所有已登录设备与会话），并在「账号与安全」中开启两步验证。\r\n",
			when, ip, deviceLabel, method,
		)
		return subject, body, true

	case alertKindPasswordReset:
		subject = "Open Remote 安全提醒：账号密码已重置"
		body = fmt.Sprintf(
			"你好：\r\n\r\n你的 Open Remote 账号密码已成功重置，所有历史登录会话均已失效。\r\n\r\n时间：%s\r\n来源 IP：%s\r\n\r\n如为本人操作，请忽略此邮件。如非本人操作，说明你的邮箱可能存在安全风险，请立即检查邮箱安全并重新重置账号密码。\r\n",
			when, ip,
		)
		return subject, body, true

	case alertKind2FAEnabled:
		subject = "Open Remote 安全提醒：已开启两步验证"
		body = fmt.Sprintf(
			"你好：\r\n\r\n你的 Open Remote 账号已开启两步验证，其他历史登录会话均已退出。\r\n\r\n时间：%s\r\n来源 IP：%s\r\n\r\n请妥善离线保管恢复码。如非本人操作，请立即重置密码并联系服务器管理员协助处理。\r\n",
			when, ip,
		)
		return subject, body, true

	case alertKind2FADisabled:
		subject = "Open Remote 安全提醒：已关闭两步验证"
		body = fmt.Sprintf(
			"你好：\r\n\r\n你的 Open Remote 账号已关闭两步验证，当前仅使用密码保护登录。\r\n\r\n时间：%s\r\n来源 IP：%s\r\n\r\n如非本人操作，请立即在登录页重置密码，并重新开启两步验证。\r\n",
			when, ip,
		)
		return subject, body, true

	case alertKind2FARecovery:
		subject = "Open Remote 安全提醒：已重新生成恢复码"
		body = fmt.Sprintf(
			"你好：\r\n\r\n你的 Open Remote 账号已重新生成两步验证恢复码，原有恢复码均已失效。\r\n\r\n时间：%s\r\n来源 IP：%s\r\n\r\n如非本人操作，请立即重置密码并检查两步验证设置。\r\n",
			when, ip,
		)
		return subject, body, true

	case alertKind2FAReset:
		subject = "Open Remote 安全提醒：管理员已重置两步验证"
		body = fmt.Sprintf(
			"你好：\r\n\r\n服务器管理员已重置你的 Open Remote 账号两步验证，所有历史登录会话均已退出。\r\n\r\n时间：%s\r\n\r\n如不知情，请联系服务器管理员核实，并尽快重新登录、检查密码安全及重新开启两步验证。\r\n",
			when,
		)
		return subject, body, true

	default:
		return "", "", false
	}
}
