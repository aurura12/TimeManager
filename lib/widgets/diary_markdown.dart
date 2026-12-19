import 'package:markdown/markdown.dart' as md;
import 'package:material_ui/material_ui.dart';

import '../theme/app_theme.dart';
import '../theme/app_tokens.dart';
import '../utils/diary_markdown.dart';

/// 只读、可选字的本地阅读视图。HTML 仅作文字，图片仅展示替代文字，
/// 不请求远端资源，也不会解析或打开本机文件。
class DiaryMarkdown extends StatefulWidget {
  const DiaryMarkdown(this.body, {super.key});

  final String body;

  @override
  State<DiaryMarkdown> createState() => _DiaryMarkdownState();
}

class _DiaryMarkdownState extends State<DiaryMarkdown> {
  late List<md.Node> _nodes = parseDiaryMarkdown(widget.body);

  @override
  void didUpdateWidget(DiaryMarkdown oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.body != oldWidget.body) _nodes = parseDiaryMarkdown(widget.body);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final renderer = _DiaryRenderer(scheme, AppSurfaces.of(context));
    return SelectionArea(child: renderer.blocks(_nodes));
  }
}

class _DiaryRenderer {
  _DiaryRenderer(this.scheme, this.surfaces);

  final ColorScheme scheme;
  final AppSurfaces surfaces;

  TextStyle get body => AppText.body.copyWith(color: scheme.onSurface);
  TextStyle get code => body.copyWith(fontFamily: 'monospace');

  Widget blocks(List<md.Node> nodes, {double gap = AppSpacing.md}) {
    // 紧凑列表的 li 可以直接包含行内节点，后面还可能跟嵌套列表。
    final children = <Widget>[];
    final inline = <InlineSpan>[];
    void flush() {
      if (inline.isEmpty) return;
      children.add(Text.rich(TextSpan(children: List.of(inline)), style: body));
      inline.clear();
    }

    for (final node in nodes) {
      final block = node is md.Element ? _block(node) : null;
      if (block == null) {
        inline.add(_span(node));
      } else {
        flush();
        children.add(block);
      }
    }
    flush();
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: gap,
      children: children,
    );
  }

  Widget? _block(md.Element element) {
    final nodes = element.children ?? const <md.Node>[];
    switch (element.tag) {
      case 'h1':
      case 'h2':
      case 'h3':
      case 'h4':
      case 'h5':
      case 'h6':
      case 'p':
        final style = switch (element.tag) {
          'h1' => AppText.pageTitle,
          'h2' => AppText.sectionTitle,
          'p' => AppText.body,
          _ => AppText.body.copyWith(fontWeight: FontWeight.bold),
        };
        return Text.rich(
          TextSpan(children: nodes.map(_span).toList()),
          style: style.copyWith(color: scheme.onSurface),
        );
      case 'blockquote':
        return Container(
          padding: AppSpacing.card,
          decoration: BoxDecoration(
            color: surfaces.subtle,
            border: Border(
                left: BorderSide(
                    color: scheme.primary, width: AppSizes.diaryQuoteBorder)),
          ),
          child: blocks(nodes, gap: AppSpacing.sm),
        );
      case 'pre':
        return Container(
          padding: AppSpacing.card,
          decoration: BoxDecoration(
              color: surfaces.subtle, borderRadius: AppRadius.badgeAll),
          child: Text(element.textContent.replaceFirst(RegExp(r'\n$'), ''),
              style: code),
        );
      case 'hr':
        return Divider(color: scheme.outlineVariant);
      case 'ul':
      case 'ol':
        var index = int.tryParse(element.attributes['start'] ?? '') ?? 1;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: AppSpacing.xs,
          children: [
            for (final item in nodes.whereType<md.Element>())
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(element.tag == 'ol' ? '${index++}.' : '•',
                      style: body.copyWith(color: scheme.primary)),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                      child: blocks(item.children ?? const [],
                          gap: AppSpacing.xs)),
                ],
              ),
          ],
        );
      case 'table':
        return Table(
          border: TableBorder.all(color: surfaces.border),
          children: [
            for (final group in nodes.whereType<md.Element>())
              for (final row
                  in (group.children ?? const []).whereType<md.Element>())
                TableRow(
                  children: [
                    for (final cell
                        in (row.children ?? const []).whereType<md.Element>())
                      Padding(
                        padding: const EdgeInsets.all(AppSpacing.sm),
                        child: Text.rich(
                          _span(cell),
                          style: cell.tag == 'th'
                              ? body.copyWith(fontWeight: FontWeight.bold)
                              : body,
                        ),
                      ),
                  ],
                ),
          ],
        );
      default:
        return null;
    }
  }

  TextSpan _span(md.Node node) {
    if (node is! md.Element) return TextSpan(text: node.textContent);
    final attributes = node.attributes;
    switch (node.tag) {
      case 'br':
        return const TextSpan(text: '\n');
      case 'img':
        final alt = attributes['alt'] ?? '';
        return TextSpan(text: alt.isEmpty ? '[图片]' : '[图片 · $alt]');
      case 'input':
        return TextSpan(text: attributes.containsKey('checked') ? '☑ ' : '☐ ');
    }
    final style = switch (node.tag) {
      'strong' => const TextStyle(fontWeight: FontWeight.bold),
      'em' => const TextStyle(fontStyle: FontStyle.italic),
      'del' => const TextStyle(decoration: TextDecoration.lineThrough),
      'code' =>
        TextStyle(fontFamily: 'monospace', backgroundColor: surfaces.subtle),
      'a' => TextStyle(color: scheme.primary),
      _ => null,
    };
    final url = attributes['href'];
    return TextSpan(
      style: style,
      children: [
        ...?node.children?.map(_span),
        if (node.tag == 'a' && url != null && url != node.textContent)
          TextSpan(text: ' ($url)'),
      ],
    );
  }
}
