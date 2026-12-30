// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

part of '../state.dart';

extension TerminalHost on AppState {
  IncomingRequest? get incomingTerminal =>
      _terminalRequests.values.firstOrNull?.request;

  Future<bool> requestTerminalAccess(
    String id,
    Map<String, Object?> event, {
    bool local = false,
  }) {
    final source = event['source'];
    if (id.isEmpty ||
        _terminalRequests.containsKey(id) ||
        event['kind'] != 'request' ||
        event['assist'] == true ||
        source is! String ||
        source.isEmpty ||
        source == client.device?.id) {
      return Future.value(false);
    }
    if (HostService.terminal.canAccept(event, local: local, requireApproval: _requireApproval)) {
      return Future.value(true);
    }
    // Older helpers do not report a binding. Keep approval scoped to the
    // original request so a late answer cannot authorize the next session.
    final peer = event['requester'] as Map?;
    final name = peer?['name'] as String?;
    final request = IncomingRequest(
      terminalId: id,
      local: local,
      name: name == null || name.isEmpty ? source : name,
      platform: peer?['platform'] as String? ?? '',
      control: false,
    );
    final answer = Completer<bool>();
    _set(() => _terminalRequests[id] = (request: request, answer: answer));
    return answer.future;
  }

  void _cancelTerminalRequests([String? id]) {
    final ids = id == null
        ? _terminalRequests.keys.where((k) => !k.startsWith('lan:')).toList()
        : [id];
    for (final key in ids) {
      final pending = _terminalRequests.remove(key);
      if (pending == null) continue;
      pending.answer.complete(false);
    }
    if (ids.isNotEmpty) _notify();
  }

  void _showTerminals() {
    final text = _terminalPeers.values.join('、');
    final channel = localPlatform() == 'macos'
        ? 'openremote/macos_app'
        : 'openremote_native';
    MethodChannel(channel).invokeMethod<void>('terminalPeers', text).ignore();
  }

  static const _terminalIdleTimeout = Duration(seconds: 30);

  void _armTerminalIdleTimer() {
    _terminalIdleTimer?.cancel();
    final host = _terminalHost;
    if (host == null) return;
    _terminalIdleTimer = Timer(_terminalIdleTimeout, () {
      _terminalIdleTimer = null;
      if (_terminalHost != host || _terminalActiveIds.isNotEmpty) return;
      _stopTerminal();
    });
  }

  void _wakeTerminalHost() {
    if (_terminalHost != null) {
      if (_terminalActiveIds.isEmpty) _armTerminalIdleTimer();
      return;
    }
    if (_terminalStarting) return;
    _terminalRetry?.cancel();
    unawaited(_startTerminal(onDemand: true));
  }

  void _stopTerminal() {
    _terminalEpoch++;
    _terminalIdleTimer?.cancel();
    _terminalIdleTimer = null;
    _terminalStarting = false;
    _terminalActiveIds.clear();
    _terminalHost?.stop();
    _terminalHost = null;
    _cancelTerminalRequests();
    _terminalRetry?.cancel();
    _terminalFailures = 0;
    if (_terminalPeers.isNotEmpty) {
      _terminalPeers.removeWhere((id, _) => !id.startsWith('lan:'));
      _showTerminals();
    }
  }

  void _scheduleTerminal(int epoch) {
    if (!_hostWanted || epoch != _terminalEpoch) return;
    _terminalRetry?.cancel();
    final delay = 1 << min(_terminalFailures++, 5);
    _terminalRetry = Timer(Duration(seconds: delay), () => _startTerminal());
  }

  // The broker verifies both devices and their account before the host
  // acknowledges a terminal channel. Never consult a per-device trust cache.
  Future<void> _startTerminal({bool onDemand = false}) async {
    final session = client.session,
        device = client.device,
        server = client.server;
    final platform = localPlatform();
    if (!_hostWanted ||
        _terminalHost != null ||
        _terminalStarting ||
        session == null ||
        device == null ||
        server == null ||
        !{'macos', 'windows', 'linux'}.contains(platform)) {
      return;
    }
    _terminalStarting = true;
    final epoch = ++_terminalEpoch;
    late final FilesProcess host;
    try {
      host = await FilesProcess.start('terminal-host', server.toString());
    } on FileHelperUnavailable {
      _terminalStarting = false;
      return;
    } catch (_) {
      _terminalStarting = false;
      if (!_serviceWakeMode) _scheduleTerminal(epoch);
      return;
    }
    _terminalStarting = false;
    if (epoch != _terminalEpoch ||
        !_hostWanted ||
        client.session?.token != session.token) {
      host.stop();
      return;
    }
    _terminalHost = host;
    _terminalActiveIds.clear();
    if (onDemand || _serviceWakeMode) _armTerminalIdleTimer();
    void ended() {
      if (_terminalHost != host) return;
      _terminalIdleTimer?.cancel();
      _terminalIdleTimer = null;
      _terminalActiveIds.clear();
      _terminalHost = null;
      _cancelTerminalRequests();
      host.stop();
      if (_terminalPeers.isNotEmpty) {
        _terminalPeers.removeWhere((id, _) => !id.startsWith('lan:'));
        _showTerminals();
      }
      if (!_serviceWakeMode) _scheduleTerminal(epoch);
    }

    host.events.listen(
      (event) {
        if (_terminalHost != host) return;
        final id = event['id'] as String? ?? '';
        switch (event['kind']) {
          case 'ready':
            _terminalFailures = 0;
          case 'request':
            if (id.isNotEmpty) _terminalActiveIds.add(id);
            _terminalIdleTimer?.cancel();
            _terminalIdleTimer = null;
            final prompt = requestTerminalAccess(id, event);
            unawaited(
              prompt.then((allow) {
                if (_terminalHost == host && epoch == _terminalEpoch) {
                  host.send({'kind': 'decision', 'id': id, 'allow': allow});
                }
              }),
            );
          case 'connected':
            if (id.isNotEmpty) _terminalActiveIds.add(id);
            _terminalIdleTimer?.cancel();
            _terminalIdleTimer = null;
            final name = (event['requester'] as Map?)?['name'] as String?;
            _terminalPeers[id] = name != null && name.isNotEmpty
                ? name
                : event['source'] as String;
            _showTerminals();
          case 'left':
            if (_terminalRequests.containsKey(id)) _cancelTerminalRequests(id);
            if (_terminalPeers.remove(id) != null) _showTerminals();
            _terminalActiveIds.remove(id);
            if ((onDemand || _serviceWakeMode) && _terminalActiveIds.isEmpty) {
              _armTerminalIdleTimer();
            }
        }
      },
      onDone: ended,
      onError: (Object _) => ended(),
      cancelOnError: true,
    );
    host.send({
      'token': session.token,
      'user': session.user,
      'device': {
        'id': device.id,
        'name': device.name,
        'platform': platform,
        'accepts': true,
      },
    });
  }
}
