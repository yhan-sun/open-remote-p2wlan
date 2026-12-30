// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'dart:async';

import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openremote_app/pages/phone_session.dart';
import 'package:openremote_app/pages/session/remote_models.dart';
import 'package:openremote_ui/openremote_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets(
      '${platform.name}: foreground restores only the same active microphone',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        tester.view.physicalSize = const Size(844, 390);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        const remote = MethodChannel('openremote_native/remote');
        const window = MethodChannel('openremote/session_window');
        final messenger = tester.binding.defaultBinaryMessenger;
        final calls = <bool>[];
        var prompts = 0;
        var checks = 0;
        var authorized = true;
        Completer<bool>? pendingCheck;
        messenger.setMockMethodCallHandler(remote, (call) async {
          if (call.method == 'viewerStart') {
            return {'id': 'mic', 'textureId': 1};
          }
          if (call.method == 'viewerMicrophone') {
            calls.add((call.arguments as Map)['enabled'] as bool);
          }
          return null;
        });
        messenger.setMockMethodCallHandler(window, (call) async {
          if (call.method == 'requestMicrophone') {
            prompts++;
            return true;
          }
          if (call.method == 'hasMicrophonePermission') {
            checks++;
            return pendingCheck?.future ?? authorized;
          }
          return null;
        });
        addTearDown(() {
          messenger.setMockMethodCallHandler(remote, null);
          messenger.setMockMethodCallHandler(window, null);
        });

        Future<void> event(
          String kind, [
          Map<String, Object?> fields = const {},
        ]) async {
          await messenger.handlePlatformMessage(
            remote.name,
            const StandardMethodCodec().encodeMethodCall(
              MethodCall('viewerEvent', {
                'id': 'mic',
                'event': {'kind': kind, ...fields},
              }),
            ),
            (_) {},
          );
          await tester.pump();
        }

        Future<void> pause() async {
          for (final state in [
            AppLifecycleState.inactive,
            AppLifecycleState.hidden,
            AppLifecycleState.paused,
          ]) {
            tester.binding.handleAppLifecycleStateChanged(state);
          }
          await tester.pump();
        }

        Future<void> resume() async {
          for (final state in [
            AppLifecycleState.hidden,
            AppLifecycleState.inactive,
            AppLifecycleState.resumed,
          ]) {
            tester.binding.handleAppLifecycleStateChanged(state);
          }
          await tester.pump();
          await tester.pump();
        }

        Future<void> confirmed(bool enabled) =>
            event('microphone-state', {'enabled': enabled});

        await tester.pumpWidget(
          MaterialApp(
            theme: ORTheme.build(brightness: Brightness.dark),
            home: const PhoneSessionPage(
              deviceName: 'Test host',
              landscape: true,
              remote: RemoteTarget(
                server: 'https://test.example',
                token: 'stub',
                source: 'phone',
                target: 'desktop',
                platform: 'macos',
                mode: 'control',
              ),
            ),
          ),
        );
        await tester.pump();
        await event('accepted', {'mode': 'control'});
        await event('microphone-available');
        await event('video-size', {'width': 1920, 'height': 1080});
        await tester.pump(const Duration(seconds: 1));
        await tester.tap(
          find.descendant(
            of: find.byType(ORSessionDock),
            matching: find.text('Controls'),
          ),
        );
        await tester.pumpAndSettle();
        final controls = find.byKey(const ValueKey('session-panel-controls'));
        final peripherals = find.descendant(
          of: controls,
          matching: find.text('Peripherals'),
        );
        await tester.scrollUntilVisible(
          peripherals.hitTestable(),
          95,
          scrollable: find.descendant(
            of: controls,
            matching: find.byWidgetPredicate(
              (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
            ),
          ),
        );
        await tester.tap(peripherals.hitTestable());
        await tester.pumpAndSettle();
        final mic = find.text('Microphone');
        await tester.ensureVisible(mic);
        await tester.pumpAndSettle();
        Future<void> toggle() async {
          await tester.tap(mic);
          await tester.pumpAndSettle();
        }

        await pause();
        await resume();
        expect(calls, isEmpty);
        await toggle();
        await confirmed(true);
        await pause();
        expect(calls, [true, false]);
        await confirmed(false);
        await resume();
        expect(calls, [true, false, true]);
        expect(prompts, 1);
        expect(checks, 1);
        await confirmed(true);

        // A fast resume must wait for the previous native stop acknowledgment.
        await pause();
        await resume();
        expect(calls.last, isFalse);
        await confirmed(false);
        await tester.pump();
        expect(calls, [true, false, true, false, true]);
        await confirmed(true);
        await toggle();
        await confirmed(false);
        await pause();
        await resume();
        expect(calls.where((v) => v), hasLength(3));

        // Revocation while away must not prompt or turn the mic on.
        await toggle();
        await confirmed(true);
        await pause();
        await confirmed(false);
        authorized = false;
        await resume();
        expect(calls.last, isFalse);
        expect(prompts, 2);
        expect(checks, 3);
        await tester.pumpAndSettle();

        // A stale authorization on a lost link may not activate audio.
        authorized = true;
        await toggle();
        await confirmed(true);
        await pause();
        await confirmed(false);
        pendingCheck = Completer<bool>();
        await resume();
        expect(checks, 4);
        await event('microphone-unavailable');
        pendingCheck.complete(true);
        await tester.pumpAndSettle();
        expect(calls.last, isFalse);
        expect(prompts, 3);
        pendingCheck = null;
        await event('microphone-available');

        // Even if control returns before resume, a lost link cancels intent.
        await toggle();
        await confirmed(true);
        await pause();
        await confirmed(false);
        await event('state', {'state': 'recovering'});
        await event('state', {'state': 'connected'});
        await resume();
        expect(calls.last, isFalse);
        expect(checks, 4);

        // A second pause invalidates the first result, without losing intent.
        await toggle();
        await confirmed(true);
        await pause();
        await confirmed(false);
        pendingCheck = Completer<bool>();
        await resume();
        expect(checks, 5);
        await pause();
        pendingCheck.complete(true);
        pendingCheck = null;
        await tester.pump();
        expect(calls.last, isFalse);
        await resume();
        expect(calls.last, isTrue);
        expect(checks, 6);
        await confirmed(true);

        await pause();
        await confirmed(false);
        await event('accepted', {'mode': 'view'});
        await resume();
        expect(calls.last, isFalse);
        expect(checks, 6);
        expect(prompts, 5);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}
