<p align="center">
  <img src="packages/openremote_ui/assets/brand/mark.png" width="88" alt="OpenRemote 图标">
</p>

<h1 align="center">开源远控 · OpenRemote</h1>

<p align="center">
  随时随地控制你的电脑。局域网内直接配对，跨网络可自建服务器。
</p>

<p align="center">
  <a href="https://github.com/pepedd864/open-remote-releases/releases/latest"><img src="https://img.shields.io/github/v/release/pepedd864/open-remote-releases?label=release" alt="最新版本"></a>
  <a href="https://github.com/pepedd864/open-remote/actions/workflows/ci.yml"><img src="https://github.com/pepedd864/open-remote/actions/workflows/ci.yml/badge.svg" alt="CI 状态"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0--only-blue" alt="许可证：GPL-3.0-only"></a>
</p>

<p align="center">
  <a href="README.md">English</a> · <strong>简体中文</strong>
</p>

<p align="center">
  <a href="https://github.com/pepedd864/open-remote-releases/releases/latest">下载</a> ·
  <a href="#远程桌面性能实测">性能实测</a> ·
  <a href="#快速开始">快速开始</a> ·
  <a href="docs/SELF_HOSTING.zh-CN.md">自建服务器</a> ·
  <a href="docs/BUILD.zh-CN.md">从源码构建</a> ·
  <a href="#参与贡献">参与贡献</a>
</p>

<p align="center">QQ 交流群：<strong>1097100424</strong></p>

![电脑上的设备页，手机上显示同一批设备](assets/screenshots/zh/hero.webp)

OpenRemote 是一款开源远程桌面软件，覆盖 macOS、Windows、Linux、Android、iOS 和网页。同一局域网或组网内的设备无需账号即可直接配对连接；跨网络访问可自建信令与中继服务器。

> [!NOTE]
> OpenRemote 仍在积极开发，尚未发布 1.0。更新时请尽量让两端保持同一版本。界面支持简体中文和英文。

> [!WARNING]
> **安全提示：远程控制权限等于把电脑交给对方，请先读完再使用。**
>
> - **只从官方渠道下载。** 安装包只在 [open-remote-releases](https://github.com/pepedd864/open-remote-releases/releases/latest) 和官方国内镜像 [CNB](https://cnb.cool/openremote-app/open-remote-release/-/releases) 发布，不要安装群文件、网盘或他人转发的副本。
> - **自建服务必须使用 HTTPS。** HTTP 会明文传输密码和登录凭证，仅用于本机调试，不要绕过客户端限制。
> - **不要使用陌生人提供的服务器。** 服务器管理员可见账号、设备和连接记录，恶意服务器还可能冒充你的设备。
> - **警惕远程诈骗。** 任何自称客服、警察或银行人员要求你安装软件、提供验证码或确认配对的，都可能是诈骗。
> - **只配对自己信任的设备。** 配对后默认可直接控制桌面、读写文件和使用终端；设备丢失或转让后请立即取消配对并移出账号。
> - **保管好自建服务器。** 使用强密码并开启两步验证，不公开 `.env` 和密钥，及时更新服务端和客户端。
> - **只控制你有权使用的设备。** 未经同意控制或监视他人设备可能违法。

## 核心特性

**即装即连，跨网也省心**

- **免账号直连**：同一局域网自动发现配对，也支持通过组网软件直连，不依赖账号和服务器。
- **P2P 优先与弱网恢复**：跨网优先端到端直连，打不通时自动切走自建中继；弱网自适应抗丢包，短暂断线保留最后一帧。
- **日常设备管理**：支持远程唤醒（WOL）、关机、重启、设备页一键「快速启动」常用应用，以及手机扫码授权电脑登录与远程更新被控端。

**高画质、多屏与音视频**

- **硬件编解码与高规格画质**：原生屏幕采集，协商 H.264 / H.265 / AV1，支持真彩 4:4:4、HDR10、实验性 5K–8K（H.265 SDR）及全链路「编解码与显示能力」自检。
- **流畅渲染与视图控制**：支持原生渲染与高刷新率屏幕，提供适应窗口、1:1 原始大小以及手动设置分辨率、码率上限和独立的串流帧率上限（15–240 FPS 多档可选）。
- **多屏与显示扩展**：支持多显示器单屏切换、分屏多窗与合屏浏览，支持单应用独立窗口、无屏虚拟屏（Windows 可选核显或独显）及无线副屏。
- **声音、麦克风与剪贴板**：支持系统声音传输（macOS 音画分离独立恢复）、远程麦克风和双向文字/图片剪贴板同步。

**全场景操控与游戏外设**

- **移动端顺手操控**：支持屏幕触控（含 Windows 被控端原生十指触控）、触控板指针、虚拟鼠键、外接键鼠以及小窗模式（画中画）。
- **360° 相对鼠标与指针锁定**：PC 与移动端均支持被控端鼠标无边界旋转视角，适配 3D 建模与游戏操作。
- **虚拟键位与游戏手柄**：内置 WASD 等虚拟键位，支持可视化编辑与剪贴板导入分享；手机连接手柄即可直控 Windows 电脑并内置手柄测试页。

**效率工具与自动化**

- **文件传输**：设备间点对点传输文件，独立于远控画面单独使用。
- **持久化远程终端**：断开连接后会话继续在远端运行，随时重连继续操作。
- **端口映射与远程协助**：支持将远端服务映射到本地访问；凭设备 ID 与临时验证码或固定密码即可发起协助（支持「仅观看」）。
- **命令行控制**：桌面端内置 `open-remote ctl`，可在终端查设备、建连、截屏与发送输入，方便脚本与自动化集成。

**隐私、安全与完全自建**

- **端到端加密**：画面与数据经 WebRTC（DTLS / SRTP）端到端加密传输，中继节点仅转发密文。
- **防窥与本机审批**：支持被控端防窥屏（黑屏/模糊并屏蔽本机键鼠）、结束自动锁屏，以及按电脑独立开启的「被控前需要本机确认」（含同账号接管审批）。
- **锁屏与无人值守**：Windows 系统助手支持远程操作锁屏、登录界面与 UAC 弹窗；macOS 13+ 配对后默认申请「局域网无人值守」。首次需系统授权，取消后可在「局域网配对」中点「完成授权」。
- **完全开源自建**：账号（支持两步验证）、信令、TURN 中继与 `/admin` 管理后台全部可自部署，支持中继黑白名单、关闭注册与邮箱邀请建号。

实际可用功能取决于两端平台与硬件，见[平台支持](#平台支持)。

<!-- openremote-performance -->

## 远程桌面性能实测

Mac 控制 Windows · 2560 × 1440 · 目标 60 FPS · 每轮动态采样 20 秒

2026 年 12 月 28–29 日在同一对设备上分批测试，每款软件在各场景下取一轮。各软件的码率、传输路径和帧率设置有所不同。粗体标识 OpenRemote，横线表示未纳入比较。

<details open>
<summary><strong>重度丢包</strong> · 双向各 10% 丢包 · 额外 80 ms 往返延迟 · OpenRemote 0.5.1 候选版</summary>

| 指标 | OpenRemote | UU 远程 | Moonlight | RustDesk |
|:---|---:|---:|---:|---:|
| 动态帧率 ↑（FPS） | **57.80** | 56.90 | 50.25 | 10.30 |
| 超过 100 ms 的间隔 ↓（次） | **1** | 0 | 26 | 51 |
| 最长画面间隔 ↓（ms） | **127** | 88 | 241 | 1318 |
| 长间隔累计 ↓（秒） | **0.13** | 0.00 | 3.82 | 14.23 |
| 点击回显（命中 / 尝试） | **20/20** | 20/20 | 20/20 | 3/15 |
| 点击延迟 P95 ↓（ms） | **144** | 210 | 230 | — |
| 静态画质 SSIM ↑ | **0.9939** | 0.9955 | 0.9190 | 0.8290 |
| 接收带宽（Mbps） | **10.76** | 32.49 | 49.35 | 0.55 |

<details>
<summary>更多指标 · 点击延迟中位数、画质和 CPU 占用、恢复后帧率</summary>

| 指标 | OpenRemote | UU 远程 | Moonlight | RustDesk |
|:---|---:|---:|---:|---:|
| 点击延迟 P50 ↓（ms） | **124** | 132 | 140 | — |
| 静态 PSNR-Y ↑（dB） | **46.03** | 47.31 | 32.99 | 28.16 |
| Mac 主控 CPU（%） | **2.41** | 3.23 | 2.82 | 1.74 |
| Windows 被控 CPU（%） | **1.85** | 4.29 | 2.01 | 0.51 |
| 解除限制后帧率 ↑（FPS） | **59.45** | 56.45 | 59.75 | 28.15 |

</details>

</details>

<details>
<summary><strong>带宽受限</strong> · Windows 上行 5 Mbps · OpenRemote 0.5.1 候选版</summary>

| 指标 | OpenRemote | UU 远程 | Moonlight | RustDesk |
|:---|---:|---:|---:|---:|
| 动态帧率 ↑（FPS） | **51.50** | — | 0.05 | 26.85 |
| 超过 100 ms 的间隔 ↓（次） | **4** | — | 1 | 31 |
| 最长画面间隔 ↓（ms） | **140** | — | 19992 | 285 |
| 长间隔累计 ↓（秒） | **0.48** | — | 19.99 | 5.03 |
| 点击回显（命中 / 尝试） | **20/20** | — | 0/20 | 7/20 |
| 点击延迟 P95 ↓（ms） | **160** | — | — | — |
| 静态画质 SSIM ↑ | **0.9611** | — | — | 0.9704 |
| 接收带宽（Mbps） | **4.16** | — | 4.90 | 3.15 |

UU 远程切换至非局域网线路，实收超出限速值，该轮数据留空。Moonlight 这一轮仅检测到一个新帧，此单轮异常结果仍待复核。

<details>
<summary>更多指标 · 点击延迟中位数、画质和 CPU 占用、恢复后帧率</summary>

| 指标 | OpenRemote | UU 远程 | Moonlight | RustDesk |
|:---|---:|---:|---:|---:|
| 点击延迟 P50 ↓（ms） | **75** | — | — | — |
| 静态 PSNR-Y ↑（dB） | **37.17** | — | — | 33.50 |
| Mac 主控 CPU（%） | **2.16** | — | 0.61 | 3.04 |
| Windows 被控 CPU（%） | **2.17** | — | 2.04 | 0.70 |
| 解除限制后帧率 ↑（FPS） | **58.45** | — | 59.45 | 27.60 |

</details>

</details>

<details>
<summary><strong>正常网络</strong> · 局域网直连 · 无额外限制 · OpenRemote 0.5.0</summary>

| 指标 | OpenRemote | UU 远程 | Moonlight | RustDesk |
|:---|---:|---:|---:|---:|
| 动态帧率 ↑（FPS） | **57.70** | 56.55 | 59.60 | 29.55 |
| 超过 100 ms 的间隔 ↓（次） | **0** | 0 | 0 | 0 |
| 最长画面间隔 ↓（ms） | **74** | 99 | 58 | 59 |
| 长间隔累计 ↓（秒） | **0.00** | 0.00 | 0.00 | 0.00 |
| 点击回显（命中 / 尝试） | **20/20** | 20/20 | 20/20 | 7/20 |
| 点击延迟 P95 ↓（ms） | **67** | 56 | 74 | — |
| 静态画质 SSIM ↑ | **0.9949** | 0.9963 | 0.9959 | 0.9746 |
| 接收带宽（Mbps） | **28.69** | 32.73 | 45.53 | 3.22 |

<details>
<summary>更多指标 · 点击延迟中位数、画质和 CPU 占用</summary>

| 指标 | OpenRemote | UU 远程 | Moonlight | RustDesk |
|:---|---:|---:|---:|---:|
| 点击延迟 P50 ↓（ms） | **53** | 44 | 57 | — |
| 静态 PSNR-Y ↑（dB） | **47.16** | 48.36 | 47.99 | 33.66 |
| Mac 主控 CPU（%） | **3.48** | 2.97 | 3.14 | 3.28 |
| Windows 被控 CPU（%） | **3.61** | 3.62 | 1.99 | 0.68 |

</details>

</details>

<details>
<summary><strong>轻度丢包</strong> · 双向各 3% 丢包 · 无额外延迟 · OpenRemote 0.5.0</summary>

| 指标 | OpenRemote | UU 远程 | Moonlight | RustDesk |
|:---|---:|---:|---:|---:|
| 动态帧率 ↑（FPS） | **51.00** | 56.55 | 59.35 | 28.55 |
| 超过 100 ms 的间隔 ↓（次） | **9** | 0 | 0 | 1 |
| 最长画面间隔 ↓（ms） | **126** | 92 | 50 | 109 |
| 长间隔累计 ↓（秒） | **0.99** | 0.00 | 0.00 | 0.11 |
| 点击回显（命中 / 尝试） | **20/20** | 20/20 | 20/20 | 7/20 |
| 点击延迟 P95 ↓（ms） | **95** | 78 | 63 | — |
| 静态画质 SSIM ↑ | **0.9944** | 0.9960 | 0.9958 | 0.9691 |
| 接收带宽（Mbps） | **21.12** | 33.87 | 44.21 | 3.10 |

<details>
<summary>更多指标 · 点击延迟中位数、画质和 CPU 占用、恢复后帧率</summary>

| 指标 | OpenRemote | UU 远程 | Moonlight | RustDesk |
|:---|---:|---:|---:|---:|
| 点击延迟 P50 ↓（ms） | **46** | 45 | 53 | — |
| 静态 PSNR-Y ↑（dB） | **46.58** | 48.02 | 47.85 | 33.47 |
| Mac 主控 CPU（%） | **4.12** | 3.17 | 3.08 | 3.30 |
| Windows 被控 CPU（%） | **4.21** | 3.93 | 2.12 | 0.67 |
| 解除限制后帧率 ↑（FPS） | **57.95** | 56.85 | 59.45 | 29.50 |

</details>

</details>

<details>
<summary>测试方法与数据说明</summary>

- **测试条件**　同一套动态画面、点击目标和静态图卡。OpenRemote 使用 0.5.1 候选版测量重度丢包和带宽受限场景。正常网络与轻度丢包沿用 0.5.0 数据。其他软件使用同场景下的历史记录。
- **软件设置**　Moonlight 搭配 Sunshine。RustDesk 使用均衡预设，正常网络下约 30 FPS。各软件保留各自的码率设置，请结合帧率与画质理解带宽占用。
- **流畅度**　以主控端实际显示的新帧为准。统计 20 秒内超过 100 ms 的新帧间隔，包含采样窗口边界。长间隔累计取这些间隔的完整时长之和。恢复后帧率取解除限制后 20 秒的平均值。
- **操作响应**　记录从发出点击到画面出现对应变化的时间，每轮最多计 20 次。P50 为中位数，P95 反映较慢的操作。未匹配的点击按 750 ms 计分，分位数落在该上限时留空。未观察到回显时，被控端仍可能已收到输入。
- **静态画质**　每轮在运动停止后取一张对齐图卡，比较结构相似度（SSIM）和亮度通道峰值信噪比（PSNR-Y）。这两项仅描述该张静态画面。
- **资源占用**　带宽取运动期间主控进程的平均接收速率，CPU 取各端被测进程占本机 CPU 总容量的比例。

</details>

<!-- /openremote-performance -->

## 界面截图

<table>
  <tr>
    <td width="50%"><img src="assets/screenshots/zh/desktop-session.webp" alt="macOS 上的远控会话，控制中心已打开"></td>
    <td width="50%"><img src="assets/screenshots/zh/desktop-capabilities.webp" alt="编解码与显示能力全链路自检，支持 H.264、H.265、AV1、真彩 4:4:4 与 HDR10"></td>
  </tr>
  <tr>
    <td align="center">远控会话</td>
    <td align="center">编解码与显示能力自检</td>
  </tr>
  <tr>
    <td width="50%"><img src="assets/screenshots/zh/desktop-files.webp" alt="在两台电脑之间传输文件"></td>
    <td width="50%"><img src="assets/screenshots/zh/desktop-lan-pairing.webp" alt="与局域网内的附近设备配对，并查看 Mac 局域网无人值守状态"></td>
  </tr>
  <tr>
    <td align="center">文件传输</td>
    <td align="center">局域网配对</td>
  </tr>
  <tr>
    <td width="50%"><img src="assets/screenshots/zh/desktop-assistance.webp" alt="使用设备 ID 和验证码进行远程协助"></td>
    <td width="50%"><img src="assets/screenshots/zh/desktop-security.webp" alt="安全设置，可按电脑开启被控前本机确认、防窥屏和自动锁屏"></td>
  </tr>
  <tr>
    <td align="center">远程协助</td>
    <td align="center">安全与授权设置</td>
  </tr>
</table>

<table>
  <tr>
    <td width="25%"><img src="assets/screenshots/zh/phone-devices.webp" alt="手机上的设备列表"></td>
    <td width="25%"><img src="assets/screenshots/zh/phone-session-menu.webp" alt="手机上的会话操作面板"></td>
    <td width="25%"><img src="assets/screenshots/zh/phone-key-editor.webp" alt="手机上的键位编辑器"></td>
    <td width="25%"><img src="assets/screenshots/zh/phone-gamepad.webp" alt="手机上的手柄测试页"></td>
  </tr>
  <tr>
    <td align="center">设备列表</td>
    <td align="center">会话操作</td>
    <td align="center">键位编辑</td>
    <td align="center">手柄测试</td>
  </tr>
</table>

<table>
  <tr>
    <td width="50%"><img src="assets/screenshots/zh/phone-game-keys.webp" alt="手机横屏远控中的 WASD 游戏键位"></td>
    <td width="50%"><img src="assets/screenshots/zh/phone-multi-touch.webp" alt="手机横屏原生十指触控示意，右侧面板开启原生多点触控并支持最多 10 个触点"></td>
  </tr>
  <tr>
    <td align="center">横屏 WASD 游戏键位</td>
    <td align="center">原生十指触控（10 点并发）</td>
  </tr>
</table>

<sub>桌面截图来自 macOS 应用，手机截图来自 iOS 模拟器中运行的完整应用。设备名、硬件信息、验证码、多点触控画板和文件均为示例，远控画面来自应用内置的离线演示。</sub>

## 平台支持

| 平台 | 系统版本 | 架构 | 主控 | 被控 | 安装包 |
| --- | --- | --- | :---: | :---: | --- |
| macOS | macOS 12 及以上 | Apple Silicon（`arm64`） | ✅ | ✅ | `.dmg` / `.zip` / Homebrew |
| Windows | Windows 10 / 11（64 位） | `x64`（`x86_64`） | ✅ | ✅ | 安装程序 `.exe` / 免安装 `.zip` |
| Linux | Ubuntu 24.04+ 等 Debian 系 | `x64`（`amd64`） | ✅ | ✅ 仅 X11 | `.deb` |
| Android | Android 7.0（API 24）及以上 | `arm64-v8a` | ✅ | — | `.apk` |
| iOS / iPadOS | iOS / iPadOS 15 及以上 | `arm64` | ✅ | — | 未签名 `.ipa`（需自签） |
| 网页 | 现代浏览器（Safari 16+） | 跨平台 | 暂不支持 | — | 由自建服务器提供 |
| 自建服务端 | Linux（Docker 或独立二进制） | `amd64` / `arm64` | — | — | Docker 镜像 / `.tar.gz` |

- **系统版本与功能边界**：macOS 系统声音、开机自启动与局域网无人值守需 macOS 13+；HDR10 需两端硬件与系统支持（macOS 15+ / Windows 10+ / Android 14+ / iOS 17+）。
- **外设与触控范围**：游戏手柄与原生十指触控目前仅支持控制 Windows 被控端（主控端为移动端，十指触控亦支持 Windows 触屏）。
- **Linux 说明**：Linux 是最新加入的桌面平台，被控端仅支持 X11（暂不支持 Wayland），测试覆盖少于 macOS 和 Windows。
- **网页端说明**：目前仅支持账号登录、设备列表查看与基础管理，暂不支持浏览器远程桌面主控（请使用桌面端或移动端应用连接）。
- **未覆盖架构**：官方发布包暂不提供 Intel Mac（`x86_64`）、Windows `arm64` 或 32 位 Android 安装包（如需其他架构可参考[分平台构建指南](docs/BUILD.zh-CN.md)自行编译）。

## 快速开始

### 安装

从 [GitHub Releases](https://github.com/pepedd864/open-remote-releases/releases/latest) 下载安装包，应用内更新会自动选择可用下载源。国内访问较慢时，可使用官方 [CNB 镜像](https://cnb.cool/openremote-app/open-remote-release/-/releases)直链：[Windows 安装程序](https://cnb.cool/openremote-app/open-remote-release/-/releases/latest/download/open-remote-windows-x64-setup.exe) · [macOS DMG](https://cnb.cool/openremote-app/open-remote-release/-/releases/latest/download/open-remote-macos-arm64.dmg) · [Linux deb](https://cnb.cool/openremote-app/open-remote-release/-/releases/latest/download/open-remote-linux-x64.deb) · [Android APK](https://cnb.cool/openremote-app/open-remote-release/-/releases/latest/download/open-remote-android.apk)。

macOS 也可以通过 Homebrew 安装：

```sh
brew tap pepedd864/open-remote https://github.com/pepedd864/open-remote-releases.git
brew install --cask open-remote
```

Windows 安装程序需要管理员确认，默认安装系统助手（用于操作锁屏和 UAC 弹窗），不需要时可取消勾选。

### 连接方式

- **局域网配对（免账号、免服务器）**：在两台设备上打开 OpenRemote 并允许本地网络，进入「局域网配对」选择附近电脑（Linux 或未发现时可手动输入地址），核对六位数字并在两端确认。被控电脑按系统提示授予屏幕录制与输入权限即可。可随时在设备信息底部取消配对。
- **组网直连（免账号）**：两台设备加入同一组网后，在被控端打开「局域网配对 → 本机配对码与地址」切换至组网地址，主控端输入地址或扫码核对数字即可配对。公网地址配对默认关闭，可在「设置 → 安全」按需开启。
- **跨网络账号连接**：发布的安装包已预填一个仅提供登录和信令（不提供中继）的服务器，两台设备能直连时即可使用。需要中继或希望完全掌握数据时，请参考[自建服务器指南](docs/SELF_HOSTING.zh-CN.md)。

## 文档与工具

- **[自建服务器指南](docs/SELF_HOSTING.zh-CN.md)**：Docker Compose 一键部署、端口放行、直连模式与 `/admin` 在线中继策略、关闭公开注册与邮箱邀请建号、网页客户端挂载与升级说明。
- **[分平台构建指南](docs/BUILD.zh-CN.md)**：Go / Flutter 开发环境、Windows 与 Linux FFmpeg 硬件编码 SDK、Android / iOS 核心库编译及本地测试。
- **命令行控制（`open-remote ctl`）**：在桌面端「设置 → 通用 → 命令行工具」启用后（Linux 安装包路径为 `/opt/openremote/open-remote`），可在应用运行时通过 `open-remote ctl devices`、`connect`、`screenshot` 等命令操作会话（`open-remote ctl -h` 查看全部命令）。

## 工作原理

```mermaid
flowchart LR
  V[主控设备] <-->|信令| S[你的服务器]
  S <-->|信令| H[被控电脑]
  V <==>|WebRTC 直连| H
  V <-.->|无法直连时| R[TURN 中继]
  R <-.-> H
```

局域网内已配对设备直接交换信令，不经过服务器和中继。客户端使用 Flutter 编写，采集、编解码、渲染和输入由 Swift、C++ 与 Kotlin 原生实现；传输层与服务端使用 Go，基于 [Pion WebRTC](https://github.com/pion/webrtc)。

| 路径 | 内容 |
| --- | --- |
| [`apps/openremote`](apps/openremote) | 全平台客户端应用 |
| [`packages/openremote_native`](packages/openremote_native) | 原生采集、编解码、渲染与输入 |
| [`packages/openremote_ui`](packages/openremote_ui) | 设计系统与共用组件 |
| [`packages/openremote_client`](packages/openremote_client) | 服务端 API 的 Dart 客户端 |
| [`cmd`](cmd)、[`internal`](internal) | Go 服务端、中继、传输与命令行 |
| [`deploy`](deploy) | Docker Compose 与 Linux 服务模板 |

## 安全

- 画面和数据通过 WebRTC 传输，两端之间采用 DTLS 与 SRTP 加密，中继仅转发密文数据包。
- 同账号连接与已配对设备默认免重复确认，有效协助码或固定密码默认直接放行；如需每次连接都经本机审批，请在被控电脑的「设置 → 安全」开启「被控前需要本机确认」。

如果怀疑存在安全漏洞，请按 [SECURITY.md](SECURITY.md) 的说明私下报告。

## 参与贡献

欢迎提交 Issue、建议和 PR，开始前请阅读 [CONTRIBUTING.md](CONTRIBUTING.md)。可通过应用菜单或手机「我的」页的「帮助与反馈」反馈问题，并附带「分享日志」导出的脱敏日志（提交前仍请检查移除私人内容）。

## 许可证

OpenRemote 原创部分采用 [GNU 通用公共许可证第 3 版](LICENSE)（GPL-3.0-only），允许个人和商业使用、修改及分发。分发时请保留版权与 [NOTICE](NOTICE) 署名，并在分发二进制时提供对应源码，详见[再分发检查清单](docs/open-source-release.md)。

应用使用系统字体，网页端包含精简版 Noto Sans SC，终端包含 JetBrains Mono（均采用 OFL-1.1 许可）。第三方组件沿用各自许可证，见 [THIRD_PARTY.md](THIRD_PARTY.md)。
