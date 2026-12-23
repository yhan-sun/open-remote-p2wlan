// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'dart:math';

import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The reference is public. Key material only lives in the native vault and
/// in the running LAN helper. Never replace an unreadable paired identity.
class LanIdentity {
  LanIdentity(this._prefs, this.deviceId, {required this.macOS});

  static const _channel = MethodChannel('openremote_native/remote');
  static const _reference = 'lan.identity.mac.v1';
  final SharedPreferences _prefs;
  final String deviceId;
  final bool macOS;
  String? _provisional;
  static final _valid = RegExp(r'^[0-9a-f]{64}$');

  static String _hex(int bytes) {
    final rng = Random.secure();
    return List.generate(
      bytes,
      (_) => rng.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  static String _slot(String id) => [
    id.substring(0, 8),
    id.substring(8, 12),
    id.substring(12, 16),
    id.substring(16, 20),
    id.substring(20),
  ].join('-');

  static Map<String, Object> _args(String slot, {required bool managed}) => {
    'slot': slot,
    'verify': false,
    if (managed) 'purpose': 'lan',
  };

  Future<String> load({required bool hasPairs}) async {
    // macOS keeps the LAN seed in the helper's owner-only file (like Linux),
    // so app rebuilds never touch the login keychain or ask for its password.
    if (macOS) return '';
    final args = _args(_slot(deviceId), managed: false);
    final old = await _channel.invokeMethod<Object?>('unlockVaultRead', args);
    if (old is String && _valid.hasMatch(old)) return old;
    if (hasPairs || old != null && old != false) {
      throw const LanIdentityUnavailable();
    }
    final seed = _hex(32);
    await _write(args, seed);
    return seed;
  }

  /// Drop the pre-file-storage macOS keychain reference without reading it.
  /// The old keychain item is left untouched (and is never prompted for).
  Future<void> removeLegacyMacReference() async {
    if (macOS && _prefs.containsKey(_reference)) {
      await _prefs.remove(_reference);
    }
  }

  static Future<void> _write(Map<String, Object> args, String seed) async {
    if (await _channel.invokeMethod<bool>('unlockVaultWrite', {
          ...args,
          'secret': seed,
        }) !=
        true) {
      throw const LanIdentityUnavailable();
    }
  }

  /// The key that authenticated discovery and the confirmation code must
  /// be durable before we tell the peer that the user approved.
  Future<void> confirm() async {
    if (macOS) return;
    final seed = _provisional;
    if (seed == null) return;
    final previous = _prefs.getString(_reference);
    final slot = _slot(_hex(16));
    final args = _args(slot, managed: true);
    await _write(args, seed);
    if (!await _prefs.setString(_reference, slot)) {
      await _channel.invokeMethod<bool>('unlockVaultDelete', args);
      throw const LanIdentityUnavailable();
    }
    _provisional = null;
    // A previous installation with no remaining pairings can leave an
    // unused local key. Never delete legacy unlock credentials.
    if (previous != null && previous != slot) {
      _channel
          .invokeMethod<bool>(
            'unlockVaultDelete',
            _args(previous, managed: true),
          )
          .ignore();
    }
  }
}

class LanIdentityUnavailable implements Exception {
  const LanIdentityUnavailable();
}
