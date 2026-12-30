// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:openremote_ui/openremote_ui.dart';

import '../../logging/app_logger.dart';
import '../../strings.dart';
import 'remote_models.dart';
import 'session_multiscreen.dart';
import 'session_preferences.dart';
import 'virtual_display_editor.dart';

typedef SessionScaleChoice = ({int? percent, RemoteDisplayMode? mode, bool selected});

typedef SessionResolution = ({
  String? displayId,
  Size pixels,
  String? modeId,
  List<int> refreshRates,
});

class VirtualDisplayMode {
  const VirtualDisplayMode(this.size, this.refreshMilliHz);

  final Size size;
  final int? refreshMilliHz;

  static VirtualDisplayMode? fromJson(Object? json) {
    if (json case {
      'width': final int width,
      'height': final int height,
      'refreshMilliHz': final int refresh,
    }) {
      return VirtualDisplayMode(
        Size(width.toDouble(), height.toDouble()),
        refresh,
      );
    }
    return null;
  }

  /// Rates are in mHz. Never increase the rate if a lower timing exists.
  static int? compatibleRate(int? current, Iterable<int> rates) {
    int? lowest, floor;
    for (final rate in rates) {
      if (rate <= 0) continue;
      if (rate == current) return current;
      if (lowest == null || rate < lowest) lowest = rate;
      if (current != null && rate < current && (floor == null || rate > floor)) {
        floor = rate;
      }
    }
    return floor ?? lowest;
  }

  static String refreshLabel(int rate) =>
      '${(rate / 1000).toStringAsFixed(3).replaceFirst(RegExp(r'\.?0+$'), '')} Hz';

  String get label {
    final dimensions = '${size.width.toInt()} × ${size.height.toInt()}';
    final rate = refreshMilliHz;
    return rate == null ? dimensions : '$dimensions @ ${refreshLabel(rate)}';
  }

  bool matches(Size size, int refresh) =>
      this.size == size && refreshMilliHz == refresh;
}

class VirtualDisplayResolution {
  const VirtualDisplayResolution(this.size, this.refreshRates);

  final Size size;
  final List<int> refreshRates;
}

class SessionDisplay {
  const SessionDisplay({
    required this.id,
    required this.name,
    required this.size,
    required this.primary,
    required this.virtual,
    required this.canRemove,
    required this.canResize,
    required this.scale,
    required this.scales,
    this.canSetPrimary = false,
    this.recommendedScale,
    this.modeId,
    this.refreshMilliHz,
    this.actualRefreshMilliHz,
    this.modeBackingScale,
    this.systemScale,
    this.pixelSizeReported = false,
    this.currentMode,
    this.virtualModes = const [],
  });

  final String id;
  final String name;
  final Size size;
  final bool primary;
  final bool pixelSizeReported;
  final bool canSetPrimary;
  final bool virtual;
  final bool canRemove;
  final bool canResize;
  final int? scale;
  final List<int> scales;
  final int? recommendedScale;
  final String? modeId;
  final int? refreshMilliHz, actualRefreshMilliHz, modeBackingScale, systemScale;
  final VirtualDisplayMode? currentMode;
  final List<VirtualDisplayResolution> virtualModes;

  int? get effectiveRate =>
      currentMode?.refreshMilliHz ?? refreshMilliHz ?? actualRefreshMilliHz;

  int? rateFor(Size pixels) {
    // The active timing is known to work even if the advertised list is partial.
    if (pixels == (currentMode?.size ?? size)) return effectiveRate;
    final rates = virtualModes
        .where((mode) => mode.size == pixels)
        .expand((mode) => mode.refreshRates);
    return VirtualDisplayMode.compatibleRate(effectiveRate, rates) ?? effectiveRate;
  }
}

class SessionDisplays extends ChangeNotifier {
  SessionDisplays({
    this._preferences,
    this._macHost = false,
    this.onNotice,
    this.reconnectForSize,
  });

  // Only an explicit resize can start a reconnect. Keep its size in this
  // session until the new display list arrives, never in saved preferences.
  final bool Function()? reconnectForSize;
  ({Size size, int? scale})? _userResize;
  ({Size size, int? scale})? _resizeAfterReconnect;

  static const _lastScaleKey = 'virtualDisplayLastScale';
  static const _lastSystemScaleKey = 'virtualDisplayLastSystemScale';

  final SessionPreferences? _preferences;
  S Function()? strings;

  S get _strings => strings?.call() ?? S.ofSystem;
  final bool _macHost;
  List<SessionDisplay> _screens = const [];
  final _virtualLabels = <String, int>{};
  final _restoredScales = <String>{};
  final _restoredModes = <String>{};
  String? _current;
  String? _reportedCurrent;
  String? _pending;
  bool _pendingAdd = false;
  int? _pendingAddSystemScale;
  int? _windowsScaleAfterMode;
  ({String display, int? systemScale, int? windowsScale})? _deferredAdd;
  String? _primaryAfterSelection;
  ({String display, String key, int scale})? _pendingScale;
  ({String display, String key, int scale})? _pendingSystemScale;
  ({String display, String key, VirtualDisplayMode? requested})? _pendingMode;
  Timer? _listTimer;
  Timer? _progressTimer;
  bool _listTimedOut = false;
  bool _showProgress = false;
  bool _confirming = false;
  int _capacity = 0;
  int _sequence = 0;

  String? _waitingNotice;
  VoidCallback? _dismissWaitingNotice;
  bool _retryable = false;
  final VoidCallback? Function(String message, VoidCallback? retry)? onNotice;
  void Function(Map<String, Object> command)? send;

  List<SessionDisplay> get screens => _screens;
  bool get busy => _pending != null;
  bool get showProgress => _showProgress;
  bool get ready => _screens.isNotEmpty;
  bool get listTimedOut => _listTimedOut;
  bool get canAdd =>
      !busy &&
      _screens
              .where(
                (screen) =>
                    screen.virtual && (screen.canRemove || screen.canResize),
              )
              .length <
          _capacity;
  int get capacity => _capacity;
  SessionDisplay? get active =>
      _screens.where((screen) => screen.id == _current).firstOrNull;
  Size? get physicalSize =>
      _screens
          .where((screen) => !screen.virtual && screen.primary)
          .firstOrNull
          ?.size ??
      _screens.where((screen) => !screen.virtual).firstOrNull?.size;

  bool get mac => _macHost || active?.modeBackingScale != null;
  int? get refreshMilliHz => active?.effectiveRate;

  double _backingScale(SessionDisplay display) =>
      (display.modeBackingScale ?? (display.systemScale == 200 ? 2 : null) ??
          (_macHost && (display.scale ?? 100) > 100 ? 2 : 1)).toDouble();

  RemoteDisplayMode? physicalMode(RemoteStats stats) =>
      stats.modes.where((mode) => mode.id == (active?.modeId ?? stats.mode)).firstOrNull;

  Size? desktopSize(RemoteStats stats) {
    final display = active;
    if (display != null && display.virtual) {
      return display.currentMode?.size ?? display.size;
    }
    if (display?.pixelSizeReported == true) return display?.size;
    return physicalMode(stats)?.pixels ?? display?.size;
  }

  List<SessionResolution> resolutions(RemoteStats stats) {
    final display = active;
    if (display == null || !display.virtual) {
      final selected = physicalMode(stats);
      final byPixels = <Size, RemoteDisplayMode>{};
      for (final mode in stats.modes) {
        final existing = byPixels[mode.pixels];
        if (existing == null || mode.id == selected?.id ||
            (existing.id != selected?.id && mode.systemScale != null &&
                mode.systemScale == selected?.systemScale)) {
          byPixels[mode.pixels] = mode;
        }
      }
      return [
        for (final mode in byPixels.values)
          (displayId: display?.id, pixels: mode.pixels,
            modeId: mode.id, refreshRates: mode.refreshRates),
      ];
    }
    if (!display.canResize) return const [];
    final byPixels = <Size, Set<int>>{};
    if (display.currentMode != null) {
      for (final mode in display.virtualModes) {
        byPixels.putIfAbsent(mode.size, () => {}).addAll(mode.refreshRates);
      }
      final current = display.currentMode!;
      final rates = byPixels.putIfAbsent(current.size, () => {});
      if (current.refreshMilliHz case final rate?) rates.add(rate);
    } else {
      final portrait = display.size.width < display.size.height;
      byPixels[display.size] = {};
      for (final size in const [
        Size(3840, 2160), Size(2560, 1600), Size(2560, 1440), Size(1920, 1200),
        Size(1920, 1080), Size(1600, 900), Size(1280, 800), Size(1280, 720),
      ]) {
        byPixels[portrait ? size.flipped : size] = {};
      }
    }
    return [
      for (final entry in byPixels.entries)
        (displayId: display.id, pixels: entry.key,
          modeId: null, refreshRates: entry.value.toList()..sort((a, b) => b.compareTo(a))),
    ];
  }

  bool isCurrent(SessionResolution choice, RemoteStats stats) =>
      desktopSize(stats) == choice.pixels;

  SessionResolution? currentResolution(RemoteStats stats) =>
      resolutions(stats).where((choice) => isCurrent(choice, stats)).firstOrNull;

  List<SessionScaleChoice> scaleChoices(RemoteStats stats) {
    final display = active;
    if (!mac && (display?.scales.isNotEmpty == true || !stats.modes.any((mode) => mode.hiDpi))) {
      return [
        for (final value in display?.scales ?? const <int>[])
          (percent: value, mode: null, selected: value == display?.scale),
      ];
    }
    if (display?.virtual == true) {
      final current = display?.systemScale;
      if (current == null || display?.canResize != true) return const [];
      return [
        for (final value in const [100, 200])
          (percent: value, mode: null, selected: value == current),
      ];
    }
    final selected = physicalMode(stats);
    if (selected == null) return const [];
    final modes = {
      for (final mode in stats.modes)
        if (mode.pixels == selected.pixels) mode.id: mode,
    };
    return [
      if (modes.length > 1)
        for (final mode in modes.values)
          (percent: mode.systemScale, mode: mode, selected: mode.id == selected.id),
    ];
  }

  String scaleLabel(S s, SessionScaleChoice choice) =>
      switch (choice.percent) {
        final int percent when mac || choice.mode != null => '$percent%',
        final int percent => s.virtualScale(percent, recommended: percent == active?.recommendedScale),
        null => s.logicalDisplaySize(resolutionLabel(choice.mode!.size)),
      };

  bool canSetScale(SessionScaleChoice choice) {
    final pixels = active?.size;
    return !choice.selected && !(mac && active?.virtual == true && choice.percent == 200 &&
        pixels != null && (pixels.width.toInt().isOdd || pixels.height.toInt().isOdd));
  }

  void applyScale(SessionScaleChoice choice, ValueChanged<String> onPhysical) {
    if (busy || !canSetScale(choice)) return;
    if (choice.mode case final mode?) {
      final rate = refreshMilliHz;
      onPhysical(mode.atRefreshRate(mode.refreshRates.contains(rate) ? rate : null));
    } else if (active case final display?) {
      if (mac) {
        _request('display-config', display: display.id, systemScale: choice.percent,
            systemScaleKey: _systemScaleKey(display));
      } else {
        configure(display, scale: choice.percent);
      }
    }
  }

  bool applyResolution(SessionResolution choice, int? rate, ValueChanged<String> onPhysical) {
    final display = active;
    if (busy || display?.id != choice.displayId) return false;
    if (choice.modeId case final id?) {
      onPhysical(rate == null ? id : '$id@$rate');
    } else if (display != null && display.canResize && send != null) {
      configureMode(display, VirtualDisplayMode(choice.pixels, rate));
    } else {
      return false;
    }
    return true;
  }

  Future<bool> chooseResolution(
    BuildContext context,
    SessionResolution choice,
    ValueChanged<String> onPhysical,
  ) async {
    if (busy || active?.id != choice.displayId) return false;
    final current = refreshMilliHz;
    final rate = VirtualDisplayMode.compatibleRate(current, choice.refreshRates);
    final applied = applyResolution(choice, rate, onPhysical);
    if (applied) _notifyRateChange(context, current, rate);
    return applied;
  }

  void _notifyRateChange(BuildContext context, int? current, int? rate) {
    if (current == null || rate == null || current == rate || !context.mounted) return;
    onNotice?.call(S.of(context).displayRefreshAdjusted(
      VirtualDisplayMode.refreshLabel(current),
      VirtualDisplayMode.refreshLabel(rate),
    ), null);
  }

  bool chooseVirtualSelection(
    BuildContext context,
    SessionDisplay display, {
    required Size pixels,
    int? scalePercent,
  }) {
    final current = active;
    if (busy || send == null || current == null || current.id != display.id ||
        !current.canResize) {
      return false;
    }
    final rate = current.rateFor(pixels);
    applyVirtualSelection(
      current,
      pixels: pixels,
      scalePercent: scalePercent,
      refreshMilliHz: rate,
      userSelection: true,
    );
    _notifyRateChange(context, current.effectiveRate, rate);
    return true;
  }

  List<Size> advertisedVirtualSizes([SessionDisplay? display]) {
    final target =
        display ??
        _screens.where((s) => s.virtual && s.virtualModes.isNotEmpty).firstOrNull;
    if (target == null || target.virtualModes.isEmpty) return const [];
    return [for (final mode in target.virtualModes) mode.size];
  }

  List<int> supportedVirtualScales([SessionDisplay? display]) {
    if (mac) return const [100, 200];
    if (display != null) return List.unmodifiable(display.scales);
    final source = active?.scales.isNotEmpty == true
        ? active!
        : _screens.where((s) => s.virtual && s.scales.isNotEmpty).firstOrNull ??
            _screens.where((s) => s.scales.isNotEmpty).firstOrNull;
    return source == null ? const [] : List.unmodifiable(source.scales);
  }

  int? recommendedVirtualScale([SessionDisplay? display]) {
    if (mac) return null;
    if (display != null) return display.recommendedScale;
    final source = active?.scales.isNotEmpty == true
        ? active!
        : _screens.where((s) => s.virtual && s.scales.isNotEmpty).firstOrNull ??
            _screens.where((s) => s.scales.isNotEmpty).firstOrNull;
    return source?.recommendedScale;
  }

  int _nextVirtualSlot() {
    var number = 1;
    while (_virtualLabels.containsValue(number)) {
      number++;
    }
    return number;
  }

  /// Returns the user's last confirmed scale preference for this host (or
  /// [display] when editing an existing virtual display), filtered to the
  /// host's supported scales.
  int? rememberedVirtualScale([SessionDisplay? display]) {
    final prefs = _preferences;
    if (prefs == null || !prefs.hasHost) return null;
    final supported = supportedVirtualScales(display);
    if (supported.isEmpty) return null;
    int? saved;
    if (display != null) {
      final slotKey = mac ? _systemScaleKey(display) : _scaleKey(display);
      saved = slotKey == null ? null : prefs.read<int>(slotKey);
    }
    saved ??= prefs.read<int>(mac ? _lastSystemScaleKey : _lastScaleKey);
    if (saved == null && display == null) {
      final nextSlot = _nextVirtualSlot();
      final prefix = mac ? 'virtualDisplaySystemScale' : 'virtualDisplayScale';
      saved = prefs.read<int>('$prefix.$nextSlot');
    }
    return saved != null && supported.contains(saved) ? saved : null;
  }

  void _rememberScale(SessionDisplay display, int scale, {bool system = false}) {
    final prefs = _preferences;
    if (prefs == null || !prefs.hasHost || !display.virtual) return;
    final key = system ? _systemScaleKey(display) : _scaleKey(display);
    if (key != null) prefs.write(key, scale);
    prefs.write(system ? _lastSystemScaleKey : _lastScaleKey, scale);
  }

  Future<void> customResolution(BuildContext context, SessionDisplay display) async {
    final scales = supportedVirtualScales(display);
    final initialScale = mac
        ? (display.systemScale ?? rememberedVirtualScale(display) ?? 100)
        : (display.scale ??
            rememberedVirtualScale(display) ??
            display.recommendedScale ??
            (scales.isNotEmpty ? scales.first : null));
    final result = await showVirtualDisplayDialog(
      context,
      creating: false,
      initialPixels: display.currentMode?.size ?? display.size,
      initialScalePercent: initialScale,
      supportedScales: scales,
      recommendedScale: recommendedVirtualScale(display),
      isWindowsHost: !mac,
      advertisedModes: advertisedVirtualSizes(display),
      display: display,
    );
    final current = active;
    if (result == null || !context.mounted || current == null || current.id != display.id) return;
    chooseVirtualSelection(
      context,
      current,
      pixels: result.pixels,
      scalePercent: result.scalePercent,
    );
  }

  Future<void> addWithDialog(BuildContext context) async {
    if (!canAdd) return;
    final result = await showVirtualDisplayDialog(
      context,
      creating: true,
      initialScalePercent: rememberedVirtualScale(),
      supportedScales: supportedVirtualScales(),
      recommendedScale: recommendedVirtualScale(),
      isWindowsHost: !mac,
      advertisedModes: advertisedVirtualSizes(),
    );
    if (result == null || !context.mounted || !canAdd) return;
    add(result.pixels, scalePercent: result.scalePercent);
  }

  void reset() {
    _clearListWait();
    _screens = const [];
    _virtualLabels.clear();
    _restoredScales.clear();
    _restoredModes.clear();
    _current = null;
    _reportedCurrent = null;
    _primaryAfterSelection = null;
    _deferredAdd = null;
    _clearPending();
    _confirming = false;
    _capacity = 0;
    notifyListeners();
  }

  void waitForList() {
    if (ready || _listTimedOut || _listTimer != null) return;
    _listTimer = Timer(const Duration(seconds: 8), () {
      _listTimer = null;
      _listTimedOut = true;
      notifyListeners();
    });
  }

  void _clearListWait() {
    _listTimer?.cancel();
    _listTimer = null;
    _listTimedOut = false;
  }

  void _clearPending() {
    _clearWaitingNotice();
    _userResize = null;
    _pending = null;
    _pendingAdd = false;
    _pendingAddSystemScale = null;
    _windowsScaleAfterMode = null;
    _pendingScale = null;
    _pendingSystemScale = null;
    _pendingMode = null;
    _progressTimer?.cancel();
    _progressTimer = null;
    _showProgress = false;
  }

  void _clearWaitingNotice() {
    _dismissWaitingNotice?.call();
    _dismissWaitingNotice = null;
    _waitingNotice = null;
    _retryable = false;
  }

  @override
  void dispose() {
    _clearListWait();
    _clearPending();
    super.dispose();
  }

  void _request(
    String kind, {
    String? display,
    Size? size,
    int? scale,
    int? systemScale,
    int? refreshMilliHz,
    int? windowsScaleAfterMode,
    String? scaleKey,
    String? systemScaleKey,
    String? modeKey,
    VirtualDisplayMode? requestedMode,
  }) {
    final transport = send;
    if (busy || transport == null) return;
    AppLogger.log('setting_change', {
      'setting': 'display',
      if (size != null) 'width': size.width.round(),
      if (size != null) 'height': size.height.round(),
      'refreshMilliHz': ?refreshMilliHz,
      'systemScale': ?systemScale,
      'scale': ?scale,
    });
    final id = 'ds-${++_sequence}';
    _pending = id;
    _pendingAdd = kind == 'display-add';
    _pendingAddSystemScale = _pendingAdd ? systemScale : null;
    _windowsScaleAfterMode = windowsScaleAfterMode;
    _deferredAdd = null;
    if (display != null && scale != null && scaleKey != null) {
      _restoredScales.add(display);
      _pendingScale = (display: display, key: scaleKey, scale: scale);
    }
    if (display != null && systemScale != null && systemScaleKey != null) {
      _restoredScales.add(display);
      _pendingSystemScale = (display: display, key: systemScaleKey, scale: systemScale);
    }
    if (display != null && modeKey != null) {
      _restoredModes.add(display);
      _pendingMode = (display: display, key: modeKey, requested: requestedMode);
    }
    // Brief switches still gate input, but need no toolbar spinner.
    _showProgress = kind != 'display-set';
    if (!_showProgress) {
      _progressTimer = Timer(const Duration(milliseconds: 200), () {
        _showProgress = true;
        notifyListeners();
      });
    }
    _confirming = false;
    notifyListeners();
    transport({
      'kind': kind,
      'id': id,
      'display': ?display,
      if (size != null) 'width': size.width.round().clamp(320, 16384),
      if (size != null) 'height': size.height.round().clamp(240, 16384),
      'scale': ?scale,
      'systemScale': ?systemScale,
      'refreshMilliHz': ?refreshMilliHz,
    });
  }

  void select(SessionDisplay display) {
    if (display.id != _current) _request('display-set', display: display.id);
  }

  void setPrimary([SessionDisplay? display]) {
    final screen = display ?? active;
    if (busy ||
        send == null ||
        screen == null ||
        !screen.canSetPrimary ||
        screen.primary) {
      return;
    }
    if (screen.id != _current) {
      _primaryAfterSelection = screen.id;
      select(screen);
    } else {
      _request('display-primary', display: screen.id);
    }
  }

  void next() {
    if (_screens.length < 2) return;
    final index = _screens.indexWhere((screen) => screen.id == _current);
    select(_screens[(index + 1) % _screens.length]);
  }

  void add(Size size, {int? scalePercent, int? scale, int? systemScale}) {
    if (!canAdd) return;
    final resolvedSystemScale = systemScale ?? (mac ? scalePercent : null);
    final resolvedScale = scale ?? (!mac ? scalePercent : null);
    _request(
      'display-add',
      size: size,
      // Legacy Windows hosts silently discard add requests containing scale.
      scale: mac ? resolvedScale : null,
      windowsScaleAfterMode: mac ? null : resolvedScale,
      systemScale: resolvedSystemScale,
    );
  }

  /// Applies a ratio/device/scale selection to an existing virtual display.
  void applyVirtualSelection(
    SessionDisplay display, {
    required Size pixels,
    int? scalePercent,
    int? refreshMilliHz,
    bool userSelection = false,
  }) {
    if (busy || active?.id != display.id || !display.canResize) return;
    final rate = refreshMilliHz ?? display.rateFor(pixels);
    if (mac) {
      _request(
        'display-config',
        display: display.id,
        size: pixels,
        systemScale: scalePercent ?? display.systemScale ?? 100,
        systemScaleKey: _systemScaleKey(display),
        refreshMilliHz: rate,
        modeKey: _modeKey(display),
        requestedMode: VirtualDisplayMode(pixels, rate),
      );
    } else {
      final currentPixels = display.currentMode?.size ?? display.size;
      final rateUnchanged = rate == display.effectiveRate;
      if (pixels == currentPixels && rateUnchanged) {
        if (scalePercent != null) {
          if (scalePercent == display.scale) {
            _rememberScale(display, scalePercent);
          } else if (display.scales.contains(scalePercent)) {
            configure(display, scale: scalePercent);
          } else {
            onNotice?.call(_strings.virtualScaleUnavailable(scalePercent), null);
          }
        }
        return;
      }
      if (userSelection && reconnectForSize != null && _screens.length == 1 &&
          display.virtual && pixels != currentPixels &&
          !display.virtualModes.any((mode) => mode.size == pixels)) {
        _userResize = (size: pixels, scale: scalePercent);
      }
      _request(
        'display-config',
        display: display.id,
        size: pixels,
        // Windows may roll back the mode when DPI changes fail. Refresh
        // timing and scale also cannot share a display-config request.
        windowsScaleAfterMode: scalePercent,
        modeKey: _modeKey(display),
        refreshMilliHz: rateUnchanged ? null : rate,
        requestedMode: VirtualDisplayMode(pixels, rate),
      );
    }
  }

  void remove(SessionDisplay display) {
    if (display.canRemove) _request('display-remove', display: display.id);
  }

  void configure(SessionDisplay display, {Size? size, int? scale}) => _request(
    'display-config',
    display: display.id,
    size: size,
    scale: scale,
    scaleKey: scale == null ? null : _scaleKey(display),
    modeKey: size == null ? null : _modeKey(display),
  );

  String? _virtualKey(SessionDisplay display, String name) {
    if (_preferences?.hasHost != true || !display.virtual) return null;
    // A recreated virtual screen has a new native ID. Use its tab number.
    final number = _virtualLabels[display.id];
    return number == null ? null : '$name.$number';
  }

  String? _scaleKey(SessionDisplay display) =>
      _virtualKey(display, 'virtualDisplayScale');
  String? _modeKey(SessionDisplay display) =>
      _virtualKey(display, 'virtualDisplayMode');
  // macOS virtual screens switch between 100% and 200% (HiDPI) system scaling.
  String? _systemScaleKey(SessionDisplay display) =>
      _virtualKey(display, 'virtualDisplaySystemScale');

  void restoreScale() {
    final display = active;
    if (mac) {
      _restoreSystemScale(display);
      return;
    }
    if (display == null ||
        busy ||
        _restoredScales.contains(display.id) ||
        display.scale == null) {
      return;
    }
    final key = _scaleKey(display);
    final scale = key == null ? null : _preferences?.read<int>(key);
    if (scale == null || !display.scales.contains(scale)) return;
    _restoredScales.add(display.id);
    if (scale != display.scale) {
      _request('display-config', display: display.id, scale: scale);
    }
  }

  /// A recreated macOS virtual screen starts at its default mode and system
  /// scaling; restore both in one display-config request so restoring scaling
  /// cannot block restoring the saved resolution.
  void _restoreSystemScale(SessionDisplay? display) {
    if (display == null || busy || !display.virtual || !display.canResize ||
        _restoredScales.contains(display.id)) {
      return;
    }
    final current = display.systemScale;
    final key = _systemScaleKey(display);
    final saved = key == null ? null : _preferences?.read<int>(key);
    if (current == null || saved == null || (saved != 100 && saved != 200)) return;
    _restoredScales.add(display.id);

    VirtualDisplayMode? pendingMode;
    String? modeKey;
    if (display.currentMode != null && !_restoredModes.contains(display.id)) {
      final candidate = _savedMode(display);
      if (candidate != null) {
        _restoredModes.add(display.id);
        final rate = candidate.refreshMilliHz;
        if (rate != null && !display.currentMode!.matches(candidate.size, rate)) {
          pendingMode = candidate;
          modeKey = _modeKey(display);
        }
      }
    }

    final targetPixels = pendingMode?.size ?? display.size;
    final applyScale = saved != current &&
        (saved != 200 ||
            (!targetPixels.width.toInt().isOdd &&
                !targetPixels.height.toInt().isOdd));

    if (pendingMode != null) {
      _request(
        'display-config',
        display: display.id,
        size: pendingMode.size,
        refreshMilliHz: pendingMode.refreshMilliHz,
        systemScale: applyScale ? saved : current,
        systemScaleKey: applyScale ? key : null,
        modeKey: modeKey,
        requestedMode: pendingMode,
      );
      return;
    }
    if (applyScale) {
      _request('display-config', display: display.id, systemScale: saved, systemScaleKey: key);
    }
  }

  VirtualDisplayMode? _savedMode(SessionDisplay display) {
    final key = _modeKey(display);
    final saved = key == null ? null : _preferences?.read<String>(key);
    VirtualDisplayMode? mode;
    try {
      final data = saved == null ? null : jsonDecode(saved);
      mode = VirtualDisplayMode.fromJson(data);
      if (mode != null && mac && data is Map && data['pixelDimensions'] != true) {
        final storedBacking = data['backingScale'];
        // Legacy menus showed pixel dimensions. Preserve the number the user
        // selected as the desktop size when migrating that preference.
        final previousBacking = storedBacking == 2 ? 2.0 : 1.0;
        final size = mode.size / previousBacking * _backingScale(display);
        mode = VirtualDisplayMode(size, mode.refreshMilliHz);
      }
    } on FormatException {
      return null;
    }
    final rate = mode?.refreshMilliHz;
    if (mode == null || rate == null || rate < 1000 || rate > 1000000 ||
        mode.size.width < 320 || mode.size.width > 16384 ||
        mode.size.height < 240 || mode.size.height > 16384) {
      return null;
    }
    return mode;
  }

  void configureMode(SessionDisplay display, VirtualDisplayMode mode) {
    final rate = mode.refreshMilliHz;
    if (active?.id != display.id ||
        !display.canResize ||
        (rate != null && display.currentMode == null)) {
      return;
    }
    final legacySize = mac && rate == null && display.systemScale == null
        ? mode.size / _backingScale(display) * ((display.scale ?? 100) / 100)
        : mode.size;
    _request(
      'display-config',
      display: display.id,
      size: legacySize,
      refreshMilliHz: rate,
      systemScale: display.systemScale,
      modeKey: _modeKey(display),
      requestedMode: mode,
    );
  }

  /// Restore the last confirmed mode after a virtual screen is recreated.
  void restoreMode() {
    final display = active;
    if (display == null || busy || !display.canResize ||
        display.currentMode == null || _restoredModes.contains(display.id)) {
      return;
    }
    final mode = _savedMode(display);
    if (mode == null) return;
    final rate = mode.refreshMilliHz!;
    final key = _modeKey(display);
    _restoredModes.add(display.id);
    if (!display.currentMode!.matches(mode.size, rate)) {
      // Changing resolution on Windows can reset DPI to the new mode's
      // recommended scale; re-check the saved scale after the mode confirms.
      if (!mac) _restoredScales.remove(display.id);
      _request('display-config', display: display.id, size: mode.size,
          refreshMilliHz: rate, systemScale: display.systemScale, modeKey: mac ? key : null,
          requestedMode: mode);
    }
  }

  /// Restores saved virtual display settings in the platform-safe order:
  /// macOS combines system scale + mode into one request, while Windows must
  /// apply the saved resolution first so Windows doesn't wipe DPI on resize.
  void restoreSaved() {
    final resize = _resizeAfterReconnect;
    if (resize != null) {
      final display = active;
      if (busy || send == null || display == null) return;
      _resizeAfterReconnect = null;
      if (!mac && _screens.length == 1 && display.virtual && display.canResize &&
          display.virtualModes.any((mode) => mode.size == resize.size)) {
        _restoredModes.add(display.id);
        _restoredScales.add(display.id);
        applyVirtualSelection(display, pixels: resize.size, scalePercent: resize.scale);
        return;
      }
      onNotice?.call(S.ofSystem.virtualSizeUnavailable, null);
    }
    if (mac) {
      restoreScale();
      restoreMode();
    } else {
      restoreMode();
      restoreScale();
    }
  }

  void retry() {
    if (_pending case final id? when _retryable) {
      _clearWaitingNotice();
      _confirming = false;
      notifyListeners();
      send?.call({'kind': 'display-retry', 'id': id});
    }
  }

  void _saveVirtualMode(SessionDisplay display, VirtualDisplayMode mode, int rate) {
    final key = _modeKey(display);
    if (key == null) return;
    _preferences?.write(key, jsonEncode({
      'width': mode.size.width.toInt(),
      'height': mode.size.height.toInt(),
      'refreshMilliHz': rate,
      if (mac) 'pixelDimensions': true,
    }));
  }

  bool _finishConfirmedAdd(
    SessionDisplay added, {
    int? systemScale,
    int? windowsScale,
  }) {
    _restoredModes.add(added.id);
    _restoredScales.add(added.id);
    final mode = added.currentMode;
    final rate = mode?.refreshMilliHz;
    if (mode != null && rate != null) {
      _saveVirtualMode(added, mode, rate);
    }
    if (mac) {
      final appliedScale = added.systemScale ?? systemScale;
      if (appliedScale == 100 || appliedScale == 200) {
        _rememberScale(added, appliedScale!, system: true);
      }
      return false;
    }
    if (windowsScale != null) {
      if (added.scale != windowsScale && added.scales.contains(windowsScale)) {
        configure(added, scale: windowsScale);
        return true;
      }
      if (added.scale == windowsScale) {
        _rememberScale(added, windowsScale);
      } else if ((added.scale ?? 100) != windowsScale) {
        onNotice?.call(S.ofSystem.virtualScaleUnavailable(windowsScale), null);
      }
    } else if (added.scale case final int liveScale) {
      _rememberScale(added, liveScale);
    }
    return false;
  }

  void handle(Map<String, Object?> event) {
    if (event['kind'] == 'display-list') {
      final rows = event['displays'];
      if (rows is! List) return;
      _screens = [
        for (final row in rows)
          if (row is Map &&
              row['id'] is String &&
              row['name'] is String &&
              row['width'] is num &&
              row['height'] is num)
            SessionDisplay(
              id: row['id'] as String,
              name: row['name'] as String,
              size: Size(
                ((row['pixelWidth'] ?? row['width']) as num).toDouble(),
                ((row['pixelHeight'] ?? row['height']) as num).toDouble(),
              ),
              primary: row['primary'] == true,
              pixelSizeReported: row['pixelWidth'] is num && row['pixelHeight'] is num,
              canSetPrimary: row['canSetPrimary'] == true,
              virtual: row['virtual'] == true,
              canRemove: row['canRemove'] == true,
              canResize: row['canResize'] == true,
              scale: (row['scale'] as num?)?.toInt(),
              recommendedScale: (row['recommendedScale'] as num?)?.toInt(),
              modeId: row['modeId'] as String?,
              refreshMilliHz: row['refreshMilliHz'] as int?,
              actualRefreshMilliHz: row['actualRefreshMilliHz'] as int?,
              modeBackingScale: row['modeBackingScale'] as int?,
              systemScale: switch (row['systemScale']) {100 => 100, 200 => 200, _ => null},
              currentMode: VirtualDisplayMode.fromJson(row['currentMode']),
              virtualModes: [
                if (row['virtualModes'] case final List modes)
                  for (final mode in modes)
                    if (mode case {
                      'width': final int width,
                      'height': final int height,
                      'refreshRates': final List rates,
                    })
                      VirtualDisplayResolution(
                        Size(width.toDouble(), height.toDouble()),
                        rates.whereType<int>().toList(),
                      ),
              ],
              scales:
                  (row['scales'] as List?)
                      ?.whereType<num>()
                      .map((n) => n.toInt())
                      .toList() ??
                  const [],
            ),
      ];
      if (ready) _clearListWait();
      final virtual = _screens
          .where((screen) => screen.virtual)
          .map((screen) => screen.id)
          .toSet();
      _virtualLabels.removeWhere((id, _) => !virtual.contains(id));
      _restoredScales.removeWhere((id) => !virtual.contains(id));
      _restoredModes.removeWhere((id) => !virtual.contains(id));
      for (final id in virtual) {
        _virtualLabels.putIfAbsent(id, () {
          var number = 1;
          while (_virtualLabels.containsValue(number)) {
            number++;
          }
          return number;
        });
      }
      _reportedCurrent = event['current'] as String?;
      if (!busy) _current = _reportedCurrent;
      _capacity = (event['maxVirtual'] as num?)?.toInt() ?? 0;
      if (!busy && _deferredAdd != null) {
        final deferred = _deferredAdd!;
        final matched = _screens
            .where((screen) => screen.id == deferred.display && screen.virtual)
            .firstOrNull;
        if (matched != null) {
          _deferredAdd = null;
          _current = matched.id;
          if (_finishConfirmedAdd(
            matched,
            systemScale: deferred.systemScale,
            windowsScale: deferred.windowsScale,
          )) {
            return;
          }
        }
      }
      notifyListeners();
      return;
    }
    final id = _pending;
    if (id == null || event['id'] != id) return;
    switch (event['kind']) {
      case 'display-frame':
        if (_confirming) return;
        _confirming = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (_pending == id) send?.call({'kind': 'display-confirm', 'id': id});
        });
        WidgetsBinding.instance.ensureVisualUpdate();
      case 'display-confirmed':
        _current = event['display'] as String?;
        final wasAdd = _pendingAdd;
        final addSystemScale = _pendingAddSystemScale;
        final desiredScale = _windowsScaleAfterMode;
        final pendingScale = _pendingScale;
        final pendingSystemScale = _pendingSystemScale;
        final pendingMode = _pendingMode;
        final screen = active;
        if (pendingScale != null &&
            screen != null &&
            screen.virtual &&
            (screen.id == pendingScale.display || !mac) &&
            (screen.scale == pendingScale.scale || screen.scale == null)) {
          final key = screen.id == pendingScale.display
              ? pendingScale.key
              : (_scaleKey(screen) ?? pendingScale.key);
          _preferences?.write(key, pendingScale.scale);
          _preferences?.write(_lastScaleKey, pendingScale.scale);
        }
        if (pendingSystemScale != null &&
            screen != null &&
            screen.virtual &&
            (screen.id == pendingSystemScale.display || mac) &&
            (screen.systemScale == pendingSystemScale.scale ||
                screen.systemScale == null)) {
          final key = screen.id == pendingSystemScale.display
              ? pendingSystemScale.key
              : (_systemScaleKey(screen) ?? pendingSystemScale.key);
          _preferences?.write(key, pendingSystemScale.scale);
          _preferences?.write(_lastSystemScaleKey, pendingSystemScale.scale);
        }
        if (pendingMode != null &&
            screen != null &&
            screen.virtual &&
            (screen.id == pendingMode.display || !mac)) {
          final mode = screen.currentMode;
          final rate = mode?.refreshMilliHz;
          final requested = pendingMode.requested;
          if (mode != null &&
              rate != null &&
              (requested == null || requested.matches(mode.size, rate))) {
            final key = screen.id == pendingMode.display
                ? pendingMode.key
                : (_modeKey(screen) ?? pendingMode.key);
            _preferences?.write(key, jsonEncode({
              'width': mode.size.width.toInt(),
              'height': mode.size.height.toInt(),
              'refreshMilliHz': rate,
              if (mac) 'pixelDimensions': true,
            }));
          }
        }
        _clearPending();
        if (wasAdd) {
          if (screen != null && screen.virtual) {
            if (_finishConfirmedAdd(
              screen,
              systemScale: addSystemScale,
              windowsScale: desiredScale,
            )) {
              return;
            }
          } else if (_current case final addedId?) {
            _restoredModes.add(addedId);
            _restoredScales.add(addedId);
            _deferredAdd = (
              display: addedId,
              systemScale: addSystemScale,
              windowsScale: desiredScale,
            );
          }
        } else if (desiredScale != null && screen != null && screen.virtual) {
          _restoredScales.add(screen.id);
          if (screen.scale != desiredScale && screen.scales.contains(desiredScale)) {
            configure(screen, scale: desiredScale);
            return;
          }
          if (screen.scale == desiredScale) {
            _rememberScale(screen, desiredScale);
          } else if ((screen.scale ?? 100) != desiredScale) {
            onNotice?.call(_strings.virtualScaleUnavailable(desiredScale), null);
          }
        }
        final target = _primaryAfterSelection;
        _primaryAfterSelection = null;
        if (target != null && _current == target) {
          final screen = active;
          if (screen != null && screen.canSetPrimary && !screen.primary) {
            _request('display-primary', display: target);
            return;
          }
        }
        restoreSaved();
        notifyListeners();
      case 'display-waiting':
        final message = event['error'] as String?;
        final retryable = event['retryable'] == true;
        if (message == null ||
            (_waitingNotice == message && _retryable == retryable)) {
          return;
        }
        _clearWaitingNotice();
        _waitingNotice = message;
        _retryable = retryable;
        _dismissWaitingNotice = onNotice?.call(message, retryable ? retry : null);
      case 'display-error':
        final resize = _userResize;
        _current = _reportedCurrent ?? _current;
        _primaryAfterSelection = null;
        _deferredAdd = null;
        _clearPending();
        if (event['status'] == 'preload-on-reconnect' && event['fatal'] != true) {
          if (resize != null && reconnectForSize?.call() == true) {
            _resizeAfterReconnect = resize;
          } else {
            onNotice?.call(S.ofSystem.virtualReconnectRequired, null);
          }
        } else if (event['error'] == 'This custom resolution is not preloaded on a headless Windows host') {
          onNotice?.call(S.ofSystem.virtualSizeUnavailable, null);
        } else if (event['error'] case final String message) {
          onNotice?.call(message, null);
        }
        notifyListeners();
    }
  }

  List<ORMenuEntry> menu(
    S s, {
    required RemoteStats stats,
    required String nextShortcut,
    required bool control,
    SessionMultiScreen? multiScreen,
    ValueChanged<MultiScreenMode>? onMultiScreen,
    required ValueChanged<SessionResolution> onResolution,
    required ValueChanged<String> onPhysicalMode,
    required ValueChanged<SessionDisplay> onCustomResolution,
  }) {
    final display = active;
    final choices = resolutions(stats);
    final size = desktopSize(stats);
    final scales = scaleChoices(stats);
    final current = currentResolution(stats);
    final canChangeMode = control && !busy && !stats.pending && !stats.codecPending &&
        (display?.virtual == true || !stats.usesColorStream);
    String modeLabel(MultiScreenMode mode) => switch (mode) {
      MultiScreenMode.single => s.switchDesktopTabs,
      MultiScreenMode.split => s.splitScreens,
      MultiScreenMode.merged => s.combineDesktop,
    };
    return [
      ORMenuItem(
        label: s.currentDisplay,
        shortcut: display == null ? null : label(s, display),
        children: [
          for (final screen in screens)
            ORMenuItem(
              label: label(s, screen),
              checked: screen.id == display?.id,
              enabled: !busy && screen.id != display?.id,
              onTap: () => select(screen),
            ),
        ],
      ),
      if (multiScreen != null && multiScreen.available)
        ORMenuItem(
          label: s.multiScreen,
          icon: multiScreen.split ? Icons.view_quilt_outlined : Icons.grid_view_outlined,
          shortcut: modeLabel(multiScreen.mode),
          enabled: !busy,
          children: [
            ORMenuItem(
              label: s.switchDesktopTabs,
              checked: multiScreen.mode == MultiScreenMode.single,
              onTap: onMultiScreen == null ? null : () => onMultiScreen(MultiScreenMode.single),
            ),
            ORMenuItem(
              label: s.combineDesktop,
              checked: multiScreen.mode == MultiScreenMode.merged,
              onTap: onMultiScreen == null ? null : () => onMultiScreen(MultiScreenMode.merged),
            ),
            if (multiScreen.desktop)
              ORMenuItem(
                label: s.splitScreens,
                checked: multiScreen.mode == MultiScreenMode.split,
                onTap: onMultiScreen == null ? null : () => onMultiScreen(MultiScreenMode.split),
              ),
          ],
        ),
      if (display != null || choices.isNotEmpty) ...[
        const ORMenuDivider(),
        if (display case final screen? when screen.virtual && screen.canResize)
          ORMenuItem(
            label: s.virtualAdjustDisplay,
            enabled: canChangeMode,
            onTap: () => onCustomResolution(screen),
          ),
        ORMenuItem(
          label: mac ? s.desktopResolution : s.currentResolution,
          shortcut: size == null ? null : resolutionLabel(size),
          enabled: canChangeMode,
          children: [
            for (final choice in choices)
              ORMenuItem(
                label: resolutionLabel(choice.pixels),
                checked: isCurrent(choice, stats),
                onTap: isCurrent(choice, stats) ? null : () => onResolution(choice),
              ),
            if (display case final screen?
                when screen.virtual && screen.canResize && (screen.currentMode != null || mac))
              ORMenuItem(
                label: s.virtualAdjustDisplay,
                onTap: () => onCustomResolution(screen),
              ),
          ],
        ),
        ORMenuItem(
          label: s.displayRefreshRate,
          shortcut: refreshMilliHz == null ? '—' : VirtualDisplayMode.refreshLabel(refreshMilliHz!),
          enabled: canChangeMode && current?.refreshRates.isNotEmpty == true,
          children: [
            if (current != null)
              for (final rate in current.refreshRates)
                ORMenuItem(
                  label: VirtualDisplayMode.refreshLabel(rate),
                  checked: rate == refreshMilliHz,
                  onTap: rate == refreshMilliHz
                      ? null
                      : () => applyResolution(current, rate, onPhysicalMode),
                ),
          ],
        ),
        if (scales.isNotEmpty)
          ORMenuItem(
            label: s.systemScaling,
            shortcut: selectedScaleLabel(s, scales),
            enabled: mac ? canChangeMode : control && !busy,
            children: scaleMenu(s, scales, onPhysicalMode),
          ),
      ],
      const ORMenuDivider(),
      if (display case final screen? when screen.canSetPrimary)
        ORMenuItem(
          label: screen.primary ? s.primaryDisplay : s.setPrimaryDisplay,
          detail: screen.primary ? null : s.primaryDisplaySessionHint,
          checked: screen.primary,
          enabled: control && !busy && !screen.primary,
          onTap: setPrimary,
        ),
      ORMenuItem(
        label: s.nextScreen,
        icon: Icons.switch_video_outlined,
        isKeyCombo: true,
        shortcut: nextShortcut,
        enabled: !busy && _screens.length > 1,
        onTap: next,
      ),
    ];
  }

  String? selectedScaleLabel(S s, List<SessionScaleChoice> choices) {
    final choice = choices.where((choice) => choice.selected).firstOrNull;
    if (choice == null) return null;
    final percent = choice.percent;
    return percent == null ? scaleLabel(s, choice) : '$percent%';
  }

  List<ORMenuEntry> scaleMenu(
    S s, List<SessionScaleChoice> choices, ValueChanged<String> onPhysicalMode,
  ) {
    ORMenuEntry option(SessionScaleChoice choice) => ORMenuItem(
      label: scaleLabel(s, choice),
      checked: choice.selected,
      enabled: choice.selected || canSetScale(choice),
      onTap: canSetScale(choice) ? () => applyScale(choice, onPhysicalMode) : null,
    );
    final other = choices.where((choice) => !mac && choice.mode == null && choice.percent! > 200);
    return [
      for (final choice in choices.where((choice) => mac || choice.mode != null || choice.percent! <= 200)) option(choice),
      if (other.isNotEmpty)
        ORMenuItem(label: s.virtualOtherScales, children: other.map(option).toList()),
    ];
  }

  String label(S s, SessionDisplay display) {
    final name = display.name.trim();
    if (name.isNotEmpty &&
        name != display.id &&
        name != 'Display' &&
        name != 'OpenRemote Virtual Display' &&
        !name.startsWith('Open Remote Virtual Display ') &&
        !name.startsWith(r'\\.\DISPLAY')) {
      return name;
    }
    if (display.virtual) {
      return s.virtualDisplayNumber(_virtualLabels[display.id] ?? 1);
    }
    final physical = _screens.where((screen) => !screen.virtual).toList();
    return s.physicalDisplayNumber(physical.indexOf(display) + 1);
  }
}
