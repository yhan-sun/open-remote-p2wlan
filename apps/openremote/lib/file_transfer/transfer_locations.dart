// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

bool get desktopReceivePicker => !kIsWeb && const {
  TargetPlatform.macOS, TargetPlatform.windows, TargetPlatform.linux,
}.contains(defaultTargetPlatform);

/// Where this computer saves files it receives ("文件接收位置").
///
/// The transfer window opens its local pane here, and incoming files with no
/// explicit destination land here.
abstract final class TransferLocations {
  static const _key = 'file_receive_folder';

  /// Notifies the settings page and open transfer windows in this engine.
  static final changes = ValueNotifier<String?>(null);

  static String get _home => kIsWeb
      ? ''
      : (Platform.environment[Platform.isWindows ? 'USERPROFILE' : 'HOME'] ?? '');

  static String get defaultFolder {
    if (kIsWeb) return '';
    final home = _home;
    if (home.isEmpty) return '';
    final separator = Platform.pathSeparator;
    return '$home${separator}Downloads${separator}OpenRemote';
  }

  static Future<String> receiveFolder() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      // The picker can run in a separate file-transfer engine.
      await prefs.reload();
      final saved = prefs.getString(_key);
      if (saved != null && saved.isNotEmpty) return saved;
    } catch (_) {
      // Fall back to the default when preferences are unavailable.
    }
    return defaultFolder;
  }

  static Future<void> setReceiveFolder(String path) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, path);
    changes.value = path;
  }

  /// The receive folder, created when missing; null if it cannot be used.
  static Future<String?> ensureReceiveFolder() async {
    if (kIsWeb) return null;
    final folder = await receiveFolder();
    if (folder.isEmpty) return null;
    try {
      await Directory(folder).create(recursive: true);
      return folder;
    } on FileSystemException {
      return null;
    }
  }

  /// Shortens the home folder to "~" for display.
  static String display(String path) {
    final home = _home;
    if (home.isEmpty || !path.startsWith(home)) return path;
    final rest = path.substring(home.length);
    if (rest.isNotEmpty && rest[0] != '/' && rest[0] != r'\') return path;
    return '~$rest';
  }
}
