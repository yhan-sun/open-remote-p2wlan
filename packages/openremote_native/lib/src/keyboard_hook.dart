// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Takes this side's keys before the system acts on them, while a session
/// window controls a remote with 发送系统快捷键到被控端 on: macOS (an event
/// tap, needs Accessibility) and Windows (a low-level keyboard hook).
///
/// Taken keys arrive as [events] instead of Flutter key events:
/// `{kind: key, code: 'KeyV', down: true, repeat: false, mods: 1}` (plus
/// `sideMods` on Windows for exact left/right modifier bits). Exceptions (and,
/// on macOS/Windows, plain modifiers themselves) still reach Flutter
/// and the system. `{kind: active, active: false}` means the window lost
/// the front and the hook was let go; `true` when it is back and taken
/// again.
abstract final class ORKeyboardHook {
  static const _channel = MethodChannel('openremote_native/keyboard');
  static final _events = StreamController<Map<String, Object?>>.broadcast();
  static bool _listening = false;

  static bool get supported =>
      !kIsWeb && (defaultTargetPlatform == TargetPlatform.macOS || defaultTargetPlatform == TargetPlatform.windows || defaultTargetPlatform == TargetPlatform.linux);

  static Stream<Map<String, Object?>> get events {
    _listen();
    return _events.stream;
  }

  static void _listen() {
    if (_listening) return;
    _listening = true;
    _channel.setMethodCallHandler((call) async {
      final args = call.arguments;
      if (call.method == 'event' && args is Map) _events.add(args.cast<String, Object?>());
    });
  }

  /// Starts taking keys for this engine's window. [exceptions]: combinations
  /// left to the system, as `{mods: ctrl 1 | alt 2 | shift 4 | meta 8, key:
  /// 'Tab'}`. Returns 'ok', 'permission' (macOS: Accessibility is off) or
  /// 'unsupported'.
  static Future<String> start({List<Map<String, Object>> exceptions = const []}) async {
    if (!supported) return 'unsupported';
    _listen();
    try {
      return await _channel.invokeMethod<String>('start', {'exceptions': exceptions}) ?? 'unsupported';
    } on MissingPluginException {
      return 'unsupported';
    } on PlatformException {
      return 'unsupported';
    }
  }

  /// Lets go of the keys.
  static Future<void> stop() async {
    if (!supported) return;
    try {
      await _channel.invokeMethod<void>('stop');
    } on MissingPluginException {
      // Nothing was taken.
    }
  }
}
