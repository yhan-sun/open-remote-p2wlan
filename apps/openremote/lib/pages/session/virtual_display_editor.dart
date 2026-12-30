// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

// Preview-before-apply virtual display configuration UI (ratio, custom ratio,
// device model catalog, display scale, and sharpest-tier resolution slider).
// Preview layout concept inspired by Snug (MIT License, see THIRD_PARTY.md).

import 'dart:math' as math;

import 'package:flutter/foundation.dart' show defaultTargetPlatform, listEquals;
import 'package:material_ui/material_ui.dart';
import 'package:openremote_ui/openremote_ui.dart';

import '../../strings.dart';
import 'session_displays.dart';
import 'virtual_display_presets.dart';

/// Result confirmed by the user when tapping Create / Apply.
class VirtualDisplaySelection {
  const VirtualDisplaySelection({
    required this.pixels,
    required this.aspect,
    this.scalePercent,
    this.deviceModel,
  });

  final Size pixels;
  final int? scalePercent;
  final VirtualAspectRatio aspect;
  final VirtualDeviceModel? deviceModel;
}

enum _EditorTab { ratio, device }

/// Detects the current controller display/window geometry from [context].
///
/// Pass [obstructionInsets] (logical points) when the session avoids screen
/// cutouts so the detected viewport aspect ratio and pixel target match the
/// usable picture area.
LocalControllerDisplay detectControllerDisplay(
  BuildContext context, {
  EdgeInsets obstructionInsets = EdgeInsets.zero,
}) {
  final mq = MediaQuery.of(context);
  final windowPixels = Size(
    (mq.size.width * mq.devicePixelRatio).roundToDouble(),
    (mq.size.height * mq.devicePixelRatio).roundToDouble(),
  );
  return VirtualDeviceCatalog.detect(
    logicalSize: mq.size,
    devicePixelRatio: mq.devicePixelRatio,
    platform: defaultTargetPlatform,
    physicalScreenPixels: windowPixels,
    obstructionInsets: obstructionInsets,
  );
}

/// Opens the desktop dialog to create or reconfigure a virtual display with
/// ratio / device / custom ratio / display scale and preview-before-apply slider.
Future<VirtualDisplaySelection?> showVirtualDisplayDialog(
  BuildContext context, {
  required bool creating,
  Size? initialPixels,
  int? initialScalePercent,
  List<int> supportedScales = const [],
  int? recommendedScale,
  LocalControllerDisplay? controllerDisplay,
  bool isWindowsHost = false,
  List<Size> advertisedModes = const [],
  SessionDisplay? display,
}) {
  final local = controllerDisplay ?? detectControllerDisplay(context);
  final screenHeight = MediaQuery.sizeOf(context).height;
  return showOUDialog<VirtualDisplaySelection>(
    context,
    builder: (dialogContext) {
      final s = S.of(dialogContext);
      return ORDialog(
        title: creating ? s.addVirtualDisplay : s.virtualConfigureTitle,
        width: 520,
        closeTooltip: s.cancel,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: math.max(360, screenHeight * 0.78),
          ),
          child: VirtualDisplayEditor(
            creating: creating,
            controllerDisplay: local,
            initialPixels: initialPixels,
            initialScalePercent: initialScalePercent,
            supportedScales: supportedScales,
            recommendedScale: recommendedScale,
            isWindowsHost: isWindowsHost,
            advertisedModes: advertisedModes,
            display: display,
            darkGlass: false,
            onCancel: () => Navigator.pop(dialogContext),
            onApply: (selection) => Navigator.pop(dialogContext, selection),
          ),
        ),
      );
    },
  );
}

/// Reusable virtual display configuration editor used in both the desktop
/// dialog (`darkGlass: false`) and mobile/tablet operations sheet (`darkGlass: true`).
class VirtualDisplayEditor extends StatefulWidget {
  const VirtualDisplayEditor({
    super.key,
    required this.creating,
    required this.controllerDisplay,
    required this.onApply,
    this.onCancel,
    this.initialPixels,
    this.initialScalePercent,
    this.supportedScales = const [],
    this.recommendedScale,
    this.isWindowsHost = false,
    this.advertisedModes = const [],
    this.display,
    this.darkGlass = false,
  });

  final bool creating;
  final LocalControllerDisplay controllerDisplay;
  final ValueChanged<VirtualDisplaySelection> onApply;
  final VoidCallback? onCancel;
  final Size? initialPixels;
  final int? initialScalePercent;
  final List<int> supportedScales;
  final int? recommendedScale;
  final bool isWindowsHost;
  final List<Size> advertisedModes;
  final SessionDisplay? display;
  final bool darkGlass;

  @override
  State<VirtualDisplayEditor> createState() => _VirtualDisplayEditorState();
}

class _VirtualDisplayEditorState extends State<VirtualDisplayEditor> {
  _EditorTab _tab = _EditorTab.ratio;
  late VirtualRatioPreset _preset;
  late VirtualAspectRatio _aspect;
  late List<int> _supportedScales;
  int? _initialScale;
  int? _scalePercent;
  bool _scaleCustomized = false;
  VirtualDeviceModel? _selectedModel;
  VirtualDeviceKind? _deviceFilter;
  VirtualOrientation _deviceOrientation = VirtualOrientation.portrait;
  late VirtualResolutionPlan _plan;
  late int _tierIndex;
  final _customRatioController = TextEditingController();
  final _searchController = TextEditingController();
  String _searchQuery = '';
  bool _customInvalid = false;

  LocalControllerDisplay get _local => widget.controllerDisplay;

  int? _preferredHighScale() {
    if (_supportedScales.isEmpty) return null;
    if (_supportedScales.contains(200)) return 200;
    final below = _supportedScales.where((v) => v <= 200);
    return below.isNotEmpty ? below.last : _supportedScales.first;
  }

  int? _resolveInitialScale(int? requested) {
    if (_supportedScales.isEmpty) return null;
    if (requested != null && _supportedScales.contains(requested)) {
      return requested;
    }
    if (widget.recommendedScale != null &&
        _supportedScales.contains(widget.recommendedScale)) {
      return widget.recommendedScale;
    }
    return _supportedScales.contains(100) ? 100 : _supportedScales.first;
  }

  String _formatScale(int percent) {
    if (!widget.isWindowsHost) {
      if (percent == 100) return '1×';
      if (percent == 200) return '2×';
    }
    return '$percent%';
  }

  List<int> _resolvedSupportedScales() => widget.isWindowsHost
      ? (widget.supportedScales.isNotEmpty
          ? List<int>.from(widget.supportedScales)
          : List<int>.from(widget.display?.scales ?? const <int>[]))
      : const [100, 200];

  @override
  void initState() {
    super.initState();
    _supportedScales = _resolvedSupportedScales();
    final initial = widget.initialPixels;
    if (!widget.creating && initial != null && initial.width > 0 && initial.height > 0) {
      final detectedAspect = VirtualAspectRatio.fromSize(initial) ?? VirtualAspectRatio.r16x9;
      _preset = _matchingPreset(detectedAspect);
      _aspect = detectedAspect;
      if (_preset == VirtualRatioPreset.custom) {
        _customRatioController.text = detectedAspect.label;
      }
      _scalePercent = _resolveInitialScale(widget.initialScalePercent);
      _scaleCustomized = true;
    } else if (_local.isTouch) {
      // Mobile/tablet controllers default-recommend "本机比例" at crisp high scale,
      // unless a remembered scale preference is supplied.
      _preset = VirtualRatioPreset.localDevice;
      _aspect = _local.aspect;
      final hasRemembered =
          widget.initialScalePercent != null &&
          _supportedScales.contains(widget.initialScalePercent);
      _scalePercent = hasRemembered
          ? widget.initialScalePercent
          : _preferredHighScale();
      _scaleCustomized = hasRemembered;
      _selectedModel = _local.matchedModel;
      _deviceOrientation = _local.orientation;
    } else {
      _preset = VirtualRatioPreset.r16x9;
      _aspect = VirtualAspectRatio.r16x9;
      final hasRemembered =
          widget.initialScalePercent != null &&
          _supportedScales.contains(widget.initialScalePercent);
      _scalePercent = _resolveInitialScale(widget.initialScalePercent);
      _scaleCustomized = hasRemembered;
    }
    _initialScale = _scalePercent;
    _rebuildPlan(preferredPixels: !widget.creating ? initial : null);
  }

  @override
  void didUpdateWidget(VirtualDisplayEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextScales = _resolvedSupportedScales();
    final scalesChanged = !listEquals(nextScales, _supportedScales) ||
        oldWidget.isWindowsHost != widget.isWindowsHost;
    final localChanged =
        oldWidget.controllerDisplay.physicalPixels !=
        widget.controllerDisplay.physicalPixels;
    if (scalesChanged || localChanged) {
      if (scalesChanged) {
        _supportedScales = nextScales;
        _scalePercent = _resolveInitialScale(_scalePercent ?? widget.initialScalePercent);
        _initialScale = _resolveInitialScale(widget.initialScalePercent);
      }
      if (localChanged && _tab == _EditorTab.ratio) {
        if (_preset == VirtualRatioPreset.localDevice) {
          _aspect = _local.aspect;
        } else if (_preset == VirtualRatioPreset.phonePortrait && _local.isPhone) {
          _aspect = _local.portraitAspect;
        } else if (_preset == VirtualRatioPreset.phoneLandscape && _local.isPhone) {
          _aspect = _local.landscapeAspect;
        }
      }
      _rebuildPlan(
        preferredPixels: localChanged ? null : _plan.tiers[_tierIndex].pixels,
      );
    }
  }

  @override
  void dispose() {
    _customRatioController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  VirtualRatioPreset _matchingPreset(VirtualAspectRatio aspect) {
    if (aspect.matchesRatio(16 / 9)) return VirtualRatioPreset.r16x9;
    if (aspect.matchesRatio(16 / 10)) return VirtualRatioPreset.r16x10;
    if (aspect.matchesRatio(21 / 9, tolerance: 0.025)) return VirtualRatioPreset.r21x9;
    if (aspect.matchesRatio(4 / 3)) return VirtualRatioPreset.r4x3;
    if (aspect.matchesRatio(3 / 2)) return VirtualRatioPreset.r3x2;
    if (_local.isTouch && aspect.matchesRatio(_local.aspect.ratio)) {
      return VirtualRatioPreset.localDevice;
    }
    if (aspect.matchesRatio(9 / 20, tolerance: 0.03)) return VirtualRatioPreset.phonePortrait;
    if (aspect.matchesRatio(20 / 9, tolerance: 0.03)) return VirtualRatioPreset.phoneLandscape;
    return VirtualRatioPreset.custom;
  }

  Size get _effectiveTargetPixels {
    if (_tab == _EditorTab.device && _selectedModel != null) {
      return _selectedModel!.pixelsFor(_deviceOrientation);
    }
    final target = _local.physicalPixels;
    if (_local.isTouch && (target.height > target.width) != _aspect.isPortrait) {
      return target.flipped;
    }
    return target;
  }

  void _rebuildPlan({Size? preferredPixels}) {
    _plan = VirtualResolutionPlan.build(
      aspect: _aspect,
      scalePercent: _scalePercent ?? 100,
      isWindowsHost: widget.isWindowsHost,
      targetPixels: _effectiveTargetPixels,
      advertisedModes: widget.creating ? const [] : [
        ...widget.advertisedModes,
        ?widget.initialPixels,
      ],
    );
    // Returning to the original ratio should also restore the active tier.
    final initial = widget.initialPixels;
    if (!widget.creating && initial != null &&
        _plan.tiers.any((tier) => tier.pixels == initial)) {
      preferredPixels ??= initial;
    }
    _tierIndex = preferredPixels != null
        ? _plan.closestIndex(preferredPixels)
        : _plan.defaultIndex;
  }

  void _selectPreset(VirtualRatioPreset preset) {
    setState(() {
      _preset = preset;
      _selectedModel = null;
      _customInvalid = false;
      switch (preset) {
        case VirtualRatioPreset.localDevice:
          _aspect = _local.aspect;
          if (_local.isTouch && !_scaleCustomized) _scalePercent = _preferredHighScale();
        case VirtualRatioPreset.r16x9:
          _aspect = VirtualAspectRatio.r16x9;
        case VirtualRatioPreset.r16x10:
          _aspect = VirtualAspectRatio.r16x10;
        case VirtualRatioPreset.r21x9:
          _aspect = VirtualAspectRatio.r21x9;
        case VirtualRatioPreset.r4x3:
          _aspect = VirtualAspectRatio.r4x3;
        case VirtualRatioPreset.r3x2:
          _aspect = VirtualAspectRatio.r3x2;
        case VirtualRatioPreset.phonePortrait:
          _aspect = _local.isPhone ? _local.portraitAspect : VirtualAspectRatio.phonePortrait;
          if (_supportedScales.isNotEmpty && !_scaleCustomized) _scalePercent = _preferredHighScale();
        case VirtualRatioPreset.phoneLandscape:
          _aspect = _local.isPhone ? _local.landscapeAspect : VirtualAspectRatio.phoneLandscape;
          if (_supportedScales.isNotEmpty && !_scaleCustomized) _scalePercent = _preferredHighScale();
        case VirtualRatioPreset.custom:
          if (_customRatioController.text.trim().isEmpty) {
            _customRatioController.text = '9:20';
          }
          final parsed = VirtualAspectRatio.parse(_customRatioController.text);
          if (parsed != null) {
            _aspect = parsed;
            _customInvalid = false;
          } else {
            _customInvalid = true;
          }
      }
      _rebuildPlan();
    });
  }

  void _onCustomRatioChanged(String raw) {
    final parsed = VirtualAspectRatio.parse(raw);
    setState(() {
      if (parsed != null) {
        _aspect = parsed;
        _customInvalid = false;
        _rebuildPlan();
      } else {
        _customInvalid = raw.trim().isNotEmpty;
      }
    });
  }

  void _selectDeviceModel(VirtualDeviceModel model, {VirtualOrientation? orientation}) {
    setState(() {
      _selectedModel = model;
      _deviceOrientation = orientation ?? model.defaultOrientation;
      _aspect = model.aspectFor(_deviceOrientation);
      // Device model presets recommend a crisp high display scale unless the
      // user already has an explicit or remembered scale preference.
      if (_supportedScales.isNotEmpty && !_scaleCustomized) {
        _scalePercent = _preferredHighScale();
      }
      _customInvalid = false;
      _rebuildPlan();
    });
  }

  void _setDeviceOrientation(VirtualOrientation orientation) {
    setState(() {
      _deviceOrientation = orientation;
      if (_selectedModel != null) {
        _aspect = _selectedModel!.aspectFor(orientation);
      } else {
        final isPortrait = _aspect.isPortrait;
        if ((orientation == VirtualOrientation.portrait) != isPortrait) {
          _aspect = _aspect.flipped;
        }
      }
      _rebuildPlan();
    });
  }

  void _setScale(int percent) {
    if (_scalePercent == percent || !_supportedScales.contains(percent)) return;
    final previous = _plan.tiers[_tierIndex].pixels;
    setState(() {
      _scaleCustomized = true;
      _scalePercent = percent;
      _rebuildPlan(preferredPixels: previous);
    });
  }

  bool get _canApply {
    if (_tab == _EditorTab.ratio && _preset == VirtualRatioPreset.custom &&
        VirtualAspectRatio.parse(_customRatioController.text) == null) {
      return false;
    }
    if (widget.creating) return true;
    final tier = _plan.tiers[_tierIndex];
    // The host receives the aspect ratio through the pixel dimensions.
    // Equivalent presets and custom labels must not trigger a reconfigure.
    final scaleChanged = _supportedScales.isNotEmpty && _scalePercent != _initialScale;
    return tier.pixels != widget.initialPixels ||
        scaleChanged ||
        widget.display?.rateFor(tier.pixels) != widget.display?.effectiveRate;
  }

  void _apply() {
    if (!_canApply) return;
    final tier = _plan.tiers[_tierIndex];
    widget.onApply(
      VirtualDisplaySelection(
        pixels: tier.pixels,
        scalePercent: _supportedScales.isNotEmpty ? _scalePercent : null,
        aspect: _aspect,
        deviceModel: _tab == _EditorTab.device ? _selectedModel : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final c = context.or.colors;
    final t = context.or.text;
    final fg = widget.darkGlass ? Colors.white : c.textPrimary;
    final fgSub = widget.darkGlass ? Colors.white.withValues(alpha: 0.70) : c.textSecondary;
    final cardBg = widget.darkGlass
        ? Colors.white.withValues(alpha: 0.08)
        : c.surfaceRaised;
    final cardBorder = widget.darkGlass
        ? Colors.white.withValues(alpha: 0.12)
        : c.border;

    final tier = _plan.tiers[_tierIndex];
    final currentRate = widget.display?.effectiveRate;
    final selectedRate = widget.display?.rateFor(tier.pixels);
    final needsWindowsReload =
        widget.isWindowsHost &&
        !isWindowsZeroReloadSize(
          tier.pixels,
          advertisedModes: widget.advertisedModes,
        );
    final clarity = _plan.clarityOf(tier);
    final clarityText = switch (clarity?.kind) {
      VirtualClarityKind.sharpest => s.virtualClaritySharpest,
      VirtualClarityKind.soft => s.virtualClaritySoft(clarity!.percent ?? 80),
      VirtualClarityKind.beyond => s.virtualClarityBeyond,
      null => null,
    };

    Widget chip({
      required String label,
      required bool selected,
      required VoidCallback onTap,
      String? badge,
      Key? key,
    }) => ORPressable(
      key: key,
      onTap: onTap,
      selected: selected,
      builder: (context, st) => Container(
        constraints: BoxConstraints(minHeight: widget.darkGlass ? 36 : 30),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: selected
              ? c.accent.withValues(alpha: widget.darkGlass ? 0.28 : 0.14)
              : (st.hovered
                    ? (widget.darkGlass
                          ? Colors.white.withValues(alpha: 0.14)
                          : c.hover)
                    : cardBg),
          borderRadius: BorderRadius.circular(ORRadius.md),
          border: Border.all(
            color: selected ? c.accent : cardBorder,
            width: selected ? 1.2 : 0.75,
          ),
        ),
        child: Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 5,
          runSpacing: ORSpace.xs,
          children: [
            Text(
              label,
              style: t.label.copyWith(
                color: selected ? (widget.darkGlass ? Colors.white : c.accent) : fg,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
            if (badge != null) ...[
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                decoration: BoxDecoration(
                  color: c.accent.withValues(alpha: selected ? 0.9 : 0.22),
                  borderRadius: BorderRadius.circular(ORRadius.pill),
                ),
                child: Text(
                  badge,
                  style: t.caption.copyWith(
                    fontSize: 10.5,
                    color: selected ? c.onAccent : (widget.darkGlass ? Colors.white : c.accent),
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );

    final presets = <VirtualRatioPreset>[
      if (_local.isTouch) VirtualRatioPreset.localDevice,
      VirtualRatioPreset.r16x9,
      VirtualRatioPreset.r16x10,
      VirtualRatioPreset.r21x9,
      VirtualRatioPreset.r4x3,
      VirtualRatioPreset.r3x2,
      VirtualRatioPreset.phonePortrait,
      VirtualRatioPreset.phoneLandscape,
      if (!_local.isTouch) VirtualRatioPreset.localDevice,
      VirtualRatioPreset.custom,
    ];

    String presetLabel(VirtualRatioPreset preset) => switch (preset) {
      VirtualRatioPreset.localDevice => '${s.virtualLocalRatio} (${_local.aspect.label})',
      VirtualRatioPreset.r16x9 => '16:9',
      VirtualRatioPreset.r16x10 => '16:10',
      VirtualRatioPreset.r21x9 => '21:9',
      VirtualRatioPreset.r4x3 => '4:3',
      VirtualRatioPreset.r3x2 => '3:2',
      VirtualRatioPreset.phonePortrait => s.virtualPhonePortrait,
      VirtualRatioPreset.phoneLandscape => s.virtualPhoneLandscape,
      VirtualRatioPreset.custom => s.virtualCustomRatio,
    };

    final models = VirtualDeviceCatalog.search(_searchQuery, kind: _deviceFilter);

    final editorBody = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        ORSegmented<_EditorTab>(
          key: const ValueKey('virtual-display-mode-tabs'),
          accentSelected: widget.darkGlass,
          value: _tab,
          segments: [
            ORSegment(value: _EditorTab.ratio, label: s.virtualByRatio),
            ORSegment(value: _EditorTab.device, label: s.virtualByDevice),
          ],
          onChanged: (next) => setState(() {
            _tab = next;
            if (next == _EditorTab.device) {
              _selectedModel ??= _local.matchedModel ?? VirtualDeviceCatalog.models.first;
              _deviceOrientation = _selectedModel!.defaultOrientation;
              _aspect = _selectedModel!.aspectFor(_deviceOrientation);
              if (_supportedScales.isNotEmpty && !_scaleCustomized) {
                _scalePercent = _preferredHighScale();
              }
            }
            _rebuildPlan();
          }),
        ),
        const SizedBox(height: ORSpace.sm + 2),
        if (_tab == _EditorTab.ratio) ...[
          Wrap(
            spacing: ORSpace.xs + 2,
            runSpacing: ORSpace.xs + 2,
            children: [
              for (final preset in presets)
                chip(
                  key: ValueKey('ratio-preset-${preset.name}'),
                  label: presetLabel(preset),
                  badge: preset == VirtualRatioPreset.localDevice && _local.isTouch
                      ? s.virtualRecommendedTag
                      : null,
                  selected: _preset == preset,
                  onTap: () => _selectPreset(preset),
                ),
            ],
          ),
          if (_preset == VirtualRatioPreset.custom) ...[
            const SizedBox(height: ORSpace.sm),
            ORTextField(
              key: const ValueKey('custom-ratio-field'),
              controller: _customRatioController,
              dense: !widget.darkGlass,
              placeholder: s.virtualCustomRatioPlaceholder,
              onChanged: _onCustomRatioChanged,
            ),
            if (_customInvalid)
              Padding(
                padding: const EdgeInsets.only(top: ORSpace.xs),
                child: Text(
                  s.virtualCustomRatioInvalid,
                  style: t.caption.copyWith(color: c.danger),
                ),
              ),
          ],
        ] else ...[
          if (_local.matchedModel != null) ...[
            ORPressable(
              key: const ValueKey('detected-local-device'),
              onTap: () => _selectDeviceModel(
                _local.matchedModel!,
                orientation: _local.orientation,
              ),
              builder: (context, st) => Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: ORSpace.sm + 2,
                  vertical: ORSpace.xs + 2,
                ),
                decoration: BoxDecoration(
                  color: c.accent.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(ORRadius.md),
                  border: Border.all(color: c.accent.withValues(alpha: 0.4)),
                ),
                child: Row(
                  children: [
                    Icon(Icons.smartphone_rounded, size: 16, color: c.accent),
                    const SizedBox(width: ORSpace.xs + 2),
                    Expanded(
                      child: Text(
                        s.virtualDetectedDevice(_local.matchedModel!.displayName),
                        style: t.label.copyWith(color: fg),
                      ),
                    ),
                    ORTag(label: s.virtualRecommendedTag, accent: true),
                  ],
                ),
              ),
            ),
            const SizedBox(height: ORSpace.xs + 2),
          ],
          Row(
            children: [
              Expanded(
                flex: 3,
                child: ORSegmented<VirtualDeviceKind?>(
                  accentSelected: widget.darkGlass,
                  value: _deviceFilter,
                  segments: [
                    ORSegment(value: null, label: s.virtualAllDevices),
                    ORSegment(value: VirtualDeviceKind.phone, label: s.virtualPhones),
                    ORSegment(value: VirtualDeviceKind.tablet, label: s.virtualTablets),
                  ],
                  onChanged: (k) => setState(() => _deviceFilter = k),
                ),
              ),
              const SizedBox(width: ORSpace.xs + 2),
              Expanded(
                flex: 2,
                child: ORSegmented<VirtualOrientation>(
                  accentSelected: widget.darkGlass,
                  value: _deviceOrientation,
                  segments: [
                    ORSegment(value: VirtualOrientation.portrait, label: s.virtualPortrait),
                    ORSegment(value: VirtualOrientation.landscape, label: s.virtualLandscape),
                  ],
                  onChanged: _setDeviceOrientation,
                ),
              ),
            ],
          ),
          const SizedBox(height: ORSpace.xs + 2),
          ORTextField(
            key: const ValueKey('device-model-search'),
            controller: _searchController,
            dense: true,
            prefixIcon: Icons.search_rounded,
            placeholder: s.virtualSearchDevice,
            onChanged: (value) => setState(() => _searchQuery = value),
          ),
          const SizedBox(height: ORSpace.xs + 2),
          Container(
            height: widget.darkGlass ? 156 : 138,
            decoration: BoxDecoration(
              color: cardBg,
              borderRadius: BorderRadius.circular(ORRadius.md),
              border: Border.all(color: cardBorder),
            ),
            clipBehavior: Clip.antiAlias,
            child: models.isEmpty
                ? Center(
                    child: Text(
                      s.virtualNoDeviceMatch,
                      style: t.caption.copyWith(color: fgSub),
                    ),
                  )
                : ListView.separated(
                    padding: EdgeInsets.zero,
                    itemCount: models.length,
                    separatorBuilder: (_, _) => Divider(
                      height: 0.5,
                      thickness: 0.5,
                      color: cardBorder,
                    ),
                    itemBuilder: (context, index) {
                      final model = models[index];
                      final selected = _selectedModel?.id == model.id;
                      return ORPressable(
                        key: ValueKey('device-model-${model.id}'),
                        selected: selected,
                        onTap: () => _selectDeviceModel(model),
                        builder: (context, st) => Container(
                          color: selected
                              ? c.accent.withValues(alpha: 0.16)
                              : (st.hovered
                                    ? (widget.darkGlass
                                          ? Colors.white.withValues(alpha: 0.08)
                                          : c.hover)
                                    : Colors.transparent),
                          padding: const EdgeInsets.symmetric(
                            horizontal: ORSpace.sm + 2,
                            vertical: ORSpace.xs + 3,
                          ),
                          child: Row(
                            children: [
                              Icon(
                                model.kind == VirtualDeviceKind.tablet
                                    ? Icons.tablet_mac_rounded
                                    : Icons.phone_iphone_rounded,
                                size: 16,
                                color: selected ? c.accent : fgSub,
                              ),
                              const SizedBox(width: ORSpace.xs + 2),
                              Expanded(
                                child: Text(
                                  model.displayName,
                                  style: t.label.copyWith(
                                    color: fg,
                                    fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              const SizedBox(width: ORSpace.xs),
                              Text(
                                model.resolutionText,
                                style: t.caption.copyWith(color: fgSub),
                              ),
                              if (selected) ...[
                                const SizedBox(width: ORSpace.xs),
                                Icon(Icons.check_rounded, size: 16, color: c.accent),
                              ],
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
        const SizedBox(height: ORSpace.sm + 2),
        // Live proportional preview card ("先预览后生效").
        VirtualResolutionPreviewCard(
          key: const ValueKey('virtual-resolution-preview'),
          aspect: _aspect,
          tier: tier,
          scaleLabel: _formatScale(_scalePercent ?? 100),
          clarityText: clarityText,
          isSharpest: clarity?.isSharpest == true,
          darkGlass: widget.darkGlass,
        ),
        const SizedBox(height: ORSpace.sm),
        // Resolution tier slider + "最清晰" badge.
        Container(
          padding: const EdgeInsets.fromLTRB(
            ORSpace.sm + 2,
            ORSpace.sm,
            ORSpace.sm + 2,
            ORSpace.sm,
          ),
          decoration: BoxDecoration(
            color: cardBg,
            borderRadius: BorderRadius.circular(ORRadius.md),
            border: Border.all(color: cardBorder),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: ORSpace.xs,
                runSpacing: ORSpace.xs,
                children: [
                  Text(
                    s.virtualResolutionTier,
                    style: t.label.copyWith(color: fg, fontWeight: FontWeight.w600),
                  ),
                  Text(
                    tier.pixelLabel,
                    key: const ValueKey('virtual-preview-pixel-label'),
                    style: t.label.copyWith(
                      color: fg,
                      fontWeight: FontWeight.w600,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  if (tier.isSharpest) ...[
                    ORTag(label: s.virtualSharpestTag, accent: true),
                  ],
                ],
              ),
              if (_plan.tiers.length > 1) ...[
                const SizedBox(height: ORSpace.xs),
                Row(
                  children: [
                    Icon(Icons.text_fields_rounded, size: 18, color: fgSub),
                    const SizedBox(width: ORSpace.xs + 2),
                    Expanded(
                      child: ORSlider(
                        key: const ValueKey('virtual-resolution-slider'),
                        value: _tierIndex.toDouble(),
                        min: 0,
                        max: (_plan.tiers.length - 1).toDouble(),
                        semanticLabel: s.virtualResolutionTier,
                        onChanged: (raw) {
                          final idx = raw.round().clamp(0, _plan.tiers.length - 1);
                          if (idx != _tierIndex) setState(() => _tierIndex = idx);
                        },
                      ),
                    ),
                    const SizedBox(width: ORSpace.xs + 2),
                    Icon(Icons.text_fields_rounded, size: 13, color: fgSub),
                  ],
                ),
                const SizedBox(height: ORSpace.xs),
                Wrap(
                  spacing: ORSpace.xs,
                  runSpacing: ORSpace.xs,
                  children: [
                    for (var i = 0; i < _plan.tiers.length; i++)
                      chip(
                        key: ValueKey('tier-chip-$i'),
                        label: _plan.tiers[i].pixelLabel,
                        badge: _plan.tiers[i].isSharpest ? s.virtualSharpestTag : null,
                        selected: i == _tierIndex,
                        onTap: () => setState(() => _tierIndex = i),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: ORSpace.xs + 2),
              if (currentRate != null && selectedRate != null && currentRate != selectedRate)
                Text(
                  s.displayRefreshAdjusted(
                    VirtualDisplayMode.refreshLabel(currentRate),
                    VirtualDisplayMode.refreshLabel(selectedRate),
                  ),
                  key: const ValueKey('virtual-refresh-adjusted'),
                  style: t.caption.copyWith(color: fg),
                ),
              if (!needsWindowsReload)
                Text(
                  s.virtualPreviewHint,
                  style: t.caption.copyWith(color: fgSub),
                ),
            ],
          ),
        ),
        if (_supportedScales.isNotEmpty) ...[
          const SizedBox(height: ORSpace.sm),
          // Unified display scale selector (Windows: OS-supported % tiers; Mac: 1× / 2×).
          Container(
            key: const ValueKey('virtual-scale-section'),
            padding: const EdgeInsets.fromLTRB(
              ORSpace.sm + 2,
              ORSpace.sm,
              ORSpace.sm + 2,
              ORSpace.sm,
            ),
            decoration: BoxDecoration(
              color: cardBg,
              borderRadius: BorderRadius.circular(ORRadius.md),
              border: Border.all(color: cardBorder),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: ORSpace.xs,
                  runSpacing: ORSpace.xs,
                  children: [
                    Text(
                      s.virtualScaleTitle,
                      style: t.label.copyWith(color: fg, fontWeight: FontWeight.w600),
                    ),
                    if (_scalePercent case final selectedScale?)
                      Text(
                        _formatScale(selectedScale),
                        key: const ValueKey('virtual-scale-value'),
                        style: t.label.copyWith(
                          color: fg,
                          fontWeight: FontWeight.w600,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: ORSpace.xs + 2),
                Wrap(
                  spacing: ORSpace.xs,
                  runSpacing: ORSpace.xs,
                  children: [
                    for (final percent in _supportedScales)
                      chip(
                        key: ValueKey('virtual-scale-chip-$percent'),
                        label: _formatScale(percent),
                        badge: widget.isWindowsHost && percent == widget.recommendedScale
                            ? s.virtualRecommendedTag
                            : null,
                        selected: _scalePercent == percent,
                        onTap: () => _setScale(percent),
                      ),
                  ],
                ),
                const SizedBox(height: ORSpace.xs + 2),
                Text(
                  widget.isWindowsHost
                      ? s.virtualScaleWindowsDetail
                      : s.virtualScaleMacDetail,
                  style: t.caption.copyWith(color: fgSub),
                ),
              ],
            ),
          ),
        ],
        if (needsWindowsReload) ...[
          const SizedBox(height: ORSpace.sm),
          Container(
            key: const ValueKey('windows-reload-warning'),
            padding: const EdgeInsets.symmetric(
              horizontal: ORSpace.sm + 2,
              vertical: ORSpace.sm,
            ),
            decoration: BoxDecoration(
              color: c.warning.withValues(alpha: widget.darkGlass ? 0.20 : 0.12),
              borderRadius: BorderRadius.circular(ORRadius.md),
              border: Border.all(
                color: c.warning.withValues(alpha: widget.darkGlass ? 0.50 : 0.40),
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.warning_amber_rounded, size: 18, color: c.warning),
                const SizedBox(width: ORSpace.xs + 2),
                Expanded(
                  child: Text(
                    s.virtualWindowsReloadWarning,
                    style: t.caption.copyWith(color: fg, height: 1.35),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );

    final applyLabel = needsWindowsReload
        ? (widget.creating ? s.virtualCreateReloadAction : s.virtualApplyReloadAction)
        : (widget.creating ? s.virtualCreateAction : s.virtualApplyAction);

    final actionsRow = Padding(
      padding: const EdgeInsets.only(top: ORSpace.md),
      child: Wrap(
        alignment: WrapAlignment.end,
        spacing: ORSpace.sm,
        runSpacing: ORSpace.sm,
        children: [
          if (widget.onCancel != null)
            ORButton(
              label: s.cancel,
              variant: ORButtonVariant.secondary,
              onPressed: widget.onCancel,
            ),
          ORButton(
            key: const ValueKey('virtual-display-apply'),
            label: applyLabel,
            onPressed: _canApply ? _apply : null,
          ),
        ],
      ),
    );

    if (widget.darkGlass) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          editorBody,
          actionsRow,
        ],
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Flexible(
          child: SingleChildScrollView(
            child: editorBody,
          ),
        ),
        actionsRow,
      ],
    );
  }
}

/// Visual preview of the selected aspect ratio, logical text density, and
/// clarity relative to the controller window/screen.
class VirtualResolutionPreviewCard extends StatelessWidget {
  const VirtualResolutionPreviewCard({
    super.key,
    required this.aspect,
    required this.tier,
    this.scaleLabel,
    this.clarityText,
    this.isSharpest = false,
    this.darkGlass = false,
  });

  final VirtualAspectRatio aspect;
  final VirtualResolutionTier tier;
  final String? scaleLabel;
  final String? clarityText;
  final bool isSharpest;
  final bool darkGlass;

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final c = context.or.colors;
    final t = context.or.text;
    final fg = darkGlass ? Colors.white : c.textPrimary;
    final fgSub = darkGlass ? Colors.white.withValues(alpha: 0.72) : c.textSecondary;
    final cardBg = darkGlass
        ? Colors.white.withValues(alpha: 0.08)
        : c.surfaceRaised;
    final cardBorder = darkGlass
        ? Colors.white.withValues(alpha: 0.12)
        : c.border;

    return Container(
      padding: const EdgeInsets.all(ORSpace.sm + 2),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(ORRadius.md),
        border: Border.all(color: cardBorder),
      ),
      child: Row(
        children: [
          // Miniature screen frame whose aspect ratio & internal font scale
          // reflect the selected tier in real time.
          SizedBox(
            width: 112,
            height: 78,
            child: Center(
              child: LayoutBuilder(
                builder: (context, box) {
                  final r = aspect.ratio.clamp(0.35, 3.0);
                  double w = box.maxWidth;
                  double h = w / r;
                  if (h > box.maxHeight) {
                    h = box.maxHeight;
                    w = h * r;
                  }
                  // Larger logical desktop width => smaller simulated text scale.
                  final logicalShort = math.min(tier.logicalWidth, tier.logicalHeight);
                  final textScale = (680 / math.max(400, logicalShort)).clamp(0.55, 1.35);
                  return AnimatedContainer(
                    duration: ORMotion.fast,
                    width: w,
                    height: h,
                    padding: const EdgeInsets.all(2.5),
                    decoration: BoxDecoration(
                      color: const Color(0xFF101318),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                        color: isSharpest ? c.accent : Colors.white.withValues(alpha: 0.25),
                        width: isSharpest ? 1.4 : 0.8,
                      ),
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: ColoredBox(
                        color: const Color(0xFF1B202A),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Container(
                              height: math.max(5, 7 * textScale),
                              color: const Color(0xFF28303E),
                              padding: const EdgeInsets.symmetric(horizontal: 3),
                              alignment: Alignment.centerLeft,
                              child: Row(
                                children: [
                                  for (final dot in const [
                                    Color(0xFFFF5F56),
                                    Color(0xFFFFBD2E),
                                    Color(0xFF27C93F),
                                  ])
                                    Container(
                                      width: 2.5,
                                      height: 2.5,
                                      margin: const EdgeInsets.only(right: 2),
                                      decoration: BoxDecoration(
                                        color: dot,
                                        shape: BoxShape.circle,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            Expanded(
                              child: Padding(
                                padding: const EdgeInsets.all(3),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Text(
                                      'Aa 123',
                                      maxLines: 1,
                                      overflow: TextOverflow.clip,
                                      style: TextStyle(
                                        color: Colors.white.withValues(alpha: 0.92),
                                        fontSize: (8.5 * textScale).clamp(5.0, 12.0),
                                        fontWeight: FontWeight.w600,
                                        height: 1.1,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Container(
                                      height: math.max(2, 2.8 * textScale),
                                      width: w * 0.62,
                                      decoration: BoxDecoration(
                                        color: Colors.white.withValues(alpha: 0.28),
                                        borderRadius: BorderRadius.circular(1),
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Container(
                                      height: math.max(2, 2.8 * textScale),
                                      width: w * 0.44,
                                      decoration: BoxDecoration(
                                        color: Colors.white.withValues(alpha: 0.18),
                                        borderRadius: BorderRadius.circular(1),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
          const SizedBox(width: ORSpace.sm + 2),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        '${tier.pixelLabel} · ${aspect.label}',
                        style: t.bodyStrong.copyWith(
                          color: fg,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  tier.scalePercent != 100
                      ? s.virtualPreviewLogical(
                          tier.logicalLabel,
                          scaleLabel ?? '${tier.scalePercent}%',
                        )
                      : '${scaleLabel ?? '1×'} (${tier.pixelLabel})',
                  style: t.caption.copyWith(color: fgSub),
                ),
                if (clarityText != null) ...[
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Icon(
                        isSharpest
                            ? Icons.auto_awesome_rounded
                            : Icons.tune_rounded,
                        size: 13,
                        color: isSharpest ? c.online : fgSub,
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          clarityText!,
                          key: const ValueKey('virtual-clarity-text'),
                          style: t.caption.copyWith(
                            color: isSharpest ? c.online : fgSub,
                            fontWeight: isSharpest ? FontWeight.w600 : FontWeight.w400,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Preview-before-apply resolution picker for physical displays (slider only
/// updates preview; tapping Apply sends the mode switch).
class PhysicalResolutionPreviewEditor extends StatefulWidget {
  const PhysicalResolutionPreviewEditor({
    super.key,
    required this.choices,
    required this.currentPixels,
    required this.controllerDisplay,
    required this.onApply,
    this.darkGlass = true,
  });

  final List<SessionResolution> choices;
  final Size? currentPixels;
  final LocalControllerDisplay controllerDisplay;
  final ValueChanged<SessionResolution> onApply;
  final bool darkGlass;

  @override
  State<PhysicalResolutionPreviewEditor> createState() =>
      _PhysicalResolutionPreviewEditorState();
}

class _PhysicalResolutionPreviewEditorState
    extends State<PhysicalResolutionPreviewEditor> {
  late List<SessionResolution> _sorted;
  late int _index;
  int? _sharpestIndex;

  @override
  void initState() {
    super.initState();
    _syncChoices(resetSelection: true);
  }

  @override
  void didUpdateWidget(PhysicalResolutionPreviewEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.choices != widget.choices ||
        oldWidget.currentPixels != widget.currentPixels) {
      _syncChoices(resetSelection: false);
    }
  }

  void _syncChoices({required bool resetSelection}) {
    _sorted = List<SessionResolution>.from(widget.choices)
      ..sort((a, b) {
        final area = (a.pixels.width * a.pixels.height)
            .compareTo(b.pixels.width * b.pixels.height);
        return area != 0 ? area : a.pixels.width.compareTo(b.pixels.width);
      });
    final target = widget.controllerDisplay.physicalPixels;
    var bestIdx = 0;
    var bestErr = double.infinity;
    for (var i = 0; i < _sorted.length; i++) {
      final p = _sorted[i].pixels;
      final r = p.width / p.height;
      final fitW = math.min(target.width, target.height * r);
      final err = (math.log(p.width / math.max(1, fitW))).abs();
      if (err < bestErr) {
        bestErr = err;
        bestIdx = i;
      }
    }
    _sharpestIndex = _sorted.isEmpty ? null : bestIdx;
    if (resetSelection) {
      final cur = widget.currentPixels;
      final found = cur == null
          ? -1
          : _sorted.indexWhere((c) => c.pixels == cur);
      _index = found >= 0 ? found : (_sharpestIndex ?? 0);
    } else if (_sorted.isNotEmpty) {
      _index = _index.clamp(0, _sorted.length - 1);
    } else {
      _index = 0;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_sorted.isEmpty) return const SizedBox.shrink();
    final s = S.of(context);
    final c = context.or.colors;
    final t = context.or.text;
    final fg = widget.darkGlass ? Colors.white : c.textPrimary;
    final fgSub = widget.darkGlass ? Colors.white.withValues(alpha: 0.72) : c.textSecondary;
    final cardBg = widget.darkGlass
        ? Colors.white.withValues(alpha: 0.08)
        : c.surfaceRaised;
    final cardBorder = widget.darkGlass
        ? Colors.white.withValues(alpha: 0.12)
        : c.border;

    final selected = _sorted[_index];
    final aspect = VirtualAspectRatio.fromSize(selected.pixels) ?? VirtualAspectRatio.r16x9;
    final isSharpest = _index == _sharpestIndex;
    final changed = widget.currentPixels != selected.pixels;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        VirtualResolutionPreviewCard(
          aspect: aspect,
          tier: VirtualResolutionTier(
            pixels: selected.pixels,
            scalePercent: 100,
            isSharpest: isSharpest,
          ),
          clarityText: isSharpest ? s.virtualClaritySharpest : null,
          isSharpest: isSharpest,
          darkGlass: widget.darkGlass,
        ),
        const SizedBox(height: ORSpace.sm),
        Container(
          padding: const EdgeInsets.all(ORSpace.sm + 2),
          decoration: BoxDecoration(
            color: cardBg,
            borderRadius: BorderRadius.circular(ORRadius.md),
            border: Border.all(color: cardBorder),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: ORSpace.xs,
                runSpacing: ORSpace.xs,
                children: [
                  Text(
                    s.virtualResolutionTier,
                    style: t.label.copyWith(color: fg, fontWeight: FontWeight.w600),
                  ),
                  Text(
                    '${selected.pixels.width.toInt()} × ${selected.pixels.height.toInt()}',
                    style: t.label.copyWith(color: fg, fontWeight: FontWeight.w600),
                  ),
                  if (isSharpest) ...[
                    ORTag(label: s.virtualSharpestTag, accent: true),
                  ],
                ],
              ),
              if (_sorted.length > 1) ...[
                const SizedBox(height: ORSpace.xs),
                ORSlider(
                  key: const ValueKey('physical-resolution-slider'),
                  value: _index.toDouble(),
                  min: 0,
                  max: (_sorted.length - 1).toDouble(),
                  semanticLabel: s.virtualResolutionTier,
                  onChanged: (raw) {
                    final idx = raw.round().clamp(0, _sorted.length - 1);
                    if (idx != _index) setState(() => _index = idx);
                  },
                ),
              ],
              const SizedBox(height: ORSpace.xs),
              Text(
                s.virtualPhysicalPreviewHint,
                style: t.caption.copyWith(color: fgSub),
              ),
            ],
          ),
        ),
        const SizedBox(height: ORSpace.sm + 2),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            ORButton(
              key: const ValueKey('physical-resolution-apply'),
              label: s.virtualApplyAction,
              onPressed: changed ? () => widget.onApply(selected) : null,
            ),
          ],
        ),
      ],
    );
  }
}
