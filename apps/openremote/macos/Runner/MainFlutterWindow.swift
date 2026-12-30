// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import Cocoa
import FlutterMacOS
import desktop_multi_window
import openremote_native

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    self.contentViewController = flutterViewController
    // Drop the system title bar first: doing it later cuts its height off the
    // window size set here.
    self.styleMask.insert(.fullSizeContentView)
    // 844 x 574, shrunk to fit the screen, centred.
    let visible = (self.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    let size = NSSize(width: min(844, visible.width - 40), height: min(574, visible.height - 24))
    self.setFrame(
      NSRect(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2, width: size.width, height: size.height),
      display: true)
    self.minSize = NSSize(width: 820, height: 560)
    // Always open at this size rather than a restored one.
    self.isRestorable = false

    (NSApp.delegate as? AppDelegate)?.attach(to: flutterViewController, window: self)
    RegisterGeneratedPlugins(registry: flutterViewController)
    OpenRemoteNativePlugin.bind(controller: flutterViewController)
    // Remote sessions, file transfers, terminals and notifications open in
    // their own engines: give them the same plugins.
    FlutterMultiWindowPlugin.setOnWindowCreatedCallback { controller in
      RegisterGeneratedPlugins(registry: controller)
      OpenRemoteNativePlugin.bind(controller: controller)
    }

    super.awakeFromNib()

    // The nib starts hidden. Flutter normally starts Dart from viewWillAppear,
    // which a login item might not reach for the entire desktop session.
    _ = flutterViewController.engine.run(withEntrypoint: nil)
  }
}
