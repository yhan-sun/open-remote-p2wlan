// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'dart:async';
import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:material_ui/material_ui.dart';
import 'package:qr/qr.dart';

import '../foundation/icons.dart';
import '../foundation/theme.dart';
import '../foundation/tokens.dart';
import 'pressable.dart';

/// Circular avatar: initials, or a person glyph when signed out.
class ORAvatar extends StatelessWidget {
  const ORAvatar({super.key, this.initials, this.size = 36});
  final String? initials;
  final double size;

  @override
  Widget build(BuildContext context) {
    final c = context.or.colors;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: initials == null
            ? null
            : LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [Color.lerp(c.accent, Colors.white, 0.25)!, c.accent],
              ),
        color: initials == null ? c.surfaceMuted : null,
        border: initials == null ? Border.all(color: c.border) : null,
      ),
      alignment: Alignment.center,
      child: initials == null
          ? Icon(
              AppIcons.person,
              size: size * 0.58,
              opticalSize: AppIcons.opticalSizeFor(size * 0.58),
              color: c.textTertiary,
            )
          : Text(initials!,
              style: context.or.text.bodyStrong.copyWith(color: Colors.white, fontSize: size * 0.38)),
    );
  }
}

/// QR code. With [data] it encodes that text; without, it draws a
/// QR-looking placeholder (for demos and while a code is loading).
class ORQrPlaceholder extends StatelessWidget {
  const ORQrPlaceholder({super.key, this.size = 168, this.seed = 7, this.expired = false, this.expiredLabel, this.data});
  final double size;
  final int seed;

  /// Text to encode (a link); null shows the placeholder pattern.
  final String? data;
  final bool expired;
  final String? expiredLabel;

  @override
  Widget build(BuildContext context) {
    final c = context.or.colors;
    return Container(
      width: size,
      height: size,
      padding: const EdgeInsets.all(ORSpace.sm + 2),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(ORRadius.md),
        border: Border.all(color: c.border),
      ),
      child: Stack(fit: StackFit.expand, children: [
        CustomPaint(painter: data == null ? _QrPainter(seed) : _RealQrPainter(data!)),
        if (expired)
          ColoredBox(
            color: Colors.white.withValues(alpha: 0.92),
            child: Center(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Icon(
                  AppIcons.refresh,
                  color: c.accent,
                  size: 28,
                  opticalSize: AppIcons.opticalSizeFor(28),
                ),
                const SizedBox(height: ORSpace.xs),
                Text(expiredLabel ?? '', style: context.or.text.label.copyWith(color: const Color(0xFF16181D))),
              ]),
            ),
          ),
      ]),
    );
  }
}

class _QrPainter extends CustomPainter {
  _QrPainter(this.seed);
  final int seed;

  @override
  void paint(Canvas canvas, Size size) {
    const n = 25;
    final cell = size.width / n;
    final p = Paint()..color = const Color(0xFF16181D);
    final r = math.Random(seed);
    bool finder(int x, int y) {
      bool inBox(int ox, int oy) => x >= ox && x < ox + 7 && y >= oy && y < oy + 7;
      return inBox(0, 0) || inBox(n - 7, 0) || inBox(0, n - 7);
    }

    for (var y = 0; y < n; y++) {
      for (var x = 0; x < n; x++) {
        if (finder(x, y)) continue;
        if (r.nextDouble() < 0.48) {
          canvas.drawRect(Rect.fromLTWH(x * cell, y * cell, cell + 0.3, cell + 0.3), p);
        }
      }
    }
    for (final (ox, oy) in [(0, 0), (n - 7, 0), (0, n - 7)]) {
      final o = Offset(ox * cell, oy * cell);
      canvas.drawRRect(RRect.fromRectAndRadius(o & Size(cell * 7, cell * 7), Radius.circular(cell * 1.4)), p);
      canvas.drawRRect(
          RRect.fromRectAndRadius((o + Offset(cell, cell)) & Size(cell * 5, cell * 5), Radius.circular(cell)),
          Paint()..color = Colors.white);
      canvas.drawRRect(
          RRect.fromRectAndRadius((o + Offset(cell * 2, cell * 2)) & Size(cell * 3, cell * 3), Radius.circular(cell * 0.8)),
          p);
    }
  }

  @override
  bool shouldRepaint(_QrPainter old) => old.seed != seed;
}

class _RealQrPainter extends CustomPainter {
  _RealQrPainter(this.data) : _image = QrImage(QrCode(payload: QrPayload.fromString(data)));
  final String data;
  final QrImage _image;

  @override
  void paint(Canvas canvas, Size size) {
    final n = _image.moduleCount;
    final cell = size.shortestSide / n;
    final p = Paint()..color = const Color(0xFF16181D);
    for (var y = 0; y < n; y++) {
      for (var x = 0; x < n; x++) {
        if (_image.isDark(y, x)) {
          canvas.drawRect(Rect.fromLTWH(x * cell, y * cell, cell + 0.3, cell + 0.3), p);
        }
      }
    }
  }

  @override
  bool shouldRepaint(_RealQrPainter old) => old.data != data;
}

/// Inline information banner with optional action and close.
class ORInfoBanner extends StatelessWidget {
  const ORInfoBanner({
    super.key,
    required this.title,
    this.message,
    this.icon = AppIcons.info,
    this.action,
    this.onClose,
  });

  final String title;
  final String? message;
  final IconData icon;
  final Widget? action;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final c = context.or.colors;
    final t = context.or.text;
    return Container(
      padding: const EdgeInsets.all(ORSpace.lg),
      decoration: BoxDecoration(
        color: c.accentSoft,
        borderRadius: BorderRadius.circular(ORRadius.lg),
        border: Border.all(color: c.accent.withValues(alpha: 0.25)),
      ),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(icon, color: c.accent, size: 20),
        const SizedBox(width: ORSpace.md),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: t.bodyStrong),
            if (message != null) ...[const SizedBox(height: 2), Text(message!, style: t.label)],
            if (action != null) ...[const SizedBox(height: ORSpace.sm), action!],
          ]),
        ),
        if (onClose != null)
          ORPressable(
            onTap: onClose,
            semanticLabel: 'close',
            builder: (context, s) => Icon(AppIcons.close, size: 18,
                color: s.hovered ? c.textPrimary : c.textTertiary),
          ),
      ]),
    );
  }
}

/// Label/value rows for device info and network stats.
class ORKeyValueList extends StatelessWidget {
  const ORKeyValueList({super.key, required this.entries, this.dense = false, this.mono = false});
  final List<(String, String)> entries;
  final bool dense;
  final bool mono;

  @override
  Widget build(BuildContext context) {
    final t = context.or.text;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final (k, v) in entries)
        Padding(
          padding: EdgeInsets.symmetric(vertical: dense ? 3 : ORSpace.sm - 1),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(width: dense ? 84 : 104, child: Text(k, style: t.label)),
            Expanded(
              child: Text(v,
                  textAlign: TextAlign.right,
                  style: mono ? t.mono.copyWith(fontSize: 12) : t.body.copyWith(fontSize: dense ? 13 : 14)),
            ),
          ]),
        ),
    ]);
  }
}

class ORIconTab {
  const ORIconTab({required this.icon, required this.label});
  final IconData icon;
  final String label;
}

/// Icon-over-label tab strip (settings window header).
class ORIconTabs extends StatelessWidget {
  const ORIconTabs({super.key, required this.tabs, required this.index, required this.onChanged});
  final List<ORIconTab> tabs;
  final int index;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.or.colors;
    final t = context.or.text;
    return Row(mainAxisAlignment: MainAxisAlignment.center, children: [
      for (var i = 0; i < tabs.length; i++)
        ORPressable(
          onTap: () => onChanged(i),
          selected: i == index,
          semanticLabel: tabs[i].label,
          builder: (context, s) => TweenAnimationBuilder<double>(
            tween: Tween(end: i == index ? 2.0 : s.hovered ? 1.0 : 0.0),
            duration: ORMotion.fast,
            builder: (context, k, child) => Container(
              width: 72,
              margin: const EdgeInsets.symmetric(horizontal: 2),
              padding: const EdgeInsets.symmetric(vertical: ORSpace.sm),
              decoration: BoxDecoration(
                color: k > 1.0
                    ? Color.lerp(c.hover, c.accentSoft, k - 1.0)
                    : Color.lerp(Colors.transparent, c.hover, k),
                borderRadius: BorderRadius.circular(ORRadius.md),
              ),
              child: child,
            ),
            child: Column(children: [
              Icon(
                tabs[i].icon,
                size: 22,
                fill: AppIcons.defaultFill,
                weight: AppIcons.defaultWeight,
                color: i == index ? c.accent : c.textSecondary,
              ),
              const SizedBox(height: 4),
              Text(tabs[i].label,
                  style: t.caption.copyWith(
                    color: i == index ? c.accent : c.textSecondary,
                    fontWeight: FontWeight.w500,
                  )),
            ]),
          ),
        ),
    ]);
  }
}

/// Keyboard shortcut caps. Use the same Apple glyphs in settings, menus
/// and the in-session lock notice, including when a label arrives via IPC.
class ORKeyCaps extends StatelessWidget {
  const ORKeyCaps({super.key, required this.keys}) : _ink = null, compact = false;

  ORKeyCaps.mac(String shortcut, {super.key, required Color color, this.compact = false})
      : keys = shortcut.startsWith('fn ')
            ? ['fn', shortcut.substring(3)]
            : [for (final match in _macKeys.allMatches(shortcut)) match[0]!],
        _ink = color;

  // Split modifiers only. F12, Space and other named keys stay on one cap.
  static final _macKeys = RegExp(r'[⌃⌥⇧⌘]|[^⌃⌥⇧⌘]+');
  static const _symbols = {
    '⌃': (CupertinoIcons.control, 'Control'),
    '⌥': (CupertinoIcons.option, 'Option'),
    '⇧': (CupertinoIcons.shift, 'Shift'),
    '⌘': (CupertinoIcons.command, 'Command'),
    '↩': (CupertinoIcons.return_icon, 'Return'),
    '⇥': (CupertinoIcons.arrow_right_to_line, 'Tab'),
    '⌫': (CupertinoIcons.delete_left, 'Backspace'),
    '⌦': (CupertinoIcons.delete_right, 'Delete'),
    'Caps Lock ⇪': (CupertinoIcons.capslock, 'Caps Lock'),
    '↑': (CupertinoIcons.arrow_up, 'Up'),
    '↓': (CupertinoIcons.arrow_down, 'Down'),
    '←': (CupertinoIcons.arrow_left, 'Left'),
    '→': (CupertinoIcons.arrow_right, 'Right'),
  };

  final List<String> keys;
  final Color? _ink;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final c = context.or.colors;
    final ink = _ink ?? c.textPrimary;
    final mac = _ink != null || Theme.of(context).platform == TargetPlatform.macOS;
    final border = _ink == null ? c.border : ink.withValues(alpha: compact ? .25 : .33);
    final text = context.or.text.label.copyWith(
      color: ink,
      fontSize: compact ? 11 : 12,
      fontWeight: FontWeight.w600,
      height: 1.1,
      decoration: TextDecoration.none,
    );
    Widget cap(String key) {
      final symbol = mac ? _symbols[key] : null;
      final side = BorderSide(color: border, width: _ink == null ? 1 : .7);
      return Container(
        constraints: BoxConstraints(minWidth: compact ? 20 : 23, minHeight: compact ? 19 : 22),
        padding: EdgeInsets.symmetric(horizontal: symbol != null ? 2 : (compact ? 4 : 6), vertical: 1),
        decoration: BoxDecoration(
          color: _ink == null ? c.surfaceMuted : ink.withValues(alpha: compact ? .08 : .10),
          borderRadius: BorderRadius.circular(compact ? 4 : 5),
          border: Border(top: side, left: side, right: side, bottom: side.copyWith(width: compact ? 1.4 : 1.6)),
        ),
        child: Center(
          widthFactor: 1,
          heightFactor: 1,
          child: symbol == null
              ? Text(key, style: text, textAlign: TextAlign.center)
              : Icon(symbol.$1, semanticLabel: symbol.$2, color: ink, size: compact ? 13 : 15),
        ),
      );
    }

    return Wrap(
      spacing: _ink == null ? 4 : 3,
      runSpacing: 3,
      crossAxisAlignment: WrapCrossAlignment.center,
      alignment: WrapAlignment.center,
      children: [for (final key in keys) cap(key)],
    );
  }
}

/// Dropdown-looking field; [onTap] usually opens a popover menu.
class ORSelectField extends StatelessWidget {
  const ORSelectField({super.key, required this.value, this.onTap, this.width});
  final String value;
  final VoidCallback? onTap;
  final double? width;

  @override
  Widget build(BuildContext context) {
    final c = context.or.colors;
    final t = context.or.text;
    final d = c.darkFactor;
    final baseSurface = Color.lerp(c.surface, c.surfaceRaised, d)!;
    final borderColor = Color.lerp(
      const Color(0x220F172A),
      Colors.white.withValues(alpha: 0.14),
      d,
    )!;
    final hoverBorderColor = Color.lerp(
      const Color(0x360F172A),
      Colors.white.withValues(alpha: 0.24),
      d,
    )!;
    final shadowAlpha = 0.06 * (1 - d);

    return ORPressable(
      onTap: onTap,
      semanticLabel: value,
      builder: (context, s) => TweenAnimationBuilder<double>(
        tween: Tween(end: s.pressed ? 1.0 : s.hovered ? 0.5 : 0.0),
        duration: ORMotion.fast,
        builder: (context, k, _) {
          final overlay = k <= 0.5
              ? Color.lerp(Colors.transparent, c.hover, k * 2)!
              : Color.lerp(c.hover, c.pressed, (k - 0.5) * 2)!;
          final hoverT = (k * 2).clamp(0.0, 1.0);
          return Container(
            width: width,
            height: 32,
            padding: const EdgeInsets.only(left: ORSpace.md, right: ORSpace.sm),
            decoration: BoxDecoration(
              color: overlay.a == 0 ? baseSurface : Color.alphaBlend(overlay, baseSurface),
              borderRadius: BorderRadius.circular(ORRadius.sm + 2),
              border: Border.all(
                color: Color.lerp(borderColor, hoverBorderColor, hoverT)!,
                width: 0.85,
              ),
              boxShadow: shadowAlpha <= 0.002
                  ? null
                  : [
                      BoxShadow(
                        color: const Color(0xFF0F172A).withValues(alpha: shadowAlpha),
                        blurRadius: 3,
                        offset: const Offset(0, 1),
                      ),
                    ],
            ),
            child: Row(
              mainAxisSize: width == null ? MainAxisSize.min : MainAxisSize.max,
              children: [
                Flexible(
                  child: Text(
                    value,
                    overflow: TextOverflow.ellipsis,
                    style: t.body.copyWith(fontSize: 13, fontWeight: FontWeight.w500),
                  ),
                ),
                const SizedBox(width: ORSpace.sm - 2),
                Icon(
                  AppIcons.unfoldMore,
                  size: 15,
                  color: Color.lerp(c.textTertiary, c.textSecondary, hoverT),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// Ticking "HH:MM:SS" since [since].
class ORElapsedText extends StatefulWidget {
  const ORElapsedText({super.key, required this.since, this.style});
  final DateTime since;
  final TextStyle? style;

  @override
  State<ORElapsedText> createState() => _OUElapsedTextState();
}

class _OUElapsedTextState extends State<ORElapsedText> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final d = DateTime.now().difference(widget.since);
    String two(int v) => v.toString().padLeft(2, '0');
    return Text('${two(d.inHours)}:${two(d.inMinutes % 60)}:${two(d.inSeconds % 60)}',
        style: (widget.style ?? context.or.text.body).copyWith(
          fontFeatures: const [FontFeature.tabularFigures()],
        ));
  }
}
