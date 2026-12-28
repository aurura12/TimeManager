import 'package:flutter/foundation.dart' show ValueListenable, setEquals;
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/time_slot_resize.dart';
import '../../theme/app_tokens.dart';
import '../../utils/desktop_selection.dart';
import '../../utils/timeline_geometry.dart';
import '../time_grid.dart';

/// 待分配选区（不可变）：拖选期间只驱动网格高亮，不参与业务判断。
class SlotSelection {
  const SlotSelection({this.start, this.end, this.date});

  static const none = SlotSelection();

  final int? start;
  final int? end;
  final DateTime? date;

  /// 两端共用相同的锚点和取消逻辑。再次点选同一天同一格时返回 null。
  ({int start, int end})? rangeForGesture(
    DateTime day,
    int index, {
    required bool isClick,
    required bool isStart,
    TimelineLayout layout = TimelineLayout.compact,
  }) {
    final sameDay = date != null && DesktopSelection.isSameDay(date!, day);
    final anchor = isClick || isStart || !sameDay ? index : (start ?? index);
    final range = layout.selection(anchor, index);
    if (isClick && sameDay && start == range.start && end == range.end) {
      return null;
    }
    return range;
  }

  /// 只比年月日：选区日期可能带时分秒（来自 provider 的 currentDate），
  /// 用 `DateTime ==` 会把同一天判成两个选区，白白多通知一次网格重建。
  bool sameAs(SlotSelection other) {
    if (start != other.start || end != other.end) return false;
    final a = date;
    final b = other.date;
    if (a == null || b == null) return a == b;
    return DesktopSelection.isSameDay(a, b);
  }
}

/// 刷子手势的预览状态（不可变）：只记录归属日期与已覆盖槽位。
///
/// 逐格移动时通过 [ValueNotifier] 通知网格层，避免整页 setState。
class BrushStrokePreview {
  const BrushStrokePreview({this.date, this.indices = const <int>{}});

  static const none = BrushStrokePreview();

  final DateTime? date;
  final Set<int> indices;

  /// 只在手势发生的那个日期上画预览，避免 Windows 三列串写/串画。
  Set<int> forDate(DateTime value) {
    final strokeDate = date;
    if (strokeDate == null || indices.isEmpty) return const <int>{};
    return DesktopSelection.isSameDay(strokeDate, value)
        ? indices
        : const <int>{};
  }
}

/// Windows 三列布局中单个日期列：接收父页面统一的拖选/高亮状态，并与共享时间轴联动滚动。
class DayGrid extends StatefulWidget {
  final TimelineLayout layout;
  final DateTime date;
  final ScrollController timeAxisController;

  /// 待分配选区：由父页面统一持有，逐列判断是否落在本列日期上。
  final ValueListenable<SlotSelection> selection;
  final void Function(DateTime date, int startIndex, int endIndex)
      onSelectionChanged;
  final VoidCallback onSelectionCleared;
  final void Function(DateTime date, int index) onRemoveSlot;

  /// 远程视图等只读态：不提供拖拽把手
  final bool readOnly;

  /// 拖拽时间块边界调整时长
  final ValueChanged<TimeSlotResizeRequest> onResizeTimeBlock;

  /// 刷子模式：本列自己把触摸位置换算成「日期 + 槽位索引」再上报，
  /// 所以昨天/今天/明天不会串数据。
  final bool brushMode;

  /// 刷子预览只驱动本列网格重建：父页面逐格移动时不再 setState 整页。
  final ValueListenable<BrushStrokePreview> brushPreview;

  /// 测试注入的时钟，继续往下透传给「现在」标记。
  final DateTime Function()? clock;
  final void Function(DateTime date, int index) onBrushIndexDown;
  final void Function(DateTime date, int index) onBrushIndexMove;
  final void Function(DateTime date) onBrushEnd;
  final void Function(DateTime date) onBrushCancel;

  const DayGrid({
    super.key,
    this.layout = TimelineLayout.compact,
    required this.date,
    required this.timeAxisController,
    required this.selection,
    required this.onSelectionChanged,
    required this.onSelectionCleared,
    required this.onRemoveSlot,
    required this.onResizeTimeBlock,
    this.readOnly = false,
    this.brushMode = false,
    required this.brushPreview,
    this.clock,
    required this.onBrushIndexDown,
    required this.onBrushIndexMove,
    required this.onBrushEnd,
    required this.onBrushCancel,
  });

  @override
  State<DayGrid> createState() => _DayGridState();
}

class _DayGridState extends State<DayGrid> {
  final GlobalKey _gridKey = GlobalKey();
  final ScrollController _gridScrollController = ScrollController();

  // 上次真正画到本列的预览值（本列不适用的选区记为 null）。父页面逐格移动时
  // 三列都会收到通知，靠它把「与本列无关」的那两次通知挡掉。
  int? _shownSelectionStart;
  int? _shownSelectionEnd;
  Set<int> _shownBrushIndices = const <int>{};

  @override
  void initState() {
    super.initState();
    // 共享时间轴滚动时保持网格对齐
    widget.timeAxisController.addListener(_syncFromTimeAxis);
    widget.brushPreview.addListener(_onPreviewChanged);
    widget.selection.addListener(_onPreviewChanged);
    _rememberShownPreview();
    // 首帧定位到共享时间轴当前位置
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_gridScrollController.hasClients) {
        _gridScrollController.jumpTo(widget.timeAxisController.offset);
      }
    });
  }

  @override
  void didUpdateWidget(covariant DayGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.timeAxisController != widget.timeAxisController) {
      oldWidget.timeAxisController.removeListener(_syncFromTimeAxis);
      widget.timeAxisController.addListener(_syncFromTimeAxis);
    }
    if (oldWidget.brushPreview != widget.brushPreview) {
      oldWidget.brushPreview.removeListener(_onPreviewChanged);
      widget.brushPreview.addListener(_onPreviewChanged);
    }
    if (oldWidget.selection != widget.selection) {
      oldWidget.selection.removeListener(_onPreviewChanged);
      widget.selection.addListener(_onPreviewChanged);
    }
    if (oldWidget.date != widget.date) {
      // 换日期后「本列该画什么」整体变了，基准值要跟着重置。
      _rememberShownPreview();
      // 选中范围由父页面统一持有；日期变化时只需重新对齐滚动位置。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_gridScrollController.hasClients) {
          _gridScrollController.jumpTo(widget.timeAxisController.offset);
        }
      });
    }
  }

  @override
  void dispose() {
    widget.timeAxisController.removeListener(_syncFromTimeAxis);
    widget.brushPreview.removeListener(_onPreviewChanged);
    widget.selection.removeListener(_onPreviewChanged);
    _gridScrollController.dispose();
    super.dispose();
  }

  /// 记下当前「本列实际会画出来的预览」，作为下一次比较的基准。
  void _rememberShownPreview() {
    final selection = _selectionForThisDate;
    _shownSelectionStart = selection?.start;
    _shownSelectionEnd = selection?.end;
    _shownBrushIndices = widget.brushPreview.value.forDate(widget.date);
  }

  /// 刷子/选区预览变化只重建本列，不走父页面的整页 setState。
  ///
  /// 通知是三列共享的，但一次手势只影响其中一列：本列该画的东西没变就直接跳过，
  /// 免得逐格移动时另外两列陪着重建。
  void _onPreviewChanged() {
    if (!mounted) return;
    final selection = _selectionForThisDate;
    final brushIndices = widget.brushPreview.value.forDate(widget.date);
    if (selection?.start == _shownSelectionStart &&
        selection?.end == _shownSelectionEnd &&
        setEquals(brushIndices, _shownBrushIndices)) {
      return;
    }
    _rememberShownPreview();
    setState(() {});
  }

  void _syncFromTimeAxis() {
    if (!_gridScrollController.hasClients) return;
    final target = widget.timeAxisController.offset;
    if ((_gridScrollController.offset - target).abs() > 0.5) {
      _gridScrollController.jumpTo(target);
    }
  }

  int _calculateIndex(Offset globalPosition) {
    final RenderBox? box =
        _gridKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return 0;

    final Offset localOffset = box.globalToLocal(globalPosition);
    final double adjustedDy = localOffset.dy + widget.timeAxisController.offset;

    final row = timelineRowAt(
      adjustedDy,
      rowCount: widget.layout.rowCount,
      rowExtent: AppSizes.gridRow,
      topPadding: AppSpacing.sm,
    );

    return widget.layout.slotAt(row, localOffset.dx, box.size.width);
  }

  void _handleSelect(Offset globalPosition,
      {bool isClick = false, bool isStart = false}) {
    final currentIndex = _calculateIndex(globalPosition);
    final range = widget.selection.value.rangeForGesture(
      widget.date,
      currentIndex,
      isClick: isClick,
      isStart: isStart,
      layout: widget.layout,
    );
    if (range == null) {
      widget.onSelectionCleared();
      return;
    }
    widget.onSelectionChanged(widget.date, range.start, range.end);
  }

  /// 父页面持有的选区是否落在本列日期上；不是则本列不画高亮。
  SlotSelection? get _selectionForThisDate {
    final value = widget.selection.value;
    final date = value.date;
    if (date == null || value.start == null || value.end == null) return null;
    final applies = DesktopSelection(start: value.start, end: value.end)
        .appliesTo(date, widget.date);
    return applies ? value : null;
  }

  @override
  Widget build(BuildContext context) {
    // 网格自身不可滚动（时间轴驱动），鼠标滚轮事件由监听器转发给共享时间轴，
    // 从而光标停留在网格上时也能上下滚动（安卓无滚轮事件，不受影响）。
    // 触控板双指滑动是另一类事件（pan-zoom），必须单独转发，否则网格上滚不动。
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerSignal: (event) {
        if (event is PointerScrollEvent) {
          final axis = widget.timeAxisController;
          if (axis.hasClients) {
            axis.position.pointerScroll(event.scrollDelta.dy);
          }
        }
      },
      onPointerPanZoomUpdate: (event) {
        final axis = widget.timeAxisController;
        if (!axis.hasClients) return;
        // 与拖动一个滚动列表等价：手指下滑（pan 为正）内容跟着下移，偏移变小。
        axis.position.pointerScroll(-event.panDelta.dy);
      },
      child: TimeGrid(
        layout: widget.layout,
        gridKey: _gridKey,
        date: widget.date,
        clock: widget.clock,
        controller: _gridScrollController,
        dragStartIndex: _selectionForThisDate?.start,
        dragEndIndex: _selectionForThisDate?.end,
        brushMode: widget.brushMode,
        brushPreviewIndices: widget.brushPreview.value.forDate(widget.date),
        onBrushPointerDown: widget.brushMode
            ? (position) =>
                widget.onBrushIndexDown(widget.date, _calculateIndex(position))
            : null,
        onBrushPointerMove: widget.brushMode
            ? (position) =>
                widget.onBrushIndexMove(widget.date, _calculateIndex(position))
            : null,
        onBrushPointerUp:
            widget.brushMode ? () => widget.onBrushEnd(widget.date) : null,
        onBrushPointerCancel:
            widget.brushMode ? () => widget.onBrushCancel(widget.date) : null,
        onTapDown: (position) => _handleSelect(position, isClick: true),
        onPanStart: (position) => _handleSelect(position, isStart: true),
        onPanUpdate: (position) => _handleSelect(position),
        onRemoveSlot: (index) {
          widget.onSelectionCleared();
          widget.onRemoveSlot(widget.date, index);
        },
        readOnly: widget.readOnly,
        onResizeTimeBlock: widget.onResizeTimeBlock,
      ),
    );
  }
}
