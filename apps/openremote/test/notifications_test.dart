// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'dart:convert';

import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openremote_app/main.dart';
import 'package:openremote_app/notifications_window.dart';
import 'package:openremote_app/session_window.dart';
import 'package:openremote_app/shell.dart';
import 'package:openremote_app/state.dart';
import 'package:openremote_client/openremote_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('message center lists notifications, opens detail with link, and marks read', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final token = 'a' * 64;
    final expires = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600;
    SharedPreferences.setMockInitialValues({
      'connection.server': 'http://127.0.0.1:8080',
      'connection.session': jsonEncode({
        'server': 'http://127.0.0.1:8080',
        'user': 'alice@example.com',
        'token': token,
        'expires': expires,
      }),
    });
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final client = OpenRemoteClient(
      httpClient: MockClient((request) async {
        switch (request.url.path) {
          case '/api/account/notifications':
            return http.Response(
              jsonEncode([
                {
                  'id': '0123456789abcdef',
                  'category': 'update',
                  'title': '服务器维护通知',
                  'body': '今晚 23:00 升级维护，详见 https://example.com/notes',
                  'url': 'https://example.com/notes',
                  'linkLabel': '查看升级说明',
                  'createdAt': 1765000000,
                },
                {
                  'id': 'fedcba9876543210',
                  'category': 'notice',
                  'title': '欢迎使用 OpenRemote',
                  'body': '这是一条普通公告消息。',
                  'createdAt': 1764900000,
                },
              ]),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          case '/api/account/devices':
            return http.Response('[]', 200);
          case '/api/account':
            return http.Response(
              jsonEncode({
                'user': 'alice@example.com',
                'devices': 1,
                'deviceLimit': 8,
              }),
              200,
            );
          default:
            return http.Response('{}', 404);
        }
      }),
    );

    await tester.pumpWidget(OpenRemoteApp(client: client));
    await tester.pumpAndSettle();

    final state = AppScope.of(tester.element(find.byType(AppShell)));
    await tester.runAsync(() => state.refreshNotifications());
    await tester.pumpAndSettle();
    expect(state.notifications, hasLength(2));
    expect(state.unreadNotificationCount, 2);

    // Open full-window Message Center from the bell icon.
    await tester.tap(find.byTooltip('通知'));
    await tester.pumpAndSettle();

    expect(find.text('消息中心'), findsOneWidget);
    expect(find.text('一键已读'), findsOneWidget);
    expect(find.text('服务器维护通知'), findsOneWidget);
    expect(find.text('欢迎使用 OpenRemote'), findsOneWidget);
    // Opening the list alone does NOT mark items read.
    expect(state.unreadNotificationCount, 2);

    // Open first notification detail -> marks only that item read.
    await tester.tap(find.text('服务器维护通知'));
    await tester.pumpAndSettle();
    expect(state.unreadNotificationCount, 1);
    expect(find.text('查看升级说明'), findsWidgets);
    expect(find.text('https://example.com/notes'), findsOneWidget);

    // Navigate back to list and tap "一键已读".
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(find.text('消息中心'), findsOneWidget);
    await tester.tap(find.text('一键已读'));
    await tester.pumpAndSettle();
    expect(state.unreadNotificationCount, 0);

    // Exit Message Center back to main screen and verify menu & about dialog.
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('菜单'));
    await tester.pumpAndSettle();
    expect(find.text('锁定'), findsNothing);
    expect(find.text('帮助'), findsNothing);
    expect(find.text('关于'), findsOneWidget);

    await tester.tap(find.text('关于'));
    await tester.pumpAndSettle();
    expect(find.text('官网'), findsOneWidget);
    expect(find.text('GitHub'), findsOneWidget);
    expect(find.text('服务条款'), findsNothing);
    expect(find.text('隐私政策'), findsNothing);
    expect(find.text('开源许可'), findsNothing);

    // Drain restore()'s 2s deviceDetails/softwareReport timeout timers.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('standalone notifications window renders list, detail, and read state', (
    tester,
  ) async {
    final rawArgs = jsonEncode({
      'type': 'notifications',
      'mode': 'light',
      'lang': 'zh',
      'accent': 'blue',
      'loggedIn': true,
      'readIds': const <String>[],
      'notifications': [
        {
          'id': 'n1',
          'category': 'notice',
          'title': '独立窗口公告',
          'body': '点击底部卡片即可跳转网页。',
          'url': 'https://example.com/notice',
          'linkLabel': '查看详情',
          'createdAt': 1765000000,
        },
        {
          'id': 'n2',
          'category': 'event',
          'title': '第二条活动消息',
          'body': '活动进行中。',
          'createdAt': 1764900000,
        },
      ],
    });
    expect(isNotificationsWindow(rawArgs), isTrue);
    final decoded = sessionWindowArguments(['multi_window', '2', rawArgs]);
    expect(decoded, isNotNull);
    expect(decoded!['type'], 'notifications');

    tester.view.physicalSize = const Size(720, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(SessionWindowApp(arguments: decoded));
    await tester.pumpAndSettle();

    expect(find.text('消息中心'), findsOneWidget);
    expect(find.text('一键已读'), findsOneWidget);
    expect(find.text('独立窗口公告'), findsOneWidget);
    // In standalone window list view, the back icon is muted (no tooltip button).
    expect(find.byTooltip('返回'), findsNothing);

    await tester.tap(find.text('独立窗口公告'));
    await tester.pumpAndSettle();
    expect(find.text('查看详情'), findsWidgets);
    expect(find.byTooltip('返回'), findsOneWidget);

    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(find.text('消息中心'), findsOneWidget);

    await tester.tap(find.text('一键已读'));
    await tester.pumpAndSettle();
  });

  testWidgets('notification detail renders Markdown including tables and lists', (
    tester,
  ) async {
    const body = '''
## 维护安排
请提前保存会话，详见 [内网状态页](http://192.168.1.2/status) 与 **重要提示**。

| 节点 | 时间 | 状态 |
| --- | :---: | ---: |
| 华东 | 23:00 | `维护中` |
| 华南 | 23:30 | 正常 |

- 维护耗时约 5 分钟
- 如有疑问访问 https://example.com/help
''';
    final rawArgs = jsonEncode({
      'type': 'notifications',
      'mode': 'light',
      'lang': 'zh',
      'accent': 'blue',
      'loggedIn': true,
      'readIds': const <String>[],
      'notifications': [
        {
          'id': 'md1',
          'category': 'maintenance',
          'title': 'Markdown 维护公告',
          'body': body,
          'createdAt': 1765000000,
        },
      ],
    });
    final decoded = sessionWindowArguments(['multi_window', '3', rawArgs])!;

    tester.view.physicalSize = const Size(760, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(SessionWindowApp(arguments: decoded));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Markdown 维护公告'));
    await tester.pumpAndSettle();

    expect(find.text('维护安排'), findsOneWidget);
    expect(find.byType(Table), findsOneWidget);
    expect(find.text('节点'), findsOneWidget);
    expect(find.text('华东'), findsOneWidget);
    expect(find.text('维护中'), findsOneWidget);
    expect(find.text('•'), findsNWidgets(2));
    expect(find.textContaining('内网状态页', findRichText: true), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('phone message detail renders wide Markdown table without overflow', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final token = 'b' * 64;
    final expires = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600;
    SharedPreferences.setMockInitialValues({
      'connection.server': 'http://127.0.0.1:8080',
      'connection.session': jsonEncode({
        'server': 'http://127.0.0.1:8080',
        'user': 'bob@example.com',
        'token': token,
        'expires': expires,
      }),
    });
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final client = OpenRemoteClient(
      httpClient: MockClient((request) async {
        switch (request.url.path) {
          case '/api/account/notifications':
            return http.Response(
              jsonEncode([
                {
                  'id': '0123456789abcde0',
                  'category': 'update',
                  'title': '手机端表格公告',
                  'body': '''
### 兼容矩阵

| 平台 | 架构 | 最低版本 | 编解码 | 备注 |
| --- | :---: | :---: | :---: | --- |
| macOS | arm64 | 13.0 | 硬件 | 推荐 |
| Windows | x64 | 10 | 硬件 | 支持虚拟屏 |
''',
                  'createdAt': 1765000000,
                },
              ]),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          case '/api/account/devices':
            return http.Response('[]', 200);
          case '/api/account':
            return http.Response(
              jsonEncode({
                'user': 'bob@example.com',
                'devices': 1,
                'deviceLimit': 8,
              }),
              200,
            );
          default:
            return http.Response('{}', 404);
        }
      }),
    );

    await tester.pumpWidget(OpenRemoteApp(client: client));
    await tester.pumpAndSettle();

    final state = AppScope.of(tester.element(find.byType(AppShell)));
    await tester.runAsync(() => state.refreshNotifications());
    await tester.pumpAndSettle();

    await tester.tap(find.text('我的'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('消息中心'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('手机端表格公告'));
    await tester.pumpAndSettle();

    expect(find.text('兼容矩阵'), findsOneWidget);
    expect(find.byType(Table), findsOneWidget);
    expect(find.text('支持虚拟屏'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));
  });
}
