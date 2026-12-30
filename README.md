<p align="center">
  <img src="packages/openremote_ui/assets/brand/mark.png" width="88" alt="OpenRemote logo">
</p>

<h1 align="center">OpenRemote</h1>

<p align="center">
  Control your computers from anywhere. Pair directly on your local network, or host your own server.
</p>

<p align="center">
  <a href="https://github.com/pepedd864/open-remote-releases/releases/latest"><img src="https://img.shields.io/github/v/release/pepedd864/open-remote-releases?label=release" alt="Latest release"></a>
  <a href="https://github.com/pepedd864/open-remote/actions/workflows/ci.yml"><img src="https://github.com/pepedd864/open-remote/actions/workflows/ci.yml/badge.svg" alt="CI status"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0--only-blue" alt="License: GPL-3.0-only"></a>
</p>

<p align="center">
  <strong>English</strong> · <a href="README.zh-CN.md">简体中文</a>
</p>

<p align="center">
  <a href="https://github.com/pepedd864/open-remote-releases/releases/latest">Download</a> ·
  <a href="#remote-desktop-performance">Performance</a> ·
  <a href="#getting-started">Getting started</a> ·
  <a href="docs/SELF_HOSTING.md">Self-hosting</a> ·
  <a href="docs/BUILD.md">Building</a> ·
  <a href="#contributing">Contributing</a>
</p>

<p align="center">QQ group (mainly in Chinese): <strong>1097100424</strong></p>

![The device page on a computer, with the same devices listed on a phone](assets/screenshots/en/hero.webp)

OpenRemote is an open-source remote desktop for macOS, Windows, Linux, Android, iOS and the web. Devices on the same local or overlay network can pair and connect directly without an account; to reach computers across networks, host your own signaling and relay server.

> [!NOTE]
> OpenRemote is under active development and has not reached 1.0. Keep both devices on the same version where possible. The interface is available in English and Simplified Chinese.

> [!WARNING]
> **Security notice: remote access gives the other side control of your computer. Read this before you start.**
>
> - **Download only from official channels.** Installers are published only at [open-remote-releases](https://github.com/pepedd864/open-remote-releases/releases/latest) and our official [CNB mirror](https://cnb.cool/openremote-app/open-remote-release/-/releases). Do not install copies forwarded in chat groups or file-sharing sites.
> - **Always use HTTPS when self-hosting.** HTTP sends passwords and sign-in tokens in plain text; use it only for local debugging and never bypass the client's check.
> - **Do not use a stranger's server.** The administrator can see accounts, devices and connection logs, and a malicious server could impersonate your devices.
> - **Watch out for scams.** Anyone claiming to be support, police or a bank who asks you to install software, share a code or approve a pairing may be a scammer.
> - **Pair only with devices you trust.** Paired devices can access the desktop, files and terminal by default. If a device is lost or given away, unpair it and remove it from your account immediately.
> - **Protect your server.** Use strong passwords and two-factor authentication, keep `.env` and secrets private, and keep both server and clients updated.
> - **Control only authorized devices.** Accessing or monitoring someone else's device without consent may be illegal.

<details>
<summary><strong>安全提示（简体中文）</strong>：远程控制权限等于把电脑交给对方，使用前请先展开阅读</summary>
<ul>
<li><strong>只从官方渠道下载。</strong>安装包只在 <a href="https://github.com/pepedd864/open-remote-releases/releases/latest">open-remote-releases</a> 和官方国内镜像 <a href="https://cnb.cool/openremote-app/open-remote-release/-/releases">CNB</a> 发布，不要安装群文件、网盘或他人转发的副本。</li>
<li><strong>自建服务必须使用 HTTPS。</strong>HTTP 会明文传输密码和登录凭证，仅用于本机调试，不要绕过客户端限制。</li>
<li><strong>不要使用陌生人提供的服务器。</strong>服务器管理员可见账号、设备和连接记录，恶意服务器还可能冒充你的设备。</li>
<li><strong>警惕远程诈骗。</strong>任何自称客服、警察或银行人员要求你安装软件、提供验证码或确认配对的，都可能是诈骗。</li>
<li><strong>只配对自己信任的设备。</strong>配对后默认可直接控制桌面、读写文件和使用终端；设备丢失或转让后请立即取消配对并移出账号。</li>
<li><strong>保管好自建服务器。</strong>使用强密码并开启两步验证，不公开 <code>.env</code> 和密钥，及时更新服务端和客户端。</li>
<li><strong>只控制你有权使用的设备。</strong>未经同意控制或监视他人设备可能违法。</li>
</ul>
</details>

## Features

**Connect effortlessly across any network**

- **Account-free direct pairing**: auto-discover and pair on the same LAN, or pair directly across an overlay network without an account or server.
- **P2P first & loss resilience**: direct end-to-end connections across networks with automatic fallback to your TURN relay; adaptive packet-loss recovery keeps the last frame on screen during brief drops.
- **Everyday device management**: Wake-on-LAN / remote wake, shut down, restart, one-click **Quick launch** for remote apps, mobile QR sign-in for desktops and remote host updates.

**High quality, multi-monitor & audio**

- **Hardware codecs & colour fidelity**: native capture negotiating H.264, H.265 and AV1 with True Colour 4:4:4, HDR10, experimental 5K–8K (H.265 SDR) and an end-to-end **Codec & Display Capabilities** self-check.
- **Smooth rendering & view control**: native rendering with high-refresh-rate display support, fit-to-window or 1:1 actual-size viewing, manual resolution and bitrate limits, and independent stream frame rate caps from 15 to 240 FPS.
- **Multi-monitor & display expansion**: switch, split or merge multiple displays, stream individual remote apps in separate windows, create headless virtual displays (with GPU selection on multi-GPU Windows) or use another device as a wireless second display.
- **Audio, microphone & clipboard**: system audio streaming (with decoupled auto-recovery on macOS), remote microphone and two-way text/image clipboard sync.

**Input & gaming peripherals**

- **Touch-friendly mobile control**: direct touch (including native 10-finger multi-touch on Windows hosts), trackpad pointer, on-screen mouse/keyboard, external keyboards and mice, plus picture-in-picture mode.
- **360° relative mouse & pointer lock**: unbounded host-cursor rotation across desktop and mobile for 3D apps and games.
- **Virtual keys & game controllers**: built-in WASD layout with a visual editor and clipboard import/export; connect a game controller to your phone to play on Windows, complete with a built-in controller tester.

**Productivity & automation**

- **File transfer**: peer-to-peer file transfers usable independently from remote desktop sessions.
- **Persistent remote terminal**: terminal sessions keep running on the host after you disconnect so you can reattach anytime.
- **Port mapping & remote assistance**: forward remote services to your local machine, or help others with a device ID and temporary code or fixed password (with view-only mode).
- **Command-line control**: desktop builds include `open-remote ctl` to list devices, connect, capture screenshots and send input from scripts and automation.

**Privacy, security & full self-hosting**

- **End-to-end encryption**: media and data travel over WebRTC (DTLS / SRTP), and relay nodes forward encrypted packets only.
- **Privacy screen & local approval**: blank or blur the host screen while blocking local input, auto-lock on exit, and enable per-host **Ask before allowing remote access** (including same-account takeover approval).
- **Lock screen & unattended access**: Windows system helper supports lock screens, sign-in screens and UAC prompts. On macOS 13+, pairing automatically requests system authorization for **Unattended LAN access**. If you cancel, choose **Authorize** on the LAN pairing page to try again.
- **Fully self-hostable**: accounts (with two-step verification), signaling, TURN relay and the `/admin` console are all open-source and self-hostable, with relay allow/blocklists and invite-only registration.

Available features depend on both platforms and hardware. See [Platform support](#platform-support).

<!-- openremote-performance -->

## Remote desktop performance

Mac viewer · Windows host · 2560 × 1440 · 60 FPS target · 20 seconds of motion per run

One run per product and condition on the same two computers, recorded in separate sessions on December 28–29, 2026. Bitrates, network paths and frame rate settings varied by product. Bold values identify OpenRemote. A dash indicates a value excluded from the comparison.

<details open>
<summary><strong>Heavy loss</strong> · 10% packet loss each way · 80 ms added RTT · OpenRemote 0.5.1 candidate</summary>

| Metric | OpenRemote | UU Remote | Moonlight | RustDesk |
|:---|---:|---:|---:|---:|
| Displayed FPS ↑ | **57.80** | 56.90 | 50.25 | 10.30 |
| Gaps over 100 ms ↓ | **1** | 0 | 26 | 51 |
| Longest gap (ms) ↓ | **127** | 88 | 241 | 1318 |
| Time in long gaps (s) ↓ | **0.13** | 0.00 | 3.82 | 14.23 |
| Click feedback (hits / attempts) | **20/20** | 20/20 | 20/20 | 3/15 |
| Click latency P95 (ms) ↓ | **144** | 210 | 230 | — |
| Still image SSIM ↑ | **0.9939** | 0.9955 | 0.9190 | 0.8290 |
| Receive rate (Mbps) | **10.76** | 32.49 | 49.35 | 0.55 |

<details>
<summary>More metrics · Median click latency, image quality and CPU · FPS after recovery</summary>

| Metric | OpenRemote | UU Remote | Moonlight | RustDesk |
|:---|---:|---:|---:|---:|
| Click latency P50 (ms) ↓ | **124** | 132 | 140 | — |
| Still image PSNR-Y (dB) ↑ | **46.03** | 47.31 | 32.99 | 28.16 |
| Mac viewer CPU (%) | **2.41** | 3.23 | 2.82 | 1.74 |
| Windows host CPU (%) | **1.85** | 4.29 | 2.01 | 0.51 |
| FPS after recovery ↑ | **59.45** | 56.45 | 59.75 | 28.15 |

</details>

</details>

<details>
<summary><strong>Limited bandwidth</strong> · 5 Mbps Windows uplink · OpenRemote 0.5.1 candidate</summary>

| Metric | OpenRemote | UU Remote | Moonlight | RustDesk |
|:---|---:|---:|---:|---:|
| Displayed FPS ↑ | **51.50** | — | 0.05 | 26.85 |
| Gaps over 100 ms ↓ | **4** | — | 1 | 31 |
| Longest gap (ms) ↓ | **140** | — | 19992 | 285 |
| Time in long gaps (s) ↓ | **0.48** | — | 19.99 | 5.03 |
| Click feedback (hits / attempts) | **20/20** | — | 0/20 | 7/20 |
| Click latency P95 (ms) ↓ | **160** | — | — | — |
| Still image SSIM ↑ | **0.9611** | — | — | 0.9704 |
| Receive rate (Mbps) | **4.16** | — | 4.90 | 3.15 |

UU Remote switched away from the LAN and exceeded the link cap, so its results are omitted. Only one new frame was detected for Moonlight in this run. This isolated result needs confirmation.

<details>
<summary>More metrics · Median click latency, image quality and CPU · FPS after recovery</summary>

| Metric | OpenRemote | UU Remote | Moonlight | RustDesk |
|:---|---:|---:|---:|---:|
| Click latency P50 (ms) ↓ | **75** | — | — | — |
| Still image PSNR-Y (dB) ↑ | **37.17** | — | — | 33.50 |
| Mac viewer CPU (%) | **2.16** | — | 0.61 | 3.04 |
| Windows host CPU (%) | **2.17** | — | 2.04 | 0.70 |
| FPS after recovery ↑ | **58.45** | — | 59.45 | 27.60 |

</details>

</details>

<details>
<summary><strong>Normal network</strong> · Direct LAN · no added impairment · OpenRemote 0.5.0</summary>

| Metric | OpenRemote | UU Remote | Moonlight | RustDesk |
|:---|---:|---:|---:|---:|
| Displayed FPS ↑ | **57.70** | 56.55 | 59.60 | 29.55 |
| Gaps over 100 ms ↓ | **0** | 0 | 0 | 0 |
| Longest gap (ms) ↓ | **74** | 99 | 58 | 59 |
| Time in long gaps (s) ↓ | **0.00** | 0.00 | 0.00 | 0.00 |
| Click feedback (hits / attempts) | **20/20** | 20/20 | 20/20 | 7/20 |
| Click latency P95 (ms) ↓ | **67** | 56 | 74 | — |
| Still image SSIM ↑ | **0.9949** | 0.9963 | 0.9959 | 0.9746 |
| Receive rate (Mbps) | **28.69** | 32.73 | 45.53 | 3.22 |

<details>
<summary>More metrics · Median click latency, image quality and CPU</summary>

| Metric | OpenRemote | UU Remote | Moonlight | RustDesk |
|:---|---:|---:|---:|---:|
| Click latency P50 (ms) ↓ | **53** | 44 | 57 | — |
| Still image PSNR-Y (dB) ↑ | **47.16** | 48.36 | 47.99 | 33.66 |
| Mac viewer CPU (%) | **3.48** | 2.97 | 3.14 | 3.28 |
| Windows host CPU (%) | **3.61** | 3.62 | 1.99 | 0.68 |

</details>

</details>

<details>
<summary><strong>Light loss</strong> · 3% packet loss each way · no added delay · OpenRemote 0.5.0</summary>

| Metric | OpenRemote | UU Remote | Moonlight | RustDesk |
|:---|---:|---:|---:|---:|
| Displayed FPS ↑ | **51.00** | 56.55 | 59.35 | 28.55 |
| Gaps over 100 ms ↓ | **9** | 0 | 0 | 1 |
| Longest gap (ms) ↓ | **126** | 92 | 50 | 109 |
| Time in long gaps (s) ↓ | **0.99** | 0.00 | 0.00 | 0.11 |
| Click feedback (hits / attempts) | **20/20** | 20/20 | 20/20 | 7/20 |
| Click latency P95 (ms) ↓ | **95** | 78 | 63 | — |
| Still image SSIM ↑ | **0.9944** | 0.9960 | 0.9958 | 0.9691 |
| Receive rate (Mbps) | **21.12** | 33.87 | 44.21 | 3.10 |

<details>
<summary>More metrics · Median click latency, image quality and CPU · FPS after recovery</summary>

| Metric | OpenRemote | UU Remote | Moonlight | RustDesk |
|:---|---:|---:|---:|---:|
| Click latency P50 (ms) ↓ | **46** | 45 | 53 | — |
| Still image PSNR-Y (dB) ↑ | **46.58** | 48.02 | 47.85 | 33.47 |
| Mac viewer CPU (%) | **4.12** | 3.17 | 3.08 | 3.30 |
| Windows host CPU (%) | **4.21** | 3.93 | 2.12 | 0.67 |
| FPS after recovery ↑ | **57.95** | 56.85 | 59.45 | 29.50 |

</details>

</details>

<details>
<summary>Test methodology</summary>

- **Setup** — The same motion sequence, click targets and static test chart were used throughout. Heavy loss and limited bandwidth use an OpenRemote 0.5.1 candidate. Normal and light loss use OpenRemote 0.5.0. The other products use earlier runs under the corresponding conditions.
- **Settings** — Moonlight connected to Sunshine. RustDesk used its balanced preset and delivered about 30 FPS on the normal network. Each product retained its own bitrate settings. Read the receive rate alongside frame rate and quality.
- **Smoothness** — FPS counts distinct frames displayed on the viewer. Gaps over 100 ms include the edges of the 20-second sample. Time in long gaps sums their full durations. Recovery FPS is the average for the 20 seconds after the impairment ends.
- **Responsiveness** — Up to 20 clicks per run were matched to visible changes. P50 is the median and P95 reflects slower responses. Unmatched clicks count as 750 ms when scoring latency. Percentiles at that cutoff are omitted. A missing visual response can still mean the host received the input.
- **Still image quality** — SSIM and luma PSNR compare a single aligned chart after motion stops. These scores describe that still image only.
- **Resources** — The receive rate is the average for the viewer process during motion. CPU figures are the measured processes’ share of total CPU capacity on each computer.

</details>

<!-- /openremote-performance -->

## Screenshots

<table>
  <tr>
    <td width="50%"><img src="assets/screenshots/en/desktop-session.webp" alt="A remote session on macOS with the control centre open"></td>
    <td width="50%"><img src="assets/screenshots/en/desktop-capabilities.webp" alt="End-to-end codec and display capabilities check showing H.264, H.265, AV1, True Colour 4:4:4 and HDR10"></td>
  </tr>
  <tr>
    <td align="center">Remote session</td>
    <td align="center">Codec & display capabilities</td>
  </tr>
  <tr>
    <td width="50%"><img src="assets/screenshots/en/desktop-files.webp" alt="Transferring files between two computers"></td>
    <td width="50%"><img src="assets/screenshots/en/desktop-lan-pairing.webp" alt="Pairing with a nearby device on the local network with macOS unattended LAN access"></td>
  </tr>
  <tr>
    <td align="center">File transfer</td>
    <td align="center">LAN pairing</td>
  </tr>
  <tr>
    <td width="50%"><img src="assets/screenshots/en/desktop-assistance.webp" alt="Remote assistance with a device ID and verification code"></td>
    <td width="50%"><img src="assets/screenshots/en/desktop-security.webp" alt="Security settings with per-host local approval, privacy screen and lock on end"></td>
  </tr>
  <tr>
    <td align="center">Remote assistance</td>
    <td align="center">Security & approval</td>
  </tr>
</table>

<table>
  <tr>
    <td width="25%"><img src="assets/screenshots/en/phone-devices.webp" alt="Device list on a phone"></td>
    <td width="25%"><img src="assets/screenshots/en/phone-session-menu.webp" alt="Session menu on a phone"></td>
    <td width="25%"><img src="assets/screenshots/en/phone-key-editor.webp" alt="Key layout editor on a phone"></td>
    <td width="25%"><img src="assets/screenshots/en/phone-gamepad.webp" alt="Controller test page on a phone"></td>
  </tr>
  <tr>
    <td align="center">Devices</td>
    <td align="center">Session menu</td>
    <td align="center">Layout editor</td>
    <td align="center">Controller test</td>
  </tr>
</table>

<table>
  <tr>
    <td width="50%"><img src="assets/screenshots/en/phone-game-keys.webp" alt="A phone in landscape with the WASD layout"></td>
    <td width="50%"><img src="assets/screenshots/en/phone-multi-touch.webp" alt="Landscape native 10-finger touch demo with the Native multi-touch toggle enabled"></td>
  </tr>
  <tr>
    <td align="center">Landscape WASD keys</td>
    <td align="center">Native 10-finger touch</td>
  </tr>
</table>

<sub>Desktop screenshots come from the macOS app. Phone screenshots come from the full app in the iOS Simulator. Device names, hardware info, codes, touch canvas and files are examples, and session pictures use the built-in offline demo.</sub>

## Platform support

| Platform | OS version | Architecture | Viewer | Host | Package |
| --- | --- | --- | :---: | :---: | --- |
| macOS | macOS 12 or later | Apple Silicon (`arm64`) | ✅ | ✅ | `.dmg` / `.zip` / Homebrew |
| Windows | Windows 10 / 11 (64-bit) | `x64` (`x86_64`) | ✅ | ✅ | Installer `.exe` / portable `.zip` |
| Linux | Ubuntu 24.04+ / Debian-based | `x64` (`amd64`) | ✅ | ✅ X11 only | `.deb` |
| Android | Android 7.0 (API 24) or later | `arm64-v8a` | ✅ | — | `.apk` |
| iOS / iPadOS | iOS / iPadOS 15 or later | `arm64` | ✅ | — | Unsigned `.ipa` (self-sign) |
| Web | Modern browsers (Safari 16+) | Cross-platform | Not yet | — | Served by your own server |
| Self-hosted server | Linux (Docker or binary) | `amd64` / `arm64` | — | — | Docker image / `.tar.gz` |

- **OS feature thresholds**: macOS system audio, launch at login and unattended LAN access require macOS 13+; HDR10 requires hardware and OS support on both sides (macOS 15+ / Windows 10+ / Android 14+ / iOS 17+).
- **Controller and multi-touch scope**: game controllers and native 10-finger multi-touch currently target Windows hosts (from mobile controllers, plus Windows touchscreens for multi-touch).
- **Linux status**: Linux is the newest desktop platform; hosting supports X11 only (no Wayland yet) and has less test coverage than macOS and Windows.
- **Web client status**: currently supports account sign-in, device directory and basic management only; browser-based remote desktop viewing is not supported yet (use the desktop or mobile app to connect).
- **Architectures without official builds**: Intel Mac (`x86_64`), Windows `arm64` and 32-bit Android packages are not published officially (see the [Platform Build Guide](docs/BUILD.md) to build from source).

## Getting started

### Install

Download installers from [GitHub Releases](https://github.com/pepedd864/open-remote-releases/releases/latest); in-app updates automatically select a working mirror. If GitHub is slow from mainland China, use our official [CNB mirror](https://cnb.cool/openremote-app/open-remote-release/-/releases): [Windows installer](https://cnb.cool/openremote-app/open-remote-release/-/releases/latest/download/open-remote-windows-x64-setup.exe) · [macOS DMG](https://cnb.cool/openremote-app/open-remote-release/-/releases/latest/download/open-remote-macos-arm64.dmg) · [Linux deb](https://cnb.cool/openremote-app/open-remote-release/-/releases/latest/download/open-remote-linux-x64.deb) · [Android APK](https://cnb.cool/openremote-app/open-remote-release/-/releases/latest/download/open-remote-android.apk).

On macOS, you can also install via Homebrew:

```sh
brew tap pepedd864/open-remote https://github.com/pepedd864/open-remote-releases.git
brew install --cask open-remote
```

The Windows installer requests administrator approval and installs the system helper by default (for lock screen and UAC control); clear the checkbox if you prefer not to install it.

### Connect

- **LAN pairing (no account or server)**: open OpenRemote on both devices, allow local network access, choose **LAN pairing**, select the nearby computer (or enter its address manually on Linux), match the six-digit code on both sides and grant screen recording and input permissions on the host. Revoke anytime at the bottom of Device Info.
- **Overlay network (no account)**: once both devices share an overlay network, open **LAN pairing → Pairing code and address** on the host, switch to the overlay address and enter it (or scan the QR code) on the controller. Pairing over public IPs is off by default under **Settings → Security**.
- **Across networks with an account**: official builds come pre-filled with a signaling-only server (no relay) that works when peer-to-peer connections succeed. For relay support or full data ownership, see the [Self-Hosting Guide](docs/SELF_HOSTING.md).

## Documentation and tools

- **[Self-Hosting Guide](docs/SELF_HOSTING.md)**: Docker Compose deployment, firewall ports, direct-only mode and `/admin` runtime relay policies, invite-only registration, optional web client and upgrade notes.
- **[Platform Build Guide](docs/BUILD.md)**: Go / Flutter setup, Windows and Linux FFmpeg hardware-encoder SDKs, Android / iOS core builds and local test suites.
- **Command-line control (`open-remote ctl`)**: enable under **Settings → General → Command-line tool** on desktop (`/opt/openremote/open-remote` on Linux), then run `open-remote ctl devices`, `connect`, `screenshot` and more while the app is running (`open-remote ctl -h` for all commands).

## How it works

```mermaid
flowchart LR
  V[Controlling device] <-->|Signaling| S[Your server]
  S <-->|Signaling| H[Controlled computer]
  V <==>|Direct WebRTC connection| H
  V <-.->|Fallback| R[TURN relay]
  R <-.-> H
```

On a local network, paired devices exchange signaling directly without a server or relay. Clients are built with Flutter alongside native Swift, C++ and Kotlin code for capture, codecs, rendering and input; the transport and server are written in Go on top of [Pion WebRTC](https://github.com/pion/webrtc).

| Path | Contents |
| --- | --- |
| [`apps/openremote`](apps/openremote) | Client app for all platforms |
| [`packages/openremote_native`](packages/openremote_native) | Native capture, codecs, rendering and input |
| [`packages/openremote_ui`](packages/openremote_ui) | Design system and shared components |
| [`packages/openremote_client`](packages/openremote_client) | Dart client for the server API |
| [`cmd`](cmd), [`internal`](internal) | Go server, relay, transport and CLI |
| [`deploy`](deploy) | Docker Compose and Linux service templates |

## Security

- Media and data travel over WebRTC encrypted with DTLS and SRTP between both devices; relays forward encrypted packets only.
- Same-account and paired LAN devices connect without repeated prompts by default, and valid assistance codes or fixed passwords grant access directly. Enable **Settings → Security → Ask before allowing remote access** on any host that requires per-connection local approval.

Please report suspected vulnerabilities privately as described in [SECURITY.md](SECURITY.md).

## Contributing

Issues, ideas and pull requests are welcome—please read [CONTRIBUTING.md](CONTRIBUTING.md) first. You can report issues from **Help & feedback** in the app menu or mobile **Me** tab and attach sanitized logs via **Share logs** (still review logs to remove anything private before posting).

## License

The original portions of OpenRemote are licensed under the [GNU General Public License, version 3 only](LICENSE) (GPL-3.0-only), permitting personal and commercial use, modification and redistribution. Preserve copyright and [NOTICE](NOTICE) attributions and provide Corresponding Source when distributing binaries; see the [redistribution checklist](docs/open-source-release.md).

The apps use system fonts; the web client bundles a subsetted Noto Sans SC and the terminal bundles JetBrains Mono (both OFL-1.1). Third-party components retain their own licenses; see [THIRD_PARTY.md](THIRD_PARTY.md).
