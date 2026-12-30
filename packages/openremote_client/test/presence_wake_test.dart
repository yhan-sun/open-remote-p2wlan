// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:openremote_client/openremote_client.dart';
import 'package:test/test.dart';

void main() {
  test(
    'presence negotiates wakeSupported, forwards wake-service, and preserves flags on reconnect',
    () async {
      final registrations = <Map<String, Object?>>[];
      final reconnected = Completer<void>();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final origin = 'http://127.0.0.1:${server.port}';

      server.listen((request) async {
        if (request.uri.path != '/api/account/presence') {
          request.response.statusCode = 404;
          await request.response.close();
          return;
        }
        final ws = await WebSocketTransformer.upgrade(request);
        ws.listen((raw) {
          final msg = jsonDecode(raw as String) as Map<String, Object?>;
          if (msg['kind'] != 'register') return;
          registrations.add(msg);
          ws.add(jsonEncode({
            'kind': 'ready',
            'account': true,
            'wakeSupported': true,
          }));
          if (registrations.length == 1) {
            ws.add(jsonEncode({'kind': 'wake-service', 'mode': 'files'}));
            ws.add(jsonEncode({'kind': 'wake-service', 'mode': 'terminal'}));
          } else {
            ws.add(jsonEncode({'kind': 'wake-service', 'mode': 'files'}));
            if (!reconnected.isCompleted) reconnected.complete();
          }
        });
      });

      final client = OpenRemoteClient()
        ..device = const LocalDevice(
          id: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
          name: 'Mac Desk',
          platform: 'macos',
        )
        ..setServer(origin);
      expect(
        client.restoreSession(
          StoredSession(
            server: origin,
            user: 'wake@example.com',
            token: 'a' * 64,
            expires:
                DateTime.now().add(const Duration(hours: 1)).millisecondsSinceEpoch ~/
                    1000,
          ),
        ),
        isTrue,
      );
      addTearDown(client.close);

      final woken = <String>[];
      final twoWakes = Completer<void>();
      final threeWakes = Completer<void>();
      final firstOnline = Completer<void>();

      client.startPresence(
        wakeFiles: true,
        wakeTerminal: true,
        onWakeService: (mode) {
          woken.add(mode);
          if (woken.length == 2 && !twoWakes.isCompleted) twoWakes.complete();
          if (woken.length == 3 && !threeWakes.isCompleted) {
            threeWakes.complete();
          }
        },
        onState: (online) {
          if (online && !firstOnline.isCompleted) firstOnline.complete();
        },
      );

      await firstOnline.future.timeout(const Duration(seconds: 5));
      await twoWakes.future.timeout(const Duration(seconds: 5));
      expect(client.presenceWakeSupported, isTrue);
      expect(registrations.first['wakeFiles'], isTrue);
      expect(registrations.first['wakeTerminal'], isTrue);
      expect(woken, equals(['files', 'terminal']));

      // Reconnect must preserve wakeFiles, wakeTerminal, and onWakeService.
      client.reconnectPresence();
      await reconnected.future.timeout(const Duration(seconds: 5));
      await threeWakes.future.timeout(const Duration(seconds: 5));
      expect(registrations.length, greaterThanOrEqualTo(2));
      expect(registrations[1]['wakeFiles'], isTrue);
      expect(registrations[1]['wakeTerminal'], isTrue);
      expect(registrations[1]['replacePresence'], isTrue);
      expect(woken, equals(['files', 'terminal', 'files']));
    },
  );

  test(
    'presence reports presenceWakeSupported=false against older servers',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final origin = 'http://127.0.0.1:${server.port}';

      server.listen((request) async {
        final ws = await WebSocketTransformer.upgrade(request);
        ws.listen((raw) {
          final msg = jsonDecode(raw as String) as Map;
          if (msg['kind'] == 'register') {
            ws.add(jsonEncode({'kind': 'ready', 'account': true}));
          }
        });
      });

      final client = OpenRemoteClient()
        ..device = const LocalDevice(
          id: 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
          name: 'Mac Desk',
          platform: 'macos',
        )
        ..setServer(origin);
      expect(
        client.restoreSession(
          StoredSession(
            server: origin,
            user: 'legacy@example.com',
            token: 'b' * 64,
            expires:
                DateTime.now().add(const Duration(hours: 1)).millisecondsSinceEpoch ~/
                    1000,
          ),
        ),
        isTrue,
      );
      addTearDown(client.close);

      final onlineReady = Completer<void>();
      client.startPresence(
        wakeFiles: true,
        wakeTerminal: true,
        onWakeService: (_) {},
        onState: (online) {
          if (online && !onlineReady.isCompleted) onlineReady.complete();
        },
      );

      await onlineReady.future.timeout(const Duration(seconds: 5));
      expect(client.presenceWakeSupported, isFalse);
    },
  );
}
