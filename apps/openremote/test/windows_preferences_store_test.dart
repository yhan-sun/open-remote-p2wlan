// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:openremote_app/logging/export.dart';
import 'package:openremote_app/state.dart';
import 'package:openremote_app/windows_preferences_store.dart';
import 'package:openremote_client/openremote_client.dart';
import 'package:openremote_ui/openremote_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences_platform_interface/types.dart';

const _fastRetries = [
  Duration(milliseconds: 1),
  Duration(milliseconds: 1),
  Duration(milliseconds: 1),
  Duration(milliseconds: 1),
  Duration(milliseconds: 1),
];

void _noopLog(String event, [Map<String, Object> kv = const {}]) {}

File _mainFile(Directory dir) =>
    File('${dir.path}${Platform.pathSeparator}shared_preferences.json');
File _backupFile(Directory dir) =>
    File('${dir.path}${Platform.pathSeparator}shared_preferences.json.bak');
File _corruptFile(Directory dir) =>
    File('${dir.path}${Platform.pathSeparator}shared_preferences.json.corrupt');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SharedPreferencesStorePlatform originalStore;
  late SharedPreferencesAsyncPlatform? originalAsyncStore;

  setUp(() {
    originalStore = SharedPreferencesStorePlatform.instance;
    originalAsyncStore = SharedPreferencesAsyncPlatform.instance;
    SharedPreferences.resetStatic();
  });

  tearDown(() {
    SharedPreferencesStorePlatform.instance = originalStore;
    SharedPreferencesAsyncPlatform.instance = originalAsyncStore;
    SharedPreferences.resetStatic();
  });

  Directory createTempDir() {
    final dir = Directory.systemTemp.createTempSync('or_prefs_test_');
    addTearDown(() {
      try {
        if (!Platform.isWindows) {
          Process.runSync('chmod', ['-R', 'u+rwx', dir.path]);
        }
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      } catch (_) {}
    });
    return dir;
  }

  test('reads and writes all types in shared_preferences_windows JSON format and shares file with SharedPreferencesAsync', () async {
    final dir = createTempDir();
    final storage = ResilientJsonPreferencesStorage(
      directory: dir,
      retryDelays: _fastRetries,
      log: _noopLog,
    );
    final legacy = ResilientFilePreferencesStore(storage: storage);
    final asyncStore = ResilientFilePreferencesAsyncStore(storage: storage);
    SharedPreferencesStorePlatform.instance = legacy;
    SharedPreferencesAsyncPlatform.instance = asyncStore;

    final prefs = await SharedPreferences.getInstance();
    final asyncPrefs = SharedPreferencesAsync();

    expect(await prefs.setString('str', 'hello'), isTrue);
    expect(await prefs.setBool('flag', true), isTrue);
    expect(await prefs.setInt('count', 42), isTrue);
    expect(await prefs.setDouble('ratio', 3.5), isTrue);
    expect(await prefs.setStringList('items', ['a', 'b']), isTrue);
    expect(await prefs.setStringList('emptyList', []), isTrue);
    await asyncPrefs.setString('remote.unlock.v1.hostA', '{"slot":"s1"}');

    // On-disk JSON matches shared_preferences_windows format (`flutter.` prefix
    // for legacy keys, unprefixed for SharedPreferencesAsync keys).
    final raw =
        jsonDecode(_mainFile(dir).readAsStringSync()) as Map<String, dynamic>;
    expect(raw['flutter.str'], 'hello');
    expect(raw['flutter.flag'], isTrue);
    expect(raw['flutter.count'], 42);
    expect(raw['flutter.ratio'], 3.5);
    expect(raw['flutter.items'], ['a', 'b']);
    expect(raw['flutter.emptyList'], <Object?>[]);
    expect(raw['remote.unlock.v1.hostA'], '{"slot":"s1"}');
    expect(_backupFile(dir).existsSync(), isTrue);

    // Verify getAllWithParameters filtering.
    final filtered = await legacy.getAllWithParameters(
      GetAllParameters(
        filter: PreferencesFilter(
          prefix: 'flutter.',
          allowList: {'flutter.str', 'flutter.count'},
        ),
      ),
    );
    expect(filtered, {'flutter.str': 'hello', 'flutter.count': 42});

    // Verify remove preserves other keys, including async unlock key.
    expect(await prefs.remove('count'), isTrue);
    expect(
      await asyncPrefs.getString('remote.unlock.v1.hostA'),
      '{"slot":"s1"}',
    );

    // Simulate restart with fresh store instances on the same directory.
    SharedPreferences.resetStatic();
    final storage2 = ResilientJsonPreferencesStorage(
      directory: dir,
      retryDelays: _fastRetries,
      log: _noopLog,
    );
    SharedPreferencesStorePlatform.instance = ResilientFilePreferencesStore(
      storage: storage2,
    );
    SharedPreferencesAsyncPlatform.instance =
        ResilientFilePreferencesAsyncStore(storage: storage2);

    final prefs2 = await SharedPreferences.getInstance();
    final asyncPrefs2 = SharedPreferencesAsync();
    expect(prefs2.getString('str'), 'hello');
    expect(prefs2.getBool('flag'), isTrue);
    expect(prefs2.getInt('count'), isNull);
    expect(prefs2.getDouble('ratio'), 3.5);
    expect(prefs2.getStringList('items'), ['a', 'b']);
    expect(prefs2.getStringList('emptyList'), isEmpty);
    expect(
      await asyncPrefs2.getString('remote.unlock.v1.hostA'),
      '{"slot":"s1"}',
    );

    // Legacy clear() only removes `flutter.*` keys and preserves async keys.
    expect(await prefs2.clear(), isTrue);
    expect(prefs2.getKeys(), isEmpty);
    expect(
      await asyncPrefs2.getString('remote.unlock.v1.hostA'),
      '{"slot":"s1"}',
    );

    // Async remove() deletes the async key cleanly.
    await asyncPrefs2.remove('remote.unlock.v1.hostA');
    expect(await asyncPrefs2.getString('remote.unlock.v1.hostA'), isNull);
  });

  group('self-healing from backup on corrupt main file', () {
    final corruptionCases = <String, List<int>>{
      'truncated JSON': utf8.encode('{"flutter.device.id":"01234567'),
      'invalid UTF-8 garbage': [0xff, 0xfe, 0x00, 0x80, 0xc3, 0x28],
      'NUL bytes (zero-filled allocation)': List<int>.filled(64, 0),
      'valid JSON with trailing NUL bytes': [
        ...utf8.encode('{"flutter.device.id":"abc"}'),
        0,
        0,
      ],
      'empty 0-byte file': <int>[],
      'JSON array root': utf8.encode('[1, 2, 3]'),
      'JSON null root': utf8.encode('null'),
      'JSON primitive root': utf8.encode('"oops"'),
    };

    for (final entry in corruptionCases.entries) {
      test(
        'recovers device.id, session and approval from .bak on ${entry.key}',
        () async {
          final dir = createTempDir();
          final events = <(String, Map<String, Object>)>[];
          void record(String ev, [Map<String, Object> kv = const {}]) =>
              events.add((ev, kv));

          const savedDeviceId = '0123456789abcdef0123456789abcdef';
          final savedSession = jsonEncode(
            const StoredSession(
              server: 'https://signal.example.test',
              user: 'tester@example.test',
              token: 'tok-valid-1',
              expires: 4102444800,
            ).toJson(),
          );

          // First run writes valid preferences (which also mirrors to `.bak`).
          final store1 = ResilientFilePreferencesStore(
            directory: dir,
            retryDelays: _fastRetries,
            log: record,
          );
          expect(
            await store1.setValue('String', 'flutter.device.id', savedDeviceId),
            isTrue,
          );
          expect(
            await store1.setValue(
              'String',
              'flutter.connection.server',
              'https://signal.example.test',
            ),
            isTrue,
          );
          expect(
            await store1.setValue(
              'String',
              'flutter.connection.session',
              savedSession,
            ),
            isTrue,
          );
          expect(
            await store1.setValue(
              'Bool',
              'flutter.host.confirmRemoteAccess',
              false,
            ),
            isTrue,
          );

          // Corrupt the main file directly on disk.
          _mainFile(dir).writeAsBytesSync(entry.value, flush: true);

          // Simulate restart with fresh store reading the corrupted file.
          final store2 = ResilientFilePreferencesStore(
            directory: dir,
            retryDelays: _fastRetries,
            log: record,
          );
          final recovered = await store2.getAll();
          expect(recovered['flutter.device.id'], savedDeviceId);
          expect(
            recovered['flutter.connection.server'],
            'https://signal.example.test',
          );
          expect(recovered['flutter.connection.session'], savedSession);
          expect(recovered['flutter.host.confirmRemoteAccess'], isFalse);

          // Main file on disk has been healed to valid JSON.
          final healedOnDisk = jsonDecode(
            _mainFile(dir).readAsStringSync(),
          ) as Map<String, dynamic>;
          expect(healedOnDisk['flutter.device.id'], savedDeviceId);
          expect(healedOnDisk['flutter.host.confirmRemoteAccess'], isFalse);

          // Desensitized `prefs_corrupt` logged with no path leak.
          final corruptEvents = events
              .where((e) => e.$1 == 'prefs_corrupt')
              .toList();
          expect(corruptEvents, hasLength(1));
          expect(corruptEvents.single.$2['action'], 'restored_backup');
          expect(corruptEvents.single.$2.toString(), isNot(contains(dir.path)));
        },
      );
    }

    test('recovers from .bak when main file disappears', () async {
      final dir = createTempDir();
      final events = <(String, Map<String, Object>)>[];
      void record(String ev, [Map<String, Object> kv = const {}]) =>
          events.add((ev, kv));

      const savedDeviceId = 'abcdef0123456789abcdef0123456789';
      final store1 = ResilientFilePreferencesStore(
        directory: dir,
        retryDelays: _fastRetries,
        log: record,
      );
      expect(
        await store1.setValue('String', 'flutter.device.id', savedDeviceId),
        isTrue,
      );
      _mainFile(dir).deleteSync();

      final store2 = ResilientFilePreferencesStore(
        directory: dir,
        retryDelays: _fastRetries,
        log: record,
      );
      expect((await store2.getAll())['flutter.device.id'], savedDeviceId);
      expect(_mainFile(dir).existsSync(), isTrue);
      expect(events.where((e) => e.$1 == 'prefs_corrupt').single.$2, {
        'reason': 'missing',
        'action': 'restored_backup',
        'bytes': 0,
      });
    });
  });

  test('quarantines corrupt file to .corrupt when backup is missing or also corrupt, and heals subsequent writes', () async {
    final dir = createTempDir();
    final events = <(String, Map<String, Object>)>[];
    void record(String ev, [Map<String, Object> kv = const {}]) =>
        events.add((ev, kv));

    const rawCorrupt = '{"flutter.device.id":"broken';
    _mainFile(dir).writeAsStringSync(rawCorrupt);
    // Also write a corrupt `.bak` to ensure corrupt backup cannot break healing.
    _backupFile(dir).writeAsStringSync('not-json-either');

    final store = ResilientFilePreferencesStore(
      directory: dir,
      retryDelays: _fastRetries,
      log: record,
    );
    expect(await store.getAll(), isEmpty);
    expect(_corruptFile(dir).existsSync(), isTrue);
    expect(_corruptFile(dir).readAsStringSync(), rawCorrupt);
    expect(jsonDecode(_mainFile(dir).readAsStringSync()), isEmpty);
    expect(jsonDecode(_backupFile(dir).readAsStringSync()), isEmpty);

    expect(
      events.where((e) => e.$1 == 'prefs_corrupt').single.$2['action'],
      'quarantined',
    );

    // Subsequent writes succeed and survive restart.
    expect(
      await store.setValue('Bool', 'flutter.host.confirmRemoteAccess', false),
      isTrue,
    );
    expect(
      await store.setValue(
        'String',
        'flutter.device.id',
        'fedcba9876543210fedcba9876543210',
      ),
      isTrue,
    );

    final storeAfterRestart = ResilientFilePreferencesStore(
      directory: dir,
      retryDelays: _fastRetries,
      log: record,
    );
    final data = await storeAfterRestart.getAll();
    expect(data['flutter.host.confirmRemoteAccess'], isFalse);
    expect(data['flutter.device.id'], 'fedcba9876543210fedcba9876543210');

    // A second corruption when `.corrupt` already exists preserves the first
    // `.corrupt` artifact without throwing.
    _backupFile(dir).deleteSync();
    _mainFile(dir).writeAsStringSync('{second-corrupt');
    final storeThird = ResilientFilePreferencesStore(
      directory: dir,
      retryDelays: _fastRetries,
      log: record,
    );
    expect(await storeThird.getAll(), isEmpty);
    expect(_corruptFile(dir).readAsStringSync(), rawCorrupt);
    expect(
      events.where((e) => e.$1 == 'prefs_corrupt').last.$2['action'],
      'reset',
    );
  });

  test('serializes concurrent writes without losing keys, corrupting JSON, or leaking .tmp files', () async {
    final dir = createTempDir();
    final storage = ResilientJsonPreferencesStorage(
      directory: dir,
      retryDelays: _fastRetries,
      log: _noopLog,
    );
    final legacy = ResilientFilePreferencesStore(storage: storage);
    final asyncStore = ResilientFilePreferencesAsyncStore(storage: storage);

    final writes = <Future<Object?>>[
      for (var i = 0; i < 30; i++) legacy.setValue('Int', 'flutter.k$i', i),
      for (var i = 0; i < 10; i++)
        asyncStore.setString(
          'remote.unlock.v1.d$i',
          'val-$i',
          const SharedPreferencesOptions(),
        ),
    ];
    await Future.wait(writes);

    final onDisk =
        jsonDecode(_mainFile(dir).readAsStringSync()) as Map<String, dynamic>;
    for (var i = 0; i < 30; i++) {
      expect(onDisk['flutter.k$i'], i);
    }
    for (var i = 0; i < 10; i++) {
      expect(onDisk['remote.unlock.v1.d$i'], 'val-$i');
    }

    // No leftover `.tmp.*` files remain in the directory.
    final names = dir
        .listSync()
        .map((entity) => entity.uri.pathSegments.last)
        .toList();
    expect(names.where((name) => name.contains('.tmp.')), isEmpty);
  });

  test('retries transient Windows sharing violations on rename and read, then succeeds', () async {
    final dir = createTempDir();
    var renameFailures = 3;
    var readFailures = 2;
    final store = ResilientFilePreferencesStore(
      directory: dir,
      retryDelays: _fastRetries,
      log: _noopLog,
      renameFile: (source, targetPath) {
        if (targetPath.endsWith('.json') && renameFailures > 0) {
          renameFailures--;
          throw FileSystemException(
            'The process cannot access the file',
            targetPath,
            const OSError('sharing violation', 32),
          );
        }
        source.renameSync(targetPath);
      },
      readBytes: (file) {
        if (file.path.endsWith('.json') && readFailures > 0) {
          readFailures--;
          throw FileSystemException(
            'The process cannot access the file',
            file.path,
            const OSError('sharing violation', 32),
          );
        }
        return file.readAsBytesSync();
      },
    );

    expect(await store.setValue('String', 'flutter.key', 'ok'), isTrue);
    expect(renameFailures, 0);
    final data = await store.getAll();
    expect(data['flutter.key'], 'ok');
    expect(readFailures, 0);
  });

  test('unwritable directory or persistent rename failure returns false without corrupting valid file or leaking path', () async {
    final dir = createTempDir();
    final events = <(String, Map<String, Object>)>[];
    void record(String ev, [Map<String, Object> kv = const {}]) =>
        events.add((ev, kv));

    // Seed a valid file first.
    final healthy = ResilientFilePreferencesStore(
      directory: dir,
      retryDelays: _fastRetries,
      log: record,
    );
    expect(
      await healthy.setValue('Bool', 'flutter.host.confirmRemoteAccess', true),
      isTrue,
    );

    // Persistent access denied (code 5) during rename fails cleanly.
    final blockedStorage = ResilientJsonPreferencesStorage(
      directory: dir,
      retryDelays: _fastRetries,
      log: record,
      renameFile: (source, targetPath) {
        throw PathAccessException(
          targetPath,
          const OSError('Access is denied', 5),
          'Rename failed',
        );
      },
    );
    final blockedLegacy = ResilientFilePreferencesStore(
      storage: blockedStorage,
    );
    final blockedAsync = ResilientFilePreferencesAsyncStore(
      storage: blockedStorage,
    );

    expect(
      await blockedLegacy.setValue(
        'Bool',
        'flutter.host.confirmRemoteAccess',
        false,
      ),
      isFalse,
    );
    await expectLater(
      () => blockedAsync.setString(
        'remote.unlock.v1.x',
        'v',
        const SharedPreferencesOptions(),
      ),
      throwsA(isA<PlatformException>()),
    );

    // Existing valid file and in-memory cache remain untouched (`true`), and
    // no temp files are left behind.
    expect(
      (await blockedLegacy.getAll())['flutter.host.confirmRemoteAccess'],
      isTrue,
    );
    final onDisk =
        jsonDecode(_mainFile(dir).readAsStringSync()) as Map<String, dynamic>;
    expect(onDisk['flutter.host.confirmRemoteAccess'], isTrue);
    expect(
      dir
          .listSync()
          .map((e) => e.uri.pathSegments.last)
          .where((n) => n.contains('.tmp.')),
      isEmpty,
    );

    // Logged `prefs_write_failed` carries osErrorCode=5 and no file path.
    final failEvents = events
        .where((e) => e.$1 == 'prefs_write_failed')
        .toList();
    expect(failEvents, isNotEmpty);
    expect(failEvents.first.$2['osErrorCode'], 5);
    expect(failEvents.first.$2['reason'], 'access_denied');
    expect(failEvents.first.$2.toString(), isNot(contains(dir.path)));

    // Also verify an actually read-only directory on POSIX.
    if (!Platform.isWindows) {
      Process.runSync('chmod', ['555', dir.path]);
      final roStore = ResilientFilePreferencesStore(
        directory: dir,
        retryDelays: _fastRetries,
        log: record,
      );
      expect(await roStore.setValue('String', 'flutter.ro', 'nope'), isFalse);
      expect(
        (await roStore.getAll())['flutter.host.confirmRemoteAccess'],
        isTrue,
      );
    }
  });

  test('refreshes cache when external process updates main file', () async {
    final dir = createTempDir();
    final store = ResilientFilePreferencesStore(
      directory: dir,
      retryDelays: _fastRetries,
      log: _noopLog,
    );
    expect(await store.setValue('String', 'flutter.codec', 'h264'), isTrue);
    expect((await store.getAll())['flutter.codec'], 'h264');

    // Simulate another process updating `shared_preferences.json`.
    _mainFile(dir).writeAsStringSync('{"flutter.codec":"h265"}');
    expect((await store.getAll())['flutter.codec'], 'h265');
  });

  test('AppState.restore and setRequireApproval(false) self-heal from corrupt file and preserve device.id across restarts', () async {
    final dir = createTempDir();
    // Start with a corrupt `shared_preferences.json` and no `.bak` (the exact
    // Win11 v0.5.0 failure state from issue #19).
    _mainFile(dir).writeAsStringSync('{"flutter.device.id":"trunc');

    SharedPreferencesStorePlatform.instance = ResilientFilePreferencesStore(
      directory: dir,
      retryDelays: _fastRetries,
      log: _noopLog,
    );
    SharedPreferences.resetStatic();

    final appearance1 = ORAppearance();
    final state1 = AppState(appearance: appearance1);
    addTearDown(appearance1.dispose);
    addTearDown(state1.dispose);

    await state1.restore();
    expect(state1.failedApprovalValue, isNull);
    expect(state1.requireApproval, isFalse);
    final firstDeviceId = state1.client.device?.id;
    expect(firstDeviceId, matches(RegExp(r'^[0-9a-f]{32}$')));

    await state1.setRequireApproval(true);
    expect(state1.requireApproval, isTrue);
    expect(state1.failedApprovalValue, isNull);

    await state1.setRequireApproval(false);
    expect(state1.requireApproval, isFalse);
    expect(state1.failedApprovalValue, isNull);

    // Simulate a power cut that zeroes `shared_preferences.json` right after
    // saving `requireApproval = false`, leaving `.bak` intact.
    _mainFile(dir).writeAsBytesSync(List<int>.filled(48, 0), flush: true);

    // Restart: fresh store + fresh SharedPreferences + fresh AppState.
    SharedPreferences.resetStatic();
    SharedPreferencesStorePlatform.instance = ResilientFilePreferencesStore(
      directory: dir,
      retryDelays: _fastRetries,
      log: _noopLog,
    );
    final appearance2 = ORAppearance();
    final state2 = AppState(appearance: appearance2);
    addTearDown(appearance2.dispose);
    addTearDown(state2.dispose);

    await state2.restore();
    expect(state2.failedApprovalValue, isNull);
    expect(state2.requireApproval, isFalse);
    expect(state2.client.device?.id, firstDeviceId);
  });

  test('diagnostic export keeps allowlisted prefs error fields and strips arbitrary strings', () {
    final dir = createTempDir();
    final rows = [
      jsonEncode({
        'ts': '2026-12-29T00:00:00Z',
        'lvl': 'ERROR',
        'ev': 'prefs_corrupt',
        'kv': {
          'reason': 'invalid_json',
          'action': 'restored_backup',
          'bytes': 64,
          'path': r'D:\SecretProfile\shared_preferences.json',
        },
      }),
      jsonEncode({
        'ts': '2026-12-29T00:00:01Z',
        'lvl': 'ERROR',
        'ev': 'prefs_write_failed',
        'kv': {
          'op': 'rename',
          'reason': 'access_denied',
          'osErrorCode': 5,
          'attempt': 5,
          'message': 'secret user info',
        },
      }),
      jsonEncode({
        'ts': '2026-12-29T00:00:02Z',
        'lvl': 'ERROR',
        'ev': 'prefs_state_error',
        'kv': {
          'op': 'save_approval',
          'reason': 'write_false',
          'token': 'secret-token',
        },
      }),
    ];
    File('${dir.path}${Platform.pathSeparator}app-10-20261229.jsonl')
        .writeAsStringSync('${rows.join('\n')}\n');

    final bundle = buildBundle(dir.path, {}, null);
    final zip = ZipDecoder().decodeBytes(bundle.bytes, verify: true);
    final exported = utf8.decode(
      zip.findFile('app-10-20261229.jsonl')!.content as List<int>,
    );
    final decoded = LineSplitter.split(exported)
        .map((line) => jsonDecode(line) as Map<String, dynamic>)
        .toList();

    expect(decoded, hasLength(3));
    expect(decoded[0]['ev'], 'prefs_corrupt');
    expect(decoded[0]['kv'], {
      'bytes': 64,
      'reason': 'invalid_json',
      'action': 'restored_backup',
    });
    expect(decoded[1]['ev'], 'prefs_write_failed');
    expect(decoded[1]['kv'], {
      'osErrorCode': 5,
      'op': 'rename',
      'reason': 'access_denied',
      'attempt': 5,
    });
    expect(decoded[2]['ev'], 'prefs_state_error');
    expect(decoded[2]['kv'], {'op': 'save_approval', 'reason': 'write_false'});
    expect(exported, isNot(contains('SecretProfile')));
    expect(exported, isNot(contains('secret-token')));
  });

  test('installWindowsPreferencesStore skips under flutter test unless forced and wires both stores together', () async {
    final dir = createTempDir();
    expect(installWindowsPreferencesStore(), isFalse);
    expect(
      installWindowsPreferencesStore(
        directoryProvider: () async => dir,
        log: _noopLog,
        force: true,
      ),
      isTrue,
    );
    expect(
      SharedPreferencesStorePlatform.instance,
      isA<ResilientFilePreferencesStore>(),
    );
    expect(
      SharedPreferencesAsyncPlatform.instance,
      isA<ResilientFilePreferencesAsyncStore>(),
    );
    final prefs = await SharedPreferences.getInstance();
    final asyncPrefs = SharedPreferencesAsync();
    expect(await prefs.setBool('host.confirmRemoteAccess', false), isTrue);
    await asyncPrefs.setString('remote.unlock.v1.a', 'v1');
    expect(await prefs.setString('device.id', 'a' * 32), isTrue);
    expect(await asyncPrefs.getString('remote.unlock.v1.a'), 'v1');
    await prefs.reload();
    expect(prefs.getBool('host.confirmRemoteAccess'), isFalse);
    expect(prefs.getString('device.id'), 'a' * 32);
  });
}
