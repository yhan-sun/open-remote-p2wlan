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
  // A public pin only. The legacy Keychain locator remains unchanged.
  static const _servicePin = 'lan.identity.service.v1';
  static const _attempt = 'lan.identity.serviceAttempt.v1';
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

  Future<bool> serviceSupported() async {
    if (!macOS) return false;
    try {
      return await _channel.invokeMethod<bool>('pairingServiceSupported') ==
          true;
    } catch (_) {
      return false;
    }
  }

  String? get servicePin => macOS ? _prefs.getString(_servicePin) : null;

  String get _identitySlot => _prefs.getString(_reference) ?? _slot(deviceId);

  Map<String, Object> _serviceArgs(String? pin) => {
    'pin': ?pin,
    'slot': _identitySlot,
    'managed': _prefs.containsKey(_reference),
  };

  /// New pairings have a running helper pin. During an upgrade, native code
  /// reads the existing slot once and returns only the verified public pin.
  Future<bool> enroll(String prompt, {String? pin, bool automatic = false}) async {
    if (!macOS || _provisional != null || servicePin != null ||
        (pin != null && !_valid.hasMatch(pin))) {
      return false;
    }
    final slot = _identitySlot;
    if (automatic && _prefs.getString(_attempt) == slot) return false;
    try {
      // Persist before the system dialog, even if the app is quit mid-prompt.
      if (!await _prefs.setString(_attempt, slot)) return false;
      if (slot != _identitySlot) return false;
      final result = await _channel.invokeMethod<String>(
        'pairingServiceEnroll',
        {..._serviceArgs(pin), 'prompt': prompt},
      );
      if (result == null || !_valid.hasMatch(result) ||
          (pin != null && pin != result) || slot != _identitySlot) {
        return false;
      }
      if (await _prefs.setString(_servicePin, result)) return true;
    } catch (_) {
      // Never mark the installation active after a failed authorization.
    }
    await _prefs.reload();
    return false;
  }

  Future<String> certificate(String pin) async {
    if (pin == servicePin && _valid.hasMatch(pin)) {
      try {
        final cert = await _channel.invokeMethod<String>(
          'pairingServiceCertificate',
          _serviceArgs(pin),
        );
        if (cert != null && cert.isNotEmpty) return cert;
      } on PlatformException {
        // Never retry against the login keychain or mint a replacement.
      } on MissingPluginException {
        // The system service is unavailable.
      }
    }
    throw const LanIdentityUnavailable();
  }

  Future<String?> sign(String pin, String data) async {
    if (!macOS || !_valid.hasMatch(pin) || data.length > 224) return null;
    return _channel.invokeMethod<String>('pairingServiceSign', {
      ..._serviceArgs(pin),
      'data': data,
    });
  }

  Future<String> load({required bool hasPairs}) async {
    if (servicePin != null) throw const LanIdentityUnavailable();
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
