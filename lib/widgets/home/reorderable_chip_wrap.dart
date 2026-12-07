import 'package:material_ui/material_ui.dart';

import '../../theme/app_semantic_colors.dart';
import '../../theme/app_theme.dart';
import '../../theme/app_tokens.dart';
import '../../utils/platform_features.dart';

/// 可排序的 Chip Wrap 组件
/// 支持自动换行 + 拖动排序动画
class ReorderableChipWrap extends StatefulWidget {
  final List<String> items;
  final Color color;
  final Function(int oldIndex, int newIndex) onReorder;
  final Function(String item, int index) onTap;
  final Function(String item, int index)? onSecondaryTap;

  const ReorderableChipWrap({
    super.key,
    required this.items,
    required this.color,
    required this.onReorder,
    required this.onTap,
    this.onSecondaryTap,
  });

  @override
  State<ReorderableChipWrap> createState() => _ReorderableChipWrapState();
}

class _ReorderableChipWrapState extends State<ReorderableChipWrap> {
  int? _draggedIndex;
  final GlobalKey _wrapKey = GlobalKey();

  @override
  Widget build(BuildContext context) {
    return Wrap(
      key: _wrapKey,
      spacing: 8.0,
      runSpacing: 8.0,
      children: widget.items.asMap().entries.map((entry) {
        final index = entry.key;
        final item = entry.value;

        final draggableChild = _buildChip(item, index);
        if (useImmediateDrag) {
          return Draggable<String>(
            data: item,
            dragAnchorStrategy: pointerDragAnchorStrategy,
            feedback: _buildFeedback(item),
            childWhenDragging: Opacity(
              opacity: 0.2,
              child: draggableChild,
            ),
            onDragStarted: () => _onDragStarted(index),
            onDragUpdate: _onDragUpdate,
            onDragEnd: _onDragEnd,
            child: draggableChild,
          );
        }
        return LongPressDraggable<String>(
          data: item,
          delay: const Duration(milliseconds: 300),
          dragAnchorStrategy: pointerDragAnchorStrategy,
          feedback: _buildFeedback(item),
          childWhenDragging: Opacity(
            opacity: 0.2,
            child: _buildChip(item, index),
          ),
          onDragStarted: () => _onDragStarted(index),
          onDragUpdate: _onDragUpdate,
          onDragEnd: _onDragEnd,
          child: _buildChip(item, index),
        );
      }).toList(),
    );
  }

  Widget _buildChip(String item, int index) {
    // 半透明分类色先合成为不透明色，onColor 才不会比错
    final chipBg =
        AppSemanticColors.tint(widget.color, AppSurfaces.of(context).card, 0.8);
    return GestureDetector(
      onTap: () => widget.onTap(item, index),
      onSecondaryTap: widget.onSecondaryTap == null
          ? null
          : () => widget.onSecondaryTap!(item, index),
      child: Chip(
        visualDensity: VisualDensity.compact,
        backgroundColor: chipBg,
        label: Text(item,
            style: AppText.caption.copyWith(
              color: AppSemanticColors.onColor(chipBg),
            )),
        shape: const RoundedRectangleBorder(borderRadius: AppRadius.badgeAll),
        side: BorderSide.none,
      ),
    );
  }

  Widget _buildFeedback(String item) {
    return Material(
      elevation: 8.0,
      borderRadius: AppRadius.badgeAll,
      child: Chip(
        visualDensity: VisualDensity.compact,
        backgroundColor: widget.color,
        label: Text(item,
            style: AppText.caption.copyWith(
              color: AppSemanticColors.onColor(widget.color),
            )),
        shape: const RoundedRectangleBorder(borderRadius: AppRadius.badgeAll),
        side: BorderSide.none,
      ),
    );
  }

  void _onDragStarted(int index) {
    setState(() => _draggedIndex = index);
  }

  void _onDragUpdate(DragUpdateDetails details) {
    if (_draggedIndex == null || _draggedIndex! >= widget.items.length) return;
    final renderBox = _wrapKey.currentContext?.findRenderObject() as RenderBox?;
    if (renderBox == null) return;
    final localPos = renderBox.globalToLocal(details.globalPosition);
    final newIndex = _getItemIndexAtPosition(localPos);
    if (newIndex != null && newIndex != _draggedIndex) {
      final oldIndex = _draggedIndex!;
      widget.onReorder(oldIndex, newIndex);
      setState(() => _draggedIndex = newIndex);
    }
  }

  void _onDragEnd(DraggableDetails details) {
    setState(() => _draggedIndex = null);
  }

  int? _getItemIndexAtPosition(Offset position) {
    final wrap = _wrapKey.currentContext?.findRenderObject();
    if (wrap == null) return null;

    final box = wrap as RenderBox;
    final wrapSize = box.size;

    // 根据位置估算索引
    const chipWidth = 88.0;
    const chipHeight = 40.0;

    final col = (position.dx / chipWidth).floor();
    final row = (position.dy / chipHeight).floor();
    final index = row * (wrapSize.width ~/ chipWidth) + col;

    if (index >= 0 && index < widget.items.length) {
      return index;
    }
    return null;
  }
}
