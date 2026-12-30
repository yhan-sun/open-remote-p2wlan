// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openremote_app/pages/session/floating_ball.dart';
import 'package:openremote_app/pages/session/network_overlay.dart';
import 'package:openremote_app/pages/session/remote_models.dart';
import 'package:openremote_app/pages/session/session_coordinator.dart';
import 'package:openremote_app/pages/session/session_ipc_protocol.dart';
import 'package:openremote_app/pages/session/session_ipc_transport.dart';
import 'package:openremote_app/pages/session/session_toolbar.dart';
import 'package:openremote_app/pages/session/session_window_shell.dart';
import 'package:openremote_ui/openremote_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('child waits for remote mouse mode even if IPC state follows menu dismissal', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1440, 900);
    addTearDown(tester.view.reset);
    final shared = SessionSharedState(sessionId: 'mouse', isLive: true);
    final commands = <SessionCommand>[];
    final hub = SessionIpcHub(
      sessionId: shared.sessionId,
      readShared: () => shared,
      readViewport: (_) => null,
      onCommand: (command) async => commands.add(command),
    );
    final (server, child) = InMemoryIpcTransport.pair();
    hub.registerViewport('display:1', server);
    final client = IpcSessionClient(
      sessionId: shared.sessionId, viewportId: 'display:1',
      kind: ViewportKind.display, slot: 1, epoch: 1, transport: child,
    );
    addTearDown(() {
      hub.unregisterViewport('display:1');
      client.dispose();
    });
    await client.connect();
    var captures = 0;
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('zh'),
      supportedLocales: const [Locale('zh')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: ORTheme.build(brightness: Brightness.dark),
      home: Scaffold(body: SessionWindowShell(
        client: client, initialMenuOpen: true,
        onPointerLockRequested: () => captures++,
        videoBuilder: (_, _, _, _) => const ColoredBox(color: Colors.black),
      )),
    ));
    Future<void> select() async {
      final shell = tester.state<SessionWindowShellState>(find.byType(SessionWindowShell));
      shell.setMenuOpen(true);
      await tester.pumpAndSettle();
      for (final label in ['外设', '鼠标模式', '使用被控端鼠标']) {
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }
    }
    await select();
    expect(commands.singleWhere((c) => c.name == 'cmd.setLocalCursor').args['local'], isFalse);
    expect(captures, 0);
    expect(find.text('使用被控端鼠标'), findsNothing);
    await hub.broadcastShared(shared.copyWith(localCursor: false));
    await tester.pumpAndSettle();
    expect(captures, 1);
    await hub.broadcastShared(shared);
    await hub.broadcastShared(shared.copyWith(localCursor: false));
    await tester.pumpAndSettle();
    expect(captures, 1, reason: 'A change from another window must never capture');

    await hub.broadcastShared(shared);
    await tester.pumpAndSettle();
    await select();
    await tester.pump(const Duration(seconds: 2));
    await hub.broadcastShared(shared.copyWith(localCursor: false));
    await tester.pumpAndSettle();
    expect(captures, 1, reason: 'An expired selection must not recapture the pointer');
  }, variant: TargetPlatformVariant({TargetPlatform.macOS, TargetPlatform.windows}));

  testWidgets('SessionWindowShell renders identical 46px toolbar, shared network overlay, independent stats, and fullscreen floating ball across main and IPC child', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 720);
    addTearDown(tester.view.reset);

    final coord = SessionCoordinator(
      deviceName: 'WIN-UNIFIED',
      connecting: false,
      sessionId: 'sess-shell-1',
    );
    await coord.restorePreferences();
    coord.syncRuntimeFlags(controlsReady: true, canControl: true, hasFilesHandler: false);
    coord.stats.value = const RemoteStats(
      route: 'direct',
      protocol: 'udp',
      remoteType: 'host',
      address: '192.0.2.42',
      rtt: 6,
      loss: 0.0,
      fps: 60,
      kbps: 10000,
      size: Size(2560, 1440),
      codec: 'h265',
    );
    coord.updateViewportStreamStats(
      'display:1',
      const WindowStreamStats(
        fps: 90,
        kbps: 18000,
        size: Size(1920, 1080),
        codec: 'h265',
      ),
    );

    final (hubSide, childSide) = InMemoryIpcTransport.pair();
    coord.ipcHub.registerViewport('display:1', hubSide);
    final childClient = IpcSessionClient(
      sessionId: coord.sessionId,
      viewportId: 'display:1',
      kind: ViewportKind.display,
      slot: 1,
      epoch: 1,
      transport: childSide,
    );
    await childClient.connect();
    // Force live mode on child shared state so stats overlay renders live numbers.
    await coord.ipcHub.broadcastShared(
      coord.sharedState.value.copyWith(isLive: true, controlsReady: true),
    );
    await coord.ipcHub.pushStats(
      'display:1',
      coord.streamStatsFor('display:1'),
      coord.stats.value,
    );

    final fullScreen = ValueNotifier<bool>(false);
    addTearDown(() {
      fullScreen.dispose();
      childClient.dispose();
      coord.dispose();
    });

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh'),
        supportedLocales: const [Locale('zh')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        theme: ORTheme.build(brightness: Brightness.dark),
        home: Scaffold(
          body: SessionWindowShell(
            client: childClient,
            leadingInset: 64,
            fullScreenListenable: fullScreen,
            videoBuilder: (_, _, _, _) => const ColoredBox(color: Colors.black),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Standard 46px toolbar height (never 32px!).
    final toolbarSize = tester.getSize(find.byType(SessionToolbar));
    expect(toolbarSize.height, inInclusiveRange(46.0, 47.0));
    expect(find.byType(SessionNetworkOverlay), findsNothing);

    // Toggle global showNetworkOverlay on coordinator -> child shows overlay with its OWN 90 fps / 1920x1080!
    coord.setShowNetworkOverlay(true);
    await coord.ipcHub.broadcastShared(
      coord.sharedState.value.copyWith(isLive: true, controlsReady: true, showNetworkOverlay: true),
    );
    await tester.pumpAndSettle();
    expect(find.byType(SessionNetworkOverlay), findsOneWidget);
    expect(find.textContaining('90 fps'), findsOneWidget);
    expect(find.textContaining('1920×1080'), findsOneWidget);

    // Enter fullscreen -> 46px toolbar hides and SessionFloatingBall appears!
    fullScreen.value = true;
    await tester.pumpAndSettle();
    expect(find.byType(SessionToolbar), findsNothing);
    expect(find.byType(SessionFloatingBall), findsOneWidget);

    // Exit fullscreen -> toolbar returns.
    fullScreen.value = false;
    await tester.pumpAndSettle();
    expect(find.byType(SessionToolbar), findsOneWidget);
    expect(find.byType(SessionFloatingBall), findsNothing);
  });
}
