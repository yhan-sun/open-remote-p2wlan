// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb, visibleForTesting;
import 'package:flutter/services.dart' show PlatformException;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences_platform_interface/types.dart';

import 'logging/app_logger.dart';

typedef PreferencesLog = void Function(String event, [Map<String, Object> kv]);

const String _defaultFileName = 'shared_preferences';
const String _defaultPrefix = 'flutter.';
const Duration _racyStatWindow = Duration(seconds: 2);

/// Resolves the Windows Application Support directory used by
/// `shared_preferences_windows` (`%APPDATA%\org.openremote\Open Remote`).
Future<Directory?> defaultWindowsPreferencesDirectory() async {
  try {
    return await getApplicationSupportDirectory();
  } catch (_) {
    if (Platform.isWindows) {
      final appData = Platform.environment['APPDATA'];
      if (appData != null && appData.isNotEmpty) {
        return Directory(
          _joinPath(_joinPath(appData, 'org.openremote'), 'Open Remote'),
        );
      }
    }
    return null;
  }
}

/// Replaces the default Windows `shared_preferences` backends with an atomic,
/// serialized, self-healing JSON store sharing the exact same file path.
///
/// Must be called on Windows after `WidgetsFlutterBinding.ensureInitialized()`
/// and before any `SharedPreferences.getInstance()` or `SharedPreferencesAsync`
/// usage. Does nothing on non-Windows platforms or under `flutter test` unless
/// [force] is set.
bool installWindowsPreferencesStore({
  Future<Directory?> Function()? directoryProvider,
  PreferencesLog log = AppLogger.log,
  bool force = false,
}) {
  if (kIsWeb) return false;
  if (!force && defaultTargetPlatform != TargetPlatform.windows) {
    return false;
  }
  if (!force && Platform.environment['FLUTTER_TEST'] == 'true') {
    return false;
  }
  final storage = ResilientJsonPreferencesStorage(
    directoryProvider: directoryProvider ?? defaultWindowsPreferencesDirectory,
    log: log,
  );
  SharedPreferencesStorePlatform.instance = ResilientFilePreferencesStore(
    storage: storage,
  );
  SharedPreferencesAsyncPlatform.instance = ResilientFilePreferencesAsyncStore(
    storage: storage,
  );
  return true;
}

String _joinPath(String dir, String child) {
  if (dir.endsWith(Platform.pathSeparator) || dir.endsWith('/')) {
    return '$dir$child';
  }
  return '$dir${Platform.pathSeparator}$child';
}

({DateTime modified, int size})? _statFile(File file) {
  try {
    final stat = file.statSync();
    if (stat.type != FileSystemEntityType.file) return null;
    return (modified: stat.modified, size: stat.size);
  } on FileSystemException {
    return null;
  }
}

Object _cloneValue(Object value) =>
    value is List ? List<String>.from(value) : value;

Map<String, Object> _cloneMap(Map<String, Object> source) => {
  for (final entry in source.entries) entry.key: _cloneValue(entry.value),
};

({Map<String, Object>? data, String? corruptReason}) _parsePreferencesBytes(
  List<int> bytes,
) {
  if (bytes.isEmpty) {
    return (data: null, corruptReason: 'empty');
  }
  final String text;
  try {
    text = utf8.decode(bytes);
  } on FormatException {
    return (data: null, corruptReason: 'invalid_utf8');
  }
  if (text.trim().isEmpty) {
    return (data: null, corruptReason: 'empty');
  }
  final Object? decoded;
  try {
    decoded = jsonDecode(text);
  } on FormatException {
    return (data: null, corruptReason: 'invalid_json');
  }
  if (decoded is! Map) {
    return (data: null, corruptReason: 'invalid_root');
  }
  final result = <String, Object>{};
  for (final entry in decoded.entries) {
    final key = entry.key;
    final value = entry.value;
    if (key is! String) {
      return (data: null, corruptReason: 'invalid_root');
    }
    if (value == null) continue;
    if (value is List) {
      if (value.every((element) => element is String)) {
        result[key] = List<String>.from(value);
      }
      continue;
    }
    if (value is bool || value is int || value is double || value is String) {
      result[key] = value;
    }
  }
  return (data: result, corruptReason: null);
}

bool _isRetryableIoError(FileSystemException error) {
  final code = error.osError?.errorCode;
  if (code == null) return true;
  if (Platform.isWindows) {
    // ERROR_ACCESS_DENIED (5), ERROR_SHARING_VIOLATION (32),
    // ERROR_LOCK_VIOLATION (33), ERROR_ALREADY_EXISTS (183).
    return code == 5 || code == 32 || code == 33 || code == 183;
  }
  // POSIX transient errors (EAGAIN/EBUSY), plus Win32 sharing/access codes when
  // simulated in cross-platform tests (none collide with POSIX EACCES=13/EROFS=30).
  return code == 11 ||
      code == 16 ||
      code == 35 ||
      code == 5 ||
      code == 32 ||
      code == 33;
}

String _classifyIoReason(FileSystemException error) {
  final code = error.osError?.errorCode;
  if (code == 32 || code == 33) return 'sharing_violation';
  if (error is PathAccessException || code == 5 || code == 13 || code == 30) {
    return 'access_denied';
  }
  return 'io';
}

/// Shared crash-safe JSON backing store used by both
/// [ResilientFilePreferencesStore] and [ResilientFilePreferencesAsyncStore].
class ResilientJsonPreferencesStorage {
  ResilientJsonPreferencesStorage({
    Directory? directory,
    this.directoryProvider,
    this.fileName = _defaultFileName,
    this.log = AppLogger.log,
    this.retryDelays = defaultRetryDelays,
    @visibleForTesting
    void Function(File source, String targetPath)? renameFile,
    @visibleForTesting List<int> Function(File file)? readBytes,
  }) : _cachedDirectory = directory,
       _renameFile = renameFile ?? _defaultRename,
       _readBytes = readBytes ?? _defaultReadBytes;

  static const String defaultFileName = _defaultFileName;
  static const List<Duration> defaultRetryDelays = [
    Duration(milliseconds: 20),
    Duration(milliseconds: 40),
    Duration(milliseconds: 80),
    Duration(milliseconds: 120),
    Duration(milliseconds: 160),
  ];

  final String fileName;
  final PreferencesLog log;
  final List<Duration> retryDelays;
  final Future<Directory?> Function()? directoryProvider;
  final void Function(File source, String targetPath) _renameFile;
  final List<int> Function(File file) _readBytes;

  Directory? _cachedDirectory;
  Map<String, Object>? _cache;
  ({DateTime modified, int size})? _lastStat;
  Future<void> _queue = Future<void>.value();
  int _tmpSeq = 0;

  static void _defaultRename(File source, String targetPath) {
    source.renameSync(targetPath);
  }

  static List<int> _defaultReadBytes(File file) => file.readAsBytesSync();

  Future<T> _serialize<T>(Future<T> Function() action) {
    final next = _queue.then((_) => action());
    _queue = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }

  Future<Directory?> _resolveDirectory() async {
    final cached = _cachedDirectory;
    if (cached != null) return cached;
    final provider = directoryProvider;
    if (provider == null) return null;
    try {
      final dir = await provider();
      if (dir != null) _cachedDirectory = dir;
      return dir;
    } catch (_) {
      return null;
    }
  }

  File _mainFile(Directory dir) => File(_joinPath(dir.path, '$fileName.json'));

  File _backupFile(Directory dir) =>
      File(_joinPath(dir.path, '$fileName.json.bak'));

  File _corruptFile(Directory dir) =>
      File(_joinPath(dir.path, '$fileName.json.corrupt'));

  File _tempFile(Directory dir) =>
      File(_joinPath(dir.path, '$fileName.json.tmp.$pid.${++_tmpSeq}'));

  void _logIoFailure(String op, FileSystemException error, {int? attempt}) {
    final code = error.osError?.errorCode;
    log('prefs_write_failed', {
      'op': op,
      'reason': _classifyIoReason(error),
      'osErrorCode': ?code,
      'attempt': ?attempt,
    });
  }

  Future<List<int>> _readBytesWithRetry(File file) async {
    for (var attempt = 0; ; attempt++) {
      try {
        return _readBytes(file);
      } on FileSystemException catch (e) {
        if (attempt >= retryDelays.length || !_isRetryableIoError(e)) {
          rethrow;
        }
        await Future<void>.delayed(retryDelays[attempt]);
      }
    }
  }

  Future<int> _renameWithRetry(File source, String targetPath) async {
    for (var attempt = 0; ; attempt++) {
      try {
        _renameFile(source, targetPath);
        return attempt;
      } on FileSystemException catch (e) {
        if (attempt >= retryDelays.length || !_isRetryableIoError(e)) {
          rethrow;
        }
        await Future<void>.delayed(retryDelays[attempt]);
      }
    }
  }

  void _tryDelete(File file) {
    try {
      if (file.existsSync()) file.deleteSync();
    } on FileSystemException {
      // Best-effort cleanup of temporary files.
    }
  }

  Future<bool> _atomicReplaceFile(
    Directory dir,
    File target,
    List<int> payload, {
    required String opOnWrite,
    required String opOnRename,
  }) async {
    final tmp = _tempFile(dir);
    var renamed = false;
    try {
      for (var attempt = 0; ; attempt++) {
        try {
          tmp.writeAsBytesSync(payload, mode: FileMode.writeOnly, flush: true);
          break;
        } on FileSystemException catch (e) {
          if (attempt >= retryDelays.length || !_isRetryableIoError(e)) {
            _logIoFailure(opOnWrite, e, attempt: attempt);
            return false;
          }
          await Future<void>.delayed(retryDelays[attempt]);
        }
      }
      for (var attempt = 0; ; attempt++) {
        try {
          _renameFile(tmp, target.path);
          renamed = true;
          return true;
        } on FileSystemException catch (e) {
          if (attempt >= retryDelays.length || !_isRetryableIoError(e)) {
            _logIoFailure(opOnRename, e, attempt: attempt);
            return false;
          }
          await Future<void>.delayed(retryDelays[attempt]);
        }
      }
    } finally {
      if (!renamed) _tryDelete(tmp);
    }
  }

  Future<Map<String, Object>?> _tryReadValidBackup(File backupFile) async {
    if (_statFile(backupFile) == null) return null;
    try {
      final bytes = await _readBytesWithRetry(backupFile);
      return _parsePreferencesBytes(bytes).data;
    } on FileSystemException {
      return null;
    }
  }

  Future<bool> _ensureDirectory(Directory dir) async {
    try {
      if (!dir.existsSync()) {
        dir.createSync(recursive: true);
      }
      return true;
    } on FileSystemException catch (e) {
      _logIoFailure('dir', e);
      return false;
    }
  }

  Future<Map<String, Object>> _loadLocked() async {
    final dir = await _resolveDirectory();
    if (dir == null) {
      log('prefs_write_failed', {'op': 'dir', 'reason': 'no_dir'});
      return _cloneMap(_cache ?? const {});
    }

    final mainFile = _mainFile(dir);
    final backupFile = _backupFile(dir);
    final FileStat mainStat;
    try {
      mainStat = mainFile.statSync();
    } on FileSystemException catch (e) {
      _logIoFailure('read', e);
      return _cloneMap(_cache ?? const {});
    }

    if (mainStat.type == FileSystemEntityType.file) {
      final cached = _cache;
      final lastStat = _lastStat;
      if (cached != null &&
          lastStat != null &&
          mainStat.modified == lastStat.modified &&
          mainStat.size == lastStat.size &&
          DateTime.now().difference(mainStat.modified) > _racyStatWindow) {
        return _cloneMap(cached);
      }

      final List<int> bytes;
      try {
        bytes = await _readBytesWithRetry(mainFile);
      } on FileSystemException catch (e) {
        _logIoFailure('read', e);
        if (cached != null) return _cloneMap(cached);
        final fallback = await _tryReadValidBackup(backupFile);
        return fallback ?? <String, Object>{};
      }

      final parsed = _parsePreferencesBytes(bytes);
      if (parsed.data != null) {
        _cache = parsed.data;
        _lastStat = (modified: mainStat.modified, size: mainStat.size);
        return _cloneMap(parsed.data!);
      }

      // Main file exists but is corrupted. Prefer restoring from a valid `.bak`.
      final restored = await _tryReadValidBackup(backupFile);
      if (restored != null) {
        log('prefs_corrupt', {
          'reason': parsed.corruptReason!,
          'action': 'restored_backup',
          'bytes': bytes.length,
        });
        final payload = utf8.encode(jsonEncode(restored));
        final healed = await _atomicReplaceFile(
          dir,
          mainFile,
          payload,
          opOnWrite: 'write_tmp',
          opOnRename: 'rename',
        );
        _cache = _cloneMap(restored);
        _lastStat = healed ? _statFile(mainFile) : null;
        return _cloneMap(restored);
      }

      // No valid backup exists. Quarantine the corrupt original (without
      // clobbering an earlier `.corrupt` file) and reset to `{}`.
      final corruptFile = _corruptFile(dir);
      var quarantined = false;
      if (!corruptFile.existsSync()) {
        try {
          await _renameWithRetry(mainFile, corruptFile.path);
          quarantined = true;
        } on FileSystemException catch (e) {
          _logIoFailure('quarantine', e);
        }
      }
      log('prefs_corrupt', {
        'reason': parsed.corruptReason!,
        'action': quarantined ? 'quarantined' : 'reset',
        'bytes': bytes.length,
      });
      final emptyPayload = utf8.encode('{}');
      final healed = await _atomicReplaceFile(
        dir,
        mainFile,
        emptyPayload,
        opOnWrite: 'write_tmp',
        opOnRename: 'rename',
      );
      if (healed) {
        await _atomicReplaceFile(
          dir,
          backupFile,
          emptyPayload,
          opOnWrite: 'backup',
          opOnRename: 'backup',
        );
      }
      _cache = <String, Object>{};
      _lastStat = healed ? _statFile(mainFile) : null;
      return <String, Object>{};
    }

    if (mainStat.type == FileSystemEntityType.notFound) {
      // If main file disappeared while a valid `.bak` exists (e.g. crash or
      // external scanner interference), recover transparently from `.bak`.
      if (_statFile(backupFile) != null) {
        try {
          final bakBytes = await _readBytesWithRetry(backupFile);
          final parsedBak = _parsePreferencesBytes(bakBytes);
          if (parsedBak.data != null) {
            log('prefs_corrupt', {
              'reason': 'missing',
              'action': 'restored_backup',
              'bytes': 0,
            });
            final payload = utf8.encode(jsonEncode(parsedBak.data!));
            final healed = await _atomicReplaceFile(
              dir,
              mainFile,
              payload,
              opOnWrite: 'write_tmp',
              opOnRename: 'rename',
            );
            _cache = _cloneMap(parsedBak.data!);
            _lastStat = healed ? _statFile(mainFile) : null;
            return _cloneMap(parsedBak.data!);
          }
          log('prefs_corrupt', {
            'reason': parsedBak.corruptReason!,
            'action': 'reset',
            'bytes': bakBytes.length,
          });
          final emptyPayload = utf8.encode('{}');
          final healed = await _atomicReplaceFile(
            dir,
            mainFile,
            emptyPayload,
            opOnWrite: 'write_tmp',
            opOnRename: 'rename',
          );
          if (healed) {
            await _atomicReplaceFile(
              dir,
              backupFile,
              emptyPayload,
              opOnWrite: 'backup',
              opOnRename: 'backup',
            );
          }
          _cache = <String, Object>{};
          _lastStat = healed ? _statFile(mainFile) : null;
          return <String, Object>{};
        } on FileSystemException catch (e) {
          _logIoFailure('read', e);
        }
      }
      _cache = <String, Object>{};
      _lastStat = null;
      return <String, Object>{};
    }

    log('prefs_write_failed', {'op': 'read', 'reason': 'io'});
    return _cloneMap(_cache ?? const {});
  }

  Future<bool> _persistLocked(Map<String, Object> next) async {
    final List<int> payload;
    try {
      payload = utf8.encode(jsonEncode(next));
    } catch (_) {
      log('prefs_write_failed', {'op': 'write_tmp', 'reason': 'encode'});
      return false;
    }

    final dir = await _resolveDirectory();
    if (dir == null) {
      log('prefs_write_failed', {'op': 'dir', 'reason': 'no_dir'});
      return false;
    }
    if (!await _ensureDirectory(dir)) {
      return false;
    }

    final mainFile = _mainFile(dir);
    final backupFile = _backupFile(dir);

    // If upgrading from a version without `.bak`, snapshot the existing valid
    // main file to `.bak` before replacing `mainFile`.
    if (_statFile(backupFile) == null && _statFile(mainFile) != null) {
      try {
        final priorBytes = await _readBytesWithRetry(mainFile);
        if (_parsePreferencesBytes(priorBytes).data != null) {
          await _atomicReplaceFile(
            dir,
            backupFile,
            priorBytes,
            opOnWrite: 'backup',
            opOnRename: 'backup',
          );
        }
      } on FileSystemException {
        // Best-effort pre-seed; proceed with primary atomic write.
      }
    }

    final committed = await _atomicReplaceFile(
      dir,
      mainFile,
      payload,
      opOnWrite: 'write_tmp',
      opOnRename: 'rename',
    );
    if (!committed) {
      return false;
    }

    _cache = _cloneMap(next);
    _lastStat = _statFile(mainFile);

    // Mirror the committed state to `.bak` atomically so even the latest
    // committed settings survive external truncation of `mainFile`.
    await _atomicReplaceFile(
      dir,
      backupFile,
      payload,
      opOnWrite: 'backup',
      opOnRename: 'backup',
    );
    return true;
  }

  Future<Map<String, Object>> readAll() => _serialize(_loadLocked);

  Future<bool> setValue(String key, Object value) => _serialize(() async {
    final current = await _loadLocked();
    final next = _cloneMap(current);
    next[key] = _cloneValue(value);
    return _persistLocked(next);
  });

  Future<bool> remove(String key) => _serialize(() async {
    final current = await _loadLocked();
    final next = _cloneMap(current)..remove(key);
    return _persistLocked(next);
  });

  Future<bool> removeWhere(bool Function(String key, Object value) test) =>
      _serialize(() async {
        final current = await _loadLocked();
        final next = _cloneMap(current)..removeWhere(test);
        return _persistLocked(next);
      });
}

/// Atomic, self-healing `SharedPreferencesStorePlatform` implementation for
/// Windows (`shared_preferences.json`).
class ResilientFilePreferencesStore extends SharedPreferencesStorePlatform {
  ResilientFilePreferencesStore({
    ResilientJsonPreferencesStorage? storage,
    Directory? directory,
    Future<Directory?> Function()? directoryProvider,
    String fileName = _defaultFileName,
    PreferencesLog log = AppLogger.log,
    List<Duration> retryDelays =
        ResilientJsonPreferencesStorage.defaultRetryDelays,
    @visibleForTesting
    void Function(File source, String targetPath)? renameFile,
    @visibleForTesting List<int> Function(File file)? readBytes,
  }) : storage =
           storage ??
           ResilientJsonPreferencesStorage(
             directory: directory,
             directoryProvider:
                 directoryProvider ??
                 (directory == null
                     ? defaultWindowsPreferencesDirectory
                     : null),
             fileName: fileName,
             log: log,
             retryDelays: retryDelays,
             renameFile: renameFile,
             readBytes: readBytes,
           );

  final ResilientJsonPreferencesStorage storage;

  @override
  Future<bool> clear() => clearWithParameters(
    ClearParameters(filter: PreferencesFilter(prefix: _defaultPrefix)),
  );

  @override
  Future<bool> clearWithPrefix(String prefix) => clearWithParameters(
    ClearParameters(filter: PreferencesFilter(prefix: prefix)),
  );

  @override
  Future<bool> clearWithParameters(ClearParameters parameters) {
    final filter = parameters.filter;
    return storage.removeWhere(
      (key, _) =>
          key.startsWith(filter.prefix) &&
          (filter.allowList == null || filter.allowList!.contains(key)),
    );
  }

  @override
  Future<Map<String, Object>> getAll() => getAllWithParameters(
    GetAllParameters(filter: PreferencesFilter(prefix: _defaultPrefix)),
  );

  @override
  Future<Map<String, Object>> getAllWithPrefix(String prefix) =>
      getAllWithParameters(
        GetAllParameters(filter: PreferencesFilter(prefix: prefix)),
      );

  @override
  Future<Map<String, Object>> getAllWithParameters(
    GetAllParameters parameters,
  ) async {
    final filter = parameters.filter;
    final all = await storage.readAll();
    all.removeWhere(
      (key, _) =>
          !(key.startsWith(filter.prefix) &&
              (filter.allowList?.contains(key) ?? true)),
    );
    return all;
  }

  @override
  Future<bool> remove(String key) => storage.remove(key);

  @override
  Future<bool> setValue(String valueType, String key, Object value) {
    final normalized = valueType == 'StringList' && value is List
        ? List<String>.from(value)
        : value;
    return storage.setValue(key, normalized);
  }
}

/// Atomic, self-healing `SharedPreferencesAsyncPlatform` implementation sharing
/// the same serialized [ResilientJsonPreferencesStorage] so `SharedPreferences`
/// and `SharedPreferencesAsync` never overwrite each other's keys on Windows.
base class ResilientFilePreferencesAsyncStore
    extends SharedPreferencesAsyncPlatform {
  ResilientFilePreferencesAsyncStore({
    ResilientJsonPreferencesStorage? storage,
    Directory? directory,
    Future<Directory?> Function()? directoryProvider,
    String fileName = _defaultFileName,
    PreferencesLog log = AppLogger.log,
    List<Duration> retryDelays =
        ResilientJsonPreferencesStorage.defaultRetryDelays,
    @visibleForTesting
    void Function(File source, String targetPath)? renameFile,
    @visibleForTesting List<int> Function(File file)? readBytes,
  }) : storage =
           storage ??
           ResilientJsonPreferencesStorage(
             directory: directory,
             directoryProvider:
                 directoryProvider ??
                 (directory == null
                     ? defaultWindowsPreferencesDirectory
                     : null),
             fileName: fileName,
             log: log,
             retryDelays: retryDelays,
             renameFile: renameFile,
             readBytes: readBytes,
           );

  final ResilientJsonPreferencesStorage storage;

  Future<Map<String, Object>> _readFiltered(Set<String>? allowList) async {
    final all = await storage.readAll();
    if (allowList != null) {
      all.removeWhere((key, _) => !allowList.contains(key));
    }
    return all;
  }

  Future<void> _writeValue(String key, Object value) async {
    final ok = await storage.setValue(key, value);
    if (!ok) {
      throw PlatformException(
        code: 'prefs_write_failed',
        message: 'Failed to persist preferences',
      );
    }
  }

  @override
  Future<Set<String>> getKeys(
    GetPreferencesParameters parameters,
    SharedPreferencesOptions options,
  ) async => (await _readFiltered(parameters.filter.allowList)).keys.toSet();

  @override
  Future<Map<String, Object>> getPreferences(
    GetPreferencesParameters parameters,
    SharedPreferencesOptions options,
  ) => _readFiltered(parameters.filter.allowList);

  @override
  Future<String?> getString(
    String key,
    SharedPreferencesOptions options,
  ) async => (await _readFiltered({key}))[key] as String?;

  @override
  Future<bool?> getBool(String key, SharedPreferencesOptions options) async =>
      (await _readFiltered({key}))[key] as bool?;

  @override
  Future<double?> getDouble(
    String key,
    SharedPreferencesOptions options,
  ) async => (await _readFiltered({key}))[key] as double?;

  @override
  Future<int?> getInt(String key, SharedPreferencesOptions options) async =>
      (await _readFiltered({key}))[key] as int?;

  @override
  Future<List<String>?> getStringList(
    String key,
    SharedPreferencesOptions options,
  ) async => ((await _readFiltered({key}))[key] as List<Object?>?)
      ?.cast<String>()
      .toList();

  @override
  Future<void> setString(
    String key,
    String value,
    SharedPreferencesOptions options,
  ) => _writeValue(key, value);

  @override
  Future<void> setBool(
    String key,
    bool value,
    SharedPreferencesOptions options,
  ) => _writeValue(key, value);

  @override
  Future<void> setDouble(
    String key,
    double value,
    SharedPreferencesOptions options,
  ) => _writeValue(key, value);

  @override
  Future<void> setInt(
    String key,
    int value,
    SharedPreferencesOptions options,
  ) => _writeValue(key, value);

  @override
  Future<void> setStringList(
    String key,
    List<String> value,
    SharedPreferencesOptions options,
  ) => _writeValue(key, List<String>.from(value));

  @override
  Future<void> clear(
    ClearPreferencesParameters parameters,
    SharedPreferencesOptions options,
  ) async {
    final allowList = parameters.filter.allowList;
    final ok = await storage.removeWhere(
      (key, _) => allowList == null || allowList.contains(key),
    );
    if (!ok) {
      throw PlatformException(
        code: 'prefs_write_failed',
        message: 'Failed to clear preferences',
      );
    }
  }
}
