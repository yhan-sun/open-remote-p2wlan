// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

// Device screen dimension catalog and 2× HiDPI clarity / preview concepts
// adapted in part from Snug (MIT License):
//   Copyright (c) 2026 AoyamaShou
//   Copyright (c) 2026 zephyr4123
// See THIRD_PARTY.md at the repository root for the full MIT license notice.

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// Supported virtual display aspect ratio presets.
enum VirtualRatioPreset {
  localDevice,
  r16x9,
  r16x10,
  r21x9,
  r4x3,
  r3x2,
  phonePortrait,
  phoneLandscape,
  custom,
}

/// Device category in the built-in device model catalog.
enum VirtualDeviceKind {
  phone,
  tablet,
}

/// Orientation of a device-derived virtual display.
enum VirtualOrientation {
  portrait,
  landscape,
}

/// A validated width:height aspect ratio.
class VirtualAspectRatio {
  const VirtualAspectRatio(this.widthPart, this.heightPart, {this.labelOverride})
    : assert(widthPart > 0 && heightPart > 0);

  final double widthPart;
  final double heightPart;
  final String? labelOverride;

  /// Width divided by height.
  double get ratio => widthPart / heightPart;

  bool get isPortrait => heightPart > widthPart;

  VirtualAspectRatio get flipped =>
      VirtualAspectRatio(heightPart, widthPart);

  /// Formatted human label such as `16:9` or `9:20`.
  String get label {
    if (labelOverride != null) return labelOverride!;
    final wInt = widthPart.round();
    final hInt = heightPart.round();
    if ((widthPart - wInt).abs() < 1e-6 && (heightPart - hInt).abs() < 1e-6) {
      final g = _gcd(wInt, hInt);
      final sw = wInt ~/ g;
      final sh = hInt ~/ g;
      if (sw <= 64 && sh <= 64) return '$sw:$sh';
      // Compact approximate ratio for non-reducible physical panel sizes.
      final scaled = _approximateRatio(widthPart, heightPart);
      return '${_fmtNum(scaled.$1)}:${_fmtNum(scaled.$2)}';
    }
    return '${_fmtNum(widthPart)}:${_fmtNum(heightPart)}';
  }

  static const r16x9 = VirtualAspectRatio(16, 9);
  static const r16x10 = VirtualAspectRatio(16, 10);
  static const r21x9 = VirtualAspectRatio(21, 9);
  static const r4x3 = VirtualAspectRatio(4, 3);
  static const r3x2 = VirtualAspectRatio(3, 2);
  static const phonePortrait = VirtualAspectRatio(9, 20);
  static const phoneLandscape = VirtualAspectRatio(20, 9);

  /// Minimum and maximum supported width/height ratio (1:4 to 4:1).
  static const double minRatio = 0.25;
  static const double maxRatio = 4.0;

  static VirtualAspectRatio? fromSize(Size size) {
    if (!size.isFinite || size.width <= 0 || size.height <= 0) return null;
    final r = size.width / size.height;
    if (r < minRatio || r > maxRatio) return null;
    final w = size.width.round();
    final h = size.height.round();
    if (w > 0 && h > 0) {
      final g = _gcd(w, h);
      return VirtualAspectRatio((w ~/ g).toDouble(), (h ~/ g).toDouble());
    }
    return VirtualAspectRatio(size.width, size.height);
  }

  /// Parses user-entered custom ratio text such as `9:20`, `9：20`, `21/9`,
  /// `19.5:9`, or `1080x2400`.
  static VirtualAspectRatio? parse(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final parts = trimmed.split(RegExp(r'\s*[:：/xX×]\s*'));
    if (parts.length != 2) return null;
    final w = double.tryParse(parts[0]);
    final h = double.tryParse(parts[1]);
    if (w == null || h == null || !w.isFinite || !h.isFinite || w <= 0 || h <= 0) {
      return null;
    }
    final r = w / h;
    if (r < minRatio || r > maxRatio) return null;
    final wInt = w.round();
    final hInt = h.round();
    if ((w - wInt).abs() < 1e-6 && (h - hInt).abs() < 1e-6) {
      final g = _gcd(wInt, hInt);
      final sw = wInt ~/ g;
      final sh = hInt ~/ g;
      // Preserve clean input like 16:9 or 9:20 when both are small integers.
      if (wInt <= 64 && hInt <= 64) {
        return VirtualAspectRatio(wInt.toDouble(), hInt.toDouble(), labelOverride: '$wInt:$hInt');
      }
      return VirtualAspectRatio(sw.toDouble(), sh.toDouble());
    }
    return VirtualAspectRatio(w, h, labelOverride: '${_fmtNum(w)}:${_fmtNum(h)}');
  }

  bool matchesRatio(double otherRatio, {double tolerance = 0.015}) =>
      (ratio / otherRatio - 1).abs() <= tolerance;

  @override
  bool operator ==(Object other) =>
      other is VirtualAspectRatio &&
      (ratio - other.ratio).abs() < 1e-6 &&
      label == other.label;

  @override
  int get hashCode => Object.hash((ratio * 10000).round(), label);
}

int _gcd(int a, int b) {
  var x = a.abs();
  var y = b.abs();
  while (y != 0) {
    final t = x % y;
    x = y;
    y = t;
  }
  return x == 0 ? 1 : x;
}

String _fmtNum(double v) {
  final rounded = v.roundToDouble();
  if ((v - rounded).abs() < 1e-6) return rounded.toInt().toString();
  return v.toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), '');
}

(double, double) _approximateRatio(double w, double h) {
  if (h >= w) {
    final norm = (h / w * 9 * 2).round() / 2;
    return (9, norm);
  }
  final norm = (w / h * 9 * 2).round() / 2;
  return (norm, 9);
}

/// A built-in phone or tablet model with physical panel resolution (short side
/// first, matching Snug's catalog convention).
class VirtualDeviceModel {
  const VirtualDeviceModel({
    required this.brand,
    required this.name,
    required this.kind,
    required this.shortPixels,
    required this.longPixels,
    this.aliases = const [],
  });

  final String brand;
  final String name;
  final VirtualDeviceKind kind;
  final int shortPixels;
  final int longPixels;
  final List<String> aliases;

  String get id => '$brand $name';

  String get displayName => brand == 'Apple' ? name : '$brand $name';

  VirtualOrientation get defaultOrientation =>
      kind == VirtualDeviceKind.phone
      ? VirtualOrientation.portrait
      : VirtualOrientation.landscape;

  Size pixelsFor(VirtualOrientation orientation) =>
      orientation == VirtualOrientation.portrait
      ? Size(shortPixels.toDouble(), longPixels.toDouble())
      : Size(longPixels.toDouble(), shortPixels.toDouble());

  VirtualAspectRatio aspectFor(VirtualOrientation orientation) {
    final s = pixelsFor(orientation);
    return VirtualAspectRatio.fromSize(s)!;
  }

  String get resolutionText => '$shortPixels × $longPixels';
}

/// Information derived from the local controller device/window.
class LocalControllerDisplay {
  const LocalControllerDisplay({
    required this.physicalPixels,
    required this.logicalSize,
    required this.devicePixelRatio,
    required this.aspect,
    required this.isTouch,
    required this.isPhone,
    required this.isTablet,
    this.matchedModel,
  });

  final Size physicalPixels;
  final Size logicalSize;
  final double devicePixelRatio;
  final VirtualAspectRatio aspect;
  final bool isTouch;
  final bool isPhone;
  final bool isTablet;
  final VirtualDeviceModel? matchedModel;

  VirtualOrientation get orientation =>
      physicalPixels.height > physicalPixels.width
      ? VirtualOrientation.portrait
      : VirtualOrientation.landscape;

  /// Portrait aspect ratio derived from this device (short:long).
  VirtualAspectRatio get portraitAspect {
    final s = math.min(physicalPixels.width, physicalPixels.height);
    final l = math.max(physicalPixels.width, physicalPixels.height);
    return VirtualAspectRatio.fromSize(Size(s, l)) ?? VirtualAspectRatio.phonePortrait;
  }

  /// Landscape aspect ratio derived from this device (long:short).
  VirtualAspectRatio get landscapeAspect {
    final s = math.min(physicalPixels.width, physicalPixels.height);
    final l = math.max(physicalPixels.width, physicalPixels.height);
    return VirtualAspectRatio.fromSize(Size(l, s)) ?? VirtualAspectRatio.phoneLandscape;
  }
}

/// Built-in phone & tablet catalog adapted from Snug (`Assets/device-models.json`).
abstract final class VirtualDeviceCatalog {
  static const List<VirtualDeviceModel> models = [
    // --- Apple iPhone ---
    VirtualDeviceModel(brand: 'Apple', aliases: ['苹果', 'iPhone'], name: 'iPhone 17 Pro Max', kind: VirtualDeviceKind.phone, shortPixels: 1320, longPixels: 2868),
    VirtualDeviceModel(brand: 'Apple', aliases: ['苹果', 'iPhone'], name: 'iPhone 17 Pro', kind: VirtualDeviceKind.phone, shortPixels: 1206, longPixels: 2622),
    VirtualDeviceModel(brand: 'Apple', aliases: ['苹果', 'iPhone'], name: 'iPhone 17', kind: VirtualDeviceKind.phone, shortPixels: 1206, longPixels: 2622),
    VirtualDeviceModel(brand: 'Apple', aliases: ['苹果', 'iPhone'], name: 'iPhone Air', kind: VirtualDeviceKind.phone, shortPixels: 1260, longPixels: 2736),
    VirtualDeviceModel(brand: 'Apple', aliases: ['苹果', 'iPhone'], name: 'iPhone 16 Pro Max', kind: VirtualDeviceKind.phone, shortPixels: 1320, longPixels: 2868),
    VirtualDeviceModel(brand: 'Apple', aliases: ['苹果', 'iPhone'], name: 'iPhone 16 Pro', kind: VirtualDeviceKind.phone, shortPixels: 1206, longPixels: 2622),
    VirtualDeviceModel(brand: 'Apple', aliases: ['苹果', 'iPhone'], name: 'iPhone 16 Plus', kind: VirtualDeviceKind.phone, shortPixels: 1290, longPixels: 2796),
    VirtualDeviceModel(brand: 'Apple', aliases: ['苹果', 'iPhone'], name: 'iPhone 16', kind: VirtualDeviceKind.phone, shortPixels: 1179, longPixels: 2556),
    VirtualDeviceModel(brand: 'Apple', aliases: ['苹果', 'iPhone'], name: 'iPhone 15 Pro Max', kind: VirtualDeviceKind.phone, shortPixels: 1290, longPixels: 2796),
    VirtualDeviceModel(brand: 'Apple', aliases: ['苹果', 'iPhone'], name: 'iPhone 15 Pro', kind: VirtualDeviceKind.phone, shortPixels: 1179, longPixels: 2556),
    VirtualDeviceModel(brand: 'Apple', aliases: ['苹果', 'iPhone'], name: 'iPhone 14 Pro Max', kind: VirtualDeviceKind.phone, shortPixels: 1290, longPixels: 2796),
    VirtualDeviceModel(brand: 'Apple', aliases: ['苹果', 'iPhone'], name: 'iPhone 14 / 13', kind: VirtualDeviceKind.phone, shortPixels: 1170, longPixels: 2532),
    VirtualDeviceModel(brand: 'Apple', aliases: ['苹果', 'iPhone'], name: 'iPhone 13 mini', kind: VirtualDeviceKind.phone, shortPixels: 1080, longPixels: 2340),
    VirtualDeviceModel(brand: 'Apple', aliases: ['苹果', 'iPhone'], name: 'iPhone SE', kind: VirtualDeviceKind.phone, shortPixels: 750, longPixels: 1334),

    // --- 华为 / HUAWEI ---
    VirtualDeviceModel(brand: '华为', aliases: ['HUAWEI', 'Huawei'], name: 'Mate 80 Pro', kind: VirtualDeviceKind.phone, shortPixels: 1280, longPixels: 2832),
    VirtualDeviceModel(brand: '华为', aliases: ['HUAWEI', 'Huawei'], name: 'Mate 70 Pro', kind: VirtualDeviceKind.phone, shortPixels: 1316, longPixels: 2832),
    VirtualDeviceModel(brand: '华为', aliases: ['HUAWEI', 'Huawei'], name: 'Mate 70', kind: VirtualDeviceKind.phone, shortPixels: 1216, longPixels: 2688),
    VirtualDeviceModel(brand: '华为', aliases: ['HUAWEI', 'Huawei'], name: 'Pura 80 Ultra', kind: VirtualDeviceKind.phone, shortPixels: 1276, longPixels: 2848),
    VirtualDeviceModel(brand: '华为', aliases: ['HUAWEI', 'Huawei'], name: 'Pura 70 Pro', kind: VirtualDeviceKind.phone, shortPixels: 1260, longPixels: 2844),
    VirtualDeviceModel(brand: '华为', aliases: ['HUAWEI', 'Huawei'], name: 'Mate XT 内屏', kind: VirtualDeviceKind.phone, shortPixels: 2232, longPixels: 3184),
    VirtualDeviceModel(brand: '华为', aliases: ['HUAWEI', 'Huawei'], name: 'Mate X6 内屏', kind: VirtualDeviceKind.phone, shortPixels: 2240, longPixels: 2440),
    VirtualDeviceModel(brand: '华为', aliases: ['HUAWEI', 'Huawei'], name: 'Mate 60 Pro', kind: VirtualDeviceKind.phone, shortPixels: 1260, longPixels: 2720),

    // --- 小米 / Xiaomi / Redmi ---
    VirtualDeviceModel(brand: '小米', aliases: ['Xiaomi', 'MI'], name: '17 Pro Max', kind: VirtualDeviceKind.phone, shortPixels: 1200, longPixels: 2608),
    VirtualDeviceModel(brand: '小米', aliases: ['Xiaomi', 'MI'], name: '17', kind: VirtualDeviceKind.phone, shortPixels: 1220, longPixels: 2656),
    VirtualDeviceModel(brand: '小米', aliases: ['Xiaomi', 'MI'], name: '15 Ultra', kind: VirtualDeviceKind.phone, shortPixels: 1440, longPixels: 3200),
    VirtualDeviceModel(brand: '小米', aliases: ['Xiaomi', 'MI'], name: '15', kind: VirtualDeviceKind.phone, shortPixels: 1200, longPixels: 2670),
    VirtualDeviceModel(brand: '小米', aliases: ['Xiaomi', 'MI'], name: 'MIX Fold 4 内屏', kind: VirtualDeviceKind.phone, shortPixels: 2224, longPixels: 2488),
    VirtualDeviceModel(brand: 'Redmi', aliases: ['红米', 'Xiaomi'], name: 'K80 Pro', kind: VirtualDeviceKind.phone, shortPixels: 1440, longPixels: 3200),
    VirtualDeviceModel(brand: 'Redmi', aliases: ['红米', 'Xiaomi'], name: 'Note 14', kind: VirtualDeviceKind.phone, shortPixels: 1080, longPixels: 2400),

    // --- OPPO / 一加 ---
    VirtualDeviceModel(brand: 'OPPO', aliases: ['Oppo'], name: 'Find X9 Pro', kind: VirtualDeviceKind.phone, shortPixels: 1272, longPixels: 2772),
    VirtualDeviceModel(brand: 'OPPO', aliases: ['Oppo'], name: 'Find X8 Ultra', kind: VirtualDeviceKind.phone, shortPixels: 1440, longPixels: 3168),
    VirtualDeviceModel(brand: 'OPPO', aliases: ['Oppo'], name: 'Find X8 Pro', kind: VirtualDeviceKind.phone, shortPixels: 1264, longPixels: 2780),
    VirtualDeviceModel(brand: 'OPPO', aliases: ['Oppo'], name: 'Find N5 内屏', kind: VirtualDeviceKind.phone, shortPixels: 2248, longPixels: 2480),
    VirtualDeviceModel(brand: '一加', aliases: ['OnePlus'], name: '15', kind: VirtualDeviceKind.phone, shortPixels: 1272, longPixels: 2772),
    VirtualDeviceModel(brand: '一加', aliases: ['OnePlus'], name: '13', kind: VirtualDeviceKind.phone, shortPixels: 1440, longPixels: 3168),

    // --- vivo / iQOO ---
    VirtualDeviceModel(brand: 'vivo', aliases: ['Vivo'], name: 'X200 Ultra', kind: VirtualDeviceKind.phone, shortPixels: 1440, longPixels: 3168),
    VirtualDeviceModel(brand: 'vivo', aliases: ['Vivo'], name: 'X200 Pro', kind: VirtualDeviceKind.phone, shortPixels: 1260, longPixels: 2800),
    VirtualDeviceModel(brand: 'vivo', aliases: ['Vivo'], name: 'X200 Pro mini', kind: VirtualDeviceKind.phone, shortPixels: 1216, longPixels: 2640),
    VirtualDeviceModel(brand: 'vivo', aliases: ['Vivo'], name: 'X Fold5 内屏', kind: VirtualDeviceKind.phone, shortPixels: 2200, longPixels: 2480),
    VirtualDeviceModel(brand: 'iQOO', aliases: ['iqoo'], name: '15', kind: VirtualDeviceKind.phone, shortPixels: 1440, longPixels: 3168),
    VirtualDeviceModel(brand: 'iQOO', aliases: ['iqoo'], name: '13', kind: VirtualDeviceKind.phone, shortPixels: 1440, longPixels: 3168),

    // --- 荣耀 / HONOR ---
    VirtualDeviceModel(brand: '荣耀', aliases: ['HONOR', 'Honor'], name: 'Magic8 Pro', kind: VirtualDeviceKind.phone, shortPixels: 1256, longPixels: 2808),
    VirtualDeviceModel(brand: '荣耀', aliases: ['HONOR', 'Honor'], name: 'Magic7 Pro', kind: VirtualDeviceKind.phone, shortPixels: 1280, longPixels: 2800),
    VirtualDeviceModel(brand: '荣耀', aliases: ['HONOR', 'Honor'], name: 'Magic V5 内屏', kind: VirtualDeviceKind.phone, shortPixels: 2172, longPixels: 2352),

    // --- 三星 / Samsung ---
    VirtualDeviceModel(brand: '三星', aliases: ['Samsung', 'Galaxy'], name: 'Galaxy S26 Ultra', kind: VirtualDeviceKind.phone, shortPixels: 1440, longPixels: 3120),
    VirtualDeviceModel(brand: '三星', aliases: ['Samsung', 'Galaxy'], name: 'Galaxy S25 Ultra', kind: VirtualDeviceKind.phone, shortPixels: 1440, longPixels: 3120),
    VirtualDeviceModel(brand: '三星', aliases: ['Samsung', 'Galaxy'], name: 'Galaxy S25', kind: VirtualDeviceKind.phone, shortPixels: 1080, longPixels: 2340),
    VirtualDeviceModel(brand: '三星', aliases: ['Samsung', 'Galaxy'], name: 'Galaxy Z Fold7 内屏', kind: VirtualDeviceKind.phone, shortPixels: 1968, longPixels: 2184),
    VirtualDeviceModel(brand: '三星', aliases: ['Samsung', 'Galaxy'], name: 'Galaxy Z Flip7', kind: VirtualDeviceKind.phone, shortPixels: 1080, longPixels: 2520),

    // --- Google Pixel ---
    VirtualDeviceModel(brand: 'Google', aliases: ['谷歌', 'Pixel'], name: 'Pixel 10 Pro XL', kind: VirtualDeviceKind.phone, shortPixels: 1344, longPixels: 2992),
    VirtualDeviceModel(brand: 'Google', aliases: ['谷歌', 'Pixel'], name: 'Pixel 10 Pro', kind: VirtualDeviceKind.phone, shortPixels: 1280, longPixels: 2856),
    VirtualDeviceModel(brand: 'Google', aliases: ['谷歌', 'Pixel'], name: 'Pixel 9', kind: VirtualDeviceKind.phone, shortPixels: 1080, longPixels: 2424),

    // --- Apple iPad ---
    VirtualDeviceModel(brand: 'Apple', aliases: ['苹果', 'iPad'], name: 'iPad Pro 13" (M5/M4)', kind: VirtualDeviceKind.tablet, shortPixels: 2064, longPixels: 2752),
    VirtualDeviceModel(brand: 'Apple', aliases: ['苹果', 'iPad'], name: 'iPad Pro 11" (M5/M4)', kind: VirtualDeviceKind.tablet, shortPixels: 1668, longPixels: 2420),
    VirtualDeviceModel(brand: 'Apple', aliases: ['苹果', 'iPad'], name: 'iPad Air 13"', kind: VirtualDeviceKind.tablet, shortPixels: 2048, longPixels: 2732),
    VirtualDeviceModel(brand: 'Apple', aliases: ['苹果', 'iPad'], name: 'iPad Air 11"', kind: VirtualDeviceKind.tablet, shortPixels: 1640, longPixels: 2360),
    VirtualDeviceModel(brand: 'Apple', aliases: ['苹果', 'iPad'], name: 'iPad mini (A17 Pro)', kind: VirtualDeviceKind.tablet, shortPixels: 1488, longPixels: 2266),
    VirtualDeviceModel(brand: 'Apple', aliases: ['苹果', 'iPad'], name: 'iPad (A16 / 第 10 代)', kind: VirtualDeviceKind.tablet, shortPixels: 1640, longPixels: 2360),
    VirtualDeviceModel(brand: 'Apple', aliases: ['苹果', 'iPad'], name: 'iPad Pro 12.9"', kind: VirtualDeviceKind.tablet, shortPixels: 2048, longPixels: 2732),
    VirtualDeviceModel(brand: 'Apple', aliases: ['苹果', 'iPad'], name: 'iPad Pro 11" (第 4 代)', kind: VirtualDeviceKind.tablet, shortPixels: 1668, longPixels: 2388),

    // --- Android / HarmonyOS Tablets ---
    VirtualDeviceModel(brand: '华为', aliases: ['HUAWEI', 'MatePad'], name: 'MatePad Pro 13.2"', kind: VirtualDeviceKind.tablet, shortPixels: 1920, longPixels: 2880),
    VirtualDeviceModel(brand: '华为', aliases: ['HUAWEI', 'MatePad'], name: 'MatePad Pro 12.2"', kind: VirtualDeviceKind.tablet, shortPixels: 1840, longPixels: 2800),
    VirtualDeviceModel(brand: '华为', aliases: ['HUAWEI', 'MatePad'], name: 'MatePad Pro 11"', kind: VirtualDeviceKind.tablet, shortPixels: 1600, longPixels: 2560),
    VirtualDeviceModel(brand: '小米', aliases: ['Xiaomi', 'Pad'], name: 'Xiaomi Pad 7 Pro', kind: VirtualDeviceKind.tablet, shortPixels: 2136, longPixels: 3200),
    VirtualDeviceModel(brand: '小米', aliases: ['Xiaomi', 'Pad'], name: 'Xiaomi Pad 6S Pro 12.4"', kind: VirtualDeviceKind.tablet, shortPixels: 2032, longPixels: 3048),
    VirtualDeviceModel(brand: '小米', aliases: ['Xiaomi', 'Pad'], name: 'Xiaomi Pad 6', kind: VirtualDeviceKind.tablet, shortPixels: 1800, longPixels: 2880),
    VirtualDeviceModel(brand: '三星', aliases: ['Samsung', 'Galaxy Tab'], name: 'Galaxy Tab S10 Ultra', kind: VirtualDeviceKind.tablet, shortPixels: 1848, longPixels: 2960),
    VirtualDeviceModel(brand: '三星', aliases: ['Samsung', 'Galaxy Tab'], name: 'Galaxy Tab S10+', kind: VirtualDeviceKind.tablet, shortPixels: 1752, longPixels: 2800),
    VirtualDeviceModel(brand: '三星', aliases: ['Samsung', 'Galaxy Tab'], name: 'Galaxy Tab S9', kind: VirtualDeviceKind.tablet, shortPixels: 1600, longPixels: 2560),
    VirtualDeviceModel(brand: 'OPPO', aliases: ['Oppo', 'Pad'], name: 'OPPO Pad 3', kind: VirtualDeviceKind.tablet, shortPixels: 2000, longPixels: 2800),
    VirtualDeviceModel(brand: '一加', aliases: ['OnePlus', 'Pad'], name: 'OnePlus Pad 2', kind: VirtualDeviceKind.tablet, shortPixels: 2120, longPixels: 3000),
    VirtualDeviceModel(brand: 'vivo', aliases: ['Vivo', 'Pad'], name: 'vivo Pad3 Pro', kind: VirtualDeviceKind.tablet, shortPixels: 2064, longPixels: 3096),
    VirtualDeviceModel(brand: '荣耀', aliases: ['HONOR', 'MagicPad'], name: 'MagicPad 2 12.3"', kind: VirtualDeviceKind.tablet, shortPixels: 1920, longPixels: 3000),
    VirtualDeviceModel(brand: '联想', aliases: ['Lenovo', '拯救者', 'Legion'], name: '拯救者 Y700', kind: VirtualDeviceKind.tablet, shortPixels: 1904, longPixels: 3040),
  ];

  static String _norm(String text) =>
      text.toLowerCase().replaceAll(RegExp(r'\s+'), '');

  /// Searches the built-in catalog by brand, alias, or model name.
  static List<VirtualDeviceModel> search(
    String query, {
    VirtualDeviceKind? kind,
  }) {
    final q = _norm(query);
    return [
      for (final m in models)
        if ((kind == null || m.kind == kind) &&
            (q.isEmpty ||
                _norm('${m.brand}${m.name}').contains(q) ||
                m.aliases.any((a) => _norm('$a${m.name}').contains(q))))
          m,
    ];
  }

  /// Auto-detects the local controller display's physical size, aspect ratio,
  /// and (when unambiguous) matching catalog device model.
  ///
  /// When [obstructionInsets] is non-zero (logical points reserved for camera
  /// cutouts / Dynamic Island when "Avoid screen cutouts" is enabled), the
  /// returned [LocalControllerDisplay.physicalPixels] and aspect ratios reflect
  /// the obstruction-free viewport while [LocalControllerDisplay.matchedModel]
  /// still matches against the full physical panel dimensions.
  static LocalControllerDisplay detect({
    required Size logicalSize,
    required double devicePixelRatio,
    required TargetPlatform platform,
    Size? physicalScreenPixels,
    EdgeInsets obstructionInsets = EdgeInsets.zero,
  }) {
    final dpr = devicePixelRatio.isFinite && devicePixelRatio > 0
        ? devicePixelRatio
        : 1.0;
    final rawPixels =
        (physicalScreenPixels != null &&
            physicalScreenPixels.isFinite &&
            physicalScreenPixels.width >= 320 &&
            physicalScreenPixels.height >= 240)
        ? physicalScreenPixels
        : Size(
            (logicalSize.width * dpr).roundToDouble(),
            (logicalSize.height * dpr).roundToDouble(),
          );
    final panelPixels = rawPixels.width >= 320 && rawPixels.height >= 240
        ? rawPixels
        : const Size(1920, 1080);
    final insetWidthPx = (obstructionInsets.horizontal * dpr).roundToDouble();
    final insetHeightPx = (obstructionInsets.vertical * dpr).roundToDouble();
    final usablePixels = Size(
      math.max(0.0, panelPixels.width - insetWidthPx),
      math.max(0.0, panelPixels.height - insetHeightPx),
    );
    final safePixels = usablePixels.width >= 320 && usablePixels.height >= 240
        ? usablePixels
        : panelPixels;
    final usableLogical = Size(
      math.max(0.0, logicalSize.width - obstructionInsets.horizontal),
      math.max(0.0, logicalSize.height - obstructionInsets.vertical),
    );
    final effectiveLogical =
        usableLogical.width > 0 && usableLogical.height > 0
        ? usableLogical
        : logicalSize;
    final isMobilePlatform =
        platform == TargetPlatform.iOS || platform == TargetPlatform.android;
    final shortestLogical = math.min(logicalSize.width, logicalSize.height);
    final isPhone = isMobilePlatform && shortestLogical < 600;
    final isTablet = isMobilePlatform && shortestLogical >= 600;
    final aspect =
        VirtualAspectRatio.fromSize(safePixels) ?? VirtualAspectRatio.r16x9;

    VirtualDeviceModel? matched;
    if (isMobilePlatform) {
      final pw = math.min(panelPixels.width.round(), panelPixels.height.round());
      final ph = math.max(panelPixels.width.round(), panelPixels.height.round());
      final expectedKind = isTablet
          ? VirtualDeviceKind.tablet
          : VirtualDeviceKind.phone;
      for (final m in models) {
        if (m.kind != expectedKind) continue;
        if (platform == TargetPlatform.iOS && m.brand != 'Apple') continue;
        if (platform == TargetPlatform.android && m.brand == 'Apple') continue;
        if ((m.shortPixels - pw).abs() <= 4 && (m.longPixels - ph).abs() <= 4) {
          matched = m;
          break;
        }
      }
    }
    return LocalControllerDisplay(
      physicalPixels: safePixels,
      logicalSize: effectiveLogical,
      devicePixelRatio: dpr,
      aspect: aspect,
      isTouch: isMobilePlatform,
      isPhone: isPhone,
      isTablet: isTablet,
      matchedModel: matched,
    );
  }
}

/// Clarity relative to the controller window/screen's actual pixel area.
enum VirtualClarityKind {
  /// Fewer pushed pixels than displayed pixels (upscaled slightly, larger text).
  soft,

  /// 1:1 pixel match with the controller display/window ("最清晰").
  sharpest,

  /// More pushed pixels than displayed pixels (downscaled, fits more content).
  beyond,
}

class VirtualClarity {
  const VirtualClarity(this.kind, {this.percent});

  final VirtualClarityKind kind;
  final int? percent;

  bool get isSharpest => kind == VirtualClarityKind.sharpest;
}

/// One selectable resolution tier for a given aspect ratio.
class VirtualResolutionTier {
  const VirtualResolutionTier({
    required this.pixels,
    this.scalePercent = 100,
    this.isSharpest = false,
  }) : assert(scalePercent > 0);

  /// Physical backing pixel dimensions pushed by the host (`width` × `height`).
  final Size pixels;

  /// Display scale percentage (e.g. `100`, `125`, `150`, `200`).
  final int scalePercent;

  /// True when pushed pixels best match the controller window/screen pixels.
  final bool isSharpest;

  int get width => pixels.width.round();
  int get height => pixels.height.round();

  /// Logical UI size seen on the virtual desktop (`pixels * 100 / scalePercent`).
  Size get logicalSize => scalePercent == 100
      ? pixels
      : Size(pixels.width * 100 / scalePercent, pixels.height * 100 / scalePercent);

  int get logicalWidth => logicalSize.width.round();
  int get logicalHeight => logicalSize.height.round();

  String get pixelLabel => '$width × $height';
  String get logicalLabel => '$logicalWidth × $logicalHeight';

  VirtualResolutionTier copyWith({bool? isSharpest}) => VirtualResolutionTier(
    pixels: pixels,
    scalePercent: scalePercent,
    isSharpest: isSharpest ?? this.isSharpest,
  );
}

/// Resolution tiers + sharpest-tier analysis for a ratio and scale setting.
class VirtualResolutionPlan {
  const VirtualResolutionPlan({
    required this.aspect,
    required this.scalePercent,
    required this.tiers,
    required this.sharpestIndex,
    required this.targetFitPixels,
  });

  final VirtualAspectRatio aspect;
  final int scalePercent;
  final List<VirtualResolutionTier> tiers;
  final int? sharpestIndex;
  final Size? targetFitPixels;

  /// Recommended initial tier index (the sharpest tier when available, else mid).
  int get defaultIndex =>
      sharpestIndex ?? (tiers.length > 1 ? tiers.length ~/ 2 : 0);

  /// Clarity feedback for [tier] compared to [targetFitPixels].
  VirtualClarity? clarityOf(VirtualResolutionTier tier) {
    final target = targetFitPixels;
    if (target == null || target.width <= 0 || target.height <= 0) return null;
    if (tier.isSharpest) return const VirtualClarity(VirtualClarityKind.sharpest);
    final ratio = tier.width / target.width;
    if ((ratio - 1.0).abs() <= 0.025) {
      return const VirtualClarity(VirtualClarityKind.sharpest);
    }
    if (ratio < 1.0) {
      final pct = (ratio * 100).floor().clamp(1, 99);
      return VirtualClarity(VirtualClarityKind.soft, percent: pct);
    }
    return const VirtualClarity(VirtualClarityKind.beyond);
  }

  /// Closest tier index to an existing [currentPixels] size.
  int closestIndex(Size currentPixels) {
    var bestIndex = defaultIndex;
    var bestDelta = double.infinity;
    final targetArea = currentPixels.width * currentPixels.height;
    for (var i = 0; i < tiers.length; i++) {
      final area = tiers[i].pixels.width * tiers[i].pixels.height;
      final delta = (area - targetArea).abs();
      if (delta < bestDelta) {
        bestDelta = delta;
        bestIndex = i;
      }
    }
    return bestIndex;
  }

  // macOS CGVirtualDisplay requires 2× logical short >= 525 and long >= 800,
  // i.e. backing pixels short >= 1052 and long >= 1600 (even dimensions).
  static const int _minMac2xShort = 1052;
  static const int _minMac2xLong = 1600;
  static const int _min1xShort = 480;
  static const int _min1xLong = 640;
  static const int _maxLong = 5120;
  static const int _maxShort = 3200;

  static int _even(double value) => math.max(2, (value / 2).round() * 2);

  static Size? _sizeForShortSide(double shortSide, VirtualAspectRatio aspect, bool mac2x) {
    final r = aspect.ratio;
    final portrait = aspect.isPortrait;
    final rawW = portrait ? shortSide : shortSide * r;
    final rawH = portrait ? shortSide / r : shortSide;
    final w = _even(rawW);
    final h = _even(rawH);
    final s = math.min(w, h);
    final l = math.max(w, h);
    final minS = mac2x ? _minMac2xShort : _min1xShort;
    final minL = mac2x ? _minMac2xLong : _min1xLong;
    if (s < minS || l < minL || l > _maxLong || s > _maxShort) return null;
    return Size(w.toDouble(), h.toDouble());
  }

  static Size? _sizeForLongSide(double longSide, VirtualAspectRatio aspect, bool mac2x) {
    final r = aspect.ratio;
    final portrait = aspect.isPortrait;
    final rawW = portrait ? longSide * r : longSide;
    final rawH = portrait ? longSide : longSide / r;
    final w = _even(rawW);
    final h = _even(rawH);
    final s = math.min(w, h);
    final l = math.max(w, h);
    final minS = mac2x ? _minMac2xShort : _min1xShort;
    final minL = mac2x ? _minMac2xLong : _min1xLong;
    if (s < minS || l < minL || l > _maxLong || s > _maxShort) return null;
    return Size(w.toDouble(), h.toDouble());
  }

  static List<Size> _standardSizesFor(VirtualAspectRatio aspect) {
    if (aspect.matchesRatio(16 / 9, tolerance: 0.005)) {
      return const [
        Size(1280, 720),
        Size(1600, 900),
        Size(1920, 1080),
        Size(2560, 1440),
        Size(3200, 1800),
        Size(3840, 2160),
      ];
    }
    if (aspect.matchesRatio(16 / 10, tolerance: 0.005)) {
      return const [
        Size(1280, 800),
        Size(1440, 900),
        Size(1920, 1200),
        Size(2560, 1600),
        Size(3200, 2000),
        Size(3840, 2400),
      ];
    }
    if (aspect.matchesRatio(21 / 9, tolerance: 0.02)) {
      return const [
        Size(1920, 822),
        Size(2560, 1080),
        Size(3440, 1440),
        Size(3840, 1646),
      ];
    }
    if (aspect.matchesRatio(4 / 3, tolerance: 0.005)) {
      return const [
        Size(1024, 768),
        Size(1280, 960),
        Size(1440, 1080),
        Size(1600, 1200),
        Size(2048, 1536),
        Size(2560, 1920),
      ];
    }
    if (aspect.matchesRatio(3 / 2, tolerance: 0.005)) {
      return const [
        Size(1440, 960),
        Size(1800, 1200),
        Size(2160, 1440),
        Size(2880, 1920),
        Size(3000, 2000),
      ];
    }
    if (aspect.matchesRatio(9 / 20, tolerance: 0.005)) {
      return const [
        Size(720, 1600),
        Size(900, 2000),
        Size(1080, 2400),
        Size(1260, 2800),
        Size(1440, 3200),
        Size(1620, 3600),
      ];
    }
    if (aspect.matchesRatio(20 / 9, tolerance: 0.005)) {
      return const [
        Size(1600, 720),
        Size(2000, 900),
        Size(2400, 1080),
        Size(2800, 1260),
        Size(3200, 1440),
        Size(3600, 1620),
      ];
    }
    return const [];
  }

  /// Generates clean resolution tiers for [aspect] and [scalePercent], marking
  /// the tier whose pushed pixel dimensions best match [targetPixels] fitted at
  /// [aspect] as "最清晰" (`isSharpest == true`).
  static VirtualResolutionPlan build({
    required VirtualAspectRatio aspect,
    int scalePercent = 100,
    bool isWindowsHost = false,
    Size? targetPixels,
    Iterable<Size> advertisedModes = const [],
  }) {
    final mac2x = !isWindowsHost && scalePercent >= 200;
    final minS = mac2x ? _minMac2xShort : _min1xShort;
    final minL = mac2x ? _minMac2xLong : _min1xLong;
    final candidates = <Size>[];

    bool valid(Size s, {bool allowOdd = false}) {
      final w = s.width.round();
      final h = s.height.round();
      if ((!allowOdd || mac2x) && (w.isOdd || h.isOdd)) return false;
      final shortSide = math.min(w, h);
      final longSide = math.max(w, h);
      return shortSide >= minS &&
          longSide >= minL &&
          longSide <= _maxLong &&
          shortSide <= _maxShort;
    }

    for (final s in _standardSizesFor(aspect)) {
      if (valid(s)) candidates.add(s);
    }
    final hasStandardSizes = candidates.isNotEmpty;

    if (candidates.isEmpty) {
      // Compute the valid short-side range for arbitrary/custom ratios.
      final ratioLongOverShort = aspect.isPortrait
          ? 1.0 / aspect.ratio
          : aspect.ratio;
      final lowerShort = math.max(
        minS.toDouble(),
        minL / ratioLongOverShort,
      );
      final upperShort = math.min(
        _maxShort.toDouble(),
        _maxLong / ratioLongOverShort,
      );
      final anchorShorts = <double>[
        if (!mac2x) ...[720, 900],
        1080,
        1200,
        1440,
        1620,
        1800,
        2160,
      ];
      for (final s in anchorShorts) {
        final candidate = _sizeForShortSide(s, aspect, mac2x);
        if (candidate != null) candidates.add(candidate);
      }
      if (candidates.length < 3 && upperShort >= lowerShort) {
        const steps = 5;
        for (var i = 0; i < steps; i++) {
          final t = steps == 1 ? 0.0 : i / (steps - 1);
          final shortSide = lowerShort + (upperShort - lowerShort) * t;
          final candidate = _sizeForShortSide(shortSide, aspect, mac2x);
          if (candidate != null) candidates.add(candidate);
        }
      }
      // Guarantee at least one fallback tier at the lower bound.
      if (candidates.isEmpty) {
        final fallback = _sizeForShortSide(lowerShort.ceilToDouble(), aspect, mac2x) ??
            _sizeForLongSide(minL.toDouble(), aspect, mac2x) ??
            (aspect.isPortrait ? const Size(1080, 2400) : const Size(1920, 1080));
        candidates.add(fallback);
      }
    }

    // Compute the exact fitted controller pixel dimensions for this aspect ratio.
    Size? fitPixels;
    if (targetPixels != null &&
        targetPixels.isFinite &&
        targetPixels.width >= 320 &&
        targetPixels.height >= 240) {
      final r = aspect.ratio;
      final fitW = math.min(targetPixels.width, targetPixels.height * r);
      final fitH = fitW / r;
      final rawFit = Size(fitW.roundToDouble(), fitH.roundToDouble());
      final useRawOdd =
          isWindowsHost &&
          (rawFit.width.round().isOdd || rawFit.height.round().isOdd) &&
          isWindowsZeroReloadSize(rawFit, advertisedModes: advertisedModes);
      final targetFit = useRawOdd
          ? rawFit
          : Size(_even(fitW).toDouble(), _even(fitH).toDouble());
      fitPixels = targetFit;
      final crossOrientationTiny =
          aspect.isPortrait != (targetPixels.height > targetPixels.width) &&
          math.min(targetFit.width, targetFit.height) < 720;
      if (!crossOrientationTiny && valid(targetFit, allowOdd: useRawOdd)) {
        if (hasStandardSizes) {
          // Insert exact 1:1 fitted tier unless a standard tier is already within 2.5%.
          final closeExisting = candidates.any(
            (c) => (c.width - targetFit.width).abs() / targetFit.width <= 0.025,
          );
          if (!closeExisting) {
            // Drop any non-exact neighbor crowding within 4% of the sharpest tier.
            candidates.removeWhere(
              (c) => (c.width - targetFit.width).abs() / targetFit.width <= 0.04,
            );
            candidates.add(targetFit);
          }
        } else {
          // Synthetic anchorShorts tiers must never displace the exact
          // controller/device resolution (e.g. 1206x2622 over 1200x2608).
          candidates.removeWhere(
            (c) => (c.width - targetFit.width).abs() / targetFit.width <= 0.05,
          );
          candidates.add(targetFit);
        }
      }
    }

    // Keep host modes selectable even when they are outside the preset tiers.
    final allowOddAdvertised = isWindowsHost && !mac2x;
    for (final size in advertisedModes) {
      if (size.isFinite &&
          valid(size, allowOdd: allowOddAdvertised) &&
          aspect.matchesRatio(size.aspectRatio, tolerance: 0.005)) {
        if (!hasStandardSizes) {
          candidates.removeWhere(
            (c) =>
                c != fitPixels &&
                c != size &&
                (c.width - size.width).abs() / size.width <= 0.03,
          );
        }
        candidates.add(size);
      }
    }

    // Sort ascending by width and deduplicate exact duplicates.
    candidates.sort((a, b) => a.width.compareTo(b.width));
    final deduped = <Size>[];
    for (final s in candidates) {
      if (deduped.isEmpty || deduped.last != s) deduped.add(s);
    }

    int? sharpestIndex;
    if (fitPixels != null && deduped.isNotEmpty) {
      var bestIdx = 0;
      var bestRatioError = double.infinity;
      for (var i = 0; i < deduped.length; i++) {
        final err = (math.log(deduped[i].width / fitPixels.width)).abs();
        if (err < bestRatioError) {
          bestRatioError = err;
          bestIdx = i;
        }
      }
      sharpestIndex = bestIdx;
    }

    final tiers = [
      for (var i = 0; i < deduped.length; i++)
        VirtualResolutionTier(
          pixels: deduped[i],
          scalePercent: scalePercent,
          isSharpest: i == sharpestIndex,
        ),
    ];

    return VirtualResolutionPlan(
      aspect: aspect,
      scalePercent: scalePercent,
      tiers: tiers,
      sharpestIndex: sharpestIndex,
      targetFitPixels: fitPixels,
    );
  }
}

/// Resolutions preloaded into Windows MttVDD's `vdd_settings.xml` (mirrors
/// `internal/winsvc/vdd_settings.go`, bounded to MttVDD's 100-entry limit) so
/// common aspect ratios and mainstream portrait/tablet tiers switch via
/// ChangeDisplaySettingsExW with zero reload.
const Set<(int, int)> windowsPreloadedVirtualSizes = {
  // Flagship & standard 16:9
  (1920, 1080), (2560, 1440), (3840, 2160),
  (1280, 720), (1600, 900), (3200, 1800),
  // 16:10
  (1280, 800), (1440, 900), (1920, 1200), (2560, 1600),
  // 21:9
  (2560, 1080), (3440, 1440),
  // 4:3
  (1280, 960), (1440, 1080), (1600, 1200), (2048, 1536), (2560, 1920),
  // 3:2
  (1440, 960), (1800, 1200), (2160, 1440), (2880, 1920),
  // 9:20 phone portrait
  (720, 1600), (900, 2000), (1080, 2400), (1260, 2800), (1440, 3200),
  // 20:9 phone landscape
  (2400, 1080), (3200, 1440),
  // 9:19.5 mainstream phone portrait
  (1080, 2340), (1170, 2532), (1179, 2556), (1206, 2622), (1290, 2796), (1320, 2868),
  // 19.5:9 mainstream phone landscape
  (2556, 1179), (2622, 1206), (2796, 1290),
  // Mainstream tablets (iPad Air / Pro)
  (2360, 1640), (2420, 1668), (2732, 2048), (2752, 2064),
  // Ultra-HD desktop
  (5120, 2880), (7680, 4320),
};

/// Returns true when [pixels] can switch on Windows MttVDD via
/// `ChangeDisplaySettingsExW` without reloading the virtual display driver.
///
/// Uses the host's live [advertisedModes] when available; otherwise falls back
/// to [windowsPreloadedVirtualSizes].
bool isWindowsZeroReloadSize(
  Size pixels, {
  Iterable<Size>? advertisedModes,
}) {
  final w = pixels.width.round();
  final h = pixels.height.round();
  if (advertisedModes != null && advertisedModes.isNotEmpty) {
    return advertisedModes.any((m) => m.width.round() == w && m.height.round() == h);
  }
  return windowsPreloadedVirtualSizes.contains((w, h));
}
