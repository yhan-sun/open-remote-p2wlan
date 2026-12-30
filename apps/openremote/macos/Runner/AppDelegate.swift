// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import Cocoa
import Carbon.HIToolbox
import FlutterMacOS
import openremote_native

@main
class AppDelegate: FlutterAppDelegate, NSWindowDelegate {
  private let preferences = MacAppPreferences()
  // FlutterAppDelegate's mainFlutterWindow outlet is weak. A login launch
  // has no ordered window for AppKit to retain on the app's behalf.
  private var retainedMainWindow: NSWindow?
  private var channel: FlutterMethodChannel?
  private var statusItem: NSStatusItem?
  private var showItem: NSMenuItem?
  private var settingsItem: NSMenuItem?
  private var aboutItem: NSMenuItem?
  private var quitItem: NSMenuItem?
  private var chinese = Locale.preferredLanguages.first?.hasPrefix("zh") == true
  private var incomingRequest = false
  private var terminalPeers = ""
  private var hideAfterFullScreen = false
  private var confirmingQuit = false
  private var updateQuitRequested = false
  private var quitting = false
  private var awaitingDartQuit = false
  private var quitDeadline: TimeInterval = 0

  override func applicationDidFinishLaunching(_ notification: Notification) {
    // The registration status also applies to manual launches. Only the
    // initial open-application event tells us why this process was started.
    let loginLaunch = Self.isLoginLaunch(NSAppleEventManager.shared().currentAppleEvent)
    mainFlutterWindow?.delegate = self
    installStatusItem()
    updateAppChrome()
    preferences.start()
    // FlutterAppDelegate only implements applicationWillFinishLaunching.
    if !loginLaunch {
      mainFlutterWindow?.makeKeyAndOrderFront(nil)
    }
  }

  static func isLoginLaunch(_ event: NSAppleEventDescriptor?) -> Bool {
    guard let event, event.eventClass == kCoreEventClass, event.eventID == kAEOpenApplication else {
      return false
    }
    return event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
  }

  func attach(to controller: FlutterViewController, window: NSWindow) {
    retainedMainWindow = window
    let channel = FlutterMethodChannel(
      name: "openremote/macos_app", binaryMessenger: controller.engine.binaryMessenger)
    self.channel = channel
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { return result(FlutterMethodNotImplemented) }
      switch call.method {
      case "preferences", "setCloseAction", "setWakeMode", "setLaunchAtLogin", "openLoginItems",
        "setPauseAWDL", "removeAWDLHelper":
        guard !self.quitting else {
          return result(FlutterError(code: "app_quitting", message: nil, details: nil))
        }
        self.preferences.handle(call, result: result)
      case "setLanguage":
        self.chinese = call.arguments as? String == "zh"
        self.updateStatusItem()
        self.updateAppChrome()
        result(nil)
      case "terminalPeers":
        self.terminalPeers = call.arguments as? String ?? ""
        self.updateStatusItem()
        result(nil)
      case "setIncomingRequest":
        self.incomingRequest = call.arguments as? Bool == true
        self.updateStatusItem()
        result(nil)
      case "showIncomingRequest", "showMainWindow":
        if !self.quitting { self.showMainWindow() }
        result(nil)
      case "quitForUpdate":
        self.updateQuitRequested = true
        result(nil)
        DispatchQueue.main.async { NSApp.terminate(nil) }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    false
  }

  override func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
    if mainFlutterWindow?.isVisible == false {
      showMainWindow()
      return false
    }
    return true
  }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    guard sender === mainFlutterWindow, !quitting else { return true }
    if preferences.closeQuits {
      perform(#selector(quitFromMenu), with: nil, afterDelay: 0, inModes: [.common])
    } else if sender.styleMask.contains(.fullScreen) {
      if !hideAfterFullScreen {
        hideAfterFullScreen = true
        sender.toggleFullScreen(nil)
      }
    } else {
      sender.orderOut(nil)
    }
    return false
  }

  func windowDidExitFullScreen(_ notification: Notification) {
    if hideAfterFullScreen, let window = notification.object as? NSWindow, window === mainFlutterWindow {
      hideAfterFullScreen = false
      window.orderOut(nil)
    }
  }

  override func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    if quitting { return .terminateLater }
    if confirmingQuit { return .terminateCancel }
    if !updateQuitRequested && (OpenRemoteNativePlugin.hasActiveRemoteSessions || incomingRequest) {
      confirmingQuit = true
      sender.activate(ignoringOtherApps: true)
      let alert = NSAlert()
      alert.messageText = chinese ? "退出\(appName)？" : "Quit \(appName)?"
      alert.informativeText = chinese
        ? "退出将结束本机的远程会话和待确认的请求。"
        : "Quitting ends this Mac’s remote sessions and pending requests."
      alert.addButton(withTitle: chinese ? "取消" : "Cancel")
      alert.addButton(withTitle: quitTitle)
      let response = alert.runModal()
      confirmingQuit = false
      if response != .alertSecondButtonReturn { return .terminateCancel }
    }

    updateQuitRequested = false
    quitting = true
    preferences.stop()
    OpenRemoteNativePlugin.stopRemoteSessionsForQuit()
    awaitingDartQuit = channel != nil
    channel?.invokeMethod("prepareToQuit", arguments: nil) { [weak self] _ in
      self?.awaitingDartQuit = false
    }
    quitDeadline = ProcessInfo.processInfo.systemUptime + 2.5
    // AppKit can wait for the reply in its modal run loop.
    let timer = Timer(
      timeInterval: 0.05, target: self, selector: #selector(pollQuit(_:)), userInfo: nil, repeats: true)
    RunLoop.main.add(timer, forMode: .common)
    RunLoop.main.add(timer, forMode: .modalPanel)
    return .terminateLater
  }

  @objc private func pollQuit(_ timer: Timer) {
    if (!awaitingDartQuit && !OpenRemoteNativePlugin.hasRemoteSessionsToClose)
      || ProcessInfo.processInfo.systemUptime >= quitDeadline {
      timer.invalidate()
      NSApp.reply(toApplicationShouldTerminate: true)
    }
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }

  private var appName: String { chinese ? "开源远控" : "Open Remote" }
  private var quitTitle: String { chinese ? "退出" : "Quit" }

  private func updateAppChrome() {
    mainFlutterWindow?.title = appName
    if let appMenu = NSApp.mainMenu?.items.first?.submenu {
      appMenu.title = appName
      for item in appMenu.items {
        switch item.action {
        case #selector(openAboutFromMenu(_:)):
          item.title = chinese ? "关于\(appName)" : "About \(appName)"
        case #selector(openSettingsFromMenu(_:)):
          item.title = chinese ? "设置…" : "Settings…"
        case #selector(NSApplication.hide(_:)):
          item.title = chinese ? "隐藏\(appName)" : "Hide \(appName)"
        case #selector(NSApplication.terminate(_:)):
          item.title = chinese ? "退出\(appName)" : "Quit \(appName)"
        default:
          break
        }
      }
    }
  }

  private func installStatusItem() {
    let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    let menu = NSMenu()
    let show = NSMenuItem(title: "", action: #selector(showMainWindow), keyEquivalent: "")
    show.target = self
    let settings = NSMenuItem(title: "", action: #selector(openSettingsFromMenu(_:)), keyEquivalent: "")
    settings.target = self
    let about = NSMenuItem(title: "", action: #selector(openAboutFromMenu(_:)), keyEquivalent: "")
    about.target = self
    let quit = NSMenuItem(title: "", action: #selector(quitFromMenu), keyEquivalent: "q")
    quit.target = self
    menu.addItem(show)
    menu.addItem(.separator())
    menu.addItem(settings)
    menu.addItem(about)
    menu.addItem(.separator())
    menu.addItem(quit)
    status.menu = menu
    statusItem = status
    showItem = show
    settingsItem = settings
    aboutItem = about
    quitItem = quit
    updateStatusItem()
  }

  private func updateStatusItem() {
    let show = chinese ? "显示主界面" : "Show Main Window"
    let pending = chinese ? "有远程请求待确认" : "Remote request awaiting approval"
    let terminalLabel = chinese ? "终端" : "Terminal"
    let label = incomingRequest ? pending : appName
    let mark = incomingRequest ? "MenuBarMarkPending" : "MenuBarMark"
    let fallback = incomingRequest ? "exclamationmark.circle.fill" : "display"
    let image = NSImage(named: NSImage.Name(mark)) ??
      NSImage(systemSymbolName: fallback, accessibilityDescription: label)
    image?.isTemplate = true
    statusItem?.button?.image = image
    statusItem?.button?.setAccessibilityLabel(label)
    statusItem?.button?.toolTip = !terminalPeers.isEmpty
      ? "\(appName) · \(terminalLabel) · " + terminalPeers
      : incomingRequest ? "\(appName) · \(pending)" : appName
    showItem?.title = show
    settingsItem?.title = chinese ? "设置…" : "Settings…"
    aboutItem?.title = chinese ? "关于\(appName)" : "About \(appName)"
    quitItem?.title = quitTitle
  }

  @objc func openSettingsFromMenu(_ sender: Any?) {
    guard !quitting else { return }
    showMainWindow()
    channel?.invokeMethod("openSettings", arguments: nil)
  }

  @objc func openAboutFromMenu(_ sender: Any?) {
    guard !quitting else { return }
    showMainWindow()
    channel?.invokeMethod("openAbout", arguments: nil)
  }

  @objc private func showMainWindow() {
    guard let window = mainFlutterWindow else { return }
    hideAfterFullScreen = false
    NSApp.unhide(nil)
    if window.isMiniaturized { window.deminiaturize(nil) }
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }

  @objc private func quitFromMenu() { NSApp.terminate(nil) }
}
