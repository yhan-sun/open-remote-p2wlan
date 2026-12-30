// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openremote_app/mock.dart';
import 'package:openremote_app/pages/device_detail.dart';
import 'package:openremote_app/state.dart';
import 'package:openremote_app/strings.dart';
import 'package:openremote_client/openremote_client.dart';
import 'package:openremote_native/openremote_native.dart';
import 'package:openremote_ui/openremote_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _TestAppState extends AppState {
  _TestAppState({
    required super.appearance,
    required super.client,
    required this.testDevices,
  });

  final List<MockDevice> testDevices;

  @override
  List<MockDevice> get devices => testDevices;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final locale in const [Locale('zh'), Locale('en')]) {
    testWidgets(
      'entering desktop on unsupported viewer platform (${locale.languageCode}) explains browser limitation instead of connection failure',
      (tester) async {
        final previousDemo = AppState.demoMode;
        AppState.demoMode = false;
        debugDefaultTargetPlatformOverride = TargetPlatform.fuchsia;
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(() {
          AppState.demoMode = previousDemo;
          debugDefaultTargetPlatformOverride = null;
          tester.view.reset();
        });

        expect(ORRemote.viewerSupported, isFalse);

        final requestPaths = <String>[];
        final client = OpenRemoteClient(
          httpClient: MockClient((request) async {
            requestPaths.add('${request.method} ${request.url.path}');
            return http.Response('', 500);
          }),
        );
        const server = 'https://relay.example.com';
        client.setServer(server);
        final restored = client.restoreSession(
          StoredSession(
            server: server,
            user: 'alice@example.com',
            token: 'a' * 64,
            expires: DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600,
          ),
        );
        expect(restored, isTrue);

        final device = MockDevice.fromRemote(
          const RemoteDevice(
            id: '0123456789abcdef0123456789abcdef',
            name: 'Office PC',
            platform: 'windows',
            online: true,
            busy: true,
            accepts: true,
            controllerId: 'fedcba9876543210fedcba9876543210',
            controllerName: 'MacBook',
            controllerPlatform: 'macos',
          ),
        );

        final state = _TestAppState(
          appearance: ORAppearance(),
          client: client,
          testDevices: [device],
        );
        addTearDown(() {
          state.dispose();
          state.appearance.dispose();
        });

        await tester.pumpWidget(
          MaterialApp(
            locale: locale,
            supportedLocales: const [Locale('zh'), Locale('en')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            theme: ORTheme.build(brightness: Brightness.light),
            home: AppScope(
              state: state,
              child: DeviceDetailPage(device: device),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));

        final s = S.of(tester.element(find.byType(DeviceDetailPage)));
        requestPaths.clear();
        await tester.tap(find.text(s.enterDesktop), warnIfMissed: false);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));

        expect(find.text(s.webViewerUnsupported), findsOneWidget);
        expect(find.text(s.remoteFailed), findsNothing);
        expect(find.text(s.takeOverTitle), findsNothing);
        expect(requestPaths, isEmpty);

        // Let the toast dismiss cleanly and unmount any active timers.
        await tester.pump(const Duration(seconds: 4));
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  }
}
