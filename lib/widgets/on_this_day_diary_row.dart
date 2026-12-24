import 'package:material_ui/material_ui.dart';

import '../theme/app_tokens.dart';
import '../utils/diary_markdown.dart';
import 'diary/diary_reader_anchor.dart';

/// 「那年今日」里的一条日记：昵称徽标、纯文本摘要和完整阅读入口。
///
/// 只有被截断的摘要才可交互；桌面悬停或点按后由 [DiaryReaderAnchor]
/// 负责展示完整日记。
class OnThisDayDiaryRow extends StatelessWidget {
  const OnThisDayDiaryRow({
    super.key,
    required this.nickname,
    required this.yearLabel,
    required this.content,
  });

  static const int summaryChars = 80;

  final String nickname;

  /// 如「2025年 · 去年」，显示在阅读面板标题下方。
  final String yearLabel;

  /// 剥离 front matter 后的日记正文。
  final String content;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final plain = diaryPlainText(content);
    final plainCharacters = plain.characters;
    final isTruncated = plainCharacters.length > summaryChars;
    final summary =
        isTruncated ? '${plainCharacters.take(summaryChars)}…' : plain;

    Widget textBlock = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          summary,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
        if (isTruncated)
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.xs),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '查看全文',
                  style: AppText.caption.copyWith(
                    color: scheme.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(width: 2),
                Icon(
                  Icons.chevron_right,
                  size: 16,
                  color: scheme.primary,
                ),
              ],
            ),
          ),
      ],
    );

    if (isTruncated) {
      textBlock = DiaryReaderAnchor(
        nickname: nickname,
        yearLabel: yearLabel,
        content: content,
        child: textBlock,
      );
    } else {
      textBlock = Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: textBlock,
      );
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: scheme.secondaryContainer,
              borderRadius: AppRadius.badgeAll,
            ),
            child: Text(
              nickname,
              style: theme.textTheme.labelSmall?.copyWith(
                color: scheme.onSecondaryContainer,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(child: textBlock),
        ],
      ),
    );
  }
}
