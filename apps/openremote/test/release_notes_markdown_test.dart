// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openremote_app/dialogs/release_notes_markdown.dart';
import 'package:openremote_ui/openremote_ui.dart';

Widget _wrap(Widget child) => MaterialApp(
  theme: ORTheme.build(brightness: Brightness.light),
  home: Scaffold(
    body: Padding(padding: const EdgeInsets.all(16), child: child),
  ),
);

List<TextSpan> _leafSpans(InlineSpan root) {
  final result = <TextSpan>[];
  void visit(InlineSpan span, TextStyle? inherited, GestureRecognizer? rec) {
    if (span is! TextSpan) return;
    final style = inherited?.merge(span.style) ?? span.style;
    final recognizer = span.recognizer ?? rec;
    if (span.text != null) {
      result.add(
        TextSpan(text: span.text, style: style, recognizer: recognizer),
      );
    }
    for (final child in span.children ?? const <InlineSpan>[]) {
      visit(child, style, recognizer);
    }
  }

  visit(root, null, null);
  return result;
}

void main() {
  testWidgets('renders headings, lists, quote, divider and fenced code block', (
    tester,
  ) async {
    const markdown = '''
# OpenRemote v0.4.2

## 新增功能
- 支持 **Markdown** 渲染与 `inline_code`
  - 子列表项
- 保留 open_remote_app 下划线

### 升级步骤
1. 下载安装包
2. 运行以下命令

```bash
sudo apt install ./open-remote-linux-x64.deb
```

> 提示：升级期间连接会短暂断开。

---

常规段落含 *斜体*、~~删除线~~ 与 \\*转义星号\\*。
''';

    await tester.pumpWidget(_wrap(const ReleaseNotesMarkdown(data: markdown)));

    expect(find.text('OpenRemote v0.4.2'), findsOneWidget);
    expect(find.text('新增功能'), findsOneWidget);
    expect(find.text('升级步骤'), findsOneWidget);
    expect(find.text('•'), findsNWidgets(2));
    expect(find.text('◦'), findsOneWidget);
    expect(find.text('1.'), findsOneWidget);
    expect(find.text('2.'), findsOneWidget);
    expect(
      find.text('sudo apt install ./open-remote-linux-x64.deb'),
      findsOneWidget,
    );
    expect(find.text('提示：升级期间连接会短暂断开。'), findsOneWidget);
    expect(find.text('保留 open_remote_app 下划线'), findsOneWidget);

    final h1 = tester.widget<Text>(find.text('OpenRemote v0.4.2'));
    final h2 = tester.widget<Text>(find.text('新增功能'));
    expect(h1.style!.fontWeight, FontWeight.w700);
    expect(h1.style!.fontSize!, greaterThan(h2.style!.fontSize!));

    final richItem = tester.widget<RichText>(
      find.textContaining('支持 Markdown', findRichText: true),
    );
    final itemLeaves = _leafSpans(richItem.text);
    final boldSpan = itemLeaves.firstWhere((s) => s.text == 'Markdown');
    final codeSpan = itemLeaves.firstWhere((s) => s.text == 'inline_code');
    expect(boldSpan.style?.fontWeight, FontWeight.w600);
    expect(codeSpan.style?.fontFamily, 'Menlo');

    final para = tester.widget<RichText>(
      find.textContaining('常规段落含', findRichText: true),
    );
    final paraLeaves = _leafSpans(para.text);
    expect(
      paraLeaves.firstWhere((s) => s.text == '斜体').style?.fontStyle,
      FontStyle.italic,
    );
    expect(
      paraLeaves.firstWhere((s) => s.text == '删除线').style?.decoration,
      TextDecoration.lineThrough,
    );
    expect(
      paraLeaves.map((s) => s.text).join(),
      '常规段落含 斜体、删除线 与 *转义星号*。',
    );
  });

  testWidgets('handles nested bold/italic emphasis and keeps math stars plain', (
    tester,
  ) async {
    const markdown =
        '**bold *and italic***, *italic **and bold***, ***both***, 2 * 3 * 4';
    await tester.pumpWidget(_wrap(const ReleaseNotesMarkdown(data: markdown)));

    final rich = tester.widget<RichText>(
      find.textContaining('bold and italic', findRichText: true),
    );
    final leaves = _leafSpans(rich.text);
    expect(
      leaves.map((s) => s.text).join(),
      'bold and italic, italic and bold, both, 2 * 3 * 4',
    );
    final boldItalic = leaves.firstWhere((s) => s.text == 'and italic');
    expect(boldItalic.style?.fontWeight, FontWeight.w600);
    expect(boldItalic.style?.fontStyle, FontStyle.italic);

    final both = leaves.firstWhere((s) => s.text == 'both');
    expect(both.style?.fontWeight, FontWeight.w600);
    expect(both.style?.fontStyle, FontStyle.italic);
  });

  testWidgets(
    'only https links are clickable and remote images degrade to alt text',
    (tester) async {
      final tapped = <Uri>[];
      const markdown = '''
详见 [发布说明](https://example.com/releases/v1) 或 https://example.com/docs。
非法链接 [点我](javascript:alert(1)) 和 [明文](http://plain.example/x)。
![预览图](https://example.com/preview.png)
''';

      await tester.pumpWidget(
        _wrap(
          ReleaseNotesMarkdown(data: markdown, onTapLink: tapped.add),
        ),
      );

      expect(find.byType(Image), findsNothing);
      expect(
        find.textContaining('预览图', findRichText: true),
        findsOneWidget,
      );

      final rich = tester.widget<RichText>(
        find.textContaining('发布说明', findRichText: true),
      );
      final leaves = _leafSpans(rich.text);

      final mdLink = leaves.firstWhere((s) => s.text == '发布说明');
      final bareLink = leaves.firstWhere(
        (s) => s.text == 'https://example.com/docs',
      );
      final jsLink = leaves.firstWhere((s) => s.text!.contains('点我'));
      final httpLink = leaves.firstWhere((s) => s.text!.contains('明文'));

      expect(mdLink.recognizer, isA<TapGestureRecognizer>());
      expect(bareLink.recognizer, isA<TapGestureRecognizer>());
      expect(jsLink.recognizer, isNull);
      expect(httpLink.recognizer, isNull);

      (mdLink.recognizer! as TapGestureRecognizer).onTap!();
      (bareLink.recognizer! as TapGestureRecognizer).onTap!();
      expect(tapped, [
        Uri.parse('https://example.com/releases/v1'),
        Uri.parse('https://example.com/docs'),
      ]);
    },
  );

  testWidgets('ignores standalone HTML comment lines like <!-- cnb -->', (
    tester,
  ) async {
    const markdown = '''
<!-- cnb -->
**macOS**
- 修复锁屏问题
<!-- /cnb -->
''';
    await tester.pumpWidget(_wrap(const ReleaseNotesMarkdown(data: markdown)));
    expect(find.textContaining('<!--', findRichText: true), findsNothing);
    expect(find.textContaining('macOS', findRichText: true), findsOneWidget);
    expect(find.text('修复锁屏问题'), findsOneWidget);
  });

  testWidgets(
    'renders GFM tables with alignment, inline markdown, escaped pipes, code pipes and <br>',
    (tester) async {
      final tapped = <Uri>[];
      const markdown = r'''
版本对比：
| 平台 | 支持项 | 延迟 |
| :--- | :---: | ---: |
| **macOS** | `a | b` 与 A \| B | 12ms |
| Windows | 第一行<br>第二行 `<br>` | [详情](https://example.com/win) |
| Linux | 缺少第三列 |
| Android | 多余列 | 18ms | 应忽略 |
''';

      await tester.pumpWidget(
        _wrap(
          SizedBox(
            width: 560,
            child: ReleaseNotesMarkdown(data: markdown, onTapLink: tapped.add),
          ),
        ),
      );

      expect(find.text('版本对比：'), findsOneWidget);
      expect(find.byType(Table), findsOneWidget);
      // Fits comfortably inside 560px -> no horizontal scroll view needed.
      expect(find.byType(SingleChildScrollView), findsNothing);

      final table = tester.widget<Table>(find.byType(Table));
      // 1 header row + 4 body rows, each normalized to 3 columns.
      expect(table.children, hasLength(5));
      for (final row in table.children) {
        expect(row.children, hasLength(3));
      }

      // Header cells are bold and respect column alignments.
      final headerPlatform = tester.widget<Text>(find.text('平台'));
      final headerFeature = tester.widget<Text>(find.text('支持项'));
      final headerLatency = tester.widget<Text>(find.text('延迟'));
      expect(headerPlatform.style?.fontWeight, FontWeight.w600);
      expect(headerPlatform.textAlign, TextAlign.left);
      expect(headerFeature.textAlign, TextAlign.center);
      expect(headerLatency.textAlign, TextAlign.right);

      // Escaped pipe and code pipe stay in the same cell.
      final codePipeCell = tester.widget<RichText>(
        find.textContaining('a | b 与 A | B', findRichText: true),
      );
      final codePipeLeaves = _leafSpans(codePipeCell.text);
      expect(
        codePipeLeaves.firstWhere((s) => s.text == 'a | b').style?.fontFamily,
        'Menlo',
      );
      expect(
        codePipeLeaves.map((s) => s.text).join(),
        'a | b 与 A | B',
      );

      // <br> outside inline code becomes newline, while `<br>` inside code stays literal.
      final brCell = tester.widget<RichText>(
        find.textContaining('第一行', findRichText: true),
      );
      final brLeaves = _leafSpans(brCell.text);
      expect(brLeaves.map((s) => s.text).join(), '第一行\n第二行 <br>');
      expect(
        brLeaves.firstWhere((s) => s.text == '<br>').style?.fontFamily,
        'Menlo',
      );

      // Links inside table cells are clickable.
      final linkCell = tester.widget<RichText>(
        find.textContaining('详情', findRichText: true),
      );
      final linkLeaf = _leafSpans(linkCell.text).firstWhere(
        (s) => s.text == '详情',
      );
      expect(linkLeaf.recognizer, isA<TapGestureRecognizer>());
      (linkLeaf.recognizer! as TapGestureRecognizer).onTap!();
      expect(tapped, [Uri.parse('https://example.com/win')]);

      // Excess cell is dropped per GFM spec.
      expect(find.text('应忽略'), findsNothing);
      expect(find.text('缺少第三列'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'supports pipe tables without outer pipes and degrades mismatched delimiters to text',
    (tester) async {
      const markdown = '''
项目 | 状态
--- | ---:
同步 | 完成

标题A | 标题B
---
不是表格
''';
      await tester.pumpWidget(_wrap(const ReleaseNotesMarkdown(data: markdown)));

      expect(find.byType(Table), findsOneWidget);
      expect(find.text('项目'), findsOneWidget);
      expect(find.text('完成'), findsOneWidget);
      expect(
        find.textContaining('标题A | 标题B', findRichText: true),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'wide table scrolls horizontally in narrow viewport without overflow',
    (tester) async {
      const markdown = '''
| 平台 | 架构 | 安装包格式 | 最低系统版本 | 备注说明 |
| --- | --- | --- | --- | --- |
| macOS | arm64 / x64 | DMG / ZIP | macOS 13 | 支持硬件编解码 |
| Windows | x64 | MSI / ZIP | Windows 10 | 支持虚拟显示器 |
''';
      await tester.pumpWidget(
        _wrap(
          const SizedBox(
            width: 260,
            child: ReleaseNotesMarkdown(data: markdown),
          ),
        ),
      );

      expect(find.byType(Table), findsOneWidget);
      final scroll = tester.widget<SingleChildScrollView>(
        find.byType(SingleChildScrollView),
      );
      expect(scroll.scrollDirection, Axis.horizontal);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('allowHttpLinks enables http links while keeping javascript blocked', (
    tester,
  ) async {
    final tapped = <Uri>[];
    const markdown =
        '内网 [控制台](http://192.168.1.10:8080/status) 或 http://192.168.1.10/docs 与 [拦截](javascript:alert(1))';

    await tester.pumpWidget(
      _wrap(
        ReleaseNotesMarkdown(
          data: markdown,
          allowHttpLinks: true,
          onTapLink: tapped.add,
        ),
      ),
    );

    final rich = tester.widget<RichText>(
      find.textContaining('控制台', findRichText: true),
    );
    final leaves = _leafSpans(rich.text);
    final mdHttp = leaves.firstWhere((s) => s.text == '控制台');
    final bareHttp = leaves.firstWhere(
      (s) => s.text == 'http://192.168.1.10/docs',
    );
    final js = leaves.firstWhere((s) => s.text!.contains('拦截'));

    expect(mdHttp.recognizer, isA<TapGestureRecognizer>());
    expect(bareHttp.recognizer, isA<TapGestureRecognizer>());
    expect(js.recognizer, isNull);

    (mdHttp.recognizer! as TapGestureRecognizer).onTap!();
    (bareHttp.recognizer! as TapGestureRecognizer).onTap!();
    expect(tapped, [
      Uri.parse('http://192.168.1.10:8080/status'),
      Uri.parse('http://192.168.1.10/docs'),
    ]);
  });
}
