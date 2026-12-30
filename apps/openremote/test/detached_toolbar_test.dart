// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'dart:async';
import 'dart:isolate';
import 'dart:ui' show IsolateNameServer;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openremote_app/pages/session/detached_toolbar.dart';
import 'package:openremote_app/pages/session/session_toolbar.dart';
import 'package:openremote_app/pages/session/session_chrome.dart';
import 'package:openremote_app/pages/session/network_overlay.dart';
import 'package:openremote_app/pages/session/toolbar_menu.dart';
import 'package:openremote_ui/openremote_ui.dart';

void main() {
  testWidgets('tab strip scrolls on wheel and returns via leading arrow', (
    tester,
  ) async {
    final security = ValueNotifier(false);
    addTearDown(security.dispose);
    const device = 'Studio extended desktop - 123456789';
    for (final width in [1600, 1200, 900, 700, 500]) {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width.toDouble(), 46);
      await tester.pumpWidget(
        MaterialApp(
          theme: ORTheme.build(
            brightness: Brightness.light,
            accent: ORAccent.blue,
          ),
          home: Material(
            child: SessionToolbar(
              device: device,
              leading: 0,
              trailing: const ORWindowCaptionButtons(size: 32, maximize: true),
              tabs: (_) => SessionTabStrip(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (var i = 0; i < 9; i++)
                      SessionTab(
                        icon: AppIcons.desktop,
                        label: 'Virtual display number with a long name $i',
                        selected: i == 0,
                      ),
                  ],
                ),
              ),
              signal: (compact) => const Icon(AppIcons.signal, size: 16),
              microphone: const Icon(AppIcons.mic),
              menuOpen: false,
              onCenter: () {},
              onSecurity: (_) {},
              warning: () => false,
              security: security,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byTooltip(device), findsOneWidget);
      expect(
        find.descendant(
          of: find.byTooltip(device),
          matching: find.byIcon(AppIcons.desktop),
        ),
        findsNothing,
      );
      expect(tester.getSize(find.byIcon(AppIcons.dns)), const Size.square(16));
      expect(
        tester.getSize(find.text(device)).width,
        lessThanOrEqualTo(width < 948 ? 48 : 160),
      );
      expect(find.byIcon(AppIcons.chevronRight), findsOneWidget);
    }
    final start = tester.getCenter(find.byType(SessionTabStrip));
    await tester.sendEventToBinding(
      PointerScrollEvent(position: start, scrollDelta: const Offset(0, 50)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(AppIcons.chevronLeft));
    await tester.pumpAndSettle();
    expect(find.byIcon(AppIcons.chevronLeft), findsNothing);
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  test('toolbar ports are scoped to one session and removed at exit', () {
    final first = ToolbarHost((_) => {}), second = ToolbarHost((_) => {});
    expect(
      IsolateNameServer.lookupPortByName(first.name),
      isNot(IsolateNameServer.lookupPortByName(second.name)),
    );
    first.dispose();
    expect(IsolateNameServer.lookupPortByName(first.name), isNull);
    second.dispose();
  });
  test('Mac menu snapshots route current actions and reject stale items', () {
    final bridge = ToolbarMenu();
    var checked = false;
    var volume = 50.0;
    List<ORMenuEntry> read() => ToolbarMenu.restore(
      bridge.snapshot([
        ORMenuItem(
          label: 'Sound',
          icon: Icons.volume_up_outlined,
          children: [
            ORMenuItem(
              label: 'Mute',
              shortcut: '⌥⌘M',
              isKeyCombo: true,
              checked: checked,
              onTap: () => checked = !checked,
            ),
            ORMenuSlider(
              label: 'Volume',
              icon: Icons.volume_up_outlined,
              mutedIcon: Icons.volume_off_outlined,
              value: volume,
              onChanged: (v) => volume = v,
            ),
          ],
        ),
      ]),
      bridge.invoke,
    );
    final old = read().single as ORMenuItem;
    expect(old.icon, Icons.volume_up_outlined);
    expect((old.children!.last as ORMenuSlider).mutedIcon, Icons.volume_off_outlined);
    final mute = old.children!.first as ORMenuItem;
    expect(mute.shortcut, '⌥⌘M');
    expect(mute.isKeyCombo, isTrue);
    mute.onTap!();
    (old.children!.last as ORMenuSlider).onChanged!(75);
    final updated = (read().single as ORMenuItem).children!;
    expect((updated.first as ORMenuItem).checked, isTrue);
    expect((updated.last as ORMenuSlider).value, 75);
    bridge.snapshot([]);
    mute.onTap!();
    expect(checked, isTrue);
  });
  test(
    'two secondary ports receive main and peer changes without polling',
    () async {
      var level = 50.0;
      final host = ToolbarHost(
        (_) => {'device': 'WIN-OFFICE'},
        menu: () => [
          ORMenuSlider(
            label: 'volume',
            value: level,
            onChanged: (v) => level = v,
          ),
        ],
      );
      final first = ReceivePort(), second = ReceivePort();
      final a = StreamIterator(first), b = StreamIterator(second);
      final server = IsolateNameServer.lookupPortByName(host.name)!;
      Future<ORMenuSlider> read(
        StreamIterator iterator,
        ReceivePort client,
      ) async {
        expect(
          await iterator.moveNext().timeout(const Duration(seconds: 2)),
          isTrue,
        );
        return ToolbarMenu.restore(iterator.current['menu'], (id, value) {
              server.send([id, client.sendPort, value]);
            }).single
            as ORMenuSlider;
      }

      try {
        server.send(['state', first.sendPort, null]);
        expect((await read(a, first)).value, 50);
        server.send(['state', second.sendPort, null]);
        await read(a, first);
        (await read(b, second)).onChanged!(63);
        expect((await read(a, first)).value, 63);
        expect(level, 63);
        await read(b, second);
        level = 32;
        host.publish();
        expect((await read(a, first)).value, 32);
        expect((await read(b, second)).value, 32);
      } finally {
        await a.cancel();
        await b.cancel();
        first.close();
        second.close();
        host.dispose();
      }
    },
  );
  for (final platform in [
    TargetPlatform.macOS,
    TargetPlatform.windows,
    TargetPlatform.linux,
  ]) {
    testWidgets(
      'shared toolbar, local stream and window actions on $platform',
      (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        const channel = MethodChannel('openremote_native/toolbar');
        final calls = <String>[];
        var muted = false;
        var mic = false, starting = false;
        final commands = <String>[];
        final host = ToolbarHost(
          (command) {
            if (command.startsWith('mic-')) commands.add(command);
            return {
              'device': 'WIN-OFFICE',
              'lang': 'en',
              'canMic': true,
              'canLayout': true,
              'mic': mic,
              'micStarting': starting,
            };
          },
          menu: () => [
            ORMenuItem(
              label: 'Sound',
              checked: muted,
              onTap: () => muted = !muted,
            ),
          ],
        );
        addTearDown(host.dispose);
        final binding = tester.binding.defaultBinaryMessenger;
        binding.setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          if (call.method == 'state') {
            return {
              'port': host.name,
              'title': 'Studio · 虚拟屏 2',
              'fps': 37.5,
              'app': false,
            };
          }
          return null;
        });
        addTearDown(() {
          binding.setMockMethodCallHandler(channel, null);
          debugDefaultTargetPlatformOverride = null;
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(616, DetachedToolbarApp.barHeight);
        await tester.pumpWidget(DetachedToolbarApp(host: host));
        await tester.pump();
        expect(find.byType(SessionToolbar), findsOneWidget);
        expect(find.text('WIN-OFFICE'), findsOneWidget);
        expect(find.text('虚拟屏 2'), findsOneWidget);
        expect(find.text('Return to main window'), findsNothing);
        expect(
          find.descendant(
            of: find.byTooltip('WIN-OFFICE'),
            matching: find.byIcon(AppIcons.desktop),
          ),
          findsNothing,
        );
        expect(find.byIcon(AppIcons.fullscreen), findsNothing);
        expect(find.byIcon(AppIcons.undo), findsNothing);
        expect(find.byType(ORWallpaper), findsNothing);
        for (final width in [1600, 1200, 900, 700, 500, 880]) {
          tester.view.physicalSize = Size(width.toDouble(), DetachedToolbarApp.barHeight);
          await tester.pump();
          await tester.pump();
          expect(tester.takeException(), isNull);
          expect(
            tester.getSize(find.byIcon(AppIcons.dns)),
            const Size.square(15),
          );
          expect(
            tester.getSize(find.byIcon(AppIcons.signal)),
            const Size.square(14),
          );
          expect(
            find.byType(ORElapsedText),
            width >= 760 ? findsOneWidget : findsNothing,
          );
        }
        await tester.tap(find.byTooltip('Turn on microphone'));
        starting = true;
        await tester.pumpWidget(DetachedToolbarApp(host: host));
        await tester.tap(find.byTooltip('Cancel microphone setup'));
        starting = false;
        mic = true;
        await tester.pumpWidget(DetachedToolbarApp(host: host));
        await tester.tap(find.byTooltip('Turn off microphone'));
        expect(commands, ['mic-on', 'mic-off', 'mic-off']);
        await tester.drag(find.text('虚拟屏 2'), const Offset(90, 0));
        await tester.pump();
        expect(calls, contains('drag'));
        await tester.tap(find.byIcon(AppIcons.dns));
        tester.view.physicalSize = const Size(880, 236);
        await tester.pump();
        expect(calls, contains('expand'));
        expect(find.byType(ORElapsedText), findsOneWidget);
        expect(find.byType(ORWallpaper), findsNothing);
        expect(calls, contains('panels'));
        expect(find.byType(ORGlass), findsWidgets);
        await tester.tap(find.text('Sound'));
        await tester.pump();
        expect(muted, isTrue);
        await tester.pumpWidget(DetachedToolbarApp(host: host));
        final entry =
            tester
                    .widget<ORCascadingMenu>(find.byType(ORCascadingMenu))
                    .entries
                    .single
                as ORMenuItem;
        expect(entry.checked, isTrue);
        await tester.tap(find.byIcon(AppIcons.signal));
        await tester.pump();
        expect(
          tester
              .widget<SessionNetworkOverlay>(find.byType(SessionNetworkOverlay))
              .stats
              .fps,
          37.5,
        );
        expect(find.byType(ORPopoverCard), findsOneWidget);
        await tester.tap(find.byIcon(AppIcons.gridView));
        await tester.pump();
        expect(find.byType(ORMenuPanel), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
        debugDefaultTargetPlatformOverride = null;
      },
    );
  }

  testWidgets(
    'detached popover collapses on macOS fullscreen click, native collapse, and state flip',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      const channel = MethodChannel('openremote_native/toolbar');
      final calls = <String>[];
      var isFull = false;
      final host = ToolbarHost(
        (_) => {
          'device': 'WIN-OFFICE',
          'lang': 'en',
          'canMic': false,
          'canLayout': true,
        },
      );
      addTearDown(host.dispose);
      final binding = tester.binding.defaultBinaryMessenger;
      binding.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        if (call.method == 'state') {
          return {
            'port': host.name,
            'title': 'Studio · 虚拟屏 2',
            'fps': 60.0,
            'app': false,
            'full': isFull,
            'maximized': false,
          };
        }
        return null;
      });
      addTearDown(() {
        binding.setMockMethodCallHandler(channel, null);
        debugDefaultTargetPlatformOverride = null;
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(880, 320);
      await tester.pumpWidget(DetachedToolbarApp(host: host));
      await tester.pump();

      // 1. Clicking green fullscreen traffic light collapses open stats popover first.
      await tester.tap(find.byIcon(AppIcons.signal));
      await tester.pump();
      expect(find.byType(SessionNetworkOverlay), findsOneWidget);
      calls.clear();

      await tester.tap(find.bySemanticsLabel('Full Screen'));
      await tester.pump();
      expect(find.byType(SessionNetworkOverlay), findsNothing);
      expect(find.byType(ORPopoverCard), findsNothing);
      expect(calls, containsAllInOrder(['collapse', 'full']));

      // 2. Native 'collapse' notification (e.g. willEnterFullScreen) dismisses popover
      // without echoing another 'collapse' back to native.
      await tester.tap(find.byIcon(AppIcons.signal));
      await tester.pump();
      expect(find.byType(SessionNetworkOverlay), findsOneWidget);
      calls.clear();

      await binding.handlePlatformMessage(
        channel.name,
        const StandardMethodCodec().encodeMethodCall(
          const MethodCall('collapse'),
        ),
        (_) {},
      );
      await tester.pump();
      expect(find.byType(SessionNetworkOverlay), findsNothing);
      expect(calls, isNot(contains('collapse')));

      // 3. State poll detecting full=false -> true also collapses open popover.
      await tester.tap(find.byIcon(AppIcons.signal));
      await tester.pump();
      expect(find.byType(SessionNetworkOverlay), findsOneWidget);
      calls.clear();

      isFull = true;
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(find.byType(SessionNetworkOverlay), findsNothing);
      expect(calls, contains('collapse'));

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
