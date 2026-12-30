// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openremote_client/openremote_client.dart';
import 'package:openremote_ui/openremote_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../dialogs/release_notes_markdown.dart';
import '../state.dart';
import '../strings.dart';

String _formatDate(int unixSeconds) {
  if (unixSeconds <= 0) return '';
  final dt = DateTime.fromMillisecondsSinceEpoch(unixSeconds * 1000);
  String pad(int n) => n.toString().padLeft(2, '0');
  return '${dt.year}-${pad(dt.month)}-${pad(dt.day)}';
}

String _formatDateTime(int unixSeconds) {
  if (unixSeconds <= 0) return '';
  final dt = DateTime.fromMillisecondsSinceEpoch(unixSeconds * 1000);
  String pad(int n) => n.toString().padLeft(2, '0');
  return '${dt.year}-${pad(dt.month)}-${pad(dt.day)} ${pad(dt.hour)}:${pad(dt.minute)}';
}

/// In-app fallback route for "消息中心" on mobile, web, and widget tests.
/// Desktop uses a standalone native window via `notifications_window.dart`.
class MessageCenterPage extends StatefulWidget {
  const MessageCenterPage({super.key});

  @override
  State<MessageCenterPage> createState() => _MessageCenterPageState();
}

class _MessageCenterPageState extends State<MessageCenterPage> {
  String? _selectedId;

  @override
  Widget build(BuildContext context) {
    final g = AppScope.of(context);
    if (context.or.metrics.isMobileLayout) {
      final s = S.of(context);
      final items = g.notifications;
      return _phonePage(
        context,
        title: s.messageCenter,
        actions: [
          if (g.loggedIn && items.isNotEmpty)
            ORGlassBarButton.action(
              ORButton(
                label: s.markAllRead,
                variant: ORButtonVariant.ghost,
                onPressed: g.unreadNotificationCount > 0 ? g.markNotificationsRead : null,
              ),
            ),
        ],
        body: !g.loggedIn || items.isEmpty
            ? Center(
                child: SingleChildScrollView(
                  child: OREmptyState(
                    icon: g.loggedIn ? AppIcons.notifications : AppIcons.notificationsOff,
                    title: g.loggedIn ? s.notificationsEmpty : s.notificationsSignInHint,
                  ),
                ),
              )
            : LayoutBuilder(
                builder: (context, box) {
                  final split = box.maxWidth >= 960;
                  final selected =
                      items.where((n) => n.id == _selectedId).firstOrNull ?? items.first;
                  final list = ListView(
                    padding: EdgeInsets.all(context.or.metrics.pagePadding),
                    children: [
                      ORListGroup(
                        dividerIndent: ORListRow.plainIconIndent,
                        children: [
                          for (final item in items)
                            ORListRow(
                              icon: _categoryStyle(item.category).$2,
                              plainIcon: true,
                              title: item.title,
                              subtitle: [
                                s.notificationCategory(item.category),
                                if (item.createdAt > 0) _formatDate(item.createdAt),
                              ].join(' · '),
                              trailing: split && item == selected
                                  ? Icon(AppIcons.chevronRight, color: context.or.colors.accent)
                                  : g.readNotificationIds.contains(item.id)
                                  ? null
                                  : Icon(
                                      AppIcons.circle,
                                      size: 8,
                                      fill: AppIcons.activeFill,
                                      color: context.or.colors.accent,
                                    ),
                              showChevron: !split,
                              onTap: () {
                                g.markNotificationRead(item.id);
                                if (split) {
                                  setState(() => _selectedId = item.id);
                                  return;
                                }
                                Navigator.of(context).push(
                                  MaterialPageRoute<void>(
                                    builder: (context) => _detail(context, item),
                                  ),
                                );
                              },
                            ),
                        ],
                      ),
                    ],
                  );
                  return Center(
                    child: ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: split ? 1080 : 720),
                      child: split
                          ? Row(
                              children: [
                                SizedBox(width: 360, child: list),
                                Expanded(
                                  child: Align(
                                    alignment: Alignment.topCenter,
                                    child: _NotificationDetailView(
                                      item: selected,
                                      formattedTime: _formatDateTime(selected.createdAt),
                                    ),
                                  ),
                                ),
                              ],
                            )
                          : list,
                    ),
                  );
                },
              ),
      );
    }
    return MessageCenterView(
      items: g.notifications,
      readIds: g.readNotificationIds,
      loggedIn: g.loggedIn,
      onMarkRead: g.markNotificationRead,
      onMarkAllRead: g.markNotificationsRead,
      onBackRoot: () => Navigator.of(context).maybePop(),
    );
  }

  Widget _detail(BuildContext context, ServerNotification selected) {
    final items = AppScope.of(context).notifications;
    final item = items.where((n) => n.id == selected.id).firstOrNull ?? selected;
    return _phonePage(
      context,
      title: S.of(context).notificationCategory(item.category),
      body: _NotificationDetailView(item: item, formattedTime: _formatDateTime(item.createdAt)),
    );
  }

  Widget _phonePage(
    BuildContext context, {
    required String title,
    required Widget body,
    List<Widget>? actions,
  }) {
    final c = context.or.colors;
    return Scaffold(
      backgroundColor: c.background,
      appBar: ORTopBar.page(title: Text(title), actions: actions ?? const []),
      body: SafeArea(top: false, child: body),
    );
  }
}

class MessageCenterView extends StatefulWidget {
  const MessageCenterView({
    super.key,
    required this.items,
    required this.readIds,
    required this.loggedIn,
    required this.onMarkRead,
    required this.onMarkAllRead,
    this.standaloneWindow = false,
    this.leadingInset = 0,
    this.trailing,
    this.onBackRoot,
  });

  final List<ServerNotification> items;
  final Set<String> readIds;
  final bool loggedIn;
  final ValueChanged<String> onMarkRead;
  final VoidCallback onMarkAllRead;
  final bool standaloneWindow;
  final double leadingInset;
  final Widget? trailing;
  final VoidCallback? onBackRoot;

  @override
  State<MessageCenterView> createState() => _MessageCenterViewState();
}

class _MessageCenterViewState extends State<MessageCenterView> {
  ServerNotification? _selected;

  void _openItem(ServerNotification item) {
    widget.onMarkRead(item.id);
    setState(() => _selected = item);
  }

  void _back() {
    if (_selected != null) {
      setState(() => _selected = null);
    } else if (!widget.standaloneWindow) {
      widget.onBackRoot?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final c = context.or.colors;
    final t = context.or.text;
    final compact = MediaQuery.sizeOf(context).width < 600;
    final items = widget.items;
    final unreadCount = items.where((n) => !widget.readIds.contains(n.id)).length;
    final selected = _selected;

    // Keep detail view synced if items refreshed while reading.
    final activeDetail = selected == null
        ? null
        : items.where((n) => n.id == selected.id).firstOrNull ?? selected;

    final canGoBack =
        activeDetail != null || (!widget.standaloneWindow && widget.onBackRoot != null);

    final macLeadingSpace = widget.standaloneWindow
        ? widget.leadingInset
        : (ORWindowChrome.customTitleBar && defaultTargetPlatform == TargetPlatform.macOS
              ? 72.0
              : 0.0);
    final winTrailingSpace = !widget.standaloneWindow && ORWindowChrome.captionButtons
        ? 138.0
        : 0.0;

    return Scaffold(
      backgroundColor: c.background,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            ORWindowDragArea(
              header: true,
              child: Container(
                height: 48,
                padding: EdgeInsets.only(
                  left: ORSpace.md + macLeadingSpace,
                  right: widget.trailing != null
                      ? ORSpace.xs
                      : (ORGlassBarScope.enabled(context) ? ORSpace.md : ORSpace.lg) +
                            winTrailingSpace,
                ),
                decoration: BoxDecoration(
                  color: c.surface,
                  border: Border(bottom: BorderSide(color: c.divider)),
                ),
                child: Row(
                  children: [
                    ORGlassBarButton(
                      label: s.back,
                      symbol: 'chevron.backward',
                      onPressed: canGoBack ? _back : null,
                      fallback: _HeaderBackButton(
                        enabled: canGoBack,
                        compact: true,
                        tooltip: s.back,
                        onTap: _back,
                      ),
                    ),
                    const SizedBox(width: ORSpace.xs),
                    Expanded(
                      child: Text(
                        activeDetail == null
                            ? s.messageCenter
                            : s.notificationCategory(activeDetail.category),
                        style: t.bodyStrong,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (activeDetail == null && widget.loggedIn && items.isNotEmpty)
                      ORGlassBarButton(
                        label: s.markAllRead,
                        onPressed: unreadCount > 0 ? widget.onMarkAllRead : null,
                        fallback: _MarkAllReadButton(
                          label: s.markAllRead,
                          enabled: unreadCount > 0,
                          onTap: widget.onMarkAllRead,
                        ),
                      ),
                    if (widget.trailing != null) ...[
                      const SizedBox(width: ORSpace.sm),
                      widget.trailing!,
                    ],
                  ],
                ),
              ),
            ),
            Expanded(
              child: activeDetail != null
                  ? _NotificationDetailView(
                      item: activeDetail,
                      formattedTime: _formatDateTime(activeDetail.createdAt),
                    )
                  : !widget.loggedIn
                  ? _EmptyState(icon: AppIcons.notificationsOff, message: s.notificationsSignInHint)
                  : items.isEmpty
                  ? _EmptyState(icon: AppIcons.notifications, message: s.notificationsEmpty)
                  : ListView.separated(
                      padding: EdgeInsets.symmetric(
                        horizontal: compact ? ORSpace.md : ORSpace.xl,
                        vertical: ORSpace.lg,
                      ),
                      itemCount: items.length,
                      separatorBuilder: (_, _) => const SizedBox(height: ORSpace.md),
                      itemBuilder: (context, index) {
                        final item = items[index];
                        return Center(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 820),
                            child: _NotificationCard(
                              item: item,
                              unread: !widget.readIds.contains(item.id),
                              dateText: _formatDate(item.createdAt),
                              onTap: () => _openItem(item),
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _HeaderBackButton extends StatelessWidget {
  const _HeaderBackButton({
    required this.enabled,
    required this.compact,
    required this.tooltip,
    required this.onTap,
  });

  final bool enabled;
  final bool compact;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.or.colors;
    final box = compact ? 28.0 : 36.0;
    final iconSize = compact ? 14.0 : 18.0;
    if (!enabled) {
      return SizedBox(
        width: box,
        height: box,
        child: Center(
          child: Icon(
            AppIcons.backIos,
            size: iconSize,
            color: c.textTertiary.withValues(alpha: 0.4),
          ),
        ),
      );
    }
    return Tooltip(
      message: tooltip,
      child: ORPressable(
        onTap: onTap,
        semanticLabel: tooltip,
        builder: (context, s) => Container(
          width: box,
          height: box,
          decoration: BoxDecoration(
            color: s.pressed
                ? c.pressed
                : s.hovered
                ? c.hover
                : Colors.transparent,
            borderRadius: BorderRadius.circular(ORRadius.sm),
          ),
          child: Center(
            child: Icon(
              AppIcons.backIos,
              size: iconSize,
              color: c.textPrimary,
            ),
          ),
        ),
      ),
    );
  }
}

class _MarkAllReadButton extends StatelessWidget {
  const _MarkAllReadButton({
    required this.label,
    required this.enabled,
    required this.onTap,
  });

  final String label;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.or.colors;
    final t = context.or.text;
    final fg = enabled ? c.textPrimary : c.textTertiary;
    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: enabled ? onTap : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: ORSpace.sm,
            vertical: ORSpace.xs,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(AppIcons.markEmailRead, size: 15, color: fg),
              const SizedBox(width: 5),
              Text(label, style: t.label.copyWith(color: fg)),
            ],
          ),
        ),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.icon, required this.message});

  final IconData icon;
  final String message;

  @override
  Widget build(BuildContext context) {
    final c = context.or.colors;
    final t = context.or.text;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            icon,
            size: 44,
            opticalSize: AppIcons.opticalSizeFor(44),
            color: c.textTertiary,
          ),
          const SizedBox(height: ORSpace.md),
          Text(message, style: t.body.copyWith(color: c.textSecondary)),
        ],
      ),
    );
  }
}

(Color, IconData) _categoryStyle(String category) => switch (category) {
  'maintenance' => (const Color(0xFFF97316), AppIcons.build),
  'update' => (const Color(0xFF3378F6), AppIcons.rocket),
  'event' => (const Color(0xFF8B5CF6), AppIcons.gift),
  _ => (const Color(0xFFF5B73B), AppIcons.campaign),
};

class _NotificationCard extends StatefulWidget {
  const _NotificationCard({
    required this.item,
    required this.unread,
    required this.dateText,
    required this.onTap,
  });

  final ServerNotification item;
  final bool unread;
  final String dateText;
  final VoidCallback onTap;

  @override
  State<_NotificationCard> createState() => _NotificationCardState();
}

class _NotificationCardState extends State<_NotificationCard> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final c = context.or.colors;
    final t = context.or.text;
    final (badgeColor, badgeIcon) = _categoryStyle(widget.item.category);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: ORMotion.fast,
          padding: const EdgeInsets.symmetric(
            horizontal: ORSpace.lg,
            vertical: ORSpace.lg,
          ),
          decoration: BoxDecoration(
            color: _hover
                ? Color.alphaBlend(c.hover, c.surface)
                : c.surface,
            borderRadius: BorderRadius.circular(ORRadius.lg),
            border: Border.all(
              color: _hover ? c.accent.withValues(alpha: 0.35) : c.border,
              width: 0.8,
            ),
          ),
          child: Row(
            children: [
              SizedBox(
                width: 14,
                child: widget.unread
                    ? Center(
                        child: Container(
                          width: 7,
                          height: 7,
                          decoration: BoxDecoration(
                            color: c.danger,
                            shape: BoxShape.circle,
                          ),
                        ),
                      )
                    : null,
              ),
              const SizedBox(width: ORSpace.xs),
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: badgeColor,
                  borderRadius: BorderRadius.circular(ORRadius.md),
                ),
                child: Icon(badgeIcon, size: 22, color: Colors.white),
              ),
              const SizedBox(width: ORSpace.lg),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          s.notificationCategory(widget.item.category),
                          style: t.caption.copyWith(color: c.textSecondary),
                        ),
                        if (widget.dateText.isNotEmpty) ...[
                          const SizedBox(width: ORSpace.sm),
                          Text(
                            widget.dateText,
                            style: t.caption.copyWith(color: c.textTertiary),
                          ),
                        ],
                        if (widget.item.url.isNotEmpty) ...[
                          const SizedBox(width: ORSpace.sm),
                          Icon(
                            AppIcons.link,
                            size: 14,
                            color: c.accent,
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      widget.item.title,
                      style: t.body.copyWith(
                        fontSize: 15,
                        fontWeight: widget.unread
                            ? FontWeight.w600
                            : FontWeight.w500,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: ORSpace.md),
              Icon(
                AppIcons.chevronRight,
                size: 20,
                color: c.textTertiary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _NotificationDetailView extends StatelessWidget {
  const _NotificationDetailView({required this.item, required this.formattedTime});

  final ServerNotification item;
  final String formattedTime;

  Future<void> _openUri(Uri uri) async {
    if (uri.scheme != 'https' && uri.scheme != 'http') return;
    try {
      if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return;
    } catch (_) {
      // Fall back to clipboard when no browser is available.
    }
    await Clipboard.setData(ClipboardData(text: uri.toString()));
  }

  Future<void> _openUrl(String raw) async {
    final uri = Uri.tryParse(raw);
    if (uri == null) return;
    await _openUri(uri);
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final c = context.or.colors;
    final t = context.or.text;
    return LayoutBuilder(
      builder: (context, box) {
        final compact = box.maxWidth < 600;
        final (badgeColor, badgeIcon) = _categoryStyle(item.category);
        final parsedUrl = item.url.isEmpty ? null : Uri.tryParse(item.url);

        return SingleChildScrollView(
          padding: EdgeInsets.symmetric(
            horizontal: compact ? ORSpace.md : ORSpace.xxl,
            vertical: ORSpace.xl,
          ),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: Container(
                padding: EdgeInsets.all(compact ? ORSpace.lg : ORSpace.xxl),
                decoration: BoxDecoration(
                  color: c.surface,
                  borderRadius: BorderRadius.circular(ORRadius.lg),
                  border: Border.all(color: c.border, width: 0.8),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Wrap(
                      spacing: ORSpace.md,
                      runSpacing: ORSpace.xs,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: ORSpace.sm, vertical: 4),
                          decoration: BoxDecoration(
                            color: badgeColor.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(ORRadius.pill),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(badgeIcon, size: 14, color: badgeColor),
                              const SizedBox(width: 5),
                              Text(
                                s.notificationCategory(item.category),
                                style: t.caption.copyWith(
                                  color: badgeColor,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Text(formattedTime, style: t.caption.copyWith(color: c.textTertiary)),
                      ],
                    ),
                    const SizedBox(height: ORSpace.lg),
                    SelectableText(
                      item.title,
                      style: compact ? t.title : t.title.copyWith(fontSize: 21),
                    ),
                    const SizedBox(height: ORSpace.lg),
                    const ORDivider(),
                    const SizedBox(height: ORSpace.lg),
                    ReleaseNotesMarkdown(
                      data: item.body,
                      allowHttpLinks: true,
                      style: t.body.copyWith(
                        color: c.textPrimary,
                        height: 1.75,
                      ),
                      onTapLink: (uri) => unawaited(_openUri(uri)),
                    ),
                    if (parsedUrl != null && item.url.isNotEmpty) ...[
                      const SizedBox(height: ORSpace.xl),
                      if (compact)
                        ORListGroup(
                          children: [
                            ORListRow(
                              icon: AppIcons.openInNew,
                              title: item.linkLabel.isEmpty ? s.openLink : item.linkLabel,
                              subtitle: item.url,
                              onTap: () => unawaited(_openUrl(item.url)),
                            ),
                            ORListRow(
                              icon: AppIcons.copy,
                              title: s.copyLink,
                              onTap: () {
                                unawaited(Clipboard.setData(ClipboardData(text: item.url)));
                                showOUToast(context, s.linkCopied);
                              },
                            ),
                          ],
                        )
                      else
                        Container(
                          padding: const EdgeInsets.all(ORSpace.lg),
                          decoration: BoxDecoration(
                            color: c.surfaceMuted,
                            borderRadius: BorderRadius.circular(ORRadius.md),
                            border: Border.all(color: c.divider),
                          ),
                          child: Row(
                            children: [
                              Container(
                                width: 36,
                                height: 36,
                                decoration: BoxDecoration(
                                  color: c.accentSoft,
                                  borderRadius: BorderRadius.circular(ORRadius.sm),
                                ),
                                child: Icon(AppIcons.publicNetwork, size: 19, color: c.accent),
                              ),
                              const SizedBox(width: ORSpace.md),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      item.linkLabel.isNotEmpty ? item.linkLabel : parsedUrl.host,
                                      style: t.body.copyWith(fontWeight: FontWeight.w600),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    Text(
                                      item.url,
                                      style: t.caption.copyWith(color: c.textSecondary),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: ORSpace.sm),
                              ORIconButtonLite(
                                icon: AppIcons.copy,
                                tooltip: s.copyLink,
                                onTap: () {
                                  unawaited(Clipboard.setData(ClipboardData(text: item.url)));
                                  showOUToast(context, s.linkCopied);
                                },
                              ),
                              const SizedBox(width: ORSpace.xs),
                              ORButton(
                                label: s.openLink,
                                size: ORButtonSize.small,
                                onPressed: () => unawaited(_openUrl(item.url)),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
