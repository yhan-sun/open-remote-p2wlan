// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'package:material_ui/material_ui.dart';

import '../foundation/icons.dart';
import '../foundation/theme.dart';
import '../foundation/tokens.dart';
import 'pressable.dart';
import 'surfaces.dart';

/// Section heading with optional trailing action (快速启动 · 管理).
class ORSectionHeader extends StatelessWidget {
  const ORSectionHeader({super.key, required this.title, this.trailing, this.padding});

  final String title;
  final Widget? trailing;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    final t = context.or.text;
    return Padding(
      padding: padding ?? const EdgeInsets.only(top: ORSpace.xl, bottom: ORSpace.md),
      child: Row(children: [
        Expanded(child: Text(title, style: t.headline)),
        ?trailing,
      ]),
    );
  }
}

/// Large page title used on phones and in empty desktop pages.
class ORPageTitle extends StatelessWidget {
  const ORPageTitle({super.key, required this.title, this.subtitle});
  final String title;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    final t = context.or.text;
    final m = context.or.metrics;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(title, style: t.display.copyWith(fontSize: m.pageTitleSize + (m.isPhone ? 0 : 4))),
      if (subtitle != null) ...[
        const SizedBox(height: ORSpace.xs),
        Text(subtitle!, style: t.label),
      ],
    ]);
  }
}

/// Grouped list container (settings style): rows separated by inset dividers.
class ORListGroup extends StatelessWidget {
  const ORListGroup({
    super.key,
    required this.children,
    this.header,
    this.footer,
    this.radius,
    this.dividerIndent = ORSpace.lg,
  });

  final List<Widget> children;
  final String? header;
  final String? footer;
  final double? radius;

  /// Where row separators start; pass the text column's offset to align
  /// separators with titles when rows have icons.
  final double dividerIndent;

  @override
  Widget build(BuildContext context) {
    final t = context.or.text;
    final rows = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      if (i > 0) rows.add(ORDivider(indent: dividerIndent));
      rows.add(children[i]);
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (header != null)
        Padding(
          padding: const EdgeInsets.only(left: ORSpace.xs, bottom: ORSpace.sm),
          child: Text(header!, style: t.label.copyWith(fontWeight: FontWeight.w600)),
        ),
      ORCard(radius: radius, padding: EdgeInsets.zero, clip: true, child: Column(children: rows)),
      if (footer != null)
        Padding(
          padding: const EdgeInsets.only(left: ORSpace.xs, top: ORSpace.sm),
          child: Text(footer!, style: t.caption),
        ),
    ]);
  }
}

/// Settings row: icon, title, optional subtitle, trailing control.
class ORListRow extends StatelessWidget {
  const ORListRow({
    super.key,
    required this.title,
    this.titleWidget,
    this.subtitle,
    this.icon,
    this.trailing,
    this.expandTrailing = false,
    this.onTap,
    this.showChevron = false,
    this.destructive = false,
    this.plainIcon = false,
    this.prominent = false,
  });

  /// Text column offset when [plainIcon] is used; pass to
  /// [ORListGroup.dividerIndent] to align separators with titles.
  static const plainIconIndent = 14.0 + 20 + ORSpace.md;

  final String title;

  /// Optional visual label, for example a sequence of key caps. Tappable
  /// rows still use [title] for the accessible name.
  final Widget? titleWidget;
  final String? subtitle;
  final IconData? icon;
  final Widget? trailing;
  /// Size a short title to its contents and give the remaining width to [trailing].
  final bool expandTrailing;
  final VoidCallback? onTap;
  final bool showChevron;
  final bool destructive;

  /// Draw [icon] as a plain line glyph instead of a tinted tile.
  final bool plainIcon;

  /// Two-line content cards use a larger name and secondary metadata.
  final bool prominent;

  @override
  Widget build(BuildContext context) {
    final c = context.or.colors;
    final t = context.or.text;
    final m = context.or.metrics;
    final fillValue = expandTrailing && trailing != null;
    final label = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        titleWidget ?? Text(title, style: (prominent ? t.headline.copyWith(fontWeight: FontWeight.w400) : m.isMobileLayout ? t.body.copyWith(fontSize: 15) : t.body).copyWith(color: destructive ? c.danger : c.textPrimary)),
        if (subtitle != null) ...[
          SizedBox(height: prominent ? ORSpace.xs : 2),
          Text(subtitle!, style: prominent ? t.label.copyWith(fontWeight: FontWeight.w400) : t.caption),
        ],
      ],
    );
    Widget row(Color overlay) => Container(
          color: overlay,
          constraints: BoxConstraints(minHeight: prominent ? 72 : m.listRowHeight),
          padding: EdgeInsets.symmetric(horizontal: m.isMobileLayout ? 14 : ORSpace.lg, vertical: m.isMobileLayout ? ORSpace.xs : ORSpace.sm),
          child: Row(children: [
            if (icon != null && plainIcon) ...[
              SizedBox(
                width: m.isMobileLayout ? 20 : 24,
                child: Icon(icon, size: m.isMobileLayout ? 20 : 22, color: destructive ? c.danger : c.textPrimary),
              ),
              const SizedBox(width: ORSpace.md),
            ] else if (icon != null) ...[
              Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  color: destructive ? c.danger.withValues(alpha: 0.1) : c.accentSoft,
                  borderRadius: BorderRadius.circular(ORRadius.sm + 1),
                ),
                child: Icon(icon, size: 16, color: destructive ? c.danger : c.accent),
              ),
              const SizedBox(width: ORSpace.md),
            ],
            if (fillValue) label else Expanded(child: label),
            if (trailing != null) ...[
              const SizedBox(width: ORSpace.md),
              if (fillValue) Expanded(child: trailing!) else trailing!,
            ],
            if (showChevron) Icon(AppIcons.chevronRight, size: 20, color: c.textTertiary),
          ]),
        );
    if (onTap == null) return row(Colors.transparent);
    return ORPressable(
      onTap: onTap,
      semanticLabel: title,
      builder: (context, s) => TweenAnimationBuilder<double>(
        tween: Tween(end: s.pressed ? 1.0 : s.hovered ? 0.5 : 0.0),
        duration: ORMotion.fast,
        builder: (context, k, _) {
          final overlay = k <= 0.5
              ? Color.lerp(Colors.transparent, c.hover, k * 2)!
              : Color.lerp(c.hover, c.pressed, (k - 0.5) * 2)!;
          return row(overlay);
        },
      ),
    );
  }
}

/// Empty / error state block.
class OREmptyState extends StatelessWidget {
  const OREmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.message,
    this.action,
  });

  final IconData icon;
  final String title;
  final String? message;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final c = context.or.colors;
    final t = context.or.text;
    return Center(
      child: Padding(
        padding: context.or.metrics.isMobileLayout
            ? const EdgeInsets.fromLTRB(ORSpace.xl, ORSpace.lg, ORSpace.xl, 92)
            : const EdgeInsets.all(ORSpace.xxl),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (context.or.metrics.isMobileLayout)
            SizedBox(
              width: 92,
              height: 72,
              child: Stack(alignment: Alignment.center, children: [
                DecoratedBox(
                  decoration: BoxDecoration(shape: BoxShape.circle, color: c.accentSoft),
                  child: const SizedBox.square(dimension: 72),
                ),
                Icon(
                  AppIcons.desktop,
                  size: 46,
                  opticalSize: AppIcons.opticalSizeFor(46),
                  color: c.accent.withValues(alpha: .55),
                ),
                Positioned(
                  bottom: 6, right: 6,
                  child: DecoratedBox(
                    decoration: BoxDecoration(shape: BoxShape.circle, color: c.accent,
                        border: Border.all(color: c.background, width: 3)),
                    child: Padding(
                      padding: const EdgeInsets.all(7),
                      child: Icon(icon, size: 20, color: c.onAccent),
                    ),
                  ),
                ),
              ]),
            )
          else
            Container(
              width: 72,
              height: 72,
              decoration: BoxDecoration(color: c.accentSoft, shape: BoxShape.circle),
              child: Icon(
                icon,
                size: 34,
                opticalSize: AppIcons.opticalSizeFor(34),
                color: c.accent,
              ),
            ),
          SizedBox(height: context.or.metrics.isMobileLayout ? ORSpace.xl : ORSpace.lg),
          Text(title, style: context.or.metrics.isMobileLayout ? t.body.copyWith(fontSize: 15) : t.title, textAlign: TextAlign.center),
          if (message != null) ...[
            const SizedBox(height: ORSpace.sm),
            Text(message!, style: t.label, textAlign: TextAlign.center),
          ],
          if (action != null) ...[
            if (!context.or.metrics.isMobileLayout) const SizedBox(height: ORSpace.xl),
            if (context.or.metrics.isMobileLayout)
              TextButtonTheme(
                data: TextButtonThemeData(style: TextButton.styleFrom(textStyle: t.body.copyWith(fontSize: 15))),
                child: action!,
              )
            else
              action!,
          ],
        ]),
      ),
    );
  }
}

/// Group with a chevron header ("∨ 电脑 7") that collapses its content.
class ORCollapsibleGroup extends StatefulWidget {
  const ORCollapsibleGroup({
    super.key,
    required this.title,
    required this.child,
    this.count,
    this.initiallyExpanded = true,
    this.trailingChevron = false,
  });

  final String title;
  final int? count;
  final Widget child;
  final bool initiallyExpanded;

  /// Mobile style: muted "标题 4 ⌃" with the chevron after the count.
  final bool trailingChevron;

  @override
  State<ORCollapsibleGroup> createState() => _OUCollapsibleGroupState();
}

class _OUCollapsibleGroupState extends State<ORCollapsibleGroup> {
  late bool _open = widget.initiallyExpanded;

  @override
  Widget build(BuildContext context) {
    final c = context.or.colors;
    final t = context.or.text;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Align(
        alignment: Alignment.centerLeft,
        child: ORPressable(
          onTap: () => setState(() => _open = !_open),
          semanticLabel: widget.title,
          builder: (context, s) => Padding(
            padding: widget.trailingChevron
                ? const EdgeInsets.fromLTRB(ORSpace.xs, 2, 0, ORSpace.md)
                : const EdgeInsets.symmetric(vertical: ORSpace.md),
            child: widget.trailingChevron
                ? Row(mainAxisSize: MainAxisSize.min, children: [
                    Text(
                      widget.count == null ? widget.title : '${widget.title} ${widget.count}',
                      style: t.body.copyWith(color: c.textSecondary, fontSize: 13, height: 18 / 13),
                    ),
                    const SizedBox(width: ORSpace.xs),
                    AnimatedRotation(
                      duration: ORMotion.normal,
                      turns: _open ? 0.5 : 0,
                      child: Icon(
                        ORDeviceCenterIconScope.of(context)
                            ? ORDeviceCenterIcons.chevronDown
                            : AppIcons.chevronDown,
                        size: 16,
                        color: c.textTertiary,
                      ),
                    ),
                  ])
                : Row(mainAxisSize: MainAxisSize.min, children: [
              AnimatedRotation(
                duration: ORMotion.normal,
                turns: _open ? 0 : -0.25,
                child: Icon(
                    ORDeviceCenterIconScope.of(context)
                        ? ORDeviceCenterIcons.chevronDown
                        : AppIcons.chevronDown,
                    size: 20,
                    color: s.hovered ? c.textPrimary : c.textSecondary),
              ),
              const SizedBox(width: ORSpace.sm),
              Text(widget.title, style: t.headline),
              if (widget.count != null) ...[
                const SizedBox(width: ORSpace.xs + 2),
                Text('${widget.count}', style: t.headline.copyWith(color: c.textTertiary, fontWeight: FontWeight.w400)),
              ],
            ]),
          ),
        ),
      ),
      ClipRect(
        child: AnimatedSize(
          duration: ORMotion.normal,
          curve: ORMotion.standard,
          alignment: Alignment.topCenter,
          child: _open ? widget.child : const SizedBox(width: double.infinity),
        ),
      ),
    ]);
  }
}
