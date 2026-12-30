// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openremote_ui/openremote_ui.dart';

void main() {
  testWidgets('native layout is independent of compact desktop size', (tester) async {
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    for (final platform in [
      TargetPlatform.iOS,
      TargetPlatform.android,
      TargetPlatform.macOS,
      TargetPlatform.windows,
      TargetPlatform.linux,
    ]) {
      debugDefaultTargetPlatformOverride = platform;
      for (final size in const [
        Size(360, 220),
        Size(500, 500),
        Size(520, 520),
        Size(390, 1024),
        Size(800, 1280),
        Size(1024, 1366),
        Size(1366, 1024),
      ]) {
        final mobile = platform == TargetPlatform.iOS || platform == TargetPlatform.android;
        await tester.pumpWidget(
          MediaQuery(
            data: MediaQueryData(size: size),
            child: Builder(
              builder: (context) {
                final m = ORMetrics.of(context);
                expect(m.isMobileLayout, mobile);
                expect(m.isPhone, mobile && size.shortestSide < 600);
                expect(m.isTablet, mobile ? !m.isPhone : size.width < 960);
                return const SizedBox();
              },
            ),
          ),
        );
      }
    }
    expect(ORMetrics.forWidth(639).isMobileLayout, isTrue);
    expect(ORMetrics.forWidth(640).isMobileLayout, isFalse);
  });

  test('theme carries design-system extensions for both brightnesses', () {
    for (final b in Brightness.values) {
      for (final a in ORAccent.values) {
        final theme = ORTheme.build(brightness: b, accent: a);
        final colors = theme.extension<ORColors>()!;
        expect(colors.brightness, b);
        expect(colors.accent, a.resolve(b));
        final text = theme.extension<ORTextStyles>()!;
        for (final style in [
          text.display,
          text.title,
          text.headline,
          text.body,
          text.bodyStrong,
          text.label,
          text.caption,
          text.mono,
        ]) {
          expect(style.decoration, TextDecoration.none);
        }
        expect(theme.iconTheme.weight, AppIcons.defaultWeight);
        expect(theme.iconTheme.fill, AppIcons.defaultFill);
        expect(theme.iconTheme.opticalSize, AppIcons.defaultOpticalSize);
        expect(theme.iconTheme.color, colors.textPrimary);
        expect(theme.primaryIconTheme.weight, AppIcons.defaultWeight);
      }
    }
  });

  test('only ORDeviceCenterIcons use thin Material Symbols Rounded; AppIcons and ORIcons use 0.1.9 classic glyphs', () {
    expect(AppIcons.defaultWeight, 200);
    expect(AppIcons.activeWeight, AppIcons.defaultWeight);
    expect(AppIcons.opticalSizeFor(24), 24);
    expect(AppIcons.opticalSizeFor(36), 36);
    expect(AppIcons.opticalSizeFor(72), 48);
    expect(
      ORTextStyles.fontFallback,
      containsAll(<String>['.AppleSystemUIFont', 'Apple Symbols', 'Segoe UI Symbol']),
    );
    for (final icon in const [
      ORDeviceCenterIcons.devices,
      ORDeviceCenterIcons.fileTransfer,
      ORDeviceCenterIcons.viewMode,
      ORDeviceCenterIcons.terminal,
      ORDeviceCenterIcons.portMapping,
      ORDeviceCenterIcons.gridView,
      ORDeviceCenterIcons.apps,
      ORDeviceCenterIcons.add,
    ]) {
      expect(icon.fontFamily, 'MaterialSymbolsRounded');
      expect(icon.fontPackage, 'material_symbols_icons');
    }
    for (final icon in const [
      AppIcons.settings,
      AppIcons.refresh,
      AppIcons.edit,
      AppIcons.info,
      AppIcons.delete,
      AppIcons.systemUpdate,
    ]) {
      expect(icon.fontFamily, 'MaterialIcons');
    }
    for (final icon in const [
      ORIcons.devices,
      ORIcons.devicesSelected,
      ORIcons.assist,
      ORIcons.account,
      ORIcons.favorites,
      ORIcons.menu,
      ORIcons.more,
      ORIcons.info,
    ]) {
      expect(icon.fontFamily, 'CupertinoIcons');
    }
  });

  test('metrics follow width, not OS', () {
    expect(ORMetrics.forWidth(390).formFactor, ORFormFactor.phone);
    expect(ORMetrics.forWidth(800).formFactor, ORFormFactor.tablet);
    expect(ORMetrics.forWidth(1280).formFactor, ORFormFactor.desktop);
  });

  test('platform profile uses native materials only where supported', () {
    expect(ORPlatformProfile.forHost(ORHost.macos26).sidebar, ORMaterialEffect.liquidGlass);
    expect(ORPlatformProfile.forHost(ORHost.macos15).sidebar, ORMaterialEffect.vibrancy);
    expect(ORPlatformProfile.forHost(ORHost.windows11).sidebar, ORMaterialEffect.mica);
    expect(ORPlatformProfile.forHost(ORHost.android).sidebar, ORMaterialEffect.flat);
    expect(ORPlatformProfile.forHost(ORHost.web).popover, ORMaterialEffect.blur);
  });

  test('appearance notifies only on change', () {
    final a = ORAppearance();
    var n = 0;
    a.addListener(() => n++);
    a.accent = ORAccent.blue;
    a.accent = ORAccent.green;
    a.themeMode = ThemeMode.dark;
    a.locale = const Locale('en');
    expect(n, 3);
  });

  testWidgets('switch toggles and segmented reports selection', (tester) async {
    var on = false;
    String? picked;
    await tester.pumpWidget(MaterialApp(
      theme: ORTheme.build(brightness: Brightness.light),
      home: Scaffold(
        body: Column(children: [
          StatefulBuilder(
            builder: (context, set) => ORSwitch(value: on, onChanged: (v) => set(() => on = v)),
          ),
          SizedBox(
            width: 300,
            child: ORSegmented<String>(
              value: 'a',
              onChanged: (v) => picked = v,
              segments: const [ORSegment(value: 'a', label: 'A'), ORSegment(value: 'b', label: 'B')],
            ),
          ),
        ]),
      ),
    ));
    await tester.tap(find.byType(ORSwitch));
    await tester.pumpAndSettle();
    expect(on, isTrue);
    await tester.tap(find.text('B'));
    expect(picked, 'b');
  });

  testWidgets('slider responds to tap and drag', (tester) async {
    var value = 50.0;
    double? ended;
    await tester.pumpWidget(MaterialApp(
      theme: ORTheme.build(brightness: Brightness.light),
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 224,
            child: StatefulBuilder(
              builder: (context, set) => ORSlider(
                value: value,
                onChanged: (v) => set(() => value = v),
                onChangeEnd: (v) => ended = v,
              ),
            ),
          ),
        ),
      ),
    ));
    final box = tester.getRect(find.byType(ORSlider));
    await tester.tapAt(Offset(box.left + 12, box.center.dy));
    await tester.pumpAndSettle();
    expect(value, closeTo(0, 1));
    expect(ended, closeTo(0, 1));

    await tester.dragFrom(Offset(box.left + 12, box.center.dy), const Offset(100, 0));
    await tester.pumpAndSettle();
    expect(value, closeTo(50, 2));
    expect(ended, closeTo(50, 2));
  });

  testWidgets('cascading menu opens single-slider capsule aligned with parent row', (tester) async {
    var volume = 80.0;
    var muted = false;
    await tester.pumpWidget(MaterialApp(
      theme: ORTheme.build(brightness: Brightness.light),
      home: Scaffold(
        body: Align(
          alignment: Alignment.topRight,
          child: StatefulBuilder(
            builder: (context, set) => ORCascadingMenu(
              entries: [
                const ORMenuItem(label: 'Top'),
                ORMenuItem(
                  label: 'Sound',
                  icon: AppIcons.volumeUp,
                  children: [
                    ORMenuSlider(
                      label: 'Volume',
                      icon: AppIcons.volumeUp,
                      mutedIcon: AppIcons.volumeOff,
                      value: muted ? 0 : volume,
                      muted: muted,
                      onChanged: (v) => set(() {
                        volume = v;
                        muted = v <= 0;
                      }),
                      onChangeEnd: (v) => set(() {
                        volume = v;
                        muted = v <= 0;
                      }),
                      onToggleMute: () => set(() => muted = !muted),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    ));
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(find.text('Sound')));
    await tester.pumpAndSettle();

    expect(find.text('Volume'), findsOneWidget);
    expect(find.byType(ORSlider), findsOneWidget);
    // Capsule is vertically centered on its parent row.
    final soundCenter = tester.getCenter(find.text('Sound')).dy;
    final sliderCenter = tester.getCenter(find.byType(ORSlider)).dy;
    expect((soundCenter - sliderCenter).abs(), lessThan(4));

    // Tapping the speaker icon toggles mute without closing the menu.
    final capsule = find.ancestor(of: find.byType(ORSlider), matching: find.byType(ORMenuPanel));
    await tester.tap(find.descendant(of: capsule, matching: find.byIcon(AppIcons.volumeUp)));
    await tester.pumpAndSettle();
    expect(muted, isTrue);
    expect(find.byIcon(AppIcons.volumeOff), findsOneWidget);
  });

  testWidgets('a low resolution row opens its rates above the viewport edge', (tester) async {
    final height = ValueNotifier(300.0);
    addTearDown(height.dispose);
    var selected = false;
    await tester.pumpWidget(MaterialApp(
      theme: ORTheme.build(brightness: Brightness.light),
      home: Scaffold(
        body: ValueListenableBuilder<double>(
          valueListenable: height,
          builder: (context, available, _) => Align(
            alignment: Alignment.topRight,
            child: ORCascadingMenu(
              width: 160,
              submenuWidth: 160,
              maxHeight: available,
              entries: [
                ORMenuItem(label: 'Virtual display', children: [
                  ORMenuItem(label: 'Display mode', children: [
                    for (final mode in ['7680', '5120', '3840', '2560', '1920', '1600', '1344'])
                      ORMenuItem(label: mode),
                    ORMenuItem(label: '1280 × 720', children: [
                      for (final rate in [240, 200, 180, 165, 144, 120]) ORMenuItem(label: '$rate Hz'),
                      ORMenuItem(label: '60 Hz', onTap: () => selected = true),
                    ]),
                  ]),
                ]),
              ],
            ),
          ),
        ),
      ),
    ));
    for (final label in ['Virtual display', 'Display mode', '1280 × 720']) {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    final rates = find.ancestor(of: find.text('240 Hz'), matching: find.byType(ORMenuPanel));
    expect(tester.getTopLeft(rates).dy, lessThan(tester.getTopLeft(find.text('1280 × 720')).dy));
    expect(tester.getBottomRight(rates).dy, lessThanOrEqualTo(height.value));

    height.value = 135;
    await tester.pumpAndSettle();
    expect(tester.getBottomRight(rates).dy, lessThanOrEqualTo(height.value));
    final rateList = find.descendant(of: rates, matching: find.byType(Scrollable));
    await tester.scrollUntilVisible(find.text('60 Hz'), 65, scrollable: rateList);
    await tester.tap(find.text('60 Hz'));
    expect(selected, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a submenu flips when only the opposite side fits', (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: ORTheme.build(brightness: Brightness.light),
      home: const Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 600,
            child: ORCascadingMenu(
              anchorX: 245,
              width: 180,
              submenuWidth: 220,
              maxHeight: 300,
              entries: [
                ORMenuItem(label: 'Display mode', children: [ORMenuItem(label: '60 Hz')]),
              ],
            ),
          ),
        ),
      ),
    ));
    final parent = find.ancestor(of: find.text('Display mode'), matching: find.byType(ORMenuPanel));
    final parentRect = tester.getRect(parent);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(find.text('Display mode')));
    await tester.pumpAndSettle();

    final child = find.ancestor(of: find.text('60 Hz'), matching: find.byType(ORMenuPanel));
    expect(tester.getRect(parent), parentRect);
    expect(tester.getTopLeft(child).dx, parentRect.right + 2);
    expect(tester.getBottomRight(child).dx, lessThanOrEqualTo(600));
  });

  testWidgets('opening a submenu in a narrow window keeps full-size rows and can go back', (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: ORTheme.build(brightness: Brightness.light),
      home: const Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 500,
            child: ORCascadingMenu(
              width: 180,
              submenuWidth: 240,
              maxHeight: 160,
              entries: [
                ORMenuItem(label: 'Virtual display', children: [
                  ORMenuItem(label: 'Display mode', children: [
                    ORMenuItem(label: '1280 × 720', children: [
                      ORMenuItem(label: '240 Hz'),
                      ORMenuItem(label: '200 Hz'),
                      ORMenuItem(label: '180 Hz'),
                      ORMenuItem(label: '165 Hz'),
                      ORMenuItem(label: '144 Hz'),
                      ORMenuItem(label: '60 Hz'),
                    ]),
                  ]),
                ]),
              ],
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('Virtual display'));
    await tester.pumpAndSettle();
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(find.text('Display mode')));
    await tester.pumpAndSettle();
    expect(find.byType(ORMenuPanel), findsNWidgets(2));
    expect(find.text('Back'), findsNothing);

    await tester.tap(find.text('Display mode'));
    await tester.pumpAndSettle();
    final panel = find.byType(ORMenuPanel);
    expect(panel, findsOneWidget);
    expect(tester.getSize(panel).width, 240);
    expect(tester.getBottomRight(panel).dx, 500);
    await tester.tap(find.text('1280 × 720'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('60 Hz'), 65);
    expect(find.text('60 Hz').hitTestable(), findsOneWidget);
    expect(find.text('Back').hitTestable(), findsOneWidget);
    await tester.tap(find.text('Back'));
    await tester.pumpAndSettle();
    expect(find.text('1280 × 720'), findsOneWidget);
    await tester.tap(find.text('Back'));
    await tester.pumpAndSettle();
    expect(find.text('Virtual display'), findsOneWidget);
    expect(find.text('Display mode'), findsOneWidget);
    expect(find.text('Back'), findsNothing);
  });
}
