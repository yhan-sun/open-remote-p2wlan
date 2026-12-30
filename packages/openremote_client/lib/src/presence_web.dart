// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

import 'http_client_stub.dart';

/// Browsers are not devices of the account. Instead of presence they listen
/// on `/api/account/events` for device changes (the first message carries
/// the token: browsers cannot set headers on a WebSocket). Reconnects with
/// backoff until [close].
class PresenceConnection {
  PresenceConnection._(this._origin, this._token, this._onState, this._onDevicesChanged, this._onNotificationsChanged) {
    _connect();
  }

  final Uri _origin;
  final String _token;
  final void Function(bool online)? _onState;
  final void Function()? _onDevicesChanged;
  final void Function()? _onNotificationsChanged;
  web.WebSocket? _socket;
  Timer? _retry;
  bool _closed = false;
  Duration _delay = const Duration(seconds: 2);

  void _scheduleReconnect() {
    if (_closed) return;
    _retry?.cancel();
    _retry = Timer(_delay, _connect);
    _delay = _delay * 2 > const Duration(seconds: 30) ? const Duration(seconds: 30) : _delay * 2;
  }

  void _connect() {
    if (_closed) return;
    final url = _origin.replace(scheme: _origin.scheme == 'https' ? 'wss' : 'ws', path: '/api/account/events');
    final web.WebSocket socket;
    try {
      socket = web.WebSocket(url.toString());
    } catch (_) {
      _scheduleReconnect();
      return;
    }
    _socket = socket;
    var ready = false;
    socket.onopen = ((web.Event _) {
      try {
        socket.send(jsonEncode({'kind': 'auth', 'token': _token}).toJS);
      } catch (_) {}
    }).toJS;
    socket.onmessage = ((web.MessageEvent event) {
      final data = event.data;
      Object? m;
      if (data.isA<JSString>()) {
        try {
          m = jsonDecode((data as JSString).toDart);
        } catch (_) {
          return;
        }
      }
      if (m is! Map) return;
      switch (m['kind']) {
        case 'ready':
          ready = true;
          _delay = const Duration(seconds: 2);
          _onState?.call(true);
          // Catch up on anything missed while disconnected.
          _onDevicesChanged?.call();
        case 'devices':
          _onDevicesChanged?.call();
        case 'notifications':
          _onNotificationsChanged?.call();
      }
    }).toJS;
    socket.onclose = ((web.CloseEvent _) {
      if (ready) _onState?.call(false);
      if (_closed || !identical(_socket, socket)) return;
      _socket = null;
      _scheduleReconnect();
    }).toJS;
  }

  bool get wakeSupported => false;

  PresenceConnection reconnect() => this;

  void setDisplayReady(bool ready) {}
  void setLanBusy(bool busy) {}

  void close() {
    _closed = true;
    _retry?.cancel();
    _socket?.close();
    _socket = null;
  }
}

PresenceConnection? openPresence(Uri origin, String token, Map<String, Object> device,
        bool Function(String host) isPrivateHost, ProxySettings proxy, void Function(bool online)? onState, void Function()? onDevicesChanged, void Function(String requestId)? onListApps,
        void Function(Object? tool)? onDeviceTool, void Function(Object? invite)? onDisplayInvite, bool displayReady,
        Future<Map<String, Object>> Function()? refreshDevice, [void Function(Object?)? onDeviceUpdate, void Function()? onNotificationsChanged,
        Future<String> Function(String, String, String, String)? onTakeover, void Function(String)? onTakeoverEnded,
        bool wakeFiles = false, bool wakeTerminal = false, void Function(String mode)? onWakeService]) =>
    PresenceConnection._(origin, token, onState, onDevicesChanged, onNotificationsChanged);
