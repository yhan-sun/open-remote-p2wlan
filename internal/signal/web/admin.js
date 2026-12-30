// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

"use strict";

// Server admin console. Signs in through the normal account API (password,
// then a two-factor code if enabled) and keeps the session in sessionStorage only.

const $ = (selector) => document.querySelector(selector);
const tokenKey = "openremote-admin-token";

function readStorage(key) {
  try { return sessionStorage.getItem(key) || ""; } catch (_) { return ""; }
}
function writeStorage(key, value) {
  try {
    if (value) sessionStorage.setItem(key, value);
    else sessionStorage.removeItem(key);
  } catch (_) { /* strict privacy / sandboxed WebView */ }
}
function openDialog(dialog) {
  if (!dialog) return;
  if (typeof dialog.showModal === "function") {
    if (!dialog.open) dialog.showModal();
    return;
  }
  dialog.setAttribute("open", "");
  dialog.classList.add("dialog-fallback");
}
function closeDialog(dialog) {
  if (!dialog) return;
  if (typeof dialog.close === "function") {
    if (dialog.open) dialog.close();
    return;
  }
  if (dialog.hasAttribute("open")) {
    dialog.removeAttribute("open");
    dialog.classList.remove("dialog-fallback");
    dialog.dispatchEvent(new Event("close"));
  }
}
function isDialogOpen(dialog) {
  return !!(dialog && (dialog.open || dialog.hasAttribute("open")));
}
document.addEventListener("keydown", (event) => {
  if (event.key !== "Escape") return;
  const open = document.querySelector("dialog.dialog-fallback[open]");
  if (open) closeDialog(open);
});

let token = readStorage(tokenKey);
let ticket = "";
let recoveryMode = false;
let tab = "overview";
let accountOffset = 0;
let deviceOffset = 0;
let eventOffset = 0;
let latestServerUpdate = null;
let relaySearchRequest = 0;
let notifyPreviewing = false;
let activeNotification = null;
let copyResetTimer = 0;
const pageLimit = 50;
const eventLimit = 50;

const titles = {overview: "概览", accounts: "账号", devices: "设备", sessions: "进行中会话", notifications: "消息推送", events: "审计日志", config: "配置"};
const platforms = {macos: "macOS", windows: "Windows", android: "Android", linux: "Linux", ios: "iOS", web: "网页"};
const eventNames = {
  register: "注册", password_reset: "重置密码", login: "登录成功", login_failed: "登录失败", account_locked: "账号锁定",
  "2fa_enabled": "开启两步验证", "2fa_disabled": "关闭两步验证", "2fa_recovery_regenerated": "重新生成恢复码", "2fa_reset": "两步验证被重置",
  session_start: "会话开始", session_end: "会话结束", device_bind: "绑定设备", device_remove: "删除设备",
  admin_create_account: "管理员邀请新用户", admin_resend_invitation: "管理员重发邀请", admin_delete_account: "管理员删除账号", admin_delete_failed: "账号删除未完成",
  admin_revoke_invitation: "管理员撤销邀请",
  admin_disable: "管理员禁用账号", admin_enable: "管理员启用账号", admin_unlock: "管理员解除锁定", admin_logout: "管理员强制下线",
  admin_reset_2fa: "管理员重置两步验证", admin_kick_device: "管理员踢设备下线", admin_remove_device: "管理员解绑设备", admin_end_session: "管理员断开会话",
  admin_push_notification: "管理员发送消息推送", admin_delete_notification: "管理员删除消息推送",
  admin_registration: "管理员调整新用户注册", admin_wallpaper_upload: "管理员调整壁纸上传", admin_relay_policy: "管理员调整中继策略"
};
const relayModeNames = {
  auto: "全员可用",
  whitelist: "仅白名单可用",
  blacklist: "除黑名单外可用",
  disabled: "全员禁用",
  hard_disabled: "已禁用（启动参数）"
};
const failureNames = {password: "密码错误", two_factor: "验证码错误", locked: "账号锁定中", disabled: "账号已禁用"};
const modeNames = {control: "远程控制", view: "远程查看", files: "文件传输", terminal: "远程终端"};
const kindNames = {account: "同账号", assist: "远程协助", code: "配对码"};
const notifyCategories = {notice: "公告消息", maintenance: "维护通知", update: "版本更新", event: "活动消息"};
const notifyCategoryClasses = {notice: "tag", maintenance: "tag warn", update: "tag accent", event: "tag event"};

class ApiError extends Error {
  constructor(message, status, code) { super(message); this.status = status; this.code = code; }
}

async function api(path, options = {}) {
  const currentToken = token;
  const headers = {};
  if (options.body !== undefined) headers["Content-Type"] = "application/json";
  if (options.auth !== false && token) headers.Authorization = "Bearer " + token;
  const response = await fetch(path, {
    method: options.method || "GET", cache: "no-store", credentials: "omit", redirect: "error", headers,
    body: options.body === undefined ? undefined : JSON.stringify(options.body)
  });
  if (response.status === 204) return null;
  let result = null;
  try { result = await response.json(); } catch (_) { /* not JSON */ }
  if (currentToken !== token) throw new Error("登录已更换");
  if (!response.ok) {
    throw new ApiError((result && result.error) || "请求失败（HTTP " + response.status + "）", response.status, result && result.code);
  }
  return result;
}

function el(tag, props = {}, ...children) {
  const node = document.createElement(tag);
  for (const [key, value] of Object.entries(props)) {
    if (key === "class") node.className = value;
    else if (key === "onclick") node.addEventListener("click", value);
    else if (key === "text") node.textContent = value;
    else node.setAttribute(key, value);
  }
  for (const child of children) {
    if (child === null || child === undefined || child === false) continue;
    node.append(child instanceof Node ? child : document.createTextNode(String(child)));
  }
  return node;
}

function formatTime(unix) {
  if (!unix) return "—";
  const date = new Date(unix * 1000);
  const pad = (n) => String(n).padStart(2, "0");
  return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())} ${pad(date.getHours())}:${pad(date.getMinutes())}`;
}

function formatDuration(seconds) {
  seconds = Math.max(0, Math.floor(seconds));
  const d = Math.floor(seconds / 86400), h = Math.floor(seconds % 86400 / 3600), m = Math.floor(seconds % 3600 / 60);
  if (d) return `${d} 天 ${h} 小时`;
  if (h) return `${h} 小时 ${m} 分`;
  if (m) return `${m} 分 ${seconds % 60} 秒`;
  return `${seconds} 秒`;
}

function formatVersion(version, build) {
  if (!version) return "";
  return build ? `${version} (${build})` : version;
}

function sessionPeerSub(user, version, build) {
  const parts = [];
  if (user) parts.push(user);
  const ver = formatVersion(version, build);
  if (ver) parts.push("v" + ver);
  return parts.join(" · ") || "—";
}

function setStatus(message, ok = false) {
  const status = $("#status");
  status.textContent = message || "";
  status.classList.toggle("ok", ok);
}

function emptyRow(tbody, columns, message) {
  tbody.replaceChildren(el("tr", {}, el("td", {class: "empty", colspan: String(columns)}, message)));
}

// ---- Sign-in ----

function showSignIn(message = "") {
  closeDialog($("#create-account"));
  closeDialog($("#manage-account"));
  closeDialog($("#server-update-dialog"));
  closeDialog($("#notification-detail-dialog"));
  activeNotification = null;
  $("#notify-detail-body").replaceChildren();
  $("#notify-detail-link-card").hidden = true;
  $("#notify-detail-link").removeAttribute("href");
  $("#app").hidden = true;
  // A signed-out page must not retain IP rows or filters in the DOM.
  accountRequest++;
  deviceRequest++;
  sessionRequest++;
  eventRequest++;
  relaySearchRequest++;
  sessionIP = "";
  pendingRows = null;
  latestServerUpdate = null;
  accountOffset = 0;
  deviceOffset = 0;
  eventOffset = 0;
  for (const name of Object.keys(columns)) $("#" + name).replaceChildren();
  $("#config").replaceChildren();
  $("#client-versions").replaceChildren();
  $("#server-update").replaceChildren();
  $("#server-update").hidden = true;
  $("#overview-update-dot").hidden = true;
  $("#notify-form").reset();
  $("#notify-preview").replaceChildren();
  updateNotifyCharCount();
  setNotifyPreview(false);
  for (const input of document.querySelectorAll(".filters input")) input.value = "";
  for (const select of document.querySelectorAll(".filters select")) select.value = "";
  for (const id of ["#accounts-page", "#devices-page", "#page"]) $(id).textContent = "";
  $("#who").textContent = "";
  tab = "overview";
  $("#signin").hidden = false;
  $("#password-form").hidden = false;
  $("#code-form").hidden = true;
  $("#signin-status").textContent = message;
}

function setRecoveryMode(on) {
  recoveryMode = on;
  const input = $("#code-form").elements.code;
  $("#code-label").textContent = on ? "恢复码" : "两步验证码";
  $("#code-mode").textContent = on ? "改用验证码" : "改用恢复码";
  input.value = "";
  input.setAttribute("inputmode", on ? "text" : "numeric");
  input.setAttribute("placeholder", on ? "xxxxx-xxxxx" : "6 位数字");
  input.focus();
}

$("#password-form").addEventListener("submit", async (event) => {
  event.preventDefault();
  const form = event.currentTarget;
  const button = form.querySelector("button");
  button.disabled = true;
  $("#signin-status").textContent = "";
  try {
    const result = await api("/api/accounts/login", {method: "POST", auth: false, body: {user: form.elements.user.value, password: form.elements.password.value}});
    form.elements.password.value = "";
    if (result.twoFactorRequired) {
      ticket = result.ticket;
      form.hidden = true;
      $("#code-form").hidden = false;
      setRecoveryMode(false);
    } else {
      await finishSignIn(result.token);
    }
  } catch (error) {
    $("#signin-status").textContent = error.message;
  } finally {
    button.disabled = false;
  }
});

$("#code-form").addEventListener("submit", async (event) => {
  event.preventDefault();
  const form = event.currentTarget;
  const button = form.querySelector("button[type=submit]");
  button.disabled = true;
  $("#signin-status").textContent = "";
  try {
    const session = await api("/api/accounts/login/2fa", {method: "POST", auth: false, body: {ticket, code: form.elements.code.value.trim()}});
    ticket = "";
    await finishSignIn(session.token);
  } catch (error) {
    if (error.code === "two_factor_expired" || error.code === "account_locked") showSignIn(error.message);
    else $("#signin-status").textContent = error.message;
  } finally {
    button.disabled = false;
  }
});

$("#code-mode").addEventListener("click", () => setRecoveryMode(!recoveryMode));
$("#code-back").addEventListener("click", () => { ticket = ""; showSignIn(); });

async function finishSignIn(newToken) {
  token = newToken;
  try {
    await enter();
    writeStorage(tokenKey, token);
  } catch (error) {
    // Not an admin (or no 2FA): drop the session we just made.
    await api("/api/account/session", {method: "DELETE"}).catch(() => {});
    token = "";
    showSignIn(error.message);
  }
}

async function enter() {
  const me = await api("/admin/api/me");
  $("#who").textContent = me.user;
  $("#privacy").textContent = "IP 是服务器看到的来源地址，审计记录保留 " + (me.auditDays || 90) + " 天";
  $("#signin").hidden = true;
  $("#app").hidden = false;
  await show(tab);
}

$("#signout").addEventListener("click", async () => {
  await api("/api/account/session", {method: "DELETE"}).catch(() => {});
  token = "";
  writeStorage(tokenKey, "");
  showSignIn("已退出。");
});

// ---- Panels ----

for (const button of document.querySelectorAll("#tabs button")) {
  button.addEventListener("click", () => show(button.dataset.tab));
}
$("#refresh").addEventListener("click", () => show(tab));

// Columns in DOM order. Action headers are deliberately absent.
const columns = {
  accounts: ["email", "createdAt", "registrationIp", "lastLogin", "lastLoginIp", "devices", "online", "twoFactor", "status"],
  devices: ["name", "platform", "appVersion", "user", "status", "connectionIp", "connectedAt", "lastSeen"],
  sessions: ["viewerName", "viewerIp", "hostName", "hostIp", "kind", "path", "upBps", "downBps", "rttMs", "started", "duration"],
  notifications: ["category", "title", "body", "author", "createdAt"],
  events: ["time", "type", "user", "actor", "device", "detail", "duration", "ip", "viewerIp", "hostIp"]
};
const descendingFirst = new Set(["createdAt", "lastLogin", "devices", "online", "appVersion", "connectedAt", "lastSeen", "upBps", "downBps", "rttMs", "started", "duration", "time"]);
const orders = {};
function ordered(name, rows) {
  const state = orders[name];
  if (!state) return rows;
  const now = Date.now() / 1000;
  return adminSort.sort(rows, state, row => {
    const field = state.field;
    switch (field) {
      case "status": return name === "devices" ? (row.busy ? 0 : row.online ? 1 : 2)
        : row.deleting ? 0 : row.invited ? 1 : row.disabled ? 2 : row.lockedUntil > now ? 3 : 4;
      case "twoFactor": return Number(row.twoFactor);
      case "appVersion": return formatVersion(row.appVersion, row.appBuild) || null;
      case "duration": return row.started ? now - row.started : null;
      case "kind": return row.kind + "/" + row.mode;
      case "upBps": case "downBps": return row.source && !row.rateMissing ? row[field] : null;
      case "lastLogin": case "createdAt": case "connectedAt": case "started": case "lastSeen": case "rttMs":
        return row[field] || null;
      default: return row[field];
    }
  });
}
for (const [name, fields] of Object.entries(columns)) {
  const headers = $("#" + name).closest("table").querySelectorAll("th");
  fields.forEach((field, index) => {
    const th = headers[index];
    th.replaceChildren(el("button", {class: "sort", type: "button", onclick: () => {
      const state = orders[name] = adminSort.next(orders[name], field, descendingFirst.has(field));
      for (const header of headers) header.removeAttribute("aria-sort");
      if (state) th.setAttribute("aria-sort", state.order === "asc" ? "ascending" : "descending");
      if (name === "accounts") accountOffset = 0;
      else if (name === "devices") deviceOffset = 0;
      else if (name === "events") eventOffset = 0;
      show(name);
    }}, th.textContent));
  });
}

let sessionIP = "";
let accountRequest = 0, deviceRequest = 0, eventRequest = 0, sessionRequest = 0;
function ipCell(ip, panel = "events") {
  if (!ip) return el("td", {}, "—");
  return el("td", {}, el("button", {type: "button", class: "link ip", title: "筛选同一 IP", onclick: () => {
    if (panel === "sessions") {
      $("#session-filter").elements.ip.value = sessionIP = ip;
    } else {
      $("#event-filter").elements.ip.value = ip;
      eventOffset = 0;
    }
    show(panel);
  }}, ip));
}
$("#session-filter").addEventListener("submit", event => {
  event.preventDefault();
  sessionIP = event.target.elements.ip.value.trim();
  show("sessions");
});
for (const [form, panel] of [["#account-filter", "accounts"], ["#device-filter", "devices"], ["#session-filter", "sessions"], ["#event-filter", "events"]]) {
  $(form).addEventListener("reset", () => queueMicrotask(() => {
    if (panel === "accounts") accountOffset = 0;
    else if (panel === "devices") deviceOffset = 0;
    else if (panel === "sessions") sessionIP = "";
    else eventOffset = 0;
    show(panel);
  }));
}

function sessionRow(s, now) {
  return el("tr", {"data-id": s.id},
    el("td", {}, s.viewerName || (s.kind === "code" ? "配对码访客" : "未知设备"), el("span", {class: "sub"}, sessionPeerSub(s.viewerUser, s.viewerVersion, s.viewerBuild))),
    ipCell(s.viewerIp, "sessions"),
    el("td", {}, s.hostName || "—", el("span", {class: "sub"}, sessionPeerSub(s.hostUser, s.hostVersion, s.hostBuild))),
    ipCell(s.hostIp, "sessions"),
    el("td", {}, (kindNames[s.kind] || s.kind) + " · " + (modeNames[s.mode] || s.mode)),
    ...trafficCells(s),
    el("td", {}, formatTime(s.started)),
    el("td", {}, formatDuration(now - s.started)),
    el("td", {class: "actions"}, el("button", {class: "small danger", onclick: () => act("已断开会话", () => api("/admin/api/sessions/" + s.id, {method: "DELETE"}), "强制断开这个会话？")}, "强制断开")));
}
const sessionTable = $("#sessions").closest("table");
const pinned = () => sessionTable.matches(":hover") || sessionTable.contains(document.activeElement);
let pendingRows = null;
function renderSessions(rows, automatic) {
  const tbody = $("#sessions");
  const now = Date.now() / 1000;
  if (automatic && pinned() && tbody.querySelector("tr[data-id]")) {
    // Keep actual button nodes, focus and hit targets attached to their IDs.
    pendingRows = rows;
    const byID = new Map(rows.map(row => [row.id, row]));
    for (const tr of tbody.rows) {
      const current = byID.get(tr.dataset.id);
      tr.querySelector(".danger").disabled = !current;
      if (!current) continue;
      trafficCells(current).forEach((cell, i) => tr.cells[5 + i].replaceWith(cell));
      tr.cells[10].textContent = formatDuration(now - current.started);
    }
    return;
  }
  pendingRows = null;
  if (!rows.length) return emptyRow(tbody, 12, "没有符合条件的会话");
  tbody.replaceChildren(...ordered("sessions", rows).map(row => sessionRow(row, now)));
}
function releaseRows() {
  requestAnimationFrame(() => {
    if (!pinned() && pendingRows && tab === "sessions") renderSessions(pendingRows, false);
  });
}
sessionTable.addEventListener("pointerleave", releaseRows);
sessionTable.addEventListener("focusout", releaseRows);

let refreshing = false;
async function refreshTraffic() {
  if (refreshing || document.hidden || $("#app").hidden || !["sessions", "overview"].includes(tab)) return;
  refreshing = true;
  try { await show(tab, true); } finally { refreshing = false; }
}
setInterval(refreshTraffic, 5000);
document.addEventListener("visibilitychange", refreshTraffic);

function quantity(n, unit) {
  if (!Number.isFinite(n)) return "—";
  let i = 0;
  while (n >= 1000 && i < 4) { n /= 1000; i++; }
  return Number(n.toFixed(2)) + " " + ["", "k", "M", "G", "T"][i] + unit;
}
function trafficCells(s) {
  const source = s.source === "server" ? "服务器实测" : s.source === "client" ? "客户端上报" : "暂无数据";
  const path = {lan: "局域网直连", wan: "公网直连", relay: "中继"}[s.path] || "未知";
  const tag = s.path === "relay" ? "tag warn" : ["lan", "wan"].includes(s.path) ? "tag on" : "tag";
  const age = s.confirmedAgoSec ?? 0;
  const ago = age < 60 ? age + " 秒前" : age < 3600 ? Math.floor(age / 60) + " 分钟前" : formatDuration(age) + "前";
  const title = s.source === "server" && s.path === "relay"
    ? source + " · 最近确认于 " + ago : source;
  const bandwidth = value => s.rateMissing
    ? el("td", {title: "暂未取得中继统计"}, "—")
    : el("td", {title: source}, s.source ? quantity(value, "bps") : "—");
  return [
    el("td", {title}, el("span", {class: tag}, path)),
    bandwidth(s.upBps),
    bandwidth(s.downBps),
    el("td", {title: s.rttMs ? "客户端上报" : "暂无数据"}, s.rttMs ? s.rttMs + " ms" : "—")
  ];
}

async function show(next, automatic = false) {
  tab = next;
  $("#privacy").hidden = !["accounts", "devices", "sessions", "events"].includes(tab);
  for (const button of document.querySelectorAll("#tabs button")) button.classList.toggle("active", button.dataset.tab === tab);
  for (const panel of document.querySelectorAll("[data-panel]")) panel.hidden = panel.dataset.panel !== tab;
  $("#title").textContent = titles[tab];
  $("#new-account").hidden = tab !== "accounts";
  syncUpdateNavDot();
  setStatus("");
  try {
    await loaders[tab](automatic);
  } catch (error) {
    if (error.status === 401 || error.code === "admin_2fa_required" || error.code === "admin_password_required" || error.code === "not_admin") {
      token = "";
      writeStorage(tokenKey, "");
      showSignIn(error.message);
      return;
    }
    setStatus(error.message);
  }
}

async function act(message, request, confirmText) {
  if (confirmText && !confirm(confirmText)) return;
  try {
    await request();
    setStatus(message, true);
    await loaders[tab](true);
  } catch (error) {
    setStatus(error.message);
  }
}

function manageAccount(a) {
  const dialog = $("#manage-account");
  const actions = $("#manage-actions");
  const target = "/admin/api/accounts/" + encodeURIComponent(a.email);
  $("#manage-email").textContent = a.email;
  actions.replaceChildren();
  function action(label, path, success, question) {
    const request = () => {
      closeDialog(dialog);
      if (path) return api(target + path, {method: "POST"});
      return api(target + (a.invited ? "/invitation" : ""), {method: "DELETE"});
    };
    actions.append(el("button", {class: path ? "plain" : "danger", onclick: () => act(success, request, question)}, label));
  }
  if (a.invited && !a.deleting) {
    action("重新发送邀请", "/resend-invitation", "已重发邀请至 " + a.email);
  } else if (!a.deleting) {
    if (a.disabled) action("启用账号", "/enable", "已启用 " + a.email);
    else action("禁用账号", "/disable", "已禁用 " + a.email, "禁用 " + a.email + "？该账号会立即下线且无法登录。");
    if (a.lockedUntil > Date.now() / 1000) action("解除锁定", "/unlock", "已解除锁定");
    action("强制下线", "/logout", "已强制下线 " + a.email, "让 " + a.email + " 在所有设备上退出登录？");
    if (a.twoFactor) action("重置两步验证", "/reset-2fa", "已重置两步验证", "重置 " + a.email + " 的两步验证？该账号会下线，之后只需密码即可登录。");
  }
  if (a.invited && !a.deleting) action("撤销邀请", "", "已撤销邀请", "撤销对 " + a.email + " 的邀请？已发送的验证码将失效。");
  else if (!a.admin) action(a.deleting ? "重试删除" : "删除账号", "", "已删除 " + a.email,
    "永久删除 " + a.email + "？\n\n该账号会立即下线，服务器上的设备绑定、收藏、协助设置、壁纸和快捷启动数据将被清除。此操作无法撤销，不影响设备上的局域网配对。");
  openDialog(dialog);
}

$("#close-manage").addEventListener("click", () => closeDialog($("#manage-account")));
$("#manage-account").addEventListener("close", () => {
  $("#manage-email").textContent = "";
  $("#manage-actions").replaceChildren();
});

const createDialog = $("#create-account");
const createForm = $("#create-form");
$("#new-account").addEventListener("click", () => openDialog(createDialog));
$("#cancel-create").addEventListener("click", () => closeDialog(createDialog));
createDialog.addEventListener("close", () => {
  createForm.reset();
  createForm.querySelector(".status").textContent = "";
});
createForm.addEventListener("submit", async event => {
  event.preventDefault();
  const button = createForm.querySelector("[type=submit]");
  if (button.disabled) return;
  const body = {email: createForm.elements.email.value.trim()};
  const status = createForm.querySelector(".status");
  status.textContent = "";
  button.disabled = $("#new-account").disabled = true;
  try {
    const account = await api("/admin/api/accounts", {method: "POST", body});
    closeDialog(createDialog);
    setStatus("邀请已发送至 " + account.email, true);
    await loaders.accounts();
  } catch (error) {
    if (isDialogOpen(createDialog)) status.textContent = error.message;
    else setStatus(error.message);
  } finally {
    button.disabled = $("#new-account").disabled = false;
  }
});

function stat(label, value, small = false) {
  return el("div", {class: "stat"}, el("div", {class: "label"}, label), el("div", {class: small ? "value small" : "value"}, value));
}

function onlineUsersStat(count) {
  return el("button", {
    type: "button", class: "stat", id: "online-users",
    title: "同一账号有多台设备在线时只计一次。点击查看在线账号",
    onclick: () => {
      const form = $("#account-filter");
      form.elements.q.value = "";
      form.elements.status.value = "online";
      accountOffset = 0;
      show("accounts");
    }
  }, el("span", {class: "label"}, "在线用户数"), el("span", {class: "value"}, count ?? "—"));
}

const smtpNames = {smtp: "已配置", log: "未配置（验证码写入日志）", none: "未配置"};

function safeUrl(raw, allowHttp = false) {
  if (!raw) return "";
  try {
    let value = String(raw).trim();
    if (value.startsWith("<") && value.endsWith(">") && value.length > 2) {
      value = value.slice(1, -1).trim();
    }
    const parsed = new URL(value);
    const okProtocol = parsed.protocol === "https:" || (allowHttp && parsed.protocol === "http:");
    return okProtocol && parsed.hostname ? parsed.toString() : "";
  } catch (_) {
    return "";
  }
}

function safeHttpsUrl(raw) {
  return safeUrl(raw, false);
}

function isEscapedAt(text, index) {
  let backslashes = 0;
  for (let i = index - 1; i >= 0 && text[i] === "\\"; i--) backslashes++;
  return backslashes % 2 === 1;
}

function findClosingTicks(text, start, count) {
  let i = start;
  while (i < text.length) {
    if (text[i] === "`") {
      let run = 0;
      while (i + run < text.length && text[i + run] === "`") run++;
      if (run === count) return i;
      i += run;
    } else {
      i++;
    }
  }
  return -1;
}

function hasUnescapedPipe(line) {
  let i = 0;
  while (i < line.length) {
    const ch = line[i];
    if (ch === "\\" && i + 1 < line.length) { i += 2; continue; }
    if (ch === "`") {
      let ticks = 0;
      while (i + ticks < line.length && line[i + ticks] === "`") ticks++;
      const close = findClosingTicks(line, i + ticks, ticks);
      i = close >= 0 ? close + ticks : i + ticks;
      continue;
    }
    if (ch === "|") return true;
    i++;
  }
  return false;
}

function splitTableRow(line) {
  let text = String(line || "").trim();
  if (!text || text === "|" || !hasUnescapedPipe(text)) return null;
  if (text.startsWith("|")) text = text.slice(1);
  if (text.endsWith("|") && !isEscapedAt(text, text.length - 1)) text = text.slice(0, -1);

  const cells = [];
  let current = "";
  let i = 0;
  while (i < text.length) {
    const ch = text[i];
    if (ch === "\\" && i + 1 < text.length) {
      current += text[i + 1] === "|" ? "|" : ch + text[i + 1];
      i += 2;
      continue;
    }
    if (ch === "`") {
      let ticks = 0;
      while (i + ticks < text.length && text[i + ticks] === "`") ticks++;
      const close = findClosingTicks(text, i + ticks, ticks);
      if (close >= 0) {
        current += text.slice(i, i + ticks);
        let j = i + ticks;
        while (j < close) {
          if (text[j] === "\\" && j + 1 < close && text[j + 1] === "|") {
            current += "|";
            j += 2;
          } else {
            current += text[j];
            j++;
          }
        }
        current += text.slice(close, close + ticks);
        i = close + ticks;
        continue;
      }
      current += text.slice(i, i + ticks);
      i += ticks;
      continue;
    }
    if (ch === "|") {
      cells.push(current.trim());
      current = "";
      i++;
      continue;
    }
    current += ch;
    i++;
  }
  cells.push(current.trim());
  return cells;
}

function parseTableDelimiterRow(line) {
  const cells = splitTableRow(line);
  if (!cells || !cells.length) return null;
  const alignments = [];
  for (const cell of cells) {
    if (!/^:?-+:?$/.test(cell)) return null;
    const left = cell.startsWith(":");
    const right = cell.endsWith(":");
    alignments.push(left && right ? "center" : right ? "right" : "left");
  }
  return alignments;
}

function replaceHtmlBreaksOutsideCode(cell) {
  if (!cell.includes("<")) return cell;
  let out = "";
  let i = 0;
  while (i < cell.length) {
    const ch = cell[i];
    if (ch === "\\" && i + 1 < cell.length) {
      out += cell.slice(i, i + 2);
      i += 2;
      continue;
    }
    if (ch === "`") {
      let ticks = 0;
      while (i + ticks < cell.length && cell[i + ticks] === "`") ticks++;
      const close = findClosingTicks(cell, i + ticks, ticks);
      const end = close >= 0 ? close + ticks : i + ticks;
      out += cell.slice(i, end);
      i = end;
      continue;
    }
    if (ch === "<") {
      const m = cell.slice(i).match(/^<br\s*\/?>/i);
      if (m) {
        out += "\n";
        i += m[0].length;
        continue;
      }
    }
    out += ch;
    i++;
  }
  return out;
}

function appendInlineLine(parent, text, options = {}) {
  const allowHttp = Boolean(options.allowHttp);
  const tokenRe = /\\([\\`*_{}\[\]()#+\-.!~|>])|`([^`]+)`|!\[([^\]]*)\]\(([^)\n]+)\)|\[([^\]]+)\]\(([^)\n]+)\)|\*\*\*([^\s*](?:[^*\n]*[^\s*])?)\*\*\*|\*\*([^\s*](?:[^*\n]*[^\s*])?)\*\*|\*([^\s*](?:[^*\n]*[^\s*])?)\*|~~([^~\n]+)~~|(https?:\/\/[^\s<>)\]]+)/g;
  let cursor = 0;
  for (const m of text.matchAll(tokenRe)) {
    if (m.index > cursor) parent.append(document.createTextNode(text.slice(cursor, m.index)));
    if (m[1] !== undefined) {
      parent.append(document.createTextNode(m[1]));
    } else if (m[2] !== undefined) {
      parent.append(el("code", {}, m[2]));
    } else if (m[3] !== undefined) {
      if (m[3]) parent.append(document.createTextNode(m[3]));
    } else if (m[5] !== undefined) {
      const href = safeUrl(m[6], allowHttp);
      if (href) {
        const a = el("a", {href, target: "_blank", rel: "noreferrer"});
        appendInlineLine(a, m[5], options);
        parent.append(a);
      } else {
        appendInlineLine(parent, m[5], options);
      }
    } else if (m[7] !== undefined) {
      const strong = el("strong");
      const em = el("em");
      appendInlineLine(em, m[7], options);
      strong.append(em);
      parent.append(strong);
    } else if (m[8] !== undefined) {
      const strong = el("strong");
      appendInlineLine(strong, m[8], options);
      parent.append(strong);
    } else if (m[9] !== undefined) {
      const em = el("em");
      appendInlineLine(em, m[9], options);
      parent.append(em);
    } else if (m[10] !== undefined) {
      const del = el("del");
      appendInlineLine(del, m[10], options);
      parent.append(del);
    } else if (m[11] !== undefined) {
      if (m.index > 0 && /[A-Za-z0-9_]/.test(text[m.index - 1])) {
        parent.append(document.createTextNode(m[11]));
      } else {
        let rawUrl = m[11];
        let suffix = "";
        while (rawUrl.length > 0) {
          const last = rawUrl.slice(-1);
          if (/[.,;:!?。，；！？）)】》]/.test(last)) {
            suffix = last + suffix;
            rawUrl = rawUrl.slice(0, -1);
            continue;
          }
          if (last === ")" && (rawUrl.match(/\)/g) || []).length > (rawUrl.match(/\(/g) || []).length) {
            suffix = last + suffix;
            rawUrl = rawUrl.slice(0, -1);
            continue;
          }
          break;
        }
        const href = safeUrl(rawUrl, allowHttp);
        if (href) parent.append(el("a", {href, target: "_blank", rel: "noreferrer"}, rawUrl));
        else parent.append(document.createTextNode(rawUrl));
        if (suffix) parent.append(document.createTextNode(suffix));
      }
    }
    cursor = m.index + m[0].length;
  }
  if (cursor < text.length) parent.append(document.createTextNode(text.slice(cursor)));
}

function appendInlineMarkdown(parent, text, options = {}) {
  const parts = String(text || "").split("\n");
  parts.forEach((part, idx) => {
    if (idx > 0) parent.append(el("br"));
    appendInlineLine(parent, part, options);
  });
}

function renderMarkdown(container, raw, options = {}) {
  container.replaceChildren();
  const lines = String(raw || "").replace(/\r\n?/g, "\n").split("\n");
  const isSingleLineBlockStart = (line) =>
    /^ {0,3}(`{3,}|~{3,})/.test(line) ||
    /^ {0,3}<!--.*-->\s*$/.test(line) ||
    /^ {0,3}(?:(?:-\s*){3,}|(?:\*\s*){3,}|(?:_\s*){3,})$/.test(line) ||
    /^ {0,3}#{1,6}\s+/.test(line) ||
    /^ {0,3}>\s?/.test(line) ||
    /^ *[-*+]\s+/.test(line) ||
    /^ *\d+[.)]\s+/.test(line);

  const isTableStart = (idx) => {
    if (idx + 1 >= lines.length) return false;
    const headerLine = lines[idx];
    const delimLine = lines[idx + 1];
    if (!headerLine.trim() || !delimLine.trim() || isSingleLineBlockStart(headerLine)) return false;
    const headerCells = splitTableRow(headerLine);
    if (!headerCells || !headerCells.length) return false;
    const aligns = parseTableDelimiterRow(delimLine);
    return aligns !== null && aligns.length === headerCells.length;
  };

  const isBlockStart = (idx) => isSingleLineBlockStart(lines[idx]) || isTableStart(idx);

  let i = 0;
  while (i < lines.length) {
    const line = lines[i];
    if (!line.trim() || /^ {0,3}<!--.*-->\s*$/.test(line)) { i++; continue; }
    const fence = line.match(/^ {0,3}(`{3,}|~{3,})/);
    if (fence) {
      const closeRe = new RegExp(`^ {0,3}${fence[1][0]}{${fence[1].length},}\\s*$`);
      i++;
      const codeLines = [];
      while (i < lines.length && !closeRe.test(lines[i])) { codeLines.push(lines[i]); i++; }
      if (i < lines.length) i++;
      container.append(el("pre", {}, el("code", {}, codeLines.join("\n"))));
      continue;
    }
    if (/^ {0,3}(?:(?:-\s*){3,}|(?:\*\s*){3,}|(?:_\s*){3,})$/.test(line)) {
      container.append(el("hr"));
      i++;
      continue;
    }
    const heading = line.match(/^ {0,3}(#{1,6})\s+(.+?)\s*#*\s*$/);
    if (heading) {
      const level = Math.min(3, heading[1].length);
      const h = el("h" + level);
      appendInlineMarkdown(h, heading[2], options);
      container.append(h);
      i++;
      continue;
    }
    if (/^ {0,3}>\s?/.test(line)) {
      const qLines = [];
      while (i < lines.length && /^ {0,3}>\s?/.test(lines[i])) {
        qLines.push(lines[i].replace(/^ {0,3}>\s?/, ""));
        i++;
      }
      const bq = el("blockquote");
      appendInlineMarkdown(bq, qLines.join("\n").trim(), options);
      container.append(bq);
      continue;
    }
    if (/^ *[-*+]\s+/.test(line)) {
      const ul = el("ul");
      while (i < lines.length && /^ *[-*+]\s+/.test(lines[i])) {
        const li = el("li");
        appendInlineMarkdown(li, lines[i].replace(/^ *[-*+]\s+/, "").trim(), options);
        ul.append(li);
        i++;
      }
      container.append(ul);
      continue;
    }
    if (/^ *\d+[.)]\s+/.test(line)) {
      const ol = el("ol");
      while (i < lines.length && /^ *\d+[.)]\s+/.test(lines[i])) {
        const li = el("li");
        appendInlineMarkdown(li, lines[i].replace(/^ *\d+[.)]\s+/, "").trim(), options);
        ol.append(li);
        i++;
      }
      container.append(ol);
      continue;
    }
    if (isTableStart(i)) {
      const headerCells = splitTableRow(lines[i]);
      const aligns = parseTableDelimiterRow(lines[i + 1]);
      const colCount = aligns.length;
      const theadRow = el("tr");
      for (let col = 0; col < colCount; col++) {
        const th = el("th", {class: "align-" + aligns[col]});
        appendInlineMarkdown(th, replaceHtmlBreaksOutsideCode(headerCells[col]), options);
        theadRow.append(th);
      }
      const tbody = el("tbody");
      i += 2;
      while (i < lines.length) {
        const rowLine = lines[i];
        if (!rowLine.trim()) break;
        if (!rowLine.trimStart().startsWith("|") && isSingleLineBlockStart(rowLine)) break;
        const rawCells = splitTableRow(rowLine);
        if (!rawCells) break;
        const tr = el("tr");
        for (let col = 0; col < colCount; col++) {
          const td = el("td", {class: "align-" + aligns[col]});
          if (col < rawCells.length && rawCells[col]) {
            appendInlineMarkdown(td, replaceHtmlBreaksOutsideCode(rawCells[col]), options);
          }
          tr.append(td);
        }
        tbody.append(tr);
        i++;
      }
      const table = el("table", {}, el("thead", {}, theadRow), tbody);
      container.append(el("div", {class: "md-table-wrap"}, table));
      continue;
    }
    const paraLines = [];
    while (i < lines.length && lines[i].trim() && !isBlockStart(i)) {
      paraLines.push(lines[i].trimRight());
      i++;
    }
    if (paraLines.length) {
      const joined = paraLines.join("\n");
      const standaloneBold = joined.match(/^\*\*([^*\n]+)\*\*$/);
      if (standaloneBold) {
        container.append(el("p", {class: "md-section"}, standaloneBold[1]));
      } else {
        const p = el("p");
        appendInlineMarkdown(p, joined, options);
        container.append(p);
      }
    }
  }
}

function summaryFromNotes(notes) {
  const lines = String(notes || "").replace(/\r\n?/g, "\n").split("\n");
  for (const raw of lines) {
    const line = raw.trim();
    if (!line || /^<!--.*-->$/.test(line) || /^(`{3,}|~{3,})/.test(line)) continue;
    if (parseTableDelimiterRow(line) !== null) continue;
    let candidate = line;
    const tableCells = splitTableRow(line);
    if (tableCells && tableCells.length) {
      candidate = tableCells.filter(Boolean).join(" · ");
    }
    const plain = candidate
      .replace(/^#{1,6}\s+/, "")
      .replace(/^[-*+]\s+/, "")
      .replace(/\[([^\]]+)\]\([^)]+\)/g, "$1")
      .replace(/[*_`~]/g, "")
      .trim();
    if (plain) return plain.length > 140 ? plain.slice(0, 140) + "…" : plain;
  }
  return "";
}

function summarizeNotificationBody(body) {
  const lines = String(body || "").replace(/\r\n?/g, "\n").split("\n");
  const parts = [];
  let hasTable = false;
  let inFence = false;
  let totalLen = 0;

  for (let i = 0; i < lines.length; i++) {
    const raw = lines[i];
    const line = raw.trim();
    if (!line || /^<!--.*-->$/.test(line)) continue;
    if (/^(`{3,}|~{3,})/.test(line)) { inFence = !inFence; continue; }
    if (inFence) continue;
    if (/^(?:(?:-\s*){3,}|(?:\*\s*){3,}|(?:_\s*){3,})$/.test(line)) continue;
    if (i + 1 < lines.length) {
      const head = splitTableRow(raw);
      const delim = head && head.length ? parseTableDelimiterRow(lines[i + 1]) : null;
      if (delim && delim.length === head.length) {
        hasTable = true;
        i++;
        continue;
      }
    }
    if (parseTableDelimiterRow(line) !== null) continue;
    let candidate = line;
    const tableCells = splitTableRow(raw);
    if (tableCells && tableCells.length) {
      hasTable = true;
      if (parts.length) continue;
      candidate = tableCells.filter(Boolean).join(" · ");
    }
    const plain = candidate
      .replace(/^#{1,6}\s+/, "")
      .replace(/^>\s?/, "")
      .replace(/^[-*+]\s+/, "")
      .replace(/^\d+[.)]\s+/, "")
      .replace(/!\[([^\]]*)\]\([^)]+\)/g, "$1")
      .replace(/\[([^\]]+)\]\([^)]+\)/g, "$1")
      .replace(/<br\s*\/?>/gi, " ")
      .replace(/\\([\\`*_{}\[\]()#+\-.!~|>])/g, "$1")
      .replace(/[*_`~]/g, "")
      .replace(/\s+/g, " ")
      .trim();
    if (!plain) continue;
    if (totalLen < 180) {
      parts.push(plain);
      totalLen += plain.length;
    }
  }
  const text = parts.join(" · ");
  return {
    text: text.length > 160 ? text.slice(0, 160) + "…" : text,
    hasTable
  };
}

function openNotificationDetail(item) {
  if (!item) return;
  activeNotification = item;
  clearTimeout(copyResetTimer);
  $("#notify-detail-copy").textContent = "复制原文";
  const dialog = $("#notification-detail-dialog");
  const cat = notifyCategories[item.category] || "公告消息";
  const catEl = $("#notify-detail-category");
  catEl.className = notifyCategoryClasses[item.category] || "tag";
  catEl.textContent = cat;
  const metaParts = [];
  if (item.author) metaParts.push(item.author);
  if (item.createdAt) metaParts.push(formatTime(item.createdAt));
  $("#notify-detail-meta").textContent = metaParts.join(" · ");
  $("#notify-detail-title").textContent = item.title || "";
  const bodyBox = $("#notify-detail-body");
  if (item.body && item.body.trim()) renderMarkdown(bodyBox, item.body, {allowHttp: true});
  else bodyBox.replaceChildren(el("p", {}, "暂无内容。"));
  const linkCard = $("#notify-detail-link-card");
  const href = safeUrl(item.url, true);
  linkCard.hidden = !href;
  if (href) {
    let host = href;
    try { host = new URL(href).host || href; } catch (_) { /* keep href */ }
    $("#notify-detail-link-label").textContent = item.linkLabel || host;
    $("#notify-detail-link-url").textContent = item.url;
    $("#notify-detail-link").setAttribute("href", href);
  }
  openDialog(dialog);
}

$("#close-notify-detail-x").addEventListener("click", () => closeDialog($("#notification-detail-dialog")));
$("#close-notify-detail").addEventListener("click", () => closeDialog($("#notification-detail-dialog")));
$("#notification-detail-dialog").addEventListener("click", (event) => {
  if (event.target === event.currentTarget) closeDialog(event.currentTarget);
});
$("#notify-detail-copy").addEventListener("click", async () => {
  if (!activeNotification) return;
  const button = $("#notify-detail-copy");
  try {
    await navigator.clipboard.writeText(activeNotification.body || "");
    button.textContent = "已复制";
    clearTimeout(copyResetTimer);
    copyResetTimer = setTimeout(() => { button.textContent = "复制原文"; }, 1800);
  } catch (_) {
    button.textContent = "复制失败";
    clearTimeout(copyResetTimer);
    copyResetTimer = setTimeout(() => { button.textContent = "复制原文"; }, 1800);
  }
});
$("#notify-detail-delete").addEventListener("click", () => {
  if (!activeNotification) return;
  const target = activeNotification;
  act("已删除通知", () => {
    closeDialog($("#notification-detail-dialog"));
    activeNotification = null;
    return api("/admin/api/notifications/" + target.id, {method: "DELETE"});
  }, `删除通知「${target.title}」？`);
});

function displayVersion(ver) {
  if (!ver) return "";
  return /^[0-9]+\.[0-9]+\.[0-9]+$/.test(ver) ? "v" + ver : ver;
}

function syncUpdateNavDot() {
  const dot = $("#overview-update-dot");
  if (!dot) return;
  dot.hidden = !(latestServerUpdate && latestServerUpdate.updateAvailable && tab !== "overview");
}

function openServerUpdateDialog(info) {
  if (!info || !info.latestVersion) return;
  const dialog = $("#server-update-dialog");
  $("#update-dialog-title").textContent = "发现服务端新版本 " + displayVersion(info.latestVersion);
  const parts = [];
  if (info.currentVersion) parts.push("当前运行 " + displayVersion(info.currentVersion));
  if (info.checkedAt) parts.push("检查于 " + formatTime(info.checkedAt));
  $("#update-dialog-sub").textContent = parts.join(" · ");
  const notesBox = $("#update-dialog-notes");
  if (info.notes && info.notes.trim()) renderMarkdown(notesBox, info.notes);
  else notesBox.replaceChildren(el("p", {}, "暂无更新说明。"));
  const link = $("#update-dialog-link");
  const href = safeHttpsUrl(info.releaseUrl);
  link.hidden = !href;
  if (href) link.setAttribute("href", href);
  openDialog(dialog);
}

$("#close-update-x").addEventListener("click", () => closeDialog($("#server-update-dialog")));
$("#close-update-dialog").addEventListener("click", () => closeDialog($("#server-update-dialog")));
$("#server-update-dialog").addEventListener("click", (event) => {
  if (event.target === event.currentTarget) closeDialog(event.currentTarget);
});

function renderServerUpdateBanner(info) {
  latestServerUpdate = info || null;
  syncUpdateNavDot();
  const box = $("#server-update");
  if (!info || !info.updateAvailable) {
    box.hidden = true;
    box.replaceChildren();
    return;
  }
  const summary = summaryFromNotes(info.notes);
  const href = safeHttpsUrl(info.releaseUrl);
  const actions = el("div", {class: "update-banner-actions"},
    el("button", {type: "button", class: "ghost small", onclick: () => openServerUpdateDialog(info)}, "查看更新说明"),
    href ? el("a", {class: "button-link small", href, target: "_blank", rel: "noreferrer"}, "前往发布页") : null
  );
  const title = info.currentVersion
    ? `服务端 ${displayVersion(info.currentVersion)} → ${displayVersion(info.latestVersion)}`
    : `服务端新版本 ${displayVersion(info.latestVersion)}`;
  const main = el("div", {class: "update-banner-main"},
    el("div", {class: "update-banner-head"},
      el("span", {class: "update-banner-badge"}, "发现新版本"),
      el("span", {class: "update-banner-title"}, title)
    ),
    summary ? el("p", {class: "update-banner-summary"}, summary) : null
  );
  box.replaceChildren(main, actions);
  box.hidden = false;
}

function renderClientVersions(versions, serverVersion, updateInfo) {
  const box = $("#client-versions");
  const list = Array.isArray(versions) ? versions : [];
  let serverLabel = serverVersion ? "服务端 " + displayVersion(serverVersion) : "";
  if (serverLabel && updateInfo) {
    if (updateInfo.updateAvailable && updateInfo.latestVersion) {
      serverLabel += `（有新版 ${displayVersion(updateInfo.latestVersion)}）`;
    } else if (updateInfo.status === "current") {
      serverLabel += "（已是最新）";
    }
  }
  const note = [
    serverLabel,
    "按已绑定在线设备统计（网页与配对码连接暂不计入）"
  ].filter(Boolean).join(" · ");
  const header = el("div", {class: "version-head"},
    el("span", {class: "label"}, "在线客户端版本分布"),
    el("span", {class: "sub"}, note)
  );
  if (!list.length) {
    box.replaceChildren(header, el("div", {class: "version-empty"}, "暂无在线设备"));
    return;
  }
  const chips = list.map((item) => {
    const unknown = !item.version;
    return el("button", {
      type: "button",
      class: unknown ? "tag" : "tag ver",
      title: "点击查看该版本的在线设备",
      onclick: () => {
        const form = $("#device-filter");
        form.elements.q.value = "";
        form.elements.status.value = "online";
        form.elements.platform.value = "";
        form.elements.version.value = unknown ? "未知" : item.version;
        deviceOffset = 0;
        show("devices");
      }
    },
      unknown ? "未知 / 旧版" : "v" + item.version,
      el("strong", {class: "ver-count"}, String(item.count))
    );
  });
  box.replaceChildren(header, el("div", {class: "version-list"}, ...chips));
}

function policyRow(key, label, note, enabled, onMessage, offMessage, confirmEnable) {
  const toggle = el("button", {
    type: "button", role: "switch", "aria-checked": String(enabled),
    "aria-label": label, class: enabled ? "small" : "small ghost"
  }, enabled ? "已开启" : "已关闭");
  toggle.addEventListener("click", async () => {
    if (!enabled && confirmEnable && !confirm(confirmEnable)) return;
    toggle.disabled = true;
    try {
      await api("/admin/api/config/" + key, {method: "PUT", body: {enabled: !enabled}});
      enabled = !enabled;
      toggle.setAttribute("aria-checked", String(enabled));
      toggle.classList.toggle("ghost", !enabled);
      toggle.textContent = enabled ? "已开启" : "已关闭";
      if (toggle.isConnected) setStatus(enabled ? onMessage : offMessage, true);
    } catch (error) {
      if (toggle.isConnected) setStatus(error.message + "，请刷新配置确认当前状态");
    } finally {
      toggle.disabled = false;
    }
  });
  return [el("span", {}, label, el("small", {class: "policy-note"}, note)), toggle];
}

function formatRelayPolicyDetail(raw) {
  const m = /^mode=([a-z_]+)\s+accounts=(\d+)$/.exec(raw || "");
  if (!m) return raw || "";
  const label = relayModeNames[m[1]] || m[1];
  if (m[1] === "whitelist" || m[1] === "blacklist") return `${label}（${m[2]} 个账号）`;
  return label;
}

function relayPolicyBlock(c) {
  const initial = c.relayPolicy || {mode: "auto", users: []};
  let mode = initial.mode || "auto";
  let users = Array.isArray(initial.users) ? [...initial.users] : [];
  let saving = false;
  let searchTimer = null;
  let lastResults = [];

  const title = el("dt", {},
    "中继策略",
    el("small", {class: "policy-note"}, "决定哪些连接可以使用 TURN 中继（仍优先直连，打不通才走中继）。修改对新会话生效。")
  );

  const banners = [];
  if (c.relayDisabled) {
    banners.push(el("p", {class: "relay-banner"},
      "当前启动参数已开启 ", el("code", {}, "-disable-relay"),
      "，服务器不会签发 TURN 凭证。下方策略可先预配置，移除该参数并重启后生效。"));
  } else if (!c.turnURLs.length) {
    banners.push(el("p", {class: "relay-banner"},
      "当前未配置 TURN 地址（", el("code", {}, "-turn-url"),
      "），所有会话仅支持直连；以下策略将在配置 TURN 后生效。"));
  } else if (c.relayOnly) {
    banners.push(el("p", {class: "relay-banner"},
      "当前启动参数已开启 ", el("code", {}, "-relay-only"),
      "：被策略允许使用中继的会话将强制只走 TURN，被禁止的会话无法连接。"));
  }

  const options = [
    ["auto", "全员可用（默认，优先直连、打不通走中继）"],
    ["whitelist", "仅白名单可用（仅名单内账号可中继，其余账号和无账号连接只走直连）"],
    ["blacklist", "除黑名单外可用（名单内账号禁中继，含远程协助双方命中，其余可中继）"],
    ["disabled", "全员禁用（所有连接只走直连，不签发 TURN）"]
  ];
  const radios = [];
  const modeGroup = el("div", {class: "relay-modes", role: "radiogroup", "aria-label": "中继策略"},
    ...options.map(([value, text]) => {
      const radio = el("input", {type: "radio", name: "relay-policy-mode", value});
      radio.checked = value === mode;
      radios.push(radio);
      return el("label", {}, radio, el("span", {}, text));
    })
  );

  const listHeading = el("h3");
  const listBody = el("tbody");
  const searchInput = el("input", {
    type: "search", class: "relay-search", placeholder: "输入邮箱搜索账号…",
    autocomplete: "off", autocapitalize: "none", maxlength: "254", "aria-label": "搜索要加入中继名单的账号"
  });
  const resultBody = el("tbody");
  const columnsBox = el("div", {class: "relay-columns"},
    el("div", {}, listHeading, el("div", {class: "table-wrap"}, el("table", {},
      el("thead", {}, el("tr", {}, el("th", {}, "邮箱"), el("th", {}, ""))),
      listBody))),
    el("div", {}, el("h3", {}, "添加账号"), searchInput, el("div", {class: "table-wrap"}, el("table", {},
      el("thead", {}, el("tr", {}, el("th", {}, "邮箱"), el("th", {}, ""))),
      resultBody)))
  );

  const body = el("dd", {}, ...banners, modeGroup, columnsBox);
  const block = el("div", {class: "config-block"}, title, body);

  const syncBusy = () => {
    for (const r of radios) r.disabled = saving;
    for (const b of columnsBox.querySelectorAll("button")) b.disabled = saving;
  };

  const renderResults = () => {
    const q = searchInput.value.trim();
    const candidates = lastResults.filter((a) => !a.deleting && !users.includes(a.email));
    if (!candidates.length) {
      emptyRow(resultBody, 2, q ? "没有匹配的可添加账号" : "没有可添加的账号");
      return;
    }
    resultBody.replaceChildren(...candidates.map((a) => el("tr", {},
      el("td", {}, a.email, " ",
        a.invited ? el("span", {class: "tag warn"}, "待验证")
          : a.disabled ? el("span", {class: "tag off"}, "已禁用")
            : a.online ? el("span", {class: "tag on"}, "在线") : null),
      el("td", {class: "actions"}, el("button", {
        type: "button", class: "small", disabled: saving,
        onclick: () => commit(mode, [...users, a.email], "已加入名单：" + a.email)
      }, "添加"))
    )));
  };

  const fetchCandidates = async () => {
    if (!block.isConnected || (mode !== "whitelist" && mode !== "blacklist")) return;
    const req = ++relaySearchRequest;
    const query = new URLSearchParams({offset: "0", limit: "20"});
    const q = searchInput.value.trim();
    if (q) query.set("q", q);
    emptyRow(resultBody, 2, "搜索中…");
    try {
      const data = await api("/admin/api/accounts?" + query);
      if (req !== relaySearchRequest || !block.isConnected) return;
      lastResults = Array.isArray(data) ? data : (data.accounts || []);
      renderResults();
    } catch (error) {
      if (req !== relaySearchRequest || !block.isConnected) return;
      emptyRow(resultBody, 2, error.message || "加载账号失败");
    }
  };

  const renderList = () => {
    const showList = mode === "whitelist" || mode === "blacklist";
    columnsBox.hidden = !showList;
    if (!showList) return;
    listHeading.textContent = (mode === "whitelist" ? "白名单账号" : "黑名单账号") + `（${users.length}）`;
    const emptyText = mode === "whitelist"
      ? "名单为空（当前所有账号均不走中继）"
      : "名单为空（当前所有账号均可使用中继）";
    if (!users.length) {
      emptyRow(listBody, 2, emptyText);
    } else {
      listBody.replaceChildren(...users.map((email) => el("tr", {},
        el("td", {}, email),
        el("td", {class: "actions"}, el("button", {
          type: "button", class: "small danger", disabled: saving,
          onclick: () => commit(mode, users.filter((u) => u !== email), "已从名单移除：" + email)
        }, "移除"))
      )));
    }
    renderResults();
  };

  const commit = async (nextMode, nextUsers, okMessage) => {
    if (saving) return;
    const prevMode = mode;
    saving = true;
    syncBusy();
    try {
      const saved = await api("/admin/api/config/relay-policy", {
        method: "PUT",
        body: {mode: nextMode, users: nextUsers}
      });
      if (!block.isConnected) return;
      const wasHidden = mode !== "whitelist" && mode !== "blacklist";
      mode = saved.mode || "auto";
      users = Array.isArray(saved.users) ? saved.users : [];
      for (const r of radios) r.checked = r.value === mode;
      renderList();
      if (wasHidden && (mode === "whitelist" || mode === "blacklist")) fetchCandidates();
      setStatus(okMessage, true);
    } catch (error) {
      if (!block.isConnected) return;
      for (const r of radios) r.checked = r.value === prevMode;
      setStatus(error.message + "，请刷新配置确认当前状态");
    } finally {
      saving = false;
      if (block.isConnected) syncBusy();
    }
  };

  for (const r of radios) {
    r.addEventListener("change", () => {
      if (!r.checked) return;
      commit(r.value, users, "中继策略已更新为：" + (relayModeNames[r.value] || r.value));
    });
  }
  searchInput.addEventListener("input", () => {
    clearTimeout(searchTimer);
    searchTimer = setTimeout(fetchCandidates, 180);
  });

  renderList();
  if (mode === "whitelist" || mode === "blacklist") fetchCandidates();
  return block;
}

const loaders = {
  async overview() {
    const data = await api("/admin/api/overview");
    const paths = data.paths || {};
    const turnStatus = !data.turn
      ? (data.relayPolicyMode === "hard_disabled" ? "已禁用（启动参数）" : "未配置")
      : (data.relayPolicyMode && data.relayPolicyMode !== "auto"
        ? (relayModeNames[data.relayPolicyMode] || "已配置")
        : "已配置");
    const usersFocused = document.activeElement?.id === "online-users";
    const users = onlineUsersStat(data.onlineUsers);
    $("#stats").replaceChildren(
      stat("账号数", `${data.accounts} / ${data.accountLimit}`),
      stat("长连接", `${data.connections} / ${data.connectionLimit}`),
      users,
      stat("在线设备", data.onlineDevices),
      stat("进行中会话", data.activeSessions),
      stat("直连会话", paths.direct ?? "—"),
      stat("中继会话", paths.relay ?? "—"),
      el("div", {class: "service-stats"},
        stat("中继入口带宽", quantity(paths.ingressBps, "bps"), true),
        stat("中继出口带宽", quantity(paths.egressBps, "bps"), true),
        stat("今日中继流量", quantity(paths.todayBytes, "B"), true),
        stat("运行时长", formatDuration(data.uptime), true),
        stat("TURN 中继", turnStatus, true),
        stat("邮件（SMTP）", smtpNames[data.smtp] || data.smtp, true)
      )
    );
    if (usersFocused) users.focus({preventScroll: true});
    renderServerUpdateBanner(data.serverUpdate);
    renderClientVersions(data.clientVersions, data.serverVersion, data.serverUpdate);
  },

  async accounts(automatic = false) {
    const form = $("#account-filter");
    const query = new URLSearchParams({offset: String(accountOffset), limit: String(pageLimit)});
    if (form.elements.q.value.trim()) query.set("q", form.elements.q.value.trim());
    if (form.elements.status.value) query.set("status", form.elements.status.value);
    if (orders.accounts) {
      query.set("sort", orders.accounts.field);
      query.set("order", orders.accounts.order);
    }
    const request = ++accountRequest;
    const tbody = $("#accounts");
    if (!automatic) {
      emptyRow(tbody, 10, "加载中…");
      $("#accounts-prev").disabled = true;
      $("#accounts-next").disabled = true;
    }
    const data = await api("/admin/api/accounts?" + query);
    if (request !== accountRequest) return;
    const list = Array.isArray(data) ? data : (data.accounts || []);
    const total = Array.isArray(data) ? list.length : (data.total || 0);
    if (total > 0 && accountOffset >= total) {
      accountOffset = Math.max(0, Math.floor((total - 1) / pageLimit) * pageLimit);
      return loaders.accounts(automatic);
    }
    if (!list.length) emptyRow(tbody, 10, "没有符合条件的账号");
    else {
      const me = $("#who").textContent;
      const now = Date.now() / 1000;
      tbody.replaceChildren(...list.map((a) => {
        const state = a.deleting ? el("span", {class: "tag warn"}, "删除未完成")
          : a.invited ? el("span", {class: "tag warn"}, "待验证")
          : a.disabled ? el("span", {class: "tag off"}, "已禁用")
          : a.lockedUntil > now ? el("span", {class: "tag warn"}, "锁定至 " + formatTime(a.lockedUntil).slice(11))
          : el("span", {class: "tag on"}, "正常");
        const actions = el("td", {class: "actions"}, a.email === me
          ? el("span", {class: "sub"}, "当前账号")
          : el("button", {class: "small plain", "aria-label": "管理 " + a.email, onclick: () => manageAccount(a)}, "管理"));
        return el("tr", {},
          el("td", {}, a.email, a.admin ? el("span", {class: "sub"}, "管理员") : null,
            el("span", {class: "account-summary"}, state.cloneNode(true), "在线 " + a.online + " / " + a.devices + " 台")),
          el("td", {}, formatTime(a.createdAt)),
          ipCell(a.registrationIp),
          el("td", {}, formatTime(a.lastLogin)),
          ipCell(a.lastLoginIp),
          el("td", {}, a.devices),
          el("td", {}, a.online),
          el("td", {}, el("span", {class: a.twoFactor ? "tag on" : "tag"}, a.twoFactor ? "已开启" : "未开启")),
          el("td", {}, state),
          actions);
      }));
    }
    const pages = Math.max(1, Math.ceil(total / pageLimit));
    $("#accounts-page").textContent = `第 ${Math.floor(accountOffset / pageLimit) + 1} / ${pages} 页，共 ${total} 条`;
    $("#accounts-prev").disabled = accountOffset === 0;
    $("#accounts-next").disabled = accountOffset + pageLimit >= total;
  },

  async devices(automatic = false) {
    const form = $("#device-filter");
    const query = new URLSearchParams({offset: String(deviceOffset), limit: String(pageLimit)});
    if (form.elements.q.value.trim()) query.set("q", form.elements.q.value.trim());
    if (form.elements.status.value) query.set("status", form.elements.status.value);
    if (form.elements.platform.value) query.set("platform", form.elements.platform.value);
    const ver = form.elements.version.value.trim();
    if (ver) query.set("version", /^(未知|旧版|unknown|—)$/i.test(ver) ? "unknown" : ver.replace(/^v/i, ""));
    if (orders.devices) {
      query.set("sort", orders.devices.field);
      query.set("order", orders.devices.order);
    }
    const request = ++deviceRequest;
    const tbody = $("#devices");
    if (!automatic) {
      emptyRow(tbody, 9, "加载中…");
      $("#devices-prev").disabled = true;
      $("#devices-next").disabled = true;
    }
    const data = await api("/admin/api/devices?" + query);
    if (request !== deviceRequest) return;
    const list = Array.isArray(data) ? data : (data.devices || []);
    const total = Array.isArray(data) ? list.length : (data.total || 0);
    if (total > 0 && deviceOffset >= total) {
      deviceOffset = Math.max(0, Math.floor((total - 1) / pageLimit) * pageLimit);
      return loaders.devices(automatic);
    }
    if (!list.length) emptyRow(tbody, 9, "没有符合条件的设备");
    else tbody.replaceChildren(...list.map((d) => {
      const target = "/admin/api/devices/" + encodeURIComponent(d.user) + "/" + d.id;
      const actions = el("td", {class: "actions"});
      if (d.online) actions.append(el("button", {class: "small plain", onclick: () => act("已踢下线 " + d.name, () => api(target + "/kick", {method: "POST"}), `让 ${d.name} 断开连接？它的 App 稍后会自动重连。`)}, "踢下线"));
      actions.append(el("button", {class: "small danger", onclick: () => act("已解绑 " + d.name, () => api(target, {method: "DELETE"}), `从 ${d.user} 解绑 ${d.name}？该设备上的登录会失效。`)}, "解绑"));
      return el("tr", {},
        el("td", {}, d.name, el("span", {class: "sub"}, d.assistId ? "设备码 " + d.assistId : d.id.slice(0, 12))),
        el("td", {}, platforms[d.platform] || d.platform),
        el("td", {class: "ver-cell"}, formatVersion(d.appVersion, d.appBuild) || "—"),
        el("td", {}, d.user),
        el("td", {}, el("span", {class: d.online ? "dot on" : "dot"}), d.busy ? "会话中" : d.online ? "在线" : "离线"),
        ipCell(d.connectionIp),
        el("td", {}, formatTime(d.connectedAt)),
        el("td", {}, formatTime(d.lastSeen)),
        actions);
    }));
    const pages = Math.max(1, Math.ceil(total / pageLimit));
    $("#devices-page").textContent = `第 ${Math.floor(deviceOffset / pageLimit) + 1} / ${pages} 页，共 ${total} 条`;
    $("#devices-prev").disabled = deviceOffset === 0;
    $("#devices-next").disabled = deviceOffset + pageLimit >= total;
  },

  async sessions(automatic = false) {
    const request = ++sessionRequest;
    const rows = await api("/admin/api/sessions" + (sessionIP ? "?ip=" + encodeURIComponent(sessionIP) : ""));
    if (request === sessionRequest) renderSessions(rows, automatic);
  },

  async notifications() {
    const list = ordered("notifications", await api("/admin/api/notifications"));
    const tbody = $("#notifications");
    if (!list.length) return emptyRow(tbody, 6, "暂无已推送的系统消息");
    tbody.replaceChildren(...list.map((n) => {
      const cat = notifyCategories[n.category] || "公告消息";
      const catClass = notifyCategoryClasses[n.category] || "tag";
      const summary = summarizeNotificationBody(n.body);
      const summaryBtn = el("button", {type: "button", class: "notify-summary-btn", onclick: () => openNotificationDetail(n)},
        el("span", {class: "notify-excerpt"}, summary.text || "（空白消息）")
      );
      const contentCell = el("td", {class: "notify-summary-cell"}, summaryBtn);
      if (summary.hasTable || n.url) {
        const meta = el("div", {class: "notify-summary-meta"});
        if (summary.hasTable) meta.append(el("span", {class: "notify-chip"}, "含表格"));
        if (n.url) meta.append(el("span", {class: "sub"}, (n.linkLabel ? `[${n.linkLabel}] ` : "") + n.url));
        contentCell.append(meta);
      }
      return el("tr", {},
        el("td", {}, el("span", {class: catClass}, cat)),
        el("td", {class: "notify-title-cell"},
          el("button", {type: "button", class: "notify-title-btn", onclick: () => openNotificationDetail(n)}, n.title)
        ),
        contentCell,
        el("td", {}, n.author || "—"),
        el("td", {}, formatTime(n.createdAt)),
        el("td", {class: "actions"},
          el("button", {type: "button", class: "small ghost", onclick: () => openNotificationDetail(n)}, "查看"),
          el("button", {type: "button", class: "small danger", onclick: () => act("已删除通知", () => api("/admin/api/notifications/" + n.id, {method: "DELETE"}), `删除通知「${n.title}」？`)}, "删除")
        )
      );
    }));
  },

  async events() {
    const form = $("#event-filter");
    const query = new URLSearchParams({offset: String(eventOffset), limit: String(eventLimit)});
    if (form.elements.user.value.trim()) query.set("user", form.elements.user.value.trim());
    if (form.elements.type.value) query.set("type", form.elements.type.value);
    if (form.elements.ip.value.trim()) query.set("ip", form.elements.ip.value.trim());
    if (orders.events) {
      query.set("sort", orders.events.field);
      query.set("order", orders.events.order);
    }
    const request = ++eventRequest;
    const data = await api("/admin/api/events?" + query);
    if (request !== eventRequest) return;
    const select = form.elements.type;
    if (select.options.length === 1) {
      for (const type of data.types) select.append(el("option", {value: type}, eventNames[type] || type));
    }
    const tbody = $("#events");
    if (!data.events.length) emptyRow(tbody, 10, "没有符合条件的记录");
    else tbody.replaceChildren(...data.events.map((e) => {
      let detail = e.type === "login_failed" ? (failureNames[e.detail] || e.detail) : (e.detail || "");

      if (e.type === "admin_wallpaper_upload" || e.type === "admin_registration") detail = e.detail === "true" ? "已开启" : "已关闭";
      if (e.type === "admin_relay_policy") detail = formatRelayPolicyDetail(e.detail);
      return el("tr", {},
        el("td", {}, formatTime(e.time)),
        el("td", {}, eventNames[e.type] || e.type),
        el("td", {}, e.user || "—"),
        el("td", {}, e.actor || "—"),
        el("td", {}, e.device ? e.device.slice(0, 12) : "—"),
        el("td", {class: "wrap"}, detail || "—"),
        el("td", {}, e.type === "session_end" || e.duration ? formatDuration(e.duration || 0) : "—"),
        ipCell(e.ip), ipCell(e.viewerIp), ipCell(e.hostIp));
    }));
    const pages = Math.max(1, Math.ceil(data.total / eventLimit));
    $("#page").textContent = `第 ${Math.floor(eventOffset / eventLimit) + 1} / ${pages} 页，共 ${data.total} 条`;
    $("#prev").disabled = eventOffset === 0;
    $("#next").disabled = eventOffset + eventLimit >= data.total;
  },

  async config() {
    const c = await api("/admin/api/config");
    const update = c.serverUpdate || {enabled: false, status: "disabled"};
    latestServerUpdate = update;
    syncUpdateNavDot();
    const versionNote = !update.enabled
      ? "已通过 -check-updates=false 关闭自动检查"
      : update.checkedAt
        ? `上次检查：${formatTime(update.checkedAt)} · 只拉取公开签名清单，不上报实例信息`
        : "只拉取公开签名清单，不上报实例信息";
    const versionBadge = update.status === "available"
      ? el("span", {class: "tag accent"}, "有新版 " + displayVersion(update.latestVersion))
      : update.status === "current"
        ? el("span", {class: "tag on"}, "已是最新")
        : update.status === "checking"
          ? el("span", {class: "tag"}, "检查中…")
          : update.status === "unavailable"
            ? el("span", {class: "tag warn"}, "暂时无法连接更新源")
            : update.status === "unknown_version"
              ? el("span", {class: "tag"}, update.latestVersion ? "最新 " + displayVersion(update.latestVersion) : "未设置语义版本")
              : el("span", {class: "tag"}, "已关闭自动检查");
    const versionActions = [];
    if (update.updateAvailable) {
      versionActions.push(el("button", {type: "button", class: "small ghost", onclick: () => openServerUpdateDialog(update)}, "查看更新"));
    }
    if (update.enabled) {
      const checkBtn = el("button", {
        type: "button",
        class: "small ghost",
        onclick: async () => {
          checkBtn.disabled = true;
          checkBtn.textContent = "检查中…";
          try {
            const fresh = await api("/admin/api/update-check", {method: "POST"});
            renderServerUpdateBanner(fresh);
            await loaders.config();
            if (fresh.status === "available") setStatus("发现服务端新版本 " + displayVersion(fresh.latestVersion), true);
            else if (fresh.status === "current") setStatus("服务端已是最新版本", true);
            else if (fresh.status === "unavailable") setStatus("暂时无法访问更新源");
          } catch (error) {
            setStatus(error.message);
          } finally {
            checkBtn.disabled = false;
          }
        }
      }, update.status === "unavailable" ? "重试" : "重新检查");
      versionActions.push(checkBtn);
    }
    const versionRow = [
      el("span", {}, "服务端版本", el("small", {class: "policy-note"}, versionNote)),
      el("div", {class: "version-config-dd"},
        el("span", {}, c.serverVersion ? displayVersion(c.serverVersion) : "未设置"),
        versionBadge,
        ...versionActions
      )
    ];
    const rows = [
      policyRow("registration", "允许新用户注册",
        c.smtp !== "smtp" ? "请先配置 SMTP 邮件服务，才能通过邮箱验证账号。" : "关闭后仅受邀用户可注册。已有账号仍可登录和找回密码。",
        c.registrationEnabled === true, "已允许新用户注册", "已关闭新用户注册"),
      policyRow("wallpaper-upload", "允许账号设备上传壁纸缩略图",
        "默认关闭。关闭后已有壁纸仍可读取和删除，不影响局域网配对。",
        c.wallpaperUploadEnabled === true, "已允许上传壁纸缩略图", "已停止接收新壁纸，已有壁纸保留",
        "开启后，已登录的桌面客户端可能自动上传壁纸缩略图供同账号设备查看。请确认已告知用户并取得授权。"),
      relayPolicyBlock(c),
      versionRow,
      ["最低主控版本", c.minimumController || "不限制"],
      ["最低被控版本", c.minimumHost ? c.minimumHost + (c.forceHostUpdate ? "（开启强制更新）" : "") : "不限制"],
      ["后台强制两步验证（admin-require-2fa）", c.adminRequire2FA ? "是" : "否"],
      ["禁用中继（disable-relay）", c.relayDisabled ? "是" : "否"],
      ["仅中继（relay-only）", c.relayOnly ? "是" : "否"],
      ["中继视频码率上限", c.relayVideoBitrate ? Math.round(c.relayVideoBitrate / 1000) + " kbps" : "按画质档位"],
      ["最长会话时长", formatDuration(c.maxSession)],
      ["TURN 地址", c.turnURLs.length ? c.turnURLs.join("\n") : "未配置"],
      ["STUN 地址", c.stunURLs.length ? c.stunURLs.join("\n") : "未配置"],
      ["邮件（SMTP）", smtpNames[c.smtp] || c.smtp],
      ["账号上限", c.accountLimit],
      ["每账号设备上限", c.deviceLimit],
      ["主机密钥（OPENREMOTE_HOST_KEY）", c.hostKey ? "已设置" : "未设置"],
      ["网页版客户端", c.flutterWeb ? "已启用" : "未启用"],
      ["管理员", c.admins.join("、")]
    ];
    $("#config").replaceChildren(...rows.map((row) => Array.isArray(row)
      ? el("div", {}, el("dt", {}, row[0]), el("dd", {}, row[1]))
      : row));
  }
};

function updateNotifyCharCount() {
  const textarea = $("#notify-form").elements.body;
  const counter = $("#notify-char-count");
  const len = Array.from(textarea.value || "").length;
  counter.textContent = `${len} / 2000`;
  counter.classList.toggle("warn", len >= 1800);
}

function setNotifyPreview(show) {
  const form = $("#notify-form");
  const textarea = form.elements.body;
  const preview = $("#notify-preview");
  const editBtn = $("#notify-mode-edit");
  const previewBtn = $("#notify-mode-preview");
  notifyPreviewing = Boolean(show);
  textarea.hidden = notifyPreviewing;
  textarea.required = !notifyPreviewing;
  preview.hidden = !notifyPreviewing;
  editBtn.classList.toggle("active", !notifyPreviewing);
  editBtn.setAttribute("aria-pressed", String(!notifyPreviewing));
  previewBtn.classList.toggle("active", notifyPreviewing);
  previewBtn.setAttribute("aria-pressed", String(notifyPreviewing));
  if (notifyPreviewing) {
    const raw = textarea.value.trim();
    if (raw) renderMarkdown(preview, raw, {allowHttp: true});
    else preview.replaceChildren(el("span", {class: "empty-preview"}, "暂无内容可预览"));
  }
}

$("#notify-form").elements.body.addEventListener("input", updateNotifyCharCount);
$("#notify-mode-edit").addEventListener("click", () => setNotifyPreview(false));
$("#notify-mode-preview").addEventListener("click", () => setNotifyPreview(true));

$("#notify-form").addEventListener("submit", async (event) => {
  event.preventDefault();
  const form = event.currentTarget;
  const button = form.querySelector("button[type=submit]");
  const category = form.elements.category.value;
  const title = form.elements.title.value.trim();
  const body = form.elements.body.value.trim();
  const url = form.elements.url.value.trim();
  const linkLabel = form.elements.linkLabel.value.trim();
  if (!body) {
    if (notifyPreviewing) setNotifyPreview(false);
    form.elements.body.focus();
    form.reportValidity();
    return;
  }
  if (!title) return;
  button.disabled = true;
  try {
    await api("/admin/api/notifications", {method: "POST", body: {category, title, body, url, linkLabel}});
    form.reset();
    updateNotifyCharCount();
    setNotifyPreview(false);
    setStatus("消息已推送给当前服务器所有用户", true);
    await loaders.notifications();
  } catch (error) {
    setStatus(error.message);
  } finally {
    button.disabled = false;
  }
});

$("#account-filter").addEventListener("submit", (event) => { event.preventDefault(); accountOffset = 0; show("accounts"); });
$("#account-filter").elements.status.addEventListener("change", () => { accountOffset = 0; show("accounts"); });
$("#accounts-prev").addEventListener("click", () => { accountOffset = Math.max(0, accountOffset - pageLimit); show("accounts"); });
$("#accounts-next").addEventListener("click", () => { accountOffset += pageLimit; show("accounts"); });

$("#device-filter").addEventListener("submit", (event) => { event.preventDefault(); deviceOffset = 0; show("devices"); });
$("#device-filter").elements.status.addEventListener("change", () => { deviceOffset = 0; show("devices"); });
$("#device-filter").elements.platform.addEventListener("change", () => { deviceOffset = 0; show("devices"); });
$("#devices-prev").addEventListener("click", () => { deviceOffset = Math.max(0, deviceOffset - pageLimit); show("devices"); });
$("#devices-next").addEventListener("click", () => { deviceOffset += pageLimit; show("devices"); });

$("#event-filter").addEventListener("submit", (event) => { event.preventDefault(); eventOffset = 0; show("events"); });
$("#prev").addEventListener("click", () => { eventOffset = Math.max(0, eventOffset - eventLimit); show("events"); });
$("#next").addEventListener("click", () => { eventOffset += eventLimit; show("events"); });

if (token) {
  enter().catch((error) => {
    token = "";
    writeStorage(tokenKey, "");
    showSignIn(error.status === 401 ? "" : error.message);
  });
} else {
  showSignIn();
}
