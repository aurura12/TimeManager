/// 日记 Markdown 的正文处理。
///
/// 两个函数刻意分开：
/// - [stripDiaryFrontMatter] 只剥掉 YAML front matter，保持正文原样（用于编辑器回填）；
/// - [normalizeDiaryBody] 在剥离后还会统一换行并 trim（用于比较与差分）。
library;

import 'package:markdown/markdown.dart' as md;

final RegExp _frontMatterPattern =
    RegExp(r'^---\n([\s\S]*?)\n---\n?', multiLine: false);

/// 去掉开头的 `--- … ---` front matter；没有 front matter 时原样返回。
///
/// 不做换行归一，避免把 CRLF 文档的字节改掉。
String stripDiaryFrontMatter(String markdown) {
  final match = _frontMatterPattern.firstMatch(markdown);
  if (match == null) return markdown;
  return markdown.substring(match.end);
}

/// 比较用的归一化正文：统一换行、去 front matter、trim。
String normalizeDiaryBody(String markdown) {
  return stripDiaryFrontMatter(markdown.replaceAll('\r\n', '\n')).trim();
}

/// 仅供阅读。编辑、保存、同步和冲突比较始终使用原文。
List<md.Node> parseDiaryMarkdown(String body) => md.Document(
      extensionSet: md.ExtensionSet.gitHubFlavored,
      encodeHtml: false,
    ).parse(body);

/// 摘要从语法树提取，避免直接截断 Markdown 留下半个链接或加粗标记。
String diaryPlainText(String body) {
  String plain(md.Node node) {
    if (node is! md.Element) return node.textContent;
    if (node.tag == 'img') return node.attributes['alt'] ?? '';
    if (node.tag == 'br') return '\n';
    final block = const {'li', 'p', 'tr', 'th', 'td'}.contains(node.tag);
    final content = node.children?.map(plain).join() ?? '';
    return block ? '$content ' : content;
  }

  return parseDiaryMarkdown(body)
      .map(plain)
      .join(' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}
