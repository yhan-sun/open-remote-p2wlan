// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openremote_app/lan_directory.dart';
import 'package:openremote_app/lan_identity.dart';
import 'package:openremote_client/openremote_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('openremote_native/remote');
  const id = '0123456789abcdef0123456789abcdef';
  late SharedPreferences prefs;
  final calls = <MethodCall>[];
  final store = <String, String>{};
  bool locked = false;
  bool serviceOffline = false;
  String? enrolledPin;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    calls.clear();
    store.clear();
    locked = false;
    serviceOffline = false;
    enrolledPin = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          if (call.method == 'pairingServiceSupported') return true;
          final key =
              '${(call.arguments as Map)['purpose']}:${(call.arguments as Map)['slot']}';
          if (call.method == 'pairingServiceCertificate') {
            return locked || serviceOffline ? null : 'public-der';
          }
          if (call.method == 'pairingServiceSign') return 'signature';
          if (call.method == 'pairingServiceEnroll') {
            return locked ? null : enrolledPin ?? call.arguments['pin'] ?? 'b' * 64;
          }
          if (locked) return call.method == 'unlockVaultRead' ? null : false;
          switch (call.method) {
            case 'unlockVaultRead':
              return store[key];
            case 'unlockVaultWrite':
              store[key] = (call.arguments as Map)['secret'] as String;
              return true;
            default:
              throw StateError(call.method);
          }
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('Mac identity lives in the helper file and never touches the keychain', () async {
    await prefs.setString('lan.identity.mac.v1', 'legacy-slot');
    final key = LanIdentity(prefs, id, macOS: true);
    await key.removeLegacyMacReference();
    expect(prefs.containsKey('lan.identity.mac.v1'), isFalse);
    expect(await key.load(hasPairs: false), '');
    expect(await key.load(hasPairs: true), '');
    await key.confirm();
    await key.confirm();
    expect(calls, isEmpty);
    expect(store, isEmpty);
  });

  test('declined native vault storage prevents approval and permits retry', () async {
    final key = LanIdentity(prefs, id, macOS: false);
    final seed = await key.load(hasPairs: false);
    locked = true;
    await expectLater(key.load(hasPairs: true), throwsA(isA<LanIdentityUnavailable>()));
    expect(store.values.single, seed);
    expect(calls.last.method, 'unlockVaultRead');
  });

  for (final legacy in [true, false]) {
    test('service enrollment preserves old identity, legacy=$legacy', () async {
      const ref = 'lan.identity.mac.v1';
      const slot = 'abcdef01-2345-6789-abcd-ef0123456789';
      if (!legacy) await prefs.setString(ref, slot);
      final key = LanIdentity(prefs, id, macOS: true);
      final pin = 'b' * 64;
      locked = true;
      expect(await key.enroll('approve', pin: pin), isFalse);
      expect(key.servicePin, isNull);
      locked = false;
      expect(await key.enroll('approve', pin: pin), isTrue);
      expect(calls.last.arguments['managed'], !legacy);
      expect(
        calls.last.arguments['slot'],
        legacy ? '01234567-89ab-cdef-0123-456789abcdef' : slot,
      );
      expect(calls.last.arguments.containsKey('secret'), isFalse);
      final next = LanIdentity(prefs, id, macOS: true);
      expect(next.servicePin, pin);
      expect(await next.certificate(pin), 'public-der');
      expect(await next.sign(pin, 'challenge'), 'signature');
      locked = true;
      await expectLater(
        next.certificate(pin),
        throwsA(isA<LanIdentityUnavailable>()),
      );
      await expectLater(
        next.load(hasPairs: true),
        throwsA(isA<LanIdentityUnavailable>()),
      );
      expect(await next.enroll('approve', pin: 'f' * 64), isFalse);
      expect(next.servicePin, pin);
      expect(prefs.getString(ref), legacy ? null : slot);
      expect(calls.any((c) => c.method.startsWith('unlockVault')), isFalse);
    });
  }

  test('a different returned pin never replaces the active identity', () async {
    enrolledPin = 'c' * 64;
    final key = LanIdentity(prefs, id, macOS: true);
    expect(await key.enroll('approve', pin: 'd' * 64), isFalse);
    expect(key.servicePin, isNull);
    expect(calls.single.method, 'pairingServiceEnroll');
  });

  test('Mac enrolls automatically only after the first pairing is saved', () async {
    final directory = LanDirectory(() {})..confirm = (_, _, _) async => true;
    addTearDown(directory.dispose);
    await directory.start(prefs, LocalDevice(id: id, name: 'Mac', platform: 'macos'));
    final pin = 'd' * 64;
    directory.receive({
      'kind': 'ready', 'localPin': pin, 'origin': 'http://127.0.0.1:4567',
      'token': 'host', 'port': 0, 'bindings': <String, String>{},
    });
    for (final name in ['a', 'b']) {
      final peer = {'id': name * 32, 'name': name, 'platform': 'macos', 'pin': name * 64};
      directory.receive({
        'kind': 'confirm', 'device': peer, 'id': name, 'code': '123456',
      });
      await Future<void>.delayed(Duration.zero);
      if (name == 'a') {
        expect(directory.pairingServiceEnabled, isFalse);
        expect(calls.any((c) => c.method.startsWith('unlockVault')), isFalse);
      }
      directory.receive({'kind': 'paired', 'device': peer, 'token': name});
      await Future<void>.delayed(Duration.zero);
      expect(directory.pairingServiceEnabled, isTrue);
      expect(directory.usingPairingService, isFalse); // Keep this session running.
      expect(prefs.getString('lan.identity.service.v1'), pin);
      expect(calls.where((c) => c.method == 'pairingServiceEnroll').single.arguments['pin'], pin);
    }
    expect(prefs.getStringList('lan.pairs.v1'), hasLength(2));
  }, skip: !Platform.isMacOS);

  testWidgets('a saved Mac pairing enrolls on upgrade and never reads the vault again', (tester) async {
    await prefs.setBool('lan.identity.file.v1', true);
    await prefs.setStringList('lan.pairs.v1', [
      jsonEncode({'id': 'e' * 32, 'name': 'peer', 'platform': 'macos', 'pin': 'f' * 64}),
    ]);
    serviceOffline = true; // The service starts slowly after successful install.
    for (var launch = 0; launch < 2; launch++) {
      final directory = LanDirectory(() {});
      try {
        await directory.start(prefs, LocalDevice(id: id, name: 'Mac', platform: 'macos'));
        await tester.pump(const Duration(seconds: 1));
        expect(directory.pairingServiceEnabled, isTrue);
        expect(directory.identityUnavailable, isTrue);
        expect(prefs.getString('lan.identity.service.v1'), 'b' * 64);
        expect(calls.where((c) => c.method == 'pairingServiceEnroll'), hasLength(1));
        expect(calls.last.method, 'pairingServiceCertificate');
        expect(calls.last.arguments['pin'], 'b' * 64);
        expect(calls.any((c) => c.method.startsWith('unlockVault')), isFalse);
      } finally {
        directory.dispose();
      }
    }
  }, skip: !Platform.isMacOS);

  testWidgets('a cold service retries only the pinned identity and backs off', (
    tester,
  ) async {
    const ref = 'lan.identity.service.v1';
    final pin = 'b' * 64;
    await prefs.setString(ref, pin);
    locked = true;
    final directory = LanDirectory(() {});
    try {
      await directory.start(
        prefs,
        LocalDevice(id: id, name: 'Host', platform: 'macos'),
      );
      int attempts() =>
          calls.where((c) => c.method == 'pairingServiceCertificate').length;
      var count = 1;
      expect(attempts(), count);
      for (final seconds in [1, 2, 4, 8, 16, 30, 30]) {
        await tester.pump(Duration(milliseconds: 1000 * seconds - 1));
        expect(attempts(), count);
        await tester.pump(const Duration(milliseconds: 1));
        expect(attempts(), ++count);
        expect(directory.identityUnavailable, isTrue);
        expect(directory.ready, isFalse);
        expect(calls.last.arguments['pin'], pin);
      }
      // A pending service retry cannot use a replacement identity or
      // silently switch to the interactive vault.
      await prefs.remove(ref);
      await tester.pump(const Duration(seconds: 31));
      expect(attempts(), count);
      expect(calls.any((c) => c.method.startsWith('unlockVault')), isFalse);
    } finally {
      directory.dispose();
    }
  }, skip: !Platform.isMacOS);

  test(
    'non-Mac installations retain their existing native vault slot',
    () async {
      final key = LanIdentity(prefs, id, macOS: false);
      final seed = await key.load(hasPairs: false);
      await key.confirm();
      expect(store['null:01234567-89ab-cdef-0123-456789abcdef'], seed);
      expect(prefs.getKeys(), isEmpty);
      expect(await key.load(hasPairs: true), seed);
    },
  );
}
