// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:openremote_app/strings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openremote_app/main.dart';
import 'package:openremote_app/pages/login.dart';
import 'package:openremote_client/openremote_client.dart';
import 'package:openremote_app/pages/settings.dart';
import 'package:openremote_app/state.dart';
import 'package:openremote_ui/openremote_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> _openSettings(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(const OpenRemoteApp());
  await tester.pumpAndSettle();
  await tester.tap(find.text('我的'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('设置'));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AppState.demoMode = true;
  });

  testWidgets('narrow profile keeps the server label readable and edits the full URL', (tester) async {
    tester.view.physicalSize = const Size(300, 660);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const OpenRemoteApp());
    await tester.pumpAndSettle();
    final state = AppScope.of(tester.element(find.byType(Scaffold).first));
    const full = 'https://remote.healwrap.example.com:8443';
    const display = 'remote.healwrap.example.com:8443';
    await state.setServer(full, save: false);
    await tester.tap(find.text('我的'));
    await tester.pumpAndSettle();
    final title = find.text('服务器');
    final value = find.text(display);
    expect(value, findsOneWidget);
    expect(tester.getSize(title).height, tester.getSize(find.text('设置')).height);
    expect(tester.getRect(value).left - tester.getRect(title).right, closeTo(ORSpace.md, 0.1));
    expect(tester.widget<Text>(value).textAlign, TextAlign.end);
    expect(tester.widget<Text>(value).semanticsLabel, full);
    expect(tester.widget<Text>(value).maxLines, 1);
    expect(tester.widget<Text>(value).overflow, TextOverflow.ellipsis);
    expect(state.server, full);
    expect(state.client.server.toString(), full);
    await tester.tap(title);
    await tester.pumpAndSettle();
    expect(tester.widget<EditableText>(find.byType(EditableText)).controller.text, full);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    const local = 'http://192.168.1.10:8080';
    await state.setServer(local, save: false);
    await tester.pumpAndSettle();
    expect(find.text(local), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('phone settings cover the account tab and update appearance', (
    tester,
  ) async {
    await _openSettings(tester, const Size(390, 844));
    final page = find.byType(SettingsPage);
    final state = AppScope.of(tester.element(page));
    expect(find.byType(ORTabBar), findsNothing);
    expect(find.text('中文'), findsOneWidget);

    await tester.tap(find.text('外观模式'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('深色'));
    await tester.pumpAndSettle();
    expect(Theme.of(tester.element(page)).brightness, Brightness.dark);

    await tester.tap(find.text('主题色'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('紫色'));
    await tester.pumpAndSettle();
    expect(state.appearance.accent, ORAccent.purple);
    expect(find.text('紫色'), findsOneWidget);

    final preferRelay = find.widgetWithText(SwitchListTile, '仅使用中转线路');
    expect(
      find.textContaining('仅通过服务器中继连接'),
      findsOneWidget,
    );
    expect(tester.widget<SwitchListTile>(preferRelay).value, false);
    await tester.tap(find.text('仅使用中转线路'));
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(preferRelay).value, true);
    expect(state.preferRelay, true);

    await tester.tap(find.text('语言'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('English'));
    await tester.pumpAndSettle();
    expect(find.text('Settings'), findsOneWidget);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(page, findsNothing);
    expect(find.byType(ORTabBar), findsOneWidget);

    await tester.tap(find.byType(ORProfileHeader));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sign out'));
    await tester.pumpAndSettle();
    expect(state.loggedIn, false);
    expect(find.text('Sign out'), findsNothing);
    expect(find.text('Sign in'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'server route validates, saves explicitly and cancels without edits',
    (tester) async {
      await _openSettings(tester, const Size(390, 844));
      var saved = '';
      void open() {
        showServerAddressPrompt(
          tester.element(find.byType(SettingsPage)),
          initialServer: 'https://old.example.org',
          loggedIn: true,
          onCheck: (_) async =>
              throw const ORClientFailure(ORClientFailure.invalidServer),
          onSave: (address) async {
            saved = address;
          },
        );
      }

      open();
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'bad');
      await tester.tap(find.text('检测'));
      await tester.pumpAndSettle();
      expect(
        find.text(S.of(tester.element(find.byType(ORTopBar))).invalidServer),
        findsOneWidget,
      );
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(saved, isEmpty);
      open();
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'https://new.example.org');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(saved, 'https://new.example.org');
      expect(find.byType(SettingsPage), findsOneWidget);
    },
  );

  testWidgets('small phone wraps a long server address and scrolls choices', (
    tester,
  ) async {
    const address =
        'https://a-long-remote-access-hostname.a-long-company-name.example.com:18443';
    SharedPreferences.setMockInitialValues({'connection.server': address});
    tester.platformDispatcher.textScaleFactorTestValue = 1.4;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await _openSettings(tester, const Size(320, 568));

    final host = find.text(address);
    final server = find.text('服务器');
    await tester.ensureVisible(server);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(host).dx, tester.getTopLeft(server).dx);
    expect(
      tester.getTopLeft(host).dy,
      greaterThan(tester.getTopLeft(server).dy),
    );
    await tester.tap(server);
    await tester.pumpAndSettle();
    expect(find.text('服务器地址'), findsOneWidget);
    expect(find.byType(ORDialog), findsNothing);
    expect(find.byType(ORTopBar), findsOneWidget);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();

    tester.view.physicalSize = const Size(568, 320);
    await tester.pumpAndSettle();
    await tester.drag(
      find.descendant(
        of: find.byType(SettingsPage),
        matching: find.byType(ListView),
      ),
      const Offset(0, 500),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('主题色'));
    await tester.pumpAndSettle();
    final teal = find.text('青色');
    await tester.ensureVisible(teal);
    await tester.pumpAndSettle();
    await tester.tap(teal);
    await tester.pumpAndSettle();
    expect(find.text('青色'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('iOS glass settings uses native ORSwitch for preferRelay', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final messenger = tester.binding.defaultBinaryMessenger;
    final createdTypes = <String>[];
    final createdSwitchIds = <int>{};
    final disposedSwitchIds = <int>[];
    messenger.setMockMethodCallHandler(SystemChannels.platform_views, (
      call,
    ) async {
      if (call.method == 'create') {
        final args = call.arguments as Map;
        final type = args['viewType'] as String;
        createdTypes.add(type);
        if (type == 'openremote_native/switch') {
          createdSwitchIds.add(args['id'] as int);
        }
      } else if (call.method == 'dispose') {
        final id = call.arguments as int;
        if (createdSwitchIds.contains(id)) {
          disposedSwitchIds.add(id);
        }
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(
        SystemChannels.platform_views,
        null,
      ),
    );

    await tester.pumpWidget(const ORGlassBarScope(child: OpenRemoteApp()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('我的'));
    await tester.pumpAndSettle();
    createdSwitchIds.clear();
    disposedSwitchIds.clear();
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();

    final page = find.byType(SettingsPage);
    final state = AppScope.of(tester.element(page));
    expect(find.byType(SwitchListTile), findsNothing);
    expect(createdTypes, contains('openremote_native/switch'));
    expect(disposedSwitchIds, isEmpty);
    final preferRelayRow = find.widgetWithText(ORListRow, '仅使用中转线路');
    expect(
      find.descendant(
        of: preferRelayRow,
        matching: find.textContaining('仅通过服务器中继连接'),
      ),
      findsOneWidget,
    );
    final preferRelayView = find.descendant(
      of: preferRelayRow,
      matching: find.byType(UiKitView),
    );
    expect(preferRelayView, findsOneWidget);
    RenderUiKitView? preferRelayRender;
    void findUiKitView(RenderObject object) {
      if (object is RenderUiKitView) {
        preferRelayRender = object;
        return;
      }
      object.visitChildren(findUiKitView);
    }
    tester.element(preferRelayView).renderObject?.visitChildren(findUiKitView);
    final switchId = preferRelayRender!.viewController.id;
    expect(createdSwitchIds, contains(switchId));
    expect(state.preferRelay, isFalse);

    await tester.tap(find.text('仅使用中转线路'));
    await tester.pumpAndSettle();
    expect(state.preferRelay, isTrue);

    await messenger.handlePlatformMessage(
      'openremote_native/switch/$switchId',
      const StandardMethodCodec().encodeMethodCall(
        const MethodCall('changed', false),
      ),
      null,
    );
    await tester.pumpAndSettle();
    expect(state.preferRelay, isFalse);
  });

  testWidgets('phone export-logs row matches the other settings rows', (tester) async {
    await _openSettings(tester, const Size(390, 844));
    final title = find.text('导出诊断日志');
    await tester.scrollUntilVisible(
      title,
      200,
      scrollable: find
          .descendant(of: find.byType(SettingsPage), matching: find.byType(Scrollable))
          .first,
    );
    await tester.pumpAndSettle();
    ORListRow row(String text) => tester.widget<ORListRow>(
      find.ancestor(of: find.text(text), matching: find.byType(ORListRow)),
    );
    expect(row('导出诊断日志').icon, isNotNull);
    expect(row('导出诊断日志').showChevron, isTrue);
    expect(row('导出诊断日志').trailing, isNull);
    expect(row('导出诊断日志').subtitle, isNull);
    expect(row('键盘').subtitle, isNull);
    // Icon and text columns line up with the row above.
    expect(tester.getTopLeft(title).dx, tester.getTopLeft(find.text('服务器')).dx);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}
