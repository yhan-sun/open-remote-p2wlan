// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'dart:convert';

import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openremote_app/dialogs/update_about_dialogs.dart';
import 'package:openremote_app/main.dart';
import 'package:openremote_app/session_window.dart';
import 'package:openremote_app/state.dart';
import 'package:openremote_app/utility_windows.dart';
import 'package:openremote_ui/openremote_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _multiWindowChannel = MethodChannel('mixin.one/desktop_multi_window');
const _macAppChannel = MethodChannel('openremote/macos_app');
const _nativeChannel = MethodChannel('openremote_native');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('settings and about are no longer standalone utility window types while notifications, session, files and terminal remain supported', () {
    expect(utilityWindowType(jsonEncode({'type': 'settings'})), isNull);
    expect(utilityWindowType(jsonEncode({'type': 'about'})), isNull);
    expect(
      utilityWindowType(jsonEncode({'type': 'notifications'})),
      'notifications',
    );
    expect(isUtilityWindow(jsonEncode({'type': 'settings'})), isFalse);
    expect(isUtilityWindow(jsonEncode({'type': 'about'})), isFalse);
    expect(
      isNotificationsWindow(jsonEncode({'type': 'notifications'})),
      isTrue,
    );

    expect(
      sessionWindowArguments([
        'multi_window',
        '3',
        jsonEncode({'type': 'settings'}),
      ]),
      isNull,
    );
    expect(
      sessionWindowArguments([
        'multi_window',
        '4',
        jsonEncode({'type': 'about'}),
      ]),
      isNull,
    );
    expect(
      sessionWindowArguments([
        'multi_window',
        '5',
        jsonEncode({'type': 'notifications'}),
      ]),
      isNotNull,
    );
    expect(
      sessionWindowArguments([
        'multi_window',
        '6',
        jsonEncode({'type': 'session', 'device': 'd1'}),
      ]),
      isNotNull,
    );
    expect(
      sessionWindowArguments([
        'multi_window',
        '7',
        jsonEncode({'type': 'terminal', 'device': 'd1'}),
      ]),
      isNotNull,
    );
    expect(
      sessionWindowArguments([
        'multi_window',
        '8',
        jsonEncode({'type': 'files', 'device': 'd1'}),
      ]),
      isNotNull,
    );
  });

  for (final platform in const [TargetPlatform.macOS, TargetPlatform.windows]) {
    testWidgets(
      'opening Settings and About from app menu on $platform uses inline ORDialog and creates no new window',
      (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        SharedPreferences.setMockInitialValues({});
        AppState.demoMode = true;
        addTearDown(() => AppState.demoMode = false);

        final messenger = tester.binding.defaultBinaryMessenger;
        final multiWindowCalls = <String>[];
        messenger.setMockMethodCallHandler(_multiWindowChannel, (call) async {
          multiWindowCalls.add(call.method);
          return null;
        });
        addTearDown(
          () => messenger.setMockMethodCallHandler(_multiWindowChannel, null),
        );

        if (platform == TargetPlatform.macOS) {
          messenger.setMockMethodCallHandler(_macAppChannel, (call) async {
            if (call.method == 'preferences') {
              return {
                'closeAction': 'hide',
                'wakeMode': 'system',
                'loginStatus': 'disabled',
                'awdlHelper': 'ready',
              };
            }
            return null;
          });
          addTearDown(
            () => messenger.setMockMethodCallHandler(_macAppChannel, null),
          );
        }

        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(const OpenRemoteApp());
        await tester.pumpAndSettle();

        expect(find.textContaining('Powered by OpenRemote'), findsNothing);

        // Open Settings via top-right app menu.
        await tester.tap(find.byTooltip('菜单'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('设置'));
        await tester.pumpAndSettle();

        expect(find.byType(ORDialog), findsOneWidget);
        expect(find.text('通用'), findsOneWidget);
        expect(find.text('安全'), findsOneWidget);
        expect(find.text('键盘'), findsOneWidget);
        expect(find.text('网络'), findsOneWidget);
        expect(find.text('外观'), findsOneWidget);
        expect(multiWindowCalls, isEmpty);

        // Inline settings directly mutate AppState (network + appearance).
        final state = AppScope.of(tester.element(find.byType(ORSidebar)));
        await tester.tap(find.text('网络'));
        await tester.pumpAndSettle();
        expect(find.text('服务器'), findsOneWidget);
        expect(find.text('仅使用中转线路'), findsOneWidget);
        expect(find.textContaining('仅通过服务器中继连接'), findsOneWidget);
        expect(state.preferRelay, isFalse);
        await tester.tap(find.byType(ORSwitch).last);
        await tester.pumpAndSettle();
        expect(state.preferRelay, isTrue);

        await tester.tap(find.text('外观'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('深色'));
        await tester.pumpAndSettle();
        expect(state.appearance.themeMode, ThemeMode.dark);

        // Close Settings dialog.
        await tester.tap(find.byTooltip('完成'));
        await tester.pumpAndSettle();
        expect(find.byType(ORDialog), findsNothing);

        // Open About via top-right app menu.
        multiWindowCalls.clear();
        await tester.tap(find.byTooltip('菜单'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('关于'));
        await tester.pumpAndSettle();

        expect(find.byType(ORDialog), findsOneWidget);
        expect(find.text('开源远控'), findsAtLeastNWidgets(1));
        expect(find.text('官网'), findsOneWidget);
        expect(find.text('GitHub'), findsOneWidget);
        expect(find.text('Powered by OpenRemote'), findsOneWidget);
        for (final label in ['官网', 'GitHub', '开源许可与署名']) {
          expect(find.widgetWithText(ORButton, label), findsOneWidget);
        }
        expect(find.text('https://github.com/pepedd864/open-remote'), findsNothing);
        expect(find.text('Copyright (c) 2026 pepedd864'), findsOneWidget);
        expect(multiWindowCalls, isEmpty);

        // Close About dialog.
        await tester.tap(find.byTooltip('返回'));
        await tester.pumpAndSettle();
        expect(find.byType(ORDialog), findsNothing);
      },
    );
  }

  for (final platform in const [TargetPlatform.macOS, TargetPlatform.windows]) {
    testWidgets(
      'keyboard shortcut opens inline Settings dialog without duplicating on $platform',
      (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        SharedPreferences.setMockInitialValues({});
        AppState.demoMode = true;
        addTearDown(() => AppState.demoMode = false);

        final messenger = tester.binding.defaultBinaryMessenger;
        final multiWindowCalls = <String>[];
        messenger.setMockMethodCallHandler(_multiWindowChannel, (call) async {
          multiWindowCalls.add(call.method);
          return null;
        });
        addTearDown(
          () => messenger.setMockMethodCallHandler(_multiWindowChannel, null),
        );
        if (platform == TargetPlatform.macOS) {
          messenger.setMockMethodCallHandler(_macAppChannel, (_) async => null);
          addTearDown(
            () => messenger.setMockMethodCallHandler(_macAppChannel, null),
          );
        }

        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(const OpenRemoteApp());
        await tester.pumpAndSettle();

        final mod = platform == TargetPlatform.macOS
            ? LogicalKeyboardKey.metaLeft
            : LogicalKeyboardKey.controlLeft;
        await tester.sendKeyDownEvent(mod);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.comma);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.comma);
        await tester.sendKeyUpEvent(mod);
        await tester.pumpAndSettle();

        expect(find.byType(ORDialog), findsOneWidget);
        expect(find.text('设置'), findsOneWidget);
        expect(multiWindowCalls, isEmpty);

        // Pressing again while already open does not stack another dialog.
        await tester.sendKeyDownEvent(mod);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.comma);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.comma);
        await tester.sendKeyUpEvent(mod);
        await tester.pumpAndSettle();

        expect(find.byType(ORDialog), findsOneWidget);
        await tester.tap(find.byTooltip('完成'));
        await tester.pumpAndSettle();
        expect(find.byType(ORDialog), findsNothing);
      },
    );
  }

  testWidgets(
    'macOS menu/tray callbacks restore main window and open inline Settings and About',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      SharedPreferences.setMockInitialValues({});
      AppState.demoMode = true;
      addTearDown(() => AppState.demoMode = false);

      final messenger = tester.binding.defaultBinaryMessenger;
      final macCalls = <String>[];
      final multiWindowCalls = <String>[];
      messenger.setMockMethodCallHandler(_multiWindowChannel, (call) async {
        multiWindowCalls.add(call.method);
        return null;
      });
      messenger.setMockMethodCallHandler(_macAppChannel, (call) async {
        macCalls.add(call.method);
        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(_multiWindowChannel, null);
        messenger.setMockMethodCallHandler(_macAppChannel, null);
      });

      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(const OpenRemoteApp());
      await tester.pumpAndSettle();

      Future<void> sendNative(String method) async {
        final data = const StandardMethodCodec().encodeMethodCall(
          MethodCall(method),
        );
        await messenger.handlePlatformMessage(
          _macAppChannel.name,
          data,
          (_) {},
        );
      }

      await sendNative('openSettings');
      await tester.pumpAndSettle();
      expect(macCalls, contains('showMainWindow'));
      expect(find.byType(ORDialog), findsOneWidget);
      expect(find.text('设置'), findsOneWidget);
      expect(multiWindowCalls, isEmpty);

      await tester.tap(find.byTooltip('完成'));
      await tester.pumpAndSettle();

      macCalls.clear();
      await sendNative('openAbout');
      await tester.pumpAndSettle();
      expect(macCalls, contains('showMainWindow'));
      expect(find.byType(ORDialog), findsOneWidget);
      expect(find.text('Copyright (c) 2026 pepedd864'), findsOneWidget);
      expect(multiWindowCalls, isEmpty);

      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'Windows tray callbacks show main window and open inline Settings and About',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      SharedPreferences.setMockInitialValues({});
      AppState.demoMode = true;
      addTearDown(() => AppState.demoMode = false);

      final messenger = tester.binding.defaultBinaryMessenger;
      final nativeCalls = <String>[];
      final multiWindowCalls = <String>[];
      messenger.setMockMethodCallHandler(_multiWindowChannel, (call) async {
        multiWindowCalls.add(call.method);
        return null;
      });
      messenger.setMockMethodCallHandler(_nativeChannel, (call) async {
        nativeCalls.add(call.method);
        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(_multiWindowChannel, null);
        messenger.setMockMethodCallHandler(_nativeChannel, null);
      });

      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(const OpenRemoteApp());
      await tester.pumpAndSettle();

      Future<void> sendTray(String action) async {
        final data = const StandardMethodCodec().encodeMethodCall(
          MethodCall('trayAction', action),
        );
        await messenger.handlePlatformMessage(
          _nativeChannel.name,
          data,
          (_) {},
        );
      }

      await sendTray('openSettings');
      await tester.pumpAndSettle();
      expect(nativeCalls, contains('showWindow'));
      expect(find.byType(ORDialog), findsOneWidget);
      expect(find.text('设置'), findsOneWidget);
      expect(multiWindowCalls, isEmpty);

      await tester.tap(find.byTooltip('完成'));
      await tester.pumpAndSettle();

      nativeCalls.clear();
      await sendTray('openAbout');
      await tester.pumpAndSettle();
      expect(nativeCalls, contains('showWindow'));
      expect(find.byType(ORDialog), findsOneWidget);
      expect(find.text('Copyright (c) 2026 pepedd864'), findsOneWidget);
      expect(multiWindowCalls, isEmpty);

      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();
    },
  );

  testWidgets('redesigned update dialog renders header, notes, and actions', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(960, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh'),
        supportedLocales: const [Locale('zh'), Locale('en')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        theme: ORTheme.build(brightness: Brightness.light),
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => showUpdateDialog(context),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('稍后再说'), findsOneWidget);
    expect(find.text('重启更新'), findsOneWidget);
  });
}
