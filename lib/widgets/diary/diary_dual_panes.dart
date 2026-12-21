import 'package:material_ui/material_ui.dart';

import '../../models/diary_kind.dart';
import '../../theme/app_tokens.dart';

/// 并排时的两栏容器：乖乖固定左边、晶晶固定右边，两栏各自占一半宽度。
///
/// 只决定位置和栏头，不读业务状态；可编辑栏内容与只读栏内容都由页面传进来。
class DiaryDualPanes extends StatelessWidget {
  const DiaryDualPanes({
    super.key,
    required this.activeKind,
    required this.activeEditable,
    required this.activeChild,
    required this.peerChild,
  });

  /// 当前编辑器所在的那一栏；切身份过程中它可能短暂不可编辑。
  final DiaryKind activeKind;
  final bool activeEditable;
  final Widget activeChild;
  final Widget peerChild;

  @override
  Widget build(BuildContext context) {
    Widget pane(DiaryKind kind) {
      final active = kind == activeKind;
      return Expanded(
        child: DiaryPersonPane(
          kind: kind,
          editable: active && activeEditable,
          child: active ? activeChild : peerChild,
        ),
      );
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        pane(DiaryKind.g),
        const SizedBox(width: AppSpacing.lg),
        pane(DiaryKind.j),
      ],
    );
  }
}

class DiaryPersonPane extends StatelessWidget {
  const DiaryPersonPane({
    super.key,
    required this.kind,
    required this.editable,
    required this.child,
  });

  final DiaryKind kind;
  final bool editable;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final badgeColor =
        editable ? colorScheme.primary : colorScheme.onSurfaceVariant;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.xs,
            AppSpacing.xs,
            AppSpacing.xs,
            AppSpacing.sm,
          ),
          child: Row(
            children: [
              Text(kind.displayName, style: AppText.sectionTitle),
              const SizedBox(width: AppSpacing.sm),
              DecoratedBox(
                decoration: BoxDecoration(
                  color: badgeColor.withValues(alpha: 0.12),
                  borderRadius: AppRadius.controlAll,
                ),
                child: Padding(
                  padding: AppSpacing.chip,
                  child: Text(
                    editable ? '当前身份 · 可编辑' : '只读',
                    style: AppText.caption.copyWith(color: badgeColor),
                  ),
                ),
              ),
            ],
          ),
        ),
        Expanded(child: child),
      ],
    );
  }
}
