// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../strings.dart';

typedef TerminalMessage = Map<String, dynamic>;

class TerminalSession {
  TerminalSession(TerminalMessage item)
    : id = item['id'] as String,
      name = item['name'] as String,
      ended = item['ended'] == true,
      created = DateTime.fromMillisecondsSinceEpoch(
        (item['created'] as int) * 1000,
      );

  final String id, name;
  final bool ended;
  final DateTime created;
}

/// One transport and xterm instance survive navigation and reconnects. Only
/// session and permission changes rebuild Flutter, never the output stream.
class TerminalSessions extends ChangeNotifier {
  TerminalSessions({
    required this.send,
    required this.render,
    required this.retry,
    this.openWindow,
    this.terminateWindow,
    this.onSessionsChanged,
    String? sessionId,
    bool history = false,
    this.waitForScreen = false,
    this.strings,
  }) : active = sessionId,
       _history = sessionId != null && history;

  // Only the desktop list launches windows. A console reconnects to its own id.
  final Future<void> Function(TerminalSession, bool)? openWindow;
  final Future<bool> Function(String id)? terminateWindow;
  final Future<void> Function()? onSessionsChanged;
  final bool waitForScreen;
  final S Function()? strings;
  String? _created;
  bool _launching = false;

  Future<void> _launch(TerminalSession item, bool history) async {
    _launching = true;
    error = null;
    notifyListeners();
    try {
      await openWindow!(item, history);
    } catch (_) {
      error = (strings?.call() ?? S.ofSystem).termOpenWindowFailed;
    } finally {
      _launching = false;
      if (hasListeners) notifyListeners();
    }
  }

  final ValueChanged<TerminalMessage> send, render;
  final VoidCallback retry;
  List<TerminalSession> items = [];
  List<String> fonts = [];
  String? active, error;
  Timer? _delay;
  bool showProgress = false;
  bool _reattaching = false;
  bool hasAttached = false;
  bool _screenReady = false;
  bool get reconnecting =>
      active != null && hasAttached && (!online || _reattaching);
  bool get consoleLoading =>
      active != null &&
      !disconnected &&
      (!hasAttached || (waitForScreen && !_screenReady));
  bool get consoleFailed => active != null && disconnected && !hasAttached;
  bool get ready =>
      online && listReady && !busy && !_launching && _created == null;

  // Waiting for approval, transport setup and list/attach share one deadline.
  void _startDelay() {
    _delay ??= Timer(const Duration(milliseconds: 1500), () {
      showProgress = true;
      notifyListeners();
    });
  }

  void _stopDelay() {
    _delay?.cancel();
    _delay = null;
    showProgress = false;
  }

  void connecting() {
    _finishRefresh();
    _reattaching = false;
    disconnected = online = listReady = writer = pending = busy = false;
    if (!hasAttached) _screenReady = false;
    error = null;
    _startDelay();
    notifyListeners();
  }

  void markScreenReady(String id) {
    if (active != id || _screenReady) return;
    _screenReady = true;
    notifyListeners();
  }

  @override
  void dispose() {
    _finishRefresh();
    _stopDelay();
    super.dispose();
  }

  bool disconnected = false, listReady = false;
  bool online = false, busy = false;
  bool writer = false, ended = false, pending = false;
  bool ctrl = false, alt = false;
  bool _history, _openingHistory = false;
  bool get history => _history;
  bool get writable => online && writer && !ended && !_history;
  TerminalSession? get current =>
      items.where((it) => it.id == active).firstOrNull;
  final appearance = <String, dynamic>{
    'font': 'JetBrains',
    'size': 14,
    'theme': 'black',
    'cursor': 'block',
    'liga': false,
  };

  void changeAppearance(String key, dynamic value) {
    appearance[key] = value;
    render({'kind': 'style', 'values': appearance});
    notifyListeners();
  }

  void open([TerminalSession? item, bool readOnly = false]) {
    if (!ready) return;
    if (item != null && openWindow != null) {
      unawaited(_launch(item, readOnly || item.ended));
      return;
    }
    _startDelay();
    busy = true;
    _openingHistory = readOnly || item?.ended == true;
    error = null;
    notifyListeners();
    send(
      item == null
          ? {'kind': 'create', 'cols': 90, 'rows': 28}
          : {'kind': 'attach', 'id': item.id},
    );
  }

  void leave() {
    if (active == null) return;
    render({'kind': 'leave'});
    active = null;
    _reattaching = false;
    hasAttached = false;
    _screenReady = false;
    busy = false;
    if (online && listReady) _stopDelay();
    searching = false;
    pending = writer = ended = ctrl = alt = _history = false;
    if (online) send({'kind': 'detach'});
    notifyListeners();
  }

  bool searching = false;
  void find() {
    searching = !searching;
    notifyListeners();
  }

  void dismissError() {
    error = null;
    notifyListeners();
  }

  void refresh() => send({'kind': 'list'});

  Completer<void>? _refresh;
  Timer? _refreshTimeout;

  Future<void> refreshList() {
    if (!online) return Future.value();
    if (_refresh != null) return _refresh!.future;
    final request = _refresh = Completer<void>();
    _refreshTimeout = Timer(const Duration(seconds: 15), _finishRefresh);
    refresh();
    return request.future;
  }

  void _finishRefresh() {
    _refreshTimeout?.cancel();
    _refreshTimeout = null;
    _refresh?.complete();
    _refresh = null;
  }

  Future<void> closeSession(TerminalSession item) async {
    if (!online) return;
    if (!item.ended && terminateWindow != null) {
      try {
        if (await terminateWindow!(item.id)) return;
      } catch (_) {}
    }
    if (online) {
      send({'kind': item.ended ? 'delete' : 'terminate', 'id': item.id});
    }
  }

  bool terminateActive(String id) {
    if (!online || active != id || !writable) return false;
    send({'kind': 'terminate', 'id': id});
    return true;
  }

  void setModifiers({bool? control, bool? alternate}) {
    ctrl = control ?? ctrl;
    alt = alternate ?? alt;
    render({'kind': 'modifiers', 'ctrl': ctrl, 'alt': alt});
    notifyListeners();
  }

  void receive(TerminalMessage event) {
    final kind = event['kind'];
    final id = event['id'];
    switch (kind) {
      case 'connected':
        disconnected = false;
        online = true;
        error = null;
        _startDelay();
        render(event);
        refresh();
        if (active != null) {
          _reattaching = true;
          _openingHistory = _history;
          busy = true;
          send({'kind': 'attach', 'id': active});
        }
      case 'waiting':
        connecting();
        return;
      case 'offline':
        _finishRefresh();
        online = listReady = busy = writer = pending = false;
        render(event);
        if (event['retrying'] == true) {
          connecting();
          return;
        }
        disconnected = true;
        _stopDelay();
      case 'error':
        _finishRefresh();
        _created = null;
        if (!online || !listReady || _reattaching) {
          disconnected = true;
          online = writer = pending = false;
        }
        busy = false;
        _stopDelay();
        error = event['error'] as String?;
      case 'list':
        if (!online) return;
        _finishRefresh();
        listReady = true;
        if (!busy) _stopDelay();
        items = (event['items'] as List? ?? [])
            .cast<TerminalMessage>()
            .map(TerminalSession.new)
            .toList();
        if (_created != null) {
          final item = items.where((it) => it.id == _created).firstOrNull;
          _created = null;
          if (item != null) unawaited(_launch(item, item.ended));
        }
      case 'create':
      case 'attach':
        // A user can return to the list during reconnect.
        if (!busy) return;
        busy = false;
        if (listReady) _stopDelay();
        _reattaching = false;
        if (kind == 'create' && openWindow != null) {
          // Release the list connection's write lease before the console joins.
          _created = id as String;
          send({'kind': 'detach'});
          return;
        }
        final fresh = !hasAttached || active != id;
        active = id as String;
        hasAttached = true;
        if (!waitForScreen) {
          _screenReady = true;
        } else if (fresh) {
          _screenReady = false;
        }
        _history = _openingHistory;
        ctrl = alt = false;
        writer = event['writer'] == true && !_history;
        pending = false;
        ended = event['ended'] == true;
        render({
          ...event,
          'writer': writer,
          'history': _history,
          'fontSize': appearance['size'],
        });
        render({'kind': 'modifiers'});
        if (kind == 'create') refresh();
      case 'output':
        if (id != active || !online || _reattaching) return;
        final canWrite = event['writer'] == true && !_history;
        final isEnded = event['ended'] == true;
        final requested = event['pending'] == true;
        render(_history ? {...event, 'writer': false} : event);
        if (event['reset'] == true) {
          error = (strings?.call() ?? S.ofSystem).termHistoryIncomplete;
        } else if (writer == canWrite &&
            ended == isEnded &&
            pending == requested) {
          return;
        }
        final becameEnded = isEnded && !ended;
        writer = canWrite;
        ended = isEnded;
        pending = requested;
        if (ended) refresh();
        if (becameEnded && onSessionsChanged != null) {
          unawaited(onSessionsChanged!());
        }
      case 'rename':
      case 'terminate':
      case 'delete':
      case 'detached':
        if ((kind == 'terminate' || kind == 'delete') && active == id) leave();
        refresh();
        if (kind != 'detached' && onSessionsChanged != null) {
          unawaited(onSessionsChanged!());
        }
      case 'modifiers':
        ctrl = alt = false;
      default:
        return;
    }
    notifyListeners();
  }
}
