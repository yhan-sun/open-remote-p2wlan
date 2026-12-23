// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:nsd/nsd.dart' as nsd;
import 'package:openremote_client/openremote_client.dart';
import 'package:openremote_native/openremote_native.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'file_transfer/files_process.dart';
import 'host_name.dart';
import 'lan_identity.dart';
import 'mock.dart';
import 'network_path.dart';
import 'qr_pairing_code.dart';

typedef LanJson = Map<String, dynamic>;

class LanPeer {
  LanPeer(this.id, this.name, this.platform, this.pin);
  final String id, name, platform, pin;
  String? address, alias, token;
  bool trusted = false;
  // Only authenticated probes supply occupancy. Never persist a busy flag.
  String usage = '';
  bool get localSession => online && usage == 'lan';
  bool get accountSession => online && usage == 'account';
  DateTime? lastSeen, profileTime;
  DeviceDetails? details;
  DeviceSoftware? software;
  Uint8List? wallpaper;
  LanJson? wake;
  bool tools = false, loading = false;
  List<QuickLaunchApp> apps = const [];
  bool get desktop => ORRemote.supportsHostPlatform(platform);
  bool get online =>
      desktop &&
      trusted &&
      token != null &&
      address != null &&
      lastSeen != null;
  LanJson get identity => {
    'id': id,
    'name': name,
    'platform': platform,
    'pin': pin,
  };
  LanJson get saved => {
    ...identity,
    'alias': ?alias,
    'address': ?address,
    'details': ?details?.toJson(),
    'wake': ?wake,
    'apps': [
      for (final app in apps) {'appId': app.appId, 'name': app.name},
    ],
  };
  static LanPeer? parse(dynamic json) {
    if (json case {
      'id': final String id,
      'name': final String name,
      'platform': final String platform,
      'pin': final String pin,
    }) {
      if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(id) ||
          !RegExp(r'^[a-f0-9]{64}$').hasMatch(pin) ||
          name.trim().isEmpty ||
          name.length > 256) {
        return null;
      }
      return LanPeer(id, name, platform, pin);
    }
    return null;
  }

  RemoteDevice merge(RemoteDevice? account) {
    final a = account;
    return RemoteDevice(
      id: id,
      name: a?.name ?? alias ?? name,
      platform: platform,
      online: online || a?.online == true,
      busy: localSession || accountSession || a?.busy == true,
      lanBusy: localSession || a?.lanBusy == true,
      accepts: online || a?.accepts == true,
      filesOnline: online || a?.filesOnline == true,
      renamed: a?.renamed ?? alias != null,
      assistId: a?.assistId,
      controllerId: a?.controllerId,
      controllerName: a?.controllerName,
      controllerPlatform: a?.controllerPlatform,
      quickLaunchVersion: a?.quickLaunchVersion,
      displayReady: a?.displayReady ?? false,
      wallpaperVersion: a?.wallpaperVersion,
      lastSeen: a?.lastSeen ?? 0,
      software: a?.software ?? software,
      details: a?.details ?? details,
      tools: a?.tools ?? tools,
      canWake: a?.canWake ?? (wake != null),
    );
  }
}

/// Pairings belong to this installation. No server URL, credential or account
/// state is written into the directory or included in discovery records.
class LanDirectory with WidgetsBindingObserver {
  LanDirectory(this.changed);
  final VoidCallback changed;
  static const _type = '_openremote._tcp';
  late final LanIdentity _identity;
  bool identityUnavailable = false;
  static const _store = 'lan.pairs.v1', _share = 'lan.visible.v1';
  static const _macFileIdentity = 'lan.identity.file.v1';
  final paired = <String, LanPeer>{}, seen = <String, LanPeer>{};
  final _manual = <String>{};
  String? _requestedAddress;
  Timer? _addressTimeout;
  final _addresses = <String>{};
  List<String> get addresses => _addresses.toList();
  String origin = '', hostToken = '';
  bool visible = false, failed = false, discoverFailed = false;
  String? pairing;
  bool identityMigrated = false;
  String? question;
  Future<bool> Function(LanPeer, String, bool)? confirm;
  VoidCallback? dismiss;
  VoidCallback? pairingFailed;
  void Function(String, String)? prepare;
  VoidCallback? disconnected;
  void Function(String ref)? handoffEnded;
  String _usage = '';

  void reportUsage(String usage) {
    _usage = usage;
    if (ready) _bridge?.send({'kind': 'occupancy', 'operation': usage});
  }

  bool _closed = false, _foreground = true, _starting = false;
  int _epoch = 0;
  FilesProcess? _bridge;
  int port = 0;
  nsd.Discovery? _search;
  nsd.Registration? _ad;
  Timer? _poll, _retry, _searchFeedback;
  StreamSubscription<bool>? _path;
  late SharedPreferences _prefs;
  late LocalDevice _device;
  bool get ready => origin.isNotEmpty;
  bool get active => _bridge != null;
  bool get searching =>
      _searchFeedback?.isActive == true ||
      (!ready && !failed && (_starting || active));
  String? access(String id) =>
      ready && paired[id]?.online == true ? paired[id]?.token : null;

  List<MockDevice> merge(List<MockDevice> account, String? self) {
    if (paired.isEmpty) return account;
    final remaining = Map.of(paired);
    return [
      for (final d in account)
        if (remaining.remove(d.id) case final p?
            when !d.isThis &&
                (d.remote?.platform ?? d.platform.name) == p.platform)
          MockDevice.fromRemote(p.merge(d.remote), thisId: self)
        else
          d,
      for (final p in remaining.values)
        if (p.id != self) MockDevice.fromRemote(p.merge(null), thisId: self),
    ];
  }

  Future<void> start(SharedPreferences prefs, LocalDevice d) async {
    if (_closed) return;
    _prefs = prefs;
    _device = d;
    _identity = LanIdentity(prefs, d.id, macOS: Platform.isMacOS);
    if (Platform.isMacOS) {
      await _identity.removeLegacyMacReference();
      if (prefs.getBool(_macFileIdentity) != true) {
        if ((prefs.getStringList(_store) ?? const []).isNotEmpty) {
          // The old keychain identity cannot be read without a password
          // prompt. Start a fresh owner-only file identity and pair again.
          await prefs.remove(_store);
          identityMigrated = true;
        }
        await prefs.setBool(_macFileIdentity, true);
      }
    }
    visible = ORRemote.supported && (prefs.getBool(_share) ?? true);
    for (final raw in prefs.getStringList(_store) ?? const <String>[]) {
      try {
        final data = jsonDecode(raw) as LanJson;
        final p = LanPeer.parse(data);
        if (p == null || p.id == d.id) continue;
        p.alias = data['alias'] as String?;
        p.address = data['address'] as String?;
        p.details = DeviceDetails.fromJson(data['details']);
        p.wake = data['wake'] as LanJson?;
        p.apps = (data['apps'] as List? ?? const [])
            .map(QuickLaunchApp.fromNative)
            .nonNulls
            .toList();
        paired[p.id] = p;
      } catch (_) {
        continue;
      }
    }
    WidgetsBinding.instance.addObserver(this);
    _path = watchNetworkPath().listen((_) {
      for (final peer in paired.values) {
        peer.lastSeen = null;
      }
      seen.clear();
      changed();
      unawaited(_discover());
    });
    changed();
    await _launch();
  }

  Future<void> _launch() async {
    if (_closed || _starting || active) return;
    _starting = true;
    try {
      identityUnavailable = false;
      if (failed) {
        failed = discoverFailed = false;
        changed();
      }
      // Linux/macOS keep their per-installation key inside the native helper's
      // owner-only file; other platforms use the native secure vault.
      final seed = Platform.isLinux || Platform.isMacOS
          ? ''
          : await _identity.load(hasPairs: paired.isNotEmpty);
      final name = await resolveLocalDeviceName().timeout(
        const Duration(seconds: 2),
        onTimeout: () => _device.name,
      );
      if (_closed) return;
      final bridge = await FilesProcess.start(
        'lan',
        'openremote://local-network-v1',
      );
      if (_closed) {
        bridge.stop();
        return;
      }
      _bridge = bridge;
      void end() {
        if (_bridge != bridge) return;
        _bridge = null;
        bridge.stop();
        origin = '';
        hostToken = '';
        port = 0;
        for (final p in paired.values) {
          p.token = null;
          p.lastSeen = null;
        }
        seen.clear();
        _poll?.cancel();
        unawaited(_stopDiscovery());
        _cancelPending();
        disconnected?.call();
        _failed();
      }

      bridge.events.listen(
        (e) {
          if (_bridge == bridge && !_closed) _receive(e);
        },
        onError: (Object _) => end(),
        onDone: end,
        cancelOnError: true,
      );
      bridge.send({
        'kind': 'init',
        'device': {
          ..._device.toJson(),
          'name': name.isEmpty ? _device.name : name,
        },
        'seed': seed,
        'host': ORRemote.supported,
        'visible': visible,
        'peers': [for (final p in paired.values) p.identity],
      });
    } on LanIdentityUnavailable {
      // A rejected system prompt must not be reopened by the retry timer.
      if (!_closed) {
        identityUnavailable = failed = true;
        changed();
      }
    } on MissingPluginException {
      if (!_closed) {
        failed = true;
        changed();
      }
    } on FileHelperUnavailable {
      if (!_closed) {
        failed = true;
        changed();
      }
    } catch (_) {
      _failed();
    } finally {
      _starting = false;
    }
  }

  void _failed() {
    if (_closed) return;
    failed = true;
    pairing = null;
    changed();
    _retry?.cancel();
    _retry = Timer(const Duration(seconds: 30), _launch);
  }

  int _serial = 0;
  final _pending = <String, Completer<LanJson?>>{};
  Future<LanJson?> Function(LanPeer peer, String op, String ref)? serve;
  Future<bool> Function(String name)? approveCatalog;

  void _cancelPending() {
    for (final call in _pending.values) {
      if (!call.isCompleted) call.complete(null);
    }
    _pending.clear();
  }

  Future<LanJson> call(String id, String operation) async {
    final peer = paired[id];
    const denied = ORClientFailure('lan_unavailable');
    if (peer == null || !ready || (!peer.online && operation != 'wake')) {
      throw denied;
    }
    final ref = (++_serial).toString();
    final result = Completer<LanJson?>();
    _pending[ref] = result;
    try {
      _bridge!.send({
        'kind': 'call',
        'operation': operation,
        'id': id,
        'ref': ref,
        if (operation == 'wake') 'wake': peer.wake,
      });
      final answer = await result.future.timeout(
        const Duration(seconds: 50),
        onTimeout: () => null,
      );
      if (_closed || peer != paired[id] || answer == null) throw denied;
      return answer;
    } finally {
      _pending.remove(ref);
    }
  }

  Future<void> _respond(String id, String op, String ref) async {
    final peer = paired[id], bridge = _bridge;
    LanJson? data;
    try {
      if (peer != null && ORRemote.supported) {
        data = await serve?.call(peer, op, ref);
      }
    } catch (_) {
      data = null;
    }
    if (!_closed && bridge == _bridge) {
      bridge?.send({
        'kind': 'reply',
        'ref': ref,
        'data': peer == paired[id] ? data : null,
      });
    }
  }

  Future<void> _profile(LanPeer peer) async {
    if (!peer.online || peer.loading) return;
    peer.loading = true;
    try {
      final info = await call(peer.id, 'profile');
      final data = info['data'] as LanJson;
      final encoded = data['wallpaper'];
      peer.details = DeviceDetails.fromJson(data['details']);
      peer.software = DeviceSoftware.fromJson(data);
      peer.tools = data['tools'] == true;
      peer.wake = info['wake'] as LanJson?;
      peer.wallpaper = encoded is String && encoded.length <= 400000
          ? base64Decode(encoded)
          : null;
      peer.profileTime = DateTime.now();
      await _save();
      if (!_closed) changed();
    } catch (_) {
      // The host can go offline while gathering its display metadata.
    } finally {
      peer.loading = false;
    }
  }

  Future<List<QuickLaunchApp>> catalog(String id) async {
    final info = await call(id, 'catalog');
    final items = info['data']['apps'];
    if (items is! List) {
      throw const ORClientFailure(ORClientFailure.invalidResponse);
    }
    return items.map(QuickLaunchApp.fromNative).nonNulls.toList();
  }

  Future<QuickLaunchList> pinApps(String id, List<QuickLaunchApp> items) async {
    final p = paired[id];
    if (p == null || items.length > maxQuickLaunchApps) {
      throw const ORClientFailure(ORClientFailure.invalidRequest);
    }
    p.apps = List.unmodifiable(items);
    await _save();
    return QuickLaunchList('', p.apps);
  }

  void _receive(LanJson e) {
    final id = e['id'] as String?;
    switch (e['kind']) {
      case 'result':
        final pending = _pending.remove(e['ref']);
        pending?.complete(e['data'] is LanJson ? e : null);
        return;
      case 'handoff':
        if (id != null && (e['mode'] == 'control' || e['mode'] == 'view')) {
          unawaited(_respond(id, 'handoff-${e['mode']}', e['ref'] as String));
        }
        return;
      case 'handoff-ended':
        handoffEnded?.call(e['ref'] as String);
        return;
      case 'request':
        if (id != null) {
          unawaited(_respond(id, e['operation'] as String, e['ref'] as String));
        }
        return;
      case 'ready':
        failed = false;
        origin = e['origin'] as String;
        hostToken = e['token'] as String;
        port = e['port'] as int;
        reportUsage(_usage);
        for (final p in paired.values) {
          p.token = (e['bindings'] as Map)[p.id] as String?;
          _authorizePair(p);
        }
        unawaited(_discover());
        _poll?.cancel();
        _poll = Timer.periodic(const Duration(seconds: 10), (_) => _probe());
      case 'seen':
        final p = LanPeer.parse(e['device']);
        if (p == null || p.id == _device.id || !p.desktop) return;
        final device = paired[p.id] ?? p;
        if (device.pin != p.pin || device.platform != p.platform) return;
        final usage = e['trusted'] == true && e['usage'] is String
            ? e['usage'] as String
            : '';
        final updated =
            device.usage != usage ||
            device.lastSeen == null ||
            device.address != e['address'] ||
            device.trusted != (e['trusted'] == true);
        device.usage = usage;
        device.lastSeen = DateTime.now();
        device.address = e['address'] as String;
        device.trusted = e['trusted'] == true;
        seen[p.id] = device;
        if (device.online &&
            (updated ||
                device.profileTime == null ||
                DateTime.now().difference(device.profileTime!) >
                    const Duration(minutes: 5))) {
          unawaited(_profile(device));
        }
        if (_requestedAddress == device.address) {
          _requestedAddress = null;
          _addressTimeout?.cancel();
          if (!device.trusted) pair(device);
        }
        if (!updated) return;
        if (paired.containsKey(p.id) && device.trusted) unawaited(_save());
      case 'confirm':
        final d = LanPeer.parse(e['device']);
        if (d == null || id == null) return;
        question = id;
        unawaited(_ask(id, d, e['code'] as String, e['incoming'] == true));
      case 'dismiss':
        if (question == id) {
          question = null;
          dismiss?.call();
        }
      case 'paired':
        final d = LanPeer.parse(e['device']);
        if (d == null) return;
        final old = seen[d.id];
        d.token = e['token'] as String;
        d.trusted = true;
        if (old != null && old.pin == d.pin) {
          d.address = old.address;
          d.lastSeen = old.lastSeen;
          seen[d.id] = d;
        }
        paired[d.id] = d;
        unawaited(_profile(d));
        pairing = null;
        _authorizePair(d);
        unawaited(_save());
        _probe();
      case 'failed':
        pairing = null;
        pairingFailed?.call();
      case 'prepare':
        if (id != null && paired.containsKey(id)) {
          prepare?.call(e['role'] as String, id);
        }
      default:
        return;
    }
    changed();
  }

  Future<void> _ask(String id, LanPeer p, String code, bool incoming) async {
    var allow = false;
    try {
      if (await confirm?.call(p, code, incoming) == true &&
          !_closed &&
          question == id) {
        try {
          await _identity.confirm();
          identityUnavailable = false;
          allow = true;
        } catch (_) {
          identityUnavailable = true;
          if (incoming && !_closed) pairingFailed?.call();
        }
      }
    } finally {
      if (!_closed && question == id) {
        _bridge?.send({'kind': 'answer', 'id': id, 'allow': allow});
        question = null;
      }
    }
  }

  void pair(LanPeer p) {
    if (_closed || !ready || pairing != null || p.address == null) return;
    pairing = p.id;
    _bridge?.send({'kind': 'pair', 'address': p.address, 'device': p.identity});
    changed();
  }

  void forget(String id) {
    _bridge?.send({'kind': 'forget', 'id': id});
    final p = paired.remove(id);
    if (p != null) {
      p.token = null;
      p.trusted = false;
    }
    unawaited(_save());
    changed();
  }

  void rename(String id, String name) {
    paired[id]?.alias = name;
    unawaited(_save());
    changed();
  }

  // A binding is issued by the local helper for a saved or newly confirmed
  // pair. A discovery result alone must never grant access.
  void _authorizePair(LanPeer peer) {
    if (peer.token == null || paired[peer.id] != peer) return;
    _bridge?.send({'kind': 'auto', 'id': peer.id, 'allow': true});
  }

  Future<void> _save() async {
    if (!await _prefs.setStringList(_store, [
          for (final p in paired.values) jsonEncode(p.saved),
        ]) &&
        !_closed) {
      failed = true;
      changed();
    }
  }

  void setVisible(bool value) {
    if (!ready) return;
    visible = value;
    _bridge?.send({'kind': 'visible', 'visible': value});
    _prefs.setBool(_share, value).ignore();
    changed();
    unawaited(_discover());
  }

  Future<void> _stopDiscovery() async {
    _epoch++;
    _searchFeedback?.cancel();
    final prev = _search, ad = _ad;
    _search = null;
    _ad = null;
    if (prev != null) await nsd.stopDiscovery(prev).catchError((Object _) {});
    if (ad != null) await nsd.unregister(ad).catchError((Object _) {});
  }

  Future<void> _discover() async {
    final stop = _stopDiscovery();
    final epoch = _epoch;
    bool current() => !_closed && _foreground && ready && _epoch == epoch;
    if (!current()) return stop;
    discoverFailed = false;
    // Allow a retry if the platform never acknowledges a discovery request.
    _searchFeedback = Timer(const Duration(seconds: 9), changed);
    changed();
    await stop;
    if (!current()) return;
    _probe();
    if (port > 0) {
      try {
        final ips = await NetworkInterface.list(type: InternetAddressType.IPv4);
        if (!current()) return;
        _addresses
          ..clear()
          ..addAll(
            ips
                .expand((i) => i.addresses)
                .map((a) => a.address)
                .where(isQrPairingAddress)
                .map((ip) => '$ip:$port'),
          );
        changed();
        if (visible || paired.isNotEmpty) {
          final reg = await nsd.register(
            nsd.Service(name: 'OpenRemote-$port', type: _type, port: port),
          );
          if (!current()) {
            await nsd.unregister(reg);
            return;
          }
          _ad = reg;
        }
      } catch (_) {
        if (!current()) return;
        discoverFailed = true;
      }
    }
    if (!current()) return;
    try {
      final d = await nsd.startDiscovery(
        _type,
        ipLookupType: nsd.IpLookupType.v4,
      );
      if (!current()) {
        await nsd.stopDiscovery(d);
        return;
      }
      _search = d;
      d.addListener(_probe);
      _probe();
    } catch (_) {
      if (!current()) return;
      discoverFailed = true;
    }
    if (!current()) return;
    // Discovery keeps listening. Only show progress for the initial replies,
    // never for background probes or subsequent service updates.
    if (searching) {
      _searchFeedback?.cancel();
      if (!discoverFailed) {
        _searchFeedback = Timer(const Duration(seconds: 1), changed);
      }
    }
    changed();
  }

  void refresh() {
    if (_closed || !_foreground || searching) return;
    if (active) {
      unawaited(_discover());
    } else {
      unawaited(_launch());
    }
  }

  bool addAddress(String raw) {
    final parts = raw.trim().split(':');
    if (parts.length != 2 ||
        !isQrPairingAddress(parts.first) ||
        parts.first.startsWith('100.')) {
      return false;
    }
    final value = int.tryParse(parts.last) ?? 0;
    if (value <= 0 || value > 65535) return false;
    if (_addresses.contains('${parts.first}:$value')) return false;
    if (_manual.length >= 16) _manual.remove(_manual.first);
    _manual.add('${parts.first}:$value');
    _requestedAddress = '${parts.first}:$value';
    _addressTimeout?.cancel();
    _addressTimeout = Timer(const Duration(seconds: 9), () {
      _requestedAddress = null;
      if (!_closed) pairingFailed?.call();
    });
    _probe();
    return true;
  }

  void _probe() {
    if (!_foreground || _closed || !ready) return;
    final cutoff = DateTime.now().subtract(const Duration(seconds: 26));
    final expired = seen.values
        .where((p) => p.lastSeen == null || p.lastSeen!.isBefore(cutoff))
        .toList();
    for (final p in expired) {
      seen.remove(p.id);
      p.lastSeen = null;
    }
    if (expired.isNotEmpty) changed();
    final targets = {
      ..._manual,
      for (final p in paired.values)
        if (p.address != null) p.address!,
      for (final svc in _search?.services ?? const <nsd.Service>[])
        if (svc.port != null)
          for (final a in svc.addresses ?? const <InternetAddress>[])
            if (isQrPairingAddress(a.address)) '${a.address}:${svc.port}',
    }..removeAll(_addresses);
    for (final address in targets.take(48)) {
      _bridge?.send({'kind': 'probe', 'address': address});
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!FilesProcess.mobile) return;
    if (state == AppLifecycleState.paused) {
      _foreground = false;
      unawaited(_stopDiscovery());
    }
    if (state == AppLifecycleState.resumed) {
      _foreground = true;
      refresh();
    }
  }

  void dispose() {
    _closed = true;
    _addressTimeout?.cancel();
    _cancelPending();
    _poll?.cancel();
    _retry?.cancel();
    _path?.cancel().ignore();
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_stopDiscovery());
    _bridge?.stop();
    _bridge = null;
  }
}
