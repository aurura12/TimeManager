import 'package:material_ui/material_ui.dart';

import '../models/check_in_goal.dart';
import '../providers/desktop_layout_provider.dart';
import '../theme/app_tokens.dart';

/// 拖动排序时携带的数据：分组 + 目标 id。
///
/// 带上分组是为了让 `DragTarget` 拒绝跨组投放 —— 桌面端保留
/// 「未开始 / 进行中」分组，排序只在组内生效。
typedef CheckInGoalDragData = ({String groupId, String goalId});

/// 渲染单张目标卡。[dragHandle] 由排布板提供，页面把它放进卡片标题行；
/// [minHeight] 非空时卡片至少有这么高（内容更多时自动长高）。
typedef CheckInGoalTileBuilder = Widget Function(
  BuildContext context,
  CheckInGoal goal, {
  required Widget dragHandle,
  double? minHeight,
});

/// 桌面端打卡目标排布板：宽度按档位并排，拖动排序，拖底边调高。
///
/// 没有用 `ReorderableWrap`：它自带滚动视图，嵌在页面 ListView 里会形成
/// 嵌套滚动，而且整卡拖动会和卡片内的打卡按钮、底边拖高抢手势。
class CheckInGoalBoard extends StatefulWidget {
  const CheckInGoalBoard({
    super.key,
    required this.goals,
    required this.groupId,
    required this.widthOf,
    required this.heightOf,
    required this.onReorder,
    required this.onHeightCommitted,
    required this.tileBuilder,
  });

  /// 本组目标，已按用户顺序排好。
  final List<CheckInGoal> goals;

  /// 分组标识，投放只接受同组的目标。
  final String groupId;

  final CheckInGoalCardWidth Function(CheckInGoal goal) widthOf;
  final double? Function(CheckInGoal goal) heightOf;

  /// 把 [draggedId] 插到 [targetId] 之前。
  final void Function(String draggedId, String targetId) onReorder;

  /// [height] 为 null 表示恢复内容自适应。
  final void Function(CheckInGoal goal, double? height) onHeightCommitted;

  final CheckInGoalTileBuilder tileBuilder;

  @override
  State<CheckInGoalBoard> createState() => _CheckInGoalBoardState();
}

class _CheckInGoalBoardState extends State<CheckInGoalBoard> {
  /// 拖高过程中的即时高度，松手后提交并清掉。
  final Map<String, double> _dragHeights = {};

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final available = constraints.maxWidth;
        final halfWidth = (available - AppSpacing.lg) / 2;
        // 太窄时半栏放不下按钮行，整组退回整行。
        final halfFits = halfWidth >= AppSizes.desktopCheckInGoalMinColumnWidth;
        return Wrap(
          spacing: AppSpacing.lg,
          // 卡片自带 12 的底部间距，行间距不再叠加。
          runSpacing: 0,
          crossAxisAlignment: WrapCrossAlignment.start,
          children: [
            for (final goal in widget.goals)
              SizedBox(
                key: ValueKey<String>('check-in-goal-tile-${goal.id}'),
                width: halfFits &&
                        widget.widthOf(goal) == CheckInGoalCardWidth.half
                    ? halfWidth
                    : available,
                child: _buildTile(goal),
              ),
          ],
        );
      },
    );
  }

  Widget _buildTile(CheckInGoal goal) {
    final height = _dragHeights[goal.id] ?? widget.heightOf(goal);
    return DragTarget<CheckInGoalDragData>(
      onWillAcceptWithDetails: (details) =>
          details.data.groupId == widget.groupId &&
          details.data.goalId != goal.id,
      onAcceptWithDetails: (details) =>
          widget.onReorder(details.data.goalId, goal.id),
      builder: (context, candidates, rejected) {
        final active = candidates.isNotEmpty;
        return AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          decoration: BoxDecoration(
            borderRadius: AppRadius.cardAll,
            boxShadow: active
                ? [
                    BoxShadow(
                      color: Theme.of(context)
                          .colorScheme
                          .primary
                          .withValues(alpha: 0.7),
                      blurRadius: 2,
                      spreadRadius: 2,
                    ),
                  ]
                : null,
          ),
          child: Stack(
            children: [
              widget.tileBuilder(
                context,
                goal,
                dragHandle: _buildDragHandle(goal),
                minHeight: height,
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: AppSizes.desktopCheckInResizeHandleHeight,
                child: _buildHeightHandle(goal, height),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildDragHandle(CheckInGoal goal) {
    final color = Theme.of(context).colorScheme.onSurfaceVariant;
    return MouseRegion(
      cursor: SystemMouseCursors.grab,
      child: Tooltip(
        message: '拖动排序',
        // 空 onTap：手柄上的点击不冒泡到卡片，避免误开详情页。
        child: GestureDetector(
          onTap: () {},
          child: Draggable<CheckInGoalDragData>(
            data: (groupId: widget.groupId, goalId: goal.id),
            feedback: _buildDragFeedback(goal),
            childWhenDragging: Opacity(
              opacity: 0.35,
              child: _dragHandleIcon(color),
            ),
            child: _dragHandleIcon(color),
          ),
        ),
      ),
    );
  }

  Widget _dragHandleIcon(Color color) {
    return SizedBox(
      width: 30,
      height: 30,
      child: Icon(
        Icons.drag_indicator,
        size: 18,
        color: color.withValues(alpha: 0.6),
      ),
    );
  }

  Widget _buildDragFeedback(CheckInGoal goal) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: Colors.transparent,
      child: Container(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.sm,
        ),
        decoration: BoxDecoration(
          color: scheme.inverseSurface,
          borderRadius: AppRadius.controlAll,
          boxShadow: [
            BoxShadow(
              color: scheme.shadow.withValues(alpha: 0.2),
              blurRadius: 12,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(goal.icon, size: 16, color: scheme.onInverseSurface),
            const SizedBox(width: AppSpacing.xs),
            Text(
              goal.name,
              style: AppText.caption.copyWith(color: scheme.onInverseSurface),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHeightHandle(CheckInGoal goal, double? height) {
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    return MouseRegion(
      cursor: SystemMouseCursors.resizeUpDown,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onVerticalDragStart: (_) {
          _dragHeights[goal.id] =
              height ?? AppSizes.desktopCheckInGoalMinHeight;
        },
        onVerticalDragUpdate: (details) {
          final current =
              _dragHeights[goal.id] ?? AppSizes.desktopCheckInGoalMinHeight;
          setState(() {
            _dragHeights[goal.id] = (current + details.delta.dy).clamp(
              AppSizes.desktopCheckInGoalMinHeight,
              AppSizes.desktopCheckInGoalMaxHeight,
            );
          });
        },
        onVerticalDragEnd: (_) => _commitHeight(goal),
        onVerticalDragCancel: () => _commitHeight(goal),
        onDoubleTap: () => widget.onHeightCommitted(goal, null),
        child: Tooltip(
          message: '拖动调整高度，双击恢复默认',
          child: Center(
            child: Container(
              width: AppSizes.desktopCheckInResizeHandleWidth,
              height: AppSizes.desktopCheckInResizeHandleThickness,
              decoration: BoxDecoration(
                color: muted.withValues(alpha: 0.45),
                borderRadius: BorderRadius.circular(
                  AppSizes.desktopCheckInResizeHandleThickness / 2,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _commitHeight(CheckInGoal goal) {
    final height = _dragHeights.remove(goal.id);
    if (height == null) return;
    widget.onHeightCommitted(goal, height);
  }
}
