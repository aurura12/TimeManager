import 'dart:async';
import 'dart:io';
import '../utils/platform_features.dart';

import 'package:flutter/foundation.dart' show ValueListenable, setEquals;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_slidable/flutter_slidable.dart';
import 'package:provider/provider.dart';
import 'package:reorderables/reorderables.dart';
import '../models/category.dart';
import '../models/event_label_style.dart';
import '../models/schedule_template.dart';
import '../models/sync_center_state.dart';
import '../models/time_slot_resize.dart';
import '../providers/event_label_style_provider.dart';
import '../providers/time_provider.dart';
import '../providers/desktop_layout_provider.dart';
import '../theme/app_semantic_colors.dart';
import '../theme/app_theme.dart';
import '../theme/app_tokens.dart';
import '../widgets/brush_mode_card.dart';
import '../widgets/day_change_boundary.dart';
import '../widgets/date_picker_panel.dart';
import '../widgets/desktop_shortcut_host.dart';
import '../widgets/event_label_text.dart';
import '../widgets/legacy_material_bridge.dart';
import '../widgets/motion_transitions.dart';
import '../widgets/sync_status_button.dart';
import '../widgets/template_bar.dart';
import '../widgets/time_grid.dart';
import '../widgets/voice_schedule_sheet.dart';
import 'archived_events_screen.dart';
import 'global_search_screen.dart';
import 'desktop_shortcut_settings_screen.dart';
import 'sync_center_screen.dart';
import '../models/global_search_result.dart';
import '../services/app_identity_service.dart';
import '../utils/app_snack_bar.dart';
import '../utils/desktop_selection.dart';
import '../utils/haptics.dart';
import '../utils/keyboard_dismiss.dart';
import '../utils/local_day_range.dart';
import '../utils/timeline_geometry.dart';

/// Windows 三列视图下列头高度，与左侧时间标签占位共用，保证对齐。
const double _kDayHeaderHeight = 40;
const List<String> _kWeekdayLabels = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];

enum _HomeToolbarAction { keyboardHelp, undo, redo, remoteView }

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, this.clock});

  /// 测试注入的时钟；生产不传。
  final DateTime Function()? clock;

  @override
  State<HomeScreen> createState() => HomeScreenState();
}

class HomeScreenState extends State<HomeScreen> {
  final GlobalKey _gridKey = GlobalKey();
  // 左侧时间轴滚动；右侧网格跟随同步，自身不可滚动
  final ScrollController _scrollController = ScrollController();
  final ScrollController _gridScrollController = ScrollController();
  final ScrollController _categoryScrollController = ScrollController();
  double? _categoryDragWidth;
  int _categoryResizeVersion = 0;
  StreamSubscription? _syncSubscription;
  late final TimeProvider _timeProvider;
  late DateTime _observedDate;

  /// 本次新增、需要播放一次入场动画的分类。
  String? _enteringCategoryId;

  // 当前选中待分配的范围（跨平台统一）。
  // Windows 双列下由各 _DayGrid 上报其日期，安卓恒为当前日期。
  int? _selectionStart;
  int? _selectionEnd;
  DateTime? _selectionDate;

  /// 选区高亮的预览状态：拖选时只让网格层重建，不 setState 整页。
  final ValueNotifier<_SlotSelection> _selectionPreview =
      ValueNotifier<_SlotSelection>(_SlotSelection.none);

  // --- 刷子模式 ---
  // 当前没有选中时间格时点事件进入刷子模式：之后点击/拖动网格直接写入该事件。
  String? _brushCategoryId;
  String? _brushSubLabel;
  // 一次刷子手势的归属日期与覆盖槽位；手势期间只做预览，松手才落数据。
  DateTime? _brushStrokeDate;
  Set<int> _brushStrokeIndices = <int>{};
  bool _isBrushPointerDown = false;

  /// 刷子手势的预览状态：逐格移动时只让网格层重建，不 setState 整页
  /// （整页重建包含顶栏、事件栏和三列网格，低端机上会明显掉帧）。
  final ValueNotifier<_BrushStrokePreview> _brushPreview =
      ValueNotifier<_BrushStrokePreview>(_BrushStrokePreview.none);

  bool _isDatePickerVisible = false;

  bool get _isBrushMode => _brushCategoryId != null;

  /// 按 id 找当前刷子事件；事件可能在刷子模式开着时被删掉，找不到就返回 null。
  Category? _findBrushCategory(TimeProvider provider) {
    for (final category in provider.categories) {
      if (category.id == _brushCategoryId) return category;
    }
    return null;
  }

  /// 刷子卡片上显示的当前事件名
  String _currentBrushLabel(TimeProvider provider) {
    final name = _findBrushCategory(provider)?.name;
    if (name == null) return '未知事件';
    return _brushSubLabel == null ? name : '$name · $_brushSubLabel';
  }

  bool _isSameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  @override
  void initState() {
    super.initState();
    // 初始滚动到配置的开始时间
    final timeProvider = Provider.of<TimeProvider>(context, listen: false);
    _timeProvider = timeProvider;
    _observedDate = timeProvider.currentDate;
    timeProvider.addListener(_handleProviderDateChanged);
    _scrollController.addListener(_syncGridScroll);
    // 首帧先滚到「现在」，晚上打开不用再手动找位置。
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToCurrentTime());

    // 监听同步状态并显示提示
    _syncSubscription = timeProvider.syncStatusStream.listen((message) {
      // 详细日程横幅已经展示 Gitee 的结果，避免再弹一次底部 SnackBar。
      final isScheduleSyncMessage = message == "日程同步成功" ||
          message.startsWith("日程同步失败") ||
          message == "未配置同步 Token";
      if (mounted &&
          !isScheduleSyncMessage &&
          message != "SYNCING" &&
          message != "IDLE") {
        showAppSnackBar(
          context,
          message,
          duration: const Duration(seconds: 2),
        );
      }
    });
  }

  @override
  void dispose() {
    _syncSubscription?.cancel();
    _timeProvider.removeListener(_handleProviderDateChanged);
    _scrollController.removeListener(_syncGridScroll);
    _scrollController.dispose();
    _gridScrollController.dispose();
    _categoryScrollController.dispose();
    _brushPreview.dispose();
    _selectionPreview.dispose();
    super.dispose();
  }

  /// 日期也可能由壳层的回前台检查推进，而不是由记录页自己切换。
  /// 所有日期变化都先清理旧选择，避免后续事件分配写进原来的日期。
  void _handleProviderDateChanged() {
    final currentDate = _timeProvider.currentDate;
    if (_isSameDay(_observedDate, currentDate)) return;
    final wasToday = isSameLocalDay(_observedDate, _now);
    _observedDate = currentDate;
    if (_selectionStart != null ||
        _selectionEnd != null ||
        _selectionDate != null ||
        _isBrushMode ||
        _isBrushPointerDown) {
      _leaveBrushAndClearSelection();
    }
    // 从别的日期切回今天时补一次定位；切 Tab 不改日期，不会触发这里。
    if (!wasToday && isSameLocalDay(currentDate, _now)) {
      WidgetsBinding.instance
          .addPostFrameCallback((_) => _scrollToCurrentTime(animate: true));
    }
  }

  DateTime get _now => (widget.clock ?? DateTime.now)();

  /// 让「现在」落在大约视口上 1/3 处；时间轴跳转后网格由
  /// [_syncGridScroll] 自动跟随，不要重复 jump 网格。
  void _scrollToCurrentTime({bool animate = false}) {
    if (!mounted || !_scrollController.hasClients) return;
    final position = _scrollController.position;
    if (!position.hasViewportDimension || position.viewportDimension <= 0) {
      return;
    }
    final target = timelineScrollOffsetForNow(
      minutesOfDay: minutesOfDayOf(_now),
      rowExtent: AppSizes.gridRow,
      topPadding: AppSpacing.sm,
      viewportExtent: position.viewportDimension,
      maxScrollExtent: position.maxScrollExtent,
    );
    if (animate && (position.pixels - target).abs() > 1) {
      unawaited(_scrollController.animateTo(
        target,
        duration: const Duration(milliseconds: 240),
        curve: Curves.easeOutCubic,
      ));
      return;
    }
    _scrollController.jumpTo(target);
  }

  void _syncGridScroll() {
    if (!_gridScrollController.hasClients) return;
    final target = _scrollController.offset;
    if ((_gridScrollController.offset - target).abs() > 0.5) {
      _gridScrollController.jumpTo(target);
    }
  }

  // 精准计算索引：触点位置 + 滚动偏移
  int _calculateIndex(Offset globalPosition) {
    final RenderBox? box =
        _gridKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return 0;

    final Offset localOffset = box.globalToLocal(globalPosition);
    // 注意：这里的 adjustedDy 需要根据整个滚动视图的偏移来计算
    double adjustedDy = localOffset.dy + _scrollController.offset;

    final row = timelineRowAt(
      adjustedDy,
      rowExtent: AppSizes.gridRow,
      topPadding: AppSpacing.sm,
    );

    double gridWidth = box.size.width;
    int col = (localOffset.dx / (gridWidth / 6)).floor().clamp(0, 5);

    return row * 6 + col;
  }

  /// 把权威选区字段同步给只驱动网格高亮的 notifier；值没变就不通知。
  void _syncSelectionPreview() {
    final start = _selectionStart;
    final end = _selectionEnd;
    final date = _selectionDate;
    final next = start == null || end == null || date == null
        ? _SlotSelection.none
        : _SlotSelection(start: start, end: end, date: date);
    if (next.sameAs(_selectionPreview.value)) return;
    _selectionPreview.value = next;
  }

  void _handleSelect(Offset globalPosition, DateTime date,
      {bool isClick = false, bool isStart = false}) {
    final currentIndex = _calculateIndex(globalPosition);

    if (isClick) {
      // --- 逻辑修复：点击切换 ---
      // 只有「点在自己那个日期、那一格上」才是取消；和桌面端 _DayGrid 的
      // 判定保持一致，避免日期对不上时把别的时间段的选中态误清掉。
      final isSelectionForThisDate =
          _selectionDate != null && _isSameDay(_selectionDate!, date);
      if (isSelectionForThisDate &&
          _selectionStart == currentIndex &&
          _selectionEnd == currentIndex) {
        _selectionStart = null;
        _selectionEnd = null;
        _selectionDate = null;
      } else {
        // 否则，单选当前格子
        _selectionStart = currentIndex;
        _selectionEnd = currentIndex;
        _selectionDate = date;
      }
    } else {
      // --- 逻辑修复：滑动逻辑 ---
      if (isStart) {
        // 每次重新开始滑动时，重置起始点和终点为当前点
        _selectionStart = currentIndex;
      } else if (_selectionEnd == currentIndex &&
          _selectionDate != null &&
          _isSameDay(_selectionDate!, date)) {
        // 同一格内移动不重复通知网格，拖选时省掉大量无意义重建。
        return;
      }
      _selectionEnd = currentIndex;
      _selectionDate = date;
    }
    _syncSelectionPreview();
  }

  /// 桌面三列各自上报选区；高亮由 [_selectionPreview] 驱动，无需整页 setState。
  void _updateSelection(DateTime date, int start, int end) {
    _selectionStart = start;
    _selectionEnd = end;
    _selectionDate = date;
    _syncSelectionPreview();
  }

  /// 拖拽时间块边界后提交：一次手势只写一次，撤销栈也只多一条。
  void _handleResizeTimeBlock(TimeSlotResizeRequest request) {
    final provider = context.read<TimeProvider>();
    if (!provider.resizeTimeBlock(request)) return;
    if (!mounted) return;
    // 松手提交成功一次稍重的确认；被 stale 校验拒绝时不震
    playHaptic(context, HapticStrength.light);

    // 缩短可能把当前单选的那一格裁掉，别留下一个空白高亮格
    final index = _selectionStart;
    final selectionDate = _selectionDate;
    if (index == null ||
        index != _selectionEnd ||
        selectionDate == null ||
        !_isSameDay(selectionDate, request.date)) {
      return;
    }
    final slots = provider.slotsForDate(request.date);
    final stillRecorded = index >= 0 &&
        index < slots.length &&
        slots[index].recorded &&
        slots[index].label != null;
    if (!stillRecorded) _clearSelection();
  }

  /// 双击删除一格：即时执行，提示条提供撤销入口。
  /// 空格位 / 只读视图 / 覆盖事务进行中都不会真正删除，也不震。
  ///
  /// 刻意不弹「已删除 + 撤销」提示条：双击删一格是高频动作，每删一次都在
  /// 底部压一条提示很吵。要撤回用顶栏的撤销按钮 / Ctrl+Z，撤销栈照旧。
  void _removeSlot(int index, {DateTime? date}) {
    final provider = context.read<TimeProvider>();
    if (!provider.removeEventFromSlot(index, date: date)) return;
    if (!mounted) return;
    playHaptic(context, HapticStrength.light);
  }

  // --- 刷子模式：进入 / 切换 / 退出与手势记录 ---

  /// 进入刷子模式：清掉待分配的时间选择，之后点网格直接记录当前事件。
  void _enterBrushMode(Category category, {String? subLabel}) {
    setState(() {
      _brushCategoryId = category.id;
      _brushSubLabel = subLabel;
      _selectionStart = null;
      _selectionEnd = null;
      _selectionDate = null;
    });
    _syncSelectionPreview();
  }

  void _switchBrushTarget(Category category, {String? subLabel}) {
    setState(() {
      _brushCategoryId = category.id;
      _brushSubLabel = subLabel;
      _endBrushStroke();
    });
  }

  /// 退出刷子模式。公开给 MainScreen 在离开「记录」Tab 时调用。
  void exitBrushMode() {
    if (!_isBrushMode) return;
    _exitBrushMode();
  }

  void _exitBrushMode() {
    if (!mounted) return;
    setState(() {
      _brushCategoryId = null;
      _brushSubLabel = null;
      _endBrushStroke();
    });
  }

  /// 清掉一次刷子手势的临时状态（不写数据）。
  void _endBrushStroke() {
    _brushStrokeDate = null;
    _brushStrokeIndices = <int>{};
    _isBrushPointerDown = false;
    _brushPreview.value = _BrushStrokePreview.none;
  }

  /// 事件 / 子事件的统一点击入口。
  ///
  /// 有时间选择 → 保持原来的「先选时间，再选事件」；
  /// 没有时间选择 → 进入刷子模式，不写任何时间数据。
  void _handleCategoryTap(Category category, {String? subLabel}) {
    if (_isBrushMode) {
      final isCurrentTarget =
          _brushCategoryId == category.id && _brushSubLabel == subLabel;
      if (isCurrentTarget) {
        _exitBrushMode();
      } else {
        _switchBrushTarget(category, subLabel: subLabel);
      }
      return;
    }

    if (_selectionStart != null && _selectionEnd != null) {
      final provider = context.read<TimeProvider>();
      if (subLabel == null) {
        _assignCategory(category, provider);
      } else {
        _assignSubCategory(category, subLabel, provider);
      }
      return;
    }

    _enterBrushMode(category, subLabel: subLabel);
  }

  bool _isActiveBrushCategory(Category category) =>
      _isBrushMode && _brushCategoryId == category.id && _brushSubLabel == null;

  bool _isActiveBrushSubCategory(Category category, String subCategory) =>
      _isBrushMode &&
      _brushCategoryId == category.id &&
      _brushSubLabel == subCategory;

  void _brushStart(DateTime date, int index) {
    if (!_isBrushMode) return;
    _isBrushPointerDown = true;
    _brushStrokeDate = date;
    _brushStrokeIndices = <int>{index};
    _brushPreview.value = _BrushStrokePreview(
      date: date,
      indices: _brushStrokeIndices,
    );
    // 落笔这一格也给一次手感，拖动过程中由 _brushExtend 逐格补
    playHaptic(context, HapticStrength.selection);
  }

  void _brushExtend(DateTime date, int index) {
    if (!_isBrushPointerDown) return;
    final strokeDate = _brushStrokeDate;
    if (strokeDate == null || !_isSameDay(strokeDate, date)) return;
    if (_brushStrokeIndices.contains(index)) return;
    _brushStrokeIndices = <int>{..._brushStrokeIndices, index};
    _brushPreview.value = _BrushStrokePreview(
      date: strokeDate,
      indices: _brushStrokeIndices,
    );
    // 每刷进新的一格一次「嗒」，同一格内移动不重复震
    playHaptic(context, HapticStrength.selection);
  }

  /// 松手一次性落数据：一次手势 = 一次 assignCategoryToSlots =
  /// 一条撤销记录 = 一次落盘/同步，不会按格子各存一次。
  void _finishBrushStroke() {
    if (!_isBrushPointerDown) return;

    final indices = Set<int>.from(_brushStrokeIndices);
    final date = _brushStrokeDate;
    final subLabel = _brushSubLabel;

    setState(_endBrushStroke);

    if (indices.isEmpty || date == null) return;
    final provider = context.read<TimeProvider>();
    final category = _findBrushCategory(provider);
    if (category == null) return;
    provider.assignCategoryToSlots(
      indices,
      category,
      subLabel: subLabel,
      date: date,
    );
  }

  void _cancelBrushStroke() {
    if (!_isBrushPointerDown) return;
    setState(_endBrushStroke);
  }

  @override
  Widget build(BuildContext context) {
    final timeProvider = context.read<TimeProvider>();
    final currentDate =
        context.select<TimeProvider, DateTime>((p) => p.currentDate);
    // Windows 三列视图：以选中日为中间，左右各一天
    final prevDate = currentDate.subtract(const Duration(days: 1));
    final nextDate = currentDate.add(const Duration(days: 1));
    final isRemoteViewEnabled =
        context.select<TimeProvider, bool>((p) => p.isRemoteViewEnabled);
    final hasDetailedScheduleProgress = context
        .select<TimeProvider, bool>((p) => p.scheduleSyncProgress != null);
    final colorScheme = Theme.of(context).colorScheme;
    final surfaces = AppSurfaces.of(context);
    final desktopLayout = context.watch<DesktopLayoutProvider?>();

    final page = Scaffold(
      appBar: AppBar(
        // 底色、图标色、底部弱边框统一由主题给定，不再使用大面积橄榄绿
        titleSpacing: AppSpacing.sm,
        // 仅 Windows：切换日期的按钮居中；安卓保持默认左对齐
        centerTitle: isDesktopPlatform,
        actionsPadding: const EdgeInsets.only(right: AppSpacing.lg),
        title: _buildAppBarDateNav(timeProvider, currentDate),
        actions: _buildAppBarActions(
          timeProvider,
          isRemoteViewEnabled,
        ),
      ),
      body: Stack(
        children: [
          Column(
            children: [
              Expanded(
                child: LayoutBuilder(builder: (context, constraints) {
                  final resizable = isDesktopPlatform && desktopLayout != null;
                  final maxSidebarWidth = (constraints.maxWidth -
                          AppSizes.desktopCalendarMinWidth -
                          AppSpacing.sm)
                      .clamp(AppSizes.categoryPanelMinWidth,
                          AppSizes.categoryPanelMaxWidth)
                      .toDouble();
                  final sidebarWidth = resizable
                      ? (_categoryDragWidth ?? desktopLayout.categoryPanelWidth)
                          .clamp(
                              AppSizes.categoryPanelMinWidth, maxSidebarWidth)
                          .toDouble()
                      : AppSizes.categoryPanelMinWidth;
                  return Row(
                    children: [
                      Expanded(
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SizedBox(
                              width: AppSizes.gridTimeAxis,
                              child: Column(
                                children: [
                                  // Windows 下与右侧列头对齐的占位
                                  if (isDesktopPlatform)
                                    const SizedBox(height: _kDayHeaderHeight),
                                  Expanded(
                                    child: ListView.builder(
                                      key: const ValueKey('home-time-axis'),
                                      controller: _scrollController,
                                      padding: const EdgeInsets.symmetric(
                                          vertical: AppSpacing.sm),
                                      itemCount: 24,
                                      itemExtent: AppSizes.gridRow,
                                      itemBuilder: (context, h) =>
                                          _buildTimeLabelRow(h),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (isDesktopPlatform)
                              Expanded(
                                // 列头与三列网格一起淡入；左侧时间轴保持不动，
                                // 否则刻度与格子会在过渡期间错位。
                                child: ValueChangeTransition(
                                  value: currentDate,
                                  child: Column(
                                    children: [
                                      // 三列日期头（插入与网格行相同的分割线占位以保持列宽一致）
                                      Row(
                                        children: [
                                          Expanded(
                                              child:
                                                  _DayHeader(date: prevDate)),
                                          VerticalDivider(
                                            width: 1,
                                            thickness: 1,
                                            color: surfaces.joinDivider,
                                          ),
                                          Expanded(
                                              child: _DayHeader(
                                                  date: currentDate)),
                                          VerticalDivider(
                                            width: 1,
                                            thickness: 1,
                                            color: surfaces.joinDivider,
                                          ),
                                          Expanded(
                                              child:
                                                  _DayHeader(date: nextDate)),
                                        ],
                                      ),
                                      // 三列网格：昨天 / 今天 / 明天
                                      Expanded(
                                        child: Row(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Expanded(
                                              child: _DayGrid(
                                                date: prevDate,
                                                clock: widget.clock,
                                                brushMode: _isBrushMode,
                                                brushPreview: _brushPreview,
                                                onBrushIndexDown: _brushStart,
                                                onBrushIndexMove: _brushExtend,
                                                onBrushEnd: (_) =>
                                                    _finishBrushStroke(),
                                                onBrushCancel: (_) =>
                                                    _cancelBrushStroke(),
                                                timeAxisController:
                                                    _scrollController,
                                                selection: _selectionPreview,
                                                onSelectionChanged:
                                                    _updateSelection,
                                                onSelectionCleared:
                                                    _clearSelection,
                                                readOnly: isRemoteViewEnabled,
                                                onResizeTimeBlock:
                                                    _handleResizeTimeBlock,
                                                onRemoveSlot: (date, index) =>
                                                    _removeSlot(index,
                                                        date: date),
                                              ),
                                            ),
                                            VerticalDivider(
                                              width: 1,
                                              thickness: 1,
                                              color: surfaces.joinDivider,
                                            ),
                                            Expanded(
                                              child: _DayGrid(
                                                date: currentDate,
                                                clock: widget.clock,
                                                brushMode: _isBrushMode,
                                                brushPreview: _brushPreview,
                                                onBrushIndexDown: _brushStart,
                                                onBrushIndexMove: _brushExtend,
                                                onBrushEnd: (_) =>
                                                    _finishBrushStroke(),
                                                onBrushCancel: (_) =>
                                                    _cancelBrushStroke(),
                                                timeAxisController:
                                                    _scrollController,
                                                selection: _selectionPreview,
                                                onSelectionChanged:
                                                    _updateSelection,
                                                onSelectionCleared:
                                                    _clearSelection,
                                                readOnly: isRemoteViewEnabled,
                                                onResizeTimeBlock:
                                                    _handleResizeTimeBlock,
                                                onRemoveSlot: (date, index) =>
                                                    _removeSlot(index,
                                                        date: date),
                                              ),
                                            ),
                                            VerticalDivider(
                                              width: 1,
                                              thickness: 1,
                                              color: surfaces.joinDivider,
                                            ),
                                            Expanded(
                                              child: _DayGrid(
                                                date: nextDate,
                                                clock: widget.clock,
                                                brushMode: _isBrushMode,
                                                brushPreview: _brushPreview,
                                                onBrushIndexDown: _brushStart,
                                                onBrushIndexMove: _brushExtend,
                                                onBrushEnd: (_) =>
                                                    _finishBrushStroke(),
                                                onBrushCancel: (_) =>
                                                    _cancelBrushStroke(),
                                                timeAxisController:
                                                    _scrollController,
                                                selection: _selectionPreview,
                                                onSelectionChanged:
                                                    _updateSelection,
                                                onSelectionCleared:
                                                    _clearSelection,
                                                readOnly: isRemoteViewEnabled,
                                                onResizeTimeBlock:
                                                    _handleResizeTimeBlock,
                                                onRemoveSlot: (date, index) =>
                                                    _removeSlot(index,
                                                        date: date),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              )
                            else
                              Expanded(
                                child: ValueChangeTransition(
                                  value: currentDate,
                                  child: ValueListenableBuilder<
                                      _BrushStrokePreview>(
                                    valueListenable: _brushPreview,
                                    builder: (context, brush, _) =>
                                        ValueListenableBuilder<_SlotSelection>(
                                      valueListenable: _selectionPreview,
                                      builder: (context, selection, _) =>
                                          TimeGrid(
                                        gridKey: _gridKey,
                                        clock: widget.clock,
                                        controller: _gridScrollController,
                                        dragStartIndex: selection.start,
                                        dragEndIndex: selection.end,
                                        brushMode: _isBrushMode,
                                        brushPreviewIndices:
                                            brush.forDate(currentDate),
                                        onBrushPointerDown: _isBrushMode
                                            ? (position) => _brushStart(
                                                currentDate,
                                                _calculateIndex(position))
                                            : null,
                                        onBrushPointerMove: _isBrushMode
                                            ? (position) => _brushExtend(
                                                currentDate,
                                                _calculateIndex(position))
                                            : null,
                                        onBrushPointerUp: _isBrushMode
                                            ? _finishBrushStroke
                                            : null,
                                        onBrushPointerCancel: _isBrushMode
                                            ? _cancelBrushStroke
                                            : null,
                                        onTapDown: (position) => _handleSelect(
                                            position, currentDate,
                                            isClick: true),
                                        onPanStart: (position) => _handleSelect(
                                            position, currentDate,
                                            isStart: true),
                                        onPanUpdate: (position) =>
                                            _handleSelect(
                                                position, currentDate),
                                        readOnly: isRemoteViewEnabled,
                                        onResizeTimeBlock:
                                            _handleResizeTimeBlock,
                                        onRemoveSlot: _removeSlot,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      if (resizable)
                        _buildCategoryResizeHandle(
                            desktopLayout, sidebarWidth, maxSidebarWidth),
                      SizedBox(
                        key: const ValueKey('category-panel'),
                        width: sidebarWidth,
                        child: Selector<
                            TimeProvider,
                            ({
                              int categoriesRevision,
                              int templatesRevision,
                              DateTime currentDate
                            })>(
                          selector: (_, p) => (
                            categoriesRevision: p.categoriesRevision,
                            templatesRevision: p.templatesRevision,
                            currentDate: p.currentDate,
                          ),
                          builder: (context, data, _) =>
                              _buildCategorySidebar(timeProvider),
                        ),
                      ),
                    ],
                  );
                }),
              ),
              StreamBuilder<String>(
                stream: timeProvider.syncStatusStream,
                builder: (context, snapshot) {
                  final status = snapshot.data ?? "IDLE";
                  if (!hasDetailedScheduleProgress && status == "SYNCING") {
                    return LinearProgressIndicator(
                      backgroundColor: Colors.transparent,
                      valueColor:
                          AlwaysStoppedAnimation<Color>(colorScheme.primary),
                      minHeight: 3,
                    );
                  }
                  return const SizedBox(height: 3);
                },
              ),
            ],
          ),
          if (_isDatePickerVisible) ...[
            Positioned.fill(
              child: GestureDetector(
                onTap: () => setState(() => _isDatePickerVisible = false),
                child: Container(color: Colors.black54),
              ),
            ),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    // 仅 Windows 限制宽度，避免宽屏下日历格子等比放大；安卓保持整宽
                    maxWidth: isDesktopPlatform ? 360 : double.infinity,
                  ),
                  child: DatePickerPanel(
                    initialDate: currentDate,
                    onDateSelected: (selected) {
                      _leaveBrushAndClearSelection();
                      timeProvider.goToDate(selected);
                      setState(() {
                        _isDatePickerVisible = false;
                      });
                    },
                    onClose: () => setState(() => _isDatePickerVisible = false),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );

    // 返回键优先关闭临时浮层（日期选择 / 刷子模式），不直接退出页面
    final pageWithPopScope = PopScope(
      canPop: !_isBrushMode && !_isDatePickerVisible,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        if (_isDatePickerVisible) {
          setState(() => _isDatePickerVisible = false);
          return;
        }
        _exitBrushMode();
      },
      child: page,
    );

    return DayChangeBoundary(
      onDayChanged: _handleDayChanged,
      builder: (_) => DesktopShortcutHost(
        autofocus: true,
        onUndo: timeProvider.undo,
        onRedo: timeProvider.redo,
        isAvailable: (action) => switch (action) {
          DesktopShortcutActionType.undo => timeProvider.canUndo,
          DesktopShortcutActionType.redo => timeProvider.canRedo,
          _ => true,
        },
        onPreviousDay: _goToPreviousDay,
        onNextDay: _goToNextDay,
        onToday: _goToToday,
        onOpenSearch: _openGlobalSearch,
        onSearchPage: () => _openGlobalSearch(
            initialContentType: GlobalSearchContentType.timeRecord),
        onEscape: handleDesktopEscape,
        child: pageWithPopScope,
      ),
    );
  }

  /// 跨过午夜且用户仍停留在“今天”：推进到新的一天，并清掉属于旧日期的
  /// 待分配选择 / 刷子状态，避免下一次点击把数据写进昨天。
  void _handleDayChanged(DateTime previousDay, DateTime today) {
    if (!mounted) return;
    context.read<TimeProvider>().advanceToTodayIfNeeded(now: today);
  }

  Widget _buildTimeLabelRow(int h) {
    return Container(
      width: AppSizes.gridTimeAxis,
      height: AppSizes.gridRow,
      alignment: Alignment.center,
      child: Text(
        "${h.toString().padLeft(2, '0')}:00",
        style: AppText.gridLabel.copyWith(
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }

  Future<void> _saveCategoryPanelWidth(
      DesktopLayoutProvider layout, double? width) async {
    final version = ++_categoryResizeVersion;
    try {
      if (width == null) {
        await layout.resetCategoryPanelWidth();
      } else {
        await layout.setCategoryPanelWidth(width);
      }
    } on Object {
      if (mounted) {
        showAppSnackBar(
          context,
          '保存事件栏宽度失败，请重试',
          interruptUndo: true,
        );
      }
    } finally {
      if (mounted && version == _categoryResizeVersion) {
        setState(() => _categoryDragWidth = null);
      }
    }
  }

  Widget _buildCategoryResizeHandle(
      DesktopLayoutProvider layout, double width, double maxWidth) {
    final surfaces = AppSurfaces.of(context);
    void adjust(double delta) {
      final next = (width + delta)
          .clamp(AppSizes.categoryPanelMinWidth, maxWidth)
          .toDouble();
      setState(() => _categoryDragWidth = next);
      unawaited(_saveCategoryPanelWidth(layout, next));
    }

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
            adjust(AppSpacing.lg),
        const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
            adjust(-AppSpacing.lg),
        const SingleActivator(LogicalKeyboardKey.home): () =>
            unawaited(_saveCategoryPanelWidth(layout, null)),
      },
      child: Focus(
        child: Builder(builder: (context) {
          final focused = Focus.of(context).hasFocus;
          return Semantics(
            label: '事件栏宽度',
            value: '${width.round()}',
            increasedValue:
                '${(width + AppSpacing.lg).clamp(AppSizes.categoryPanelMinWidth, maxWidth).round()}',
            decreasedValue:
                '${(width - AppSpacing.lg).clamp(AppSizes.categoryPanelMinWidth, maxWidth).round()}',
            onIncrease: () => adjust(AppSpacing.lg),
            onDecrease: () => adjust(-AppSpacing.lg),
            child: Tooltip(
              message: '拖动调节事件栏宽度；双击恢复默认。方向键可微调',
              child: MouseRegion(
                cursor: SystemMouseCursors.resizeLeftRight,
                child: GestureDetector(
                  key: const ValueKey('category-panel-resize'),
                  behavior: HitTestBehavior.opaque,
                  onTap: () => Focus.of(context).requestFocus(),
                  onDoubleTap: () =>
                      unawaited(_saveCategoryPanelWidth(layout, null)),
                  onHorizontalDragStart: (_) {
                    Focus.of(context).requestFocus();
                    ++_categoryResizeVersion;
                    setState(() => _categoryDragWidth = width);
                  },
                  onHorizontalDragUpdate: (details) => setState(() {
                    _categoryDragWidth =
                        ((_categoryDragWidth ?? width) - details.delta.dx)
                            .clamp(AppSizes.categoryPanelMinWidth, maxWidth)
                            .toDouble();
                  }),
                  onHorizontalDragEnd: (_) => unawaited(
                      _saveCategoryPanelWidth(layout, _categoryDragWidth)),
                  onHorizontalDragCancel: () =>
                      setState(() => _categoryDragWidth = null),
                  child: Container(
                    width: AppSpacing.sm,
                    color: focused
                        ? context.wallpaperFill(
                            Theme.of(context).colorScheme.primaryContainer)
                        : surfaces.sidebar,
                    alignment: Alignment.center,
                    child: Container(
                      width: AppSizes.border,
                      height: AppSizes.minTapTarget,
                      color: focused
                          ? Theme.of(context).colorScheme.primary
                          : surfaces.border,
                    ),
                  ),
                ),
              ),
            ),
          );
        }),
      ),
    );
  }

  Widget _buildCategorySidebar(TimeProvider provider) {
    final surfaces = AppSurfaces.of(context);
    final activeCategories = provider.activeCategories;

    return Container(
      color: surfaces.sidebar,
      child: Column(
        children: [
          TemplateBar(
            provider: provider,
            // 刷子模式替换掉「模板 + 设置」标题行，语音/昨天/模板都不受影响
            headerOverride: _isBrushMode
                ? BrushModeCard(
                    label: _currentBrushLabel(provider),
                    onExit: _exitBrushMode,
                  )
                : null,
            onTemplateTap: (template) => _onTemplateTap(template, provider),
            onManageTap: () => _showTemplateManageSheet(provider),
            onCopyYesterdayTap: () => _onCopyYesterday(provider),
            onVoiceTap: Platform.isAndroid
                ? () => VoiceScheduleSheet.show(
                      context,
                      provider: provider,
                      baseDate: provider.currentDate,
                    )
                : null,
          ),
          Expanded(
            child: isDesktopPlatform
                ? _buildDesktopCategoryGrid(provider)
                : ReorderableListView.builder(
                    scrollController: _categoryScrollController,
                    // 1. 核心排序逻辑
                    itemCount: activeCategories.length,
                    onReorderItem: (oldIndex, newIndex) {
                      provider.reorderCategories(oldIndex, newIndex);
                    },

                    // 2. 补齐底部添加按钮与已归档入口
                    footer: Column(
                      children: [
                        _buildAddCategoryButton(provider),
                        _buildArchivedEntry(provider),
                      ],
                    ),

                    // 3. 列表项构建
                    itemBuilder: (context, index) {
                      final category = activeCategories[index];
                      return ListItemEntrance(
                        // ReorderableListView 要求直接子节点带 key。
                        key: ValueKey('category-entry-${category.id}'),
                        playing: _enteringCategoryId == category.id,
                        onEnd: () => _clearEnteringCategory(category.id),
                        child: _buildSlidableCategory(index, provider),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildAddCategoryButton(TimeProvider provider,
      {bool showLabel = false}) {
    final surfaces = AppSurfaces.of(context);
    return Padding(
      padding: const EdgeInsets.all(AppSpacing.sm),
      child: Tooltip(
        message: '添加事件',
        child: OutlinedButton(
          onPressed: () => _showCategoryDialog(context, provider),
          style: OutlinedButton.styleFrom(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
            backgroundColor: surfaces.card,
            side: BorderSide(color: surfaces.border),
            shape: const RoundedRectangleBorder(
                borderRadius: AppRadius.controlAll),
          ),
          child: showLabel
              ? const Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.add, size: AppSpacing.xl),
                    SizedBox(width: AppSpacing.sm),
                    Text('添加事件'),
                  ],
                )
              : const Icon(Icons.add, size: AppSpacing.xl),
        ),
      ),
    );
  }

  Widget _buildArchivedEntry(TimeProvider provider, {bool showLabel = false}) {
    final count = provider.archivedCategories.length;
    if (count == 0) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(
          AppSpacing.sm, 0, AppSpacing.sm, AppSpacing.sm),
      child: TextButton.icon(
        onPressed: () => Navigator.of(context).push(
          MaterialPageRoute(
            builder: (context) => ArchivedEventsScreen(provider: provider),
          ),
        ),
        icon: const Icon(Icons.inventory_2_outlined, size: 18),
        label: Text(showLabel ? '已归档 · $count' : '已归档 ($count)'),
        style: TextButton.styleFrom(
          minimumSize: const Size.fromHeight(40),
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
        ),
      ),
    );
  }

  Widget _buildDesktopCategoryGrid(TimeProvider provider) {
    return LayoutBuilder(builder: (context, constraints) {
      final available = constraints.maxWidth - AppSpacing.sm;
      final activeCategories = provider.activeCategories;
      final minTileWidth = AppSizes.desktopCategoryTileMinWidth *
          MediaQuery.textScalerOf(context).scale(AppText.caption.fontSize!) /
          AppText.caption.fontSize!;
      final columns = ((available + AppSpacing.sm) /
              (minTileWidth + AppSpacing.sm))
          .floor()
          .clamp(
              1, activeCategories.isEmpty ? 1 : activeCategories.length);
      final tileWidth = (available - (columns - 1) * AppSpacing.sm) / columns;
      final wrap = ReorderableWrap(
        // 不能传 controller：与 ignorePrimaryScrollController 同时出现会让
        // reorderables 走「裸 Wrap」分支、丢掉 SingleChildScrollView，导致
        // 展开分组撑高后无法滚动（桌面端）。留空由包内部自建滚动视图。
        ignorePrimaryScrollController: true,
        padding: const EdgeInsets.all(AppSpacing.xs),
        spacing: AppSpacing.sm,
        runSpacing: AppSpacing.xs,
        needsLongPressDraggable: false,
        // 默认反馈会套旧 material 的 Material，拖动时子项里的 InkWell 会断言。
        buildDraggableFeedback: materialUiDraggableFeedback,
        onReorder: provider.reorderCategories,
        footer: SizedBox(
          width: available,
          child: Column(
            children: [
              _buildAddCategoryButton(provider,
                  showLabel:
                      available >= AppSizes.desktopCategoryPanelDefaultWidth),
              _buildArchivedEntry(provider,
                  showLabel:
                      available >= AppSizes.desktopCategoryPanelDefaultWidth),
            ],
          ),
        ),
        children: [
          for (var index = 0; index < activeCategories.length; index++)
            ListItemEntrance(
              key: ValueKey(
                  'category-tile-entry-${activeCategories[index].id}'),
              playing: _enteringCategoryId == activeCategories[index].id,
              onEnd: () =>
                  _clearEnteringCategory(activeCategories[index].id),
              child: SizedBox(
                key: ValueKey('category-tile-${activeCategories[index].id}'),
                width: tileWidth,
                child: _buildSlidableCategory(index, provider),
              ),
            ),
        ],
      );

      // reorderables 仍在读旧的 MaterialLocalizations，必须包一层兼容桥。
      return LegacyMaterialBridge(child: wrap);
    });
  }

  /// 入场动画播完清掉标记，避免排序 / 重建时重复播。
  void _clearEnteringCategory(String? id) {
    if (id == null || _enteringCategoryId != id) return;
    setState(() => _enteringCategoryId = null);
  }

  Widget _buildSlidableCategory(int index, TimeProvider provider) {
    final category = provider.activeCategories[index];
    return Slidable(
      // Slidable 必须有唯一的 Key 才能在排序时保持状态
      key: ValueKey('slidable_${category.id}'),
      // 桌面横向拖动用于跨列排序，删除由右键菜单提供。
      enabled: !isDesktopPlatform,

      // 配置左滑删除按钮
      endActionPane: category.name == TimeProvider.temporaryCategoryName
          ? null
          : ActionPane(
              motion: const DrawerMotion(),
              extentRatio: 0.6, // 侧滑展开的宽度比例
              children: [
                SlidableAction(
                  onPressed: (context) =>
                      _deleteCategory(context, index, category, provider),
                  backgroundColor: AppSemanticColors.danger,
                  foregroundColor:
                      AppSemanticColors.onColor(AppSemanticColors.danger),
                  icon: Icons.delete,
                  label: '删除',
                  borderRadius: AppRadius.badgeAll,
                ),
              ],
            ),

      // 包装原有的分类 UI
      child: _buildCategoryItem(index, category, provider),
    );
  }

  Widget _buildCategoryItem(int catIndex, Category cat, TimeProvider provider) {
    bool isExpanded = provider.getCategoryExpandState(cat.id);
    bool isTemporary = cat.name == TimeProvider.temporaryCategoryName;
    // 事件名显示方式：本机偏好，未注册 Provider 时按默认两行
    final labelStyle = context.watch<EventLabelStyleProvider?>()?.style ??
        EventLabelStyle.twoLines;
    // 侧栏底下是 surfaces.subtle：半透明分类色要先合成，对比度才算得对
    final sidebarSurface = AppSurfaces.of(context).subtle;
    final subBg = AppSemanticColors.tint(cat.color, sidebarSurface, 0.6);
    final onSubBg = AppSemanticColors.onColor(subBg);
    final editBg = AppSemanticColors.tint(cat.color, sidebarSurface, 0.4);
    final onEditBg = AppSemanticColors.onColor(editBg);
    // 刷子选中态：外框 + 勾选图标用 primary 压到当前底色上可读的版本
    final brushActive = _isActiveBrushCategory(cat);
    final brushOutline = AppSemanticColors.readableOn(
        Theme.of(context).colorScheme.primary, cat.color);
    final subBrushOutline = AppSemanticColors.readableOn(
        Theme.of(context).colorScheme.primary, subBg);

    return Column(
      children: [
        // 事件项 - 使用 Row 将展开按钮和事件分开
        Container(
          margin: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
          child: Row(
            children: [
              // 展开按钮 - 使用 Listener 处理原始点击，避免与 Slidable/Reorderable 手势冲突
              // 通过记录 down 位置过滤拖动操作，只有 down/up 位置接近才视为点击
              if (!isTemporary)
                _ExpandButton(
                  isExpanded: isExpanded,
                  onTap: () {
                    final currentExpanded =
                        provider.getCategoryExpandState(cat.id);
                    provider.setCategoryExpandState(cat.id, !currentExpanded);
                  },
                ),
              // 事件主体 - 可点击分配分类（无时间选择时改为进入刷子模式）
              Expanded(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => isTemporary
                      ? _showTemporaryEventDialog(provider)
                      : _handleCategoryTap(cat),
                  onSecondaryTapDown: isDesktopPlatform
                      ? (details) => _showCategoryContextMenu(
                            details.globalPosition,
                            catIndex,
                            cat,
                            provider,
                          )
                      : null,
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
                    decoration: BoxDecoration(
                      // 分类色保持不变，激活只加外框和勾选图标
                      color: cat.color,
                      borderRadius: AppRadius.badgeAll,
                      border: brushActive
                          ? Border.all(color: brushOutline, width: 2)
                          : null,
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        if (brushActive) ...[
                          Icon(Icons.check_circle,
                              size: 14, color: brushOutline),
                          const SizedBox(width: AppSpacing.xs),
                        ],
                        Flexible(
                          child: EventLabelText(
                            text: cat.name,
                            textAlign: TextAlign.center,
                            maxLines: labelStyle.maxLines,
                            detail: cat.subCategories.isEmpty
                                ? null
                                : '${cat.subCategories.length} 个子事件',
                            style: AppText.caption.copyWith(
                              fontWeight: FontWeight.w500,
                              color: AppSemanticColors.onColor(cat.color),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        // 展开后显示子事件
        if (isExpanded && !isTemporary)
          Padding(
            padding: const EdgeInsets.only(left: 8.0, right: 4.0),
            child: Column(
              children: [
                ...cat.subCategories.asMap().entries.map((entry) {
                  String subCat = entry.value;
                  final subActive = _isActiveBrushSubCategory(cat, subCat);
                  return InkWell(
                    onTap: () => _handleCategoryTap(cat, subLabel: subCat),
                    child: Container(
                      margin: const EdgeInsets.symmetric(vertical: 2),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 4, vertical: 6),
                      decoration: BoxDecoration(
                        color: subBg,
                        borderRadius: AppRadius.gridAll,
                        border: Border.all(
                          color: subActive
                              ? subBrushOutline
                              : AppSemanticColors.onColorMuted(subBg),
                          width: subActive ? 2 : 1,
                        ),
                      ),
                      child: Row(
                        children: [
                          if (subActive) ...[
                            Icon(Icons.check_circle,
                                size: 12, color: subBrushOutline),
                            const SizedBox(width: AppSpacing.xs),
                          ] else
                            const SizedBox(width: 4),
                          Expanded(
                            child: EventLabelText(
                              text: subCat,
                              textAlign: TextAlign.left,
                              maxLines: labelStyle.maxLines,
                              style: AppText.badge.copyWith(
                                fontWeight: FontWeight.normal,
                                color: onSubBg,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                }),
                GestureDetector(
                  onTap: () => _showCategoryDialog(context, provider,
                      index: catIndex, existingCat: cat),
                  child: Container(
                    margin: const EdgeInsets.symmetric(vertical: 2),
                    padding:
                        const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                    decoration: BoxDecoration(
                      color: editBg,
                      borderRadius: AppRadius.gridAll,
                      border: Border.all(
                        color: AppSemanticColors.onColorMuted(editBg),
                        width: 1,
                      ),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.edit, color: onEditBg, size: 14),
                        const SizedBox(width: 4),
                        Text('编辑',
                            style: AppText.badge.copyWith(
                                fontWeight: FontWeight.normal,
                                color: onEditBg)),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  void _assignCategory(Category cat, TimeProvider provider) {
    if (_selectionStart != null && _selectionEnd != null) {
      int s =
          _selectionStart! < _selectionEnd! ? _selectionStart! : _selectionEnd!;
      int e =
          _selectionStart! < _selectionEnd! ? _selectionEnd! : _selectionStart!;
      Set<int> rangeIndices = {};
      for (int i = s; i <= e; i++) {
        rangeIndices.add(i);
      }
      provider.assignCategoryToSlots(rangeIndices, cat, date: _selectionDate);
      setState(() {
        _selectionStart = null;
        _selectionEnd = null;
        _selectionDate = null;
      });
      _syncSelectionPreview();
    } else {
      showAppSnackBar(
        context,
        "请先在左侧网格中选择时间块",
        duration: const Duration(seconds: 2),
      );
    }
  }

  void _assignSubCategory(Category cat, String subCat, TimeProvider provider) {
    if (_selectionStart != null && _selectionEnd != null) {
      int s =
          _selectionStart! < _selectionEnd! ? _selectionStart! : _selectionEnd!;
      int e =
          _selectionStart! < _selectionEnd! ? _selectionEnd! : _selectionStart!;
      Set<int> rangeIndices = {};
      for (int i = s; i <= e; i++) {
        rangeIndices.add(i);
      }
      provider.assignCategoryToSlots(rangeIndices, cat,
          subLabel: subCat, date: _selectionDate);
      setState(() {
        _selectionStart = null;
        _selectionEnd = null;
        _selectionDate = null;
      });
      _syncSelectionPreview();
    } else {
      showAppSnackBar(
        context,
        "请先在左侧网格中选择时间块",
        duration: const Duration(seconds: 2),
      );
    }
  }

  void _showTemporaryEventDialog(TimeProvider provider) {
    if (_selectionStart == null || _selectionEnd == null) {
      showAppSnackBar(
        context,
        "请先在左侧网格中选择时间块",
        duration: const Duration(seconds: 2),
      );
      return;
    }

    final nameController = TextEditingController();

    showDialog(
      context: context,
      // 输入类弹窗不响应遮罩点击：键盘弹起后弹窗上移、上方遮罩变大，
      // 手滑点到就会连输入一起丢掉。
      barrierDismissible: false,
      builder: (context) {
        return AlertDialog(
          title: const Text("请输入临时事件名称"),
          content: TextField(
            controller: nameController,
            onTapOutside: dismissKeyboardOnTapOutside,
            decoration: const InputDecoration(hintText: "名称尽量短"),
            autofocus: true,
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text("取消"),
            ),
            ElevatedButton(
              onPressed: () {
                final name = nameController.text.trim();
                if (name.isNotEmpty &&
                    name == TimeProvider.deletedCategoryName) {
                  showAppSnackBar(
                    context,
                    '“已删除”为系统保留名称，不能作为临时事件名称',
                  );
                  return;
                }
                if (name.isNotEmpty) {
                  Category tempCat = Category(
                      name: nameController.text,
                      color: AppSemanticColors.neutral);
                  _assignCategory(tempCat, provider);
                  Navigator.pop(context);
                }
              },
              child: const Text("确认"),
            ),
          ],
        );
      },
    ).whenComplete(() => nameController.dispose());
  }

  void _showSubCategoryMenu({
    required BuildContext context,
    required String subCat,
    required VoidCallback onRename,
    required VoidCallback onDelete,
    required bool canMove,
    required String currentCategoryId,
    required List<Category> allCategories,
    required bool Function(
            String fromCategoryId, String toCategoryId, String name)
        onMove,
  }) {
    showModalBottomSheet(
      context: context,
      // 底部弹层的底色是 surfaces.card；亮红 #FE4A49 压在其上只有约 3.3:1
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: const Text('重命名'),
              onTap: () {
                Navigator.pop(context);
                onRename();
              },
            ),
            ListTile(
              leading: Icon(Icons.delete_outline,
                  color: AppSemanticColors.readableOn(
                      AppSemanticColors.danger, AppSurfaces.of(context).card)),
              title: Text('删除',
                  style: TextStyle(
                      color: AppSemanticColors.readableOn(
                          AppSemanticColors.danger,
                          AppSurfaces.of(context).card))),
              onTap: () {
                // 只改编辑对话框里的草稿列表，点「保存修改」才落盘、
                // 取消整份丢弃，因此不弹确认也不需要撤销入口。
                Navigator.pop(context);
                onDelete();
              },
            ),
            if (canMove)
              ListTile(
                leading: const Icon(Icons.move_to_inbox),
                title: const Text('移动到...'),
                onTap: () {
                  Navigator.pop(context);
                  _showMoveSubCategoryDialog(
                    context: context,
                    subCat: subCat,
                    currentCategoryId: currentCategoryId,
                    allCategories: allCategories,
                    onMove: onMove,
                  );
                },
              ),
          ],
        ),
      ),
    );
  }

  Future<String?> _promptSubCategoryRename(
    BuildContext context,
    String currentName,
    Iterable<String> names,
  ) {
    var input = currentName;
    String? error;
    return showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setState) {
          void submit() {
            final value = input.trim();
            final duplicate = names.any((name) =>
                name != currentName &&
                name.trim().toLowerCase() == value.toLowerCase());
            if (value.isEmpty || duplicate) {
              setState(() => error =
                  value.isEmpty ? '子事件名称不能为空' : '子事件“$value”重复，请使用其他名称');
              return;
            }
            Navigator.pop(dialogContext, value);
          }

          return AlertDialog(
            title: const Text('重命名子事件'),
            content: TextFormField(
              initialValue: currentName,
              autofocus: true,
              onTapOutside: dismissKeyboardOnTapOutside,
              onChanged: (value) => input = value,
              onFieldSubmitted: (_) => submit(),
              decoration: InputDecoration(
                labelText: '子事件名称',
                helperText: '保存后更新本机已有记录、目标和模板；远端历史请先同步到本机',
                helperMaxLines: 3,
                errorText: error,
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('取消'),
              ),
              FilledButton(onPressed: submit, child: const Text('确定')),
            ],
          );
        },
      ),
    );
  }

  void _showMoveSubCategoryDialog({
    required BuildContext context,
    required String subCat,
    required String currentCategoryId,
    required List<Category> allCategories,
    required bool Function(
            String fromCategoryId, String toCategoryId, String name)
        onMove,
  }) {
    String? selectedCategoryId;

    showDialog(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('移动到...'),
          content: RadioGroup<String>(
            groupValue: selectedCategoryId,
            onChanged: (value) {
              setDialogState(() => selectedCategoryId = value);
            },
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: allCategories
                  .where((c) => c.id != currentCategoryId)
                  .map((category) => RadioListTile<String>(
                        title: Text(category.name),
                        value: category.id,
                      ))
                  .toList(),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: selectedCategoryId == null
                  ? null
                  : () {
                      final targetCat = allCategories
                          .firstWhere((c) => c.id == selectedCategoryId);
                      final moved = onMove(
                          currentCategoryId, selectedCategoryId!, subCat);
                      Navigator.pop(context);
                      // 弹层已经 pop，这里必须用 State 的 context 展示提示。
                      showAppSnackBar(
                        this.context,
                        moved
                            ? '已将"$subCat"移动到${targetCat.name}'
                            : '移动失败，请检查事件是否已变化或目标中已有同名子事件',
                        duration: const Duration(seconds: 2),
                      );
                    },
              child: const Text('移动'),
            ),
          ],
        ),
      ),
    );
  }

  void _showCategoryDialog(BuildContext context, TimeProvider provider,
      {int? index, Category? existingCat}) {
    final colorScheme = Theme.of(context).colorScheme;
    final surfaces = AppSurfaces.of(context);
    bool isEdit = index != null && existingCat != null;
    // 保存后靠差集找出这次新建的分类，只给它播一次入场动画。
    final knownCategoryIds =
        provider.categories.map((category) => category.id).toSet();

    String catName = isEdit ? existingCat.name : '';
    String? saveError;
    Color selectedColor =
        isEdit ? existingCat.color : AppSemanticColors.palette.first;
    List<String> tempSubCategories =
        isEdit ? List.from(existingCat.subCategories) : [];
    List<String> tempHiddenSubCategories =
        isEdit ? List.from(existingCat.hiddenSubCategories) : [];
    Category? expectedCategory = existingCat;
    final Category? archiveTarget = isEdit ? existingCat : null;
    // 只追踪用户明确发起的改名；排序、删除和新增不能凭位置推测。
    final originalNamesByCurrent = <String, String>{
      for (final name in [...tempSubCategories, ...tempHiddenSubCategories])
        name: name,
    };

    final nameController = TextEditingController(text: catName);
    final subCatController = TextEditingController();

    String currentHex = (selectedColor.toARGB32())
        .toRadixString(16)
        .toUpperCase()
        .padLeft(8, '0')
        .substring(2);
    final hexController = TextEditingController(text: currentHex);

    final navigator = Navigator.of(context, rootNavigator: true);
    final route = DialogRoute<void>(
      context: context,
      themes: InheritedTheme.capture(from: context, to: navigator.context),
      barrierColor: DialogTheme.of(context).barrierColor ??
          Theme.of(context).dialogTheme.barrierColor ??
          Colors.black54,
      // 输入类弹窗不响应遮罩点击：键盘弹起后弹窗上移、上方遮罩变大，
      // 手滑点到就会连输入一起丢掉。
      barrierDismissible: false,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) {
          void addSubCategory(String rawValue) {
            final value = rawValue.trim();
            if (value.isEmpty) {
              setDialogState(() => saveError = '子事件名称不能为空');
              return;
            }
            final key = value.toLowerCase();
            final duplicated = [
              ...tempSubCategories,
              ...tempHiddenSubCategories,
            ].any((item) => item.trim().toLowerCase() == key);
            if (duplicated) {
              setDialogState(() => saveError = '子事件“$value”重复，请保留一个');
              return;
            }
            setDialogState(() {
              saveError = null;
              tempSubCategories.add(value);
              subCatController.clear();
            });
          }

          void showSubCategoryMenu(String subCat, int subIndex) {
            _showSubCategoryMenu(
              context: context,
              subCat: subCat,
              currentCategoryId: existingCat?.id ?? '',
              allCategories: provider.activeCategories,
              canMove: isEdit && originalNamesByCurrent[subCat] == subCat,
              onRename: () async {
                final value = await _promptSubCategoryRename(
                  context,
                  subCat,
                  [...tempSubCategories, ...tempHiddenSubCategories],
                );
                if (!context.mounted || value == null || value == subCat) {
                  return;
                }
                setDialogState(() {
                  saveError = null;
                  final original = originalNamesByCurrent.remove(subCat);
                  tempSubCategories[subIndex] = value;
                  if (original != null) {
                    originalNamesByCurrent[value] = original;
                  }
                });
              },
              onDelete: () => setDialogState(() {
                saveError = null;
                tempSubCategories.removeAt(subIndex);
                originalNamesByCurrent.remove(subCat);
              }),
              onMove: (fromCategoryId, toCategoryId, name) {
                final sourceIndex = provider.categories
                    .indexWhere((category) => category.id == fromCategoryId);
                final destinationIndex = provider.categories
                    .indexWhere((category) => category.id == toCategoryId);
                if (sourceIndex < 0 ||
                    destinationIndex < 0 ||
                    provider.categories[sourceIndex].updatedAt !=
                        expectedCategory?.updatedAt) {
                  return false;
                }
                final destination = provider.categories[destinationIndex];
                if ([
                  ...destination.subCategories,
                  ...destination.hiddenSubCategories
                ].any((item) =>
                    item.trim().toLowerCase() == name.trim().toLowerCase())) {
                  return false;
                }
                provider.moveSubCategory(fromCategoryId, toCategoryId, name);
                final updated = provider.categories[sourceIndex];
                if (updated.subCategories.contains(name)) return false;
                setDialogState(() {
                  saveError = null;
                  tempSubCategories.remove(name);
                  originalNamesByCurrent.remove(name);
                  expectedCategory = updated;
                });
                return true;
              },
            );
          }

          return AlertDialog(
            title: SizedBox(
              width: MediaQuery.of(context).size.width * 0.8,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(isEdit ? '编辑事件' : '添加事件',
                      style: const TextStyle(fontWeight: FontWeight.bold)),
                  if (saveError != null) ...[
                    const SizedBox(height: AppSpacing.md),
                    Semantics(
                      liveRegion: true,
                      child: Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(AppSpacing.sm),
                        decoration: BoxDecoration(
                          color: colorScheme.errorContainer,
                          borderRadius: AppRadius.controlAll,
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(Icons.error_outline,
                                size: 20, color: colorScheme.onErrorContainer),
                            const SizedBox(width: AppSpacing.sm),
                            Expanded(
                              child: Text(
                                saveError!,
                                softWrap: true,
                                style: AppText.body.copyWith(
                                  color: colorScheme.onErrorContainer,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            content: SizedBox(
              width: MediaQuery.of(context).size.width * 0.8,
              child: SingleChildScrollView(
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // 1. 事件名称
                    TextField(
                      controller: nameController,
                      onTapOutside: dismissKeyboardOnTapOutside,
                      decoration: const InputDecoration(labelText: '事件名称'),
                      onChanged: (value) {
                        catName = value;
                        if (saveError != null) {
                          setDialogState(() => saveError = null);
                        }
                      },
                    ),
                    const SizedBox(height: 20),

                    // 2. 颜色选择器
                    Text('选择颜色:',
                        style: AppText.body.copyWith(
                          fontWeight: FontWeight.w500,
                        )),
                    _buildColorPalette(selectedColor, (color) {
                      setDialogState(() {
                        saveError = null;
                        selectedColor = color;
                        hexController.text = (color.toARGB32())
                            .toRadixString(16)
                            .toUpperCase()
                            .padLeft(8, '0')
                            .substring(2);
                      });
                    }),

                    // 3. 十六进制输入
                    TextField(
                      controller: hexController,
                      onTapOutside: dismissKeyboardOnTapOutside,
                      decoration: const InputDecoration(
                        labelText: '十六进制代码',
                        prefixText: '#',
                        border: InputBorder.none, // 移除自带下划线
                        isDense: true,
                      ),
                      onChanged: (value) {
                        // 用户逐字输入时先不打扰；只有达到完整长度后才校验。
                        final clean = value
                            .trim()
                            .replaceAll('#', '')
                            .replaceFirst(
                                RegExp(r'^0x', caseSensitive: false), '');
                        if (clean.length != 6 && clean.length != 8) return;

                        final parsed = AppSemanticColors.parseOpaqueHex(value);
                        if (parsed == null) {
                          showAppSnackBar(
                            context,
                            '请输入合法的6位/8位十六进制颜色值（如 #FFFFFF 或 #FFFFFFFF，透明度会被忽略）',
                          );
                          return;
                        }
                        setDialogState(() {
                          saveError = null;
                          selectedColor = parsed;
                        });
                      },
                    ),

                    // 统一的单分隔线
                    const Divider(height: 1, thickness: 1),
                    const SizedBox(height: 15),

                    // 4. 子事件区域
                    Text('编辑子事件 (点击管理，拖动到下方隐藏)',
                        style: AppText.badge.copyWith(
                          fontWeight: FontWeight.normal,
                          color: colorScheme.onSurfaceVariant,
                        )),
                    const SizedBox(height: 10),

                    // 子事件列表
                    if (tempSubCategories.isNotEmpty)
                      _ReorderableChipWrap(
                        items: tempSubCategories,
                        color: selectedColor,
                        onReorder: (oldIndex, newIndex) {
                          setDialogState(() {
                            saveError = null;
                            final item = tempSubCategories.removeAt(oldIndex);
                            tempSubCategories.insert(newIndex, item);
                          });
                        },
                        onTap: showSubCategoryMenu,
                        onSecondaryTap:
                            isDesktopPlatform ? showSubCategoryMenu : null,
                      ),

                    // 隐藏区域
                    const SizedBox(height: 10),
                    DragTarget<String>(
                      onWillAcceptWithDetails: (details) {
                        return tempSubCategories.contains(details.data);
                      },
                      onAcceptWithDetails: (details) {
                        setDialogState(() {
                          saveError = null;
                          tempSubCategories.remove(details.data);
                          tempHiddenSubCategories.add(details.data);
                        });
                      },
                      builder: (context, candidateData, rejectedData) {
                        final isHovering = candidateData.isNotEmpty;
                        // 拖拽区的底是 surfaces.subtle 上一层的 warning 淡色；
                        // 文案/图标在"hover"态下不能再直接用 warning 原色（同色系低对比），
                        // 先合成底面再取可读色。
                        final hoverBg = AppSemanticColors.tint(
                            AppSemanticColors.warning, surfaces.subtle, 0.3);
                        final hoverFg = AppSemanticColors.onTint(
                            AppSemanticColors.warning, surfaces.subtle,
                            alpha: 0.3);
                        return Container(
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 12),
                          decoration: BoxDecoration(
                            color: isHovering ? hoverBg : surfaces.subtle,
                            borderRadius: AppRadius.controlAll,
                            border: Border.all(
                              color: isHovering
                                  ? AppSemanticColors.readableOn(
                                      AppSemanticColors.warning, hoverBg)
                                  : surfaces.border,
                              width: 1,
                            ),
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(Icons.visibility_off,
                                  color: isHovering
                                      ? hoverFg
                                      : colorScheme.onSurfaceVariant,
                                  size: 16),
                              const SizedBox(width: 8),
                              Text(
                                isHovering ? '释放以隐藏' : '拖动子事件到此处隐藏',
                                style: AppText.caption.copyWith(
                                  color: isHovering
                                      ? hoverFg
                                      : colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),

                    // 5. 添加子事件输入
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: subCatController,
                            onTapOutside: dismissKeyboardOnTapOutside,
                            decoration: const InputDecoration(
                                hintText: '添加子事件', isDense: true),
                            onSubmitted: addSubCategory,
                          ),
                        ),
                        IconButton(
                          tooltip: '添加子事件',
                          icon: Icon(Icons.add_circle,
                              color: Theme.of(context).colorScheme.primary),
                          onPressed: () =>
                              addSubCategory(subCatController.text),
                        ),
                      ],
                    ),

                    // 6. 隐藏的子事件区域
                    if (tempHiddenSubCategories.isNotEmpty) ...[
                      const SizedBox(height: 15),
                      const Divider(height: 1, thickness: 1),
                      const SizedBox(height: 10),
                      Text('已隐藏的子事件 (点击恢复)',
                          style: AppText.badge.copyWith(
                            fontWeight: FontWeight.normal,
                            color: colorScheme.onSurfaceVariant,
                          )),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8.0,
                        runSpacing: 8.0,
                        children: tempHiddenSubCategories.map((hiddenSubCat) {
                          return ActionChip(
                            avatar: Icon(Icons.restore,
                                size: 14, color: colorScheme.onSurfaceVariant),
                            label: Text(hiddenSubCat,
                                style: AppText.caption.copyWith(
                                  color: colorScheme.onSurfaceVariant,
                                )),
                            backgroundColor: surfaces.subtle,
                            onPressed: () {
                              setDialogState(() {
                                saveError = null;
                                tempHiddenSubCategories.remove(hiddenSubCat);
                                tempSubCategories.add(hiddenSubCat);
                              });
                            },
                            shape: const RoundedRectangleBorder(
                                borderRadius: AppRadius.badgeAll),
                            side: BorderSide(color: surfaces.border),
                          );
                        }).toList(),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            actions: [
              if (archiveTarget != null &&
                  archiveTarget.name != TimeProvider.temporaryCategoryName)
                TextButton(
                  onPressed: () async {
                    final confirmed = await showDialog<bool>(
                      context: context,
                      builder: (dialogContext) => AlertDialog(
                        title: const Text('归档事件'),
                        content: Text(
                            '归档后「${archiveTarget.name}」和它的子事件会从首页收起，'
                            '历史记录仍按原事件统计，不会进「临时」。可以随时在「已归档」里恢复。'),
                        actions: [
                          TextButton(
                            onPressed: () =>
                                Navigator.pop(dialogContext, false),
                            child: const Text('取消'),
                          ),
                          ElevatedButton(
                            onPressed: () =>
                                Navigator.pop(dialogContext, true),
                            child: const Text('归档'),
                          ),
                        ],
                      ),
                    );
                    if (confirmed != true || !context.mounted) return;
                    if (!provider.setCategoryArchived(archiveTarget.id, true)) {
                      setDialogState(() => saveError = '归档失败，请稍后重试');
                      return;
                    }
                    if (_brushCategoryId == archiveTarget.id) {
                      _leaveBrushAndClearSelection();
                    }
                    if (context.mounted) Navigator.pop(context);
                    if (mounted) {
                      showAppSnackBar(
                          this.context, '已归档「${archiveTarget.name}」');
                    }
                  },
                  child: const Text('归档'),
                ),
              TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('取消')),
              ElevatedButton(
                onPressed: () {
                  final currentIndex = isEdit
                      ? provider.categories.indexWhere(
                          (category) => category.id == existingCat.id)
                      : -1;
                  final newCat = Category(
                    id: isEdit ? existingCat.id : null,
                    name: catName,
                    color: selectedColor,
                    subCategories: tempSubCategories,
                    hiddenSubCategories: tempHiddenSubCategories,
                  );
                  final result = isEdit
                      ? provider.updateCategoryWithResult(
                          currentIndex,
                          newCat,
                          expectedCategory: expectedCategory,
                          subCategoryRenames: {
                            for (final entry in originalNamesByCurrent.entries)
                              if (entry.key != entry.value)
                                entry.value: entry.key,
                          },
                        )
                      : provider.addCategoryWithResult(newCat);
                  if (!result.isSuccess) {
                    setDialogState(
                        () => saveError = result.error ?? '事件保存失败，请稍后重试');
                    return;
                  }
                  if (!isEdit) {
                    for (final category in provider.categories) {
                      if (knownCategoryIds.contains(category.id)) continue;
                      setState(() => _enteringCategoryId = category.id);
                      break;
                    }
                  }
                  Navigator.pop(context);
                },
                child: Text(isEdit ? '保存修改' : '确认添加'),
              ),
            ],
          );
        },
      ),
    );
    navigator.push(route);
    // push 的返回值在 pop 时就完成；completed 要等退场动画与子树销毁。
    route.completed.whenComplete(() {
      nameController.dispose();
      subCatController.dispose();
      hexController.dispose();
    });
  }

  Widget _buildColorPalette(
      Color currentColor, Function(Color) onColorChanged) {
    // 生成一个颜色矩阵：水平是色调，垂直是亮度
    // 分类自定义颜色的色相基准，集中在语义色文件里
    final hues = AppSemanticColors.pickerHues;

    return Padding(
      padding: const EdgeInsets.all(8),
      child: Column(
        children: List.generate(8, (row) {
          return Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Row(
              children: List.generate(8, (col) {
                Color baseColor = hues[col];
                // 根据行数调整亮度
                double brightness = 0.3 + (row / 7) * 0.7;
                Color color = Color.lerp(
                  Colors.black,
                  baseColor,
                  brightness,
                )!;

                return Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 2),
                    child: GestureDetector(
                      onTap: () => onColorChanged(color),
                      child: Container(
                        height: 20,
                        decoration: BoxDecoration(
                          color: color,
                          border: Border.all(
                            color: currentColor == color
                                ? AppSemanticColors.onColor(color)
                                : Colors.transparent,
                            width: 2,
                          ),
                          borderRadius: AppRadius.gridAll,
                        ),
                      ),
                    ),
                  ),
                );
              }),
            ),
          );
        }),
      ),
    );
  }

  Widget _appBarIconButton({
    required IconData icon,
    required VoidCallback? onPressed,
    String? tooltip,
    double? iconSize,
    Widget? iconWidget,
    bool compact = false,
  }) {
    final size = iconSize ?? (compact ? 16.0 : 23.0);
    final minSide = compact ? 32.0 : 40.0;
    final minHeight = compact ? 40.0 : 48.0;
    return IconButton(
      onPressed: onPressed,
      tooltip: tooltip,
      padding: EdgeInsets.zero,
      visualDensity: VisualDensity.compact,
      constraints: BoxConstraints(minWidth: minSide, minHeight: minHeight),
      icon: iconWidget ?? Icon(icon, size: size),
    );
  }

  Widget _buildAppBarDateNav(TimeProvider provider, DateTime date) {
    final colorScheme = Theme.of(context).colorScheme;
    final dateLabel = '${date.month}月${date.day}日';
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _appBarIconButton(
          icon: Icons.arrow_back_ios,
          tooltip: '前一天',
          compact: true,
          onPressed: () {
            _leaveBrushAndClearSelection();
            provider.previousDay();
          },
        ),
        Flexible(
          child: GestureDetector(
            onTap: () => _showDatePicker(),
            child: Platform.isWindows
                ? _WindowsDateNavLabel(
                    text: dateLabel,
                    underlineColor: colorScheme.onSurfaceVariant,
                  )
                : Text(
                    dateLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      decoration: TextDecoration.underline,
                      decorationColor: colorScheme.onSurfaceVariant,
                    ),
                  ),
          ),
        ),
        _appBarIconButton(
          icon: Icons.arrow_forward_ios,
          tooltip: '后一天',
          compact: true,
          onPressed: () {
            _leaveBrushAndClearSelection();
            provider.nextDay();
          },
        ),
      ],
    );
  }

  List<Widget> _buildAppBarActions(
    TimeProvider provider,
    bool remoteViewEnabled,
  ) {
    // 临时打开隐藏页时多了返回键；窄窗口把工具收进菜单，为日期导航留出空间。
    if (ModalRoute.of(context)?.impliesAppBarDismissal == true &&
        MediaQuery.sizeOf(context).width < AppSizes.dialogMaxWidth) {
      return [
        _appBarIconButton(
          icon: Icons.search,
          tooltip: '搜索记录',
          onPressed: _openGlobalSearch,
        ),
        PopupMenuButton<_HomeToolbarAction>(
          tooltip: '记录工具',
          icon: const Icon(Icons.more_vert),
          onSelected: (action) {
            switch (action) {
              case _HomeToolbarAction.keyboardHelp:
                _showKeyboardShortcutHelp();
              case _HomeToolbarAction.undo:
                provider.undo();
              case _HomeToolbarAction.redo:
                provider.redo();
              case _HomeToolbarAction.remoteView:
                _leaveBrushAndClearSelection();
                provider.toggleRemoteScheduleView();
            }
          },
          itemBuilder: (context) => [
            if (isDesktopPlatform)
              const PopupMenuItem(
                value: _HomeToolbarAction.keyboardHelp,
                child: Text('键盘快捷键'),
              ),
            PopupMenuItem(
              value: _HomeToolbarAction.undo,
              enabled: provider.canUndo,
              child: Text('撤销'),
            ),
            if (isDesktopPlatform)
              PopupMenuItem(
                value: _HomeToolbarAction.redo,
                enabled: provider.canRedo,
                child: const Text('重做'),
              ),
            PopupMenuItem(
              value: _HomeToolbarAction.remoteView,
              child: Text(remoteViewEnabled ? '关闭对方日程' : '查看对方日程'),
            ),
          ],
        ),
      ];
    }
    return [
      if (isDesktopPlatform)
        _appBarIconButton(
          icon: Icons.keyboard_outlined,
          tooltip: '键盘快捷键',
          onPressed: _showKeyboardShortcutHelp,
        ),
      _appBarIconButton(
        icon: Icons.search,
        tooltip: desktopShortcutTooltip(
            context, '全局搜索', DesktopShortcutActionType.openSearch),
        onPressed: _openGlobalSearch,
      ),
      _appBarIconButton(
        icon: Icons.undo,
        tooltip: desktopShortcutTooltip(
            context, '撤销', DesktopShortcutActionType.undo),
        onPressed: provider.canUndo ? provider.undo : null,
      ),
      if (isDesktopPlatform)
        _appBarIconButton(
          icon: Icons.redo,
          tooltip: desktopShortcutTooltip(
              context, '重做', DesktopShortcutActionType.redo),
          onPressed: provider.canRedo ? provider.redo : null,
        ),
      _appBarIconButton(
        tooltip: remoteViewEnabled ? '关闭对方日程' : '查看对方日程',
        icon: Icons.people_outline,
        iconWidget: StreamBuilder<String>(
          stream: provider.scheduleGiteeSyncStream,
          initialData: '',
          builder: (context, snapshot) {
            final surfaces = AppSurfaces.of(context);
            final status = snapshot.data ?? '';
            return Tooltip(
              message: remoteViewEnabled
                  ? (status.isNotEmpty ? status : '点击关闭对方日程')
                  : '查看对方日程',
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Icon(
                    Icons.people_outline,
                    size: AppSizes.appBarActionIcon,
                    // 面板底色上的语义色要压到可读，否则 3.4:1 的蓝看不清
                    color: remoteViewEnabled
                        ? AppSemanticColors.readableOn(
                            AppSemanticColors.info, surfaces.panel)
                        : null,
                  ),
                  if (remoteViewEnabled)
                    Positioned(
                      right: -4,
                      top: -4,
                      child: Icon(Icons.check_circle,
                          size: 12,
                          color: AppSemanticColors.readableOn(
                              AppSemanticColors.info, surfaces.panel)),
                    ),
                ],
              ),
            );
          },
        ),
        onPressed: () {
          // 对方日程是只读的，刷子留在上面只会变成"拖了没反应"
          _leaveBrushAndClearSelection();
          provider.toggleRemoteScheduleView();
        },
      ),
      // 记录页不再提供同步动作：异常才出现红点，点击进同步中心。
      SyncStatusButton(
        modules: const [
          SyncModule.schedule,
          SyncModule.categories,
          SyncModule.googleCalendar,
        ],
        onPressed: _openSyncCenter,
      ),
    ];
  }

  void _openSyncCenter() {
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) =>
            const SyncCenterScreen(initialModule: SyncModule.schedule),
      ),
    );
  }

  void _goToPreviousDay() {
    if (!mounted) return;
    _leaveBrushAndClearSelection();
    context.read<TimeProvider>().previousDay();
  }

  void _goToNextDay() {
    if (!mounted) return;
    _leaveBrushAndClearSelection();
    context.read<TimeProvider>().nextDay();
  }

  void _goToToday() {
    if (!mounted) return;
    _leaveBrushAndClearSelection();
    final now = DateTime.now();
    context
        .read<TimeProvider>()
        .goToDate(DateTime(now.year, now.month, now.day));
  }

  void _openGlobalSearch(
      {GlobalSearchContentType initialContentType =
          GlobalSearchContentType.all}) {
    if (!mounted) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        settings: const RouteSettings(name: 'global-search'),
        builder: (_) =>
            GlobalSearchScreen(initialContentType: initialContentType),
      ),
    );
  }

  /// 桌面端 Esc 的处理顺序：先关页面内浮层，再退出刷子，最后清除选择。
  /// 返回 false 时交给根层处理 Dialog/BottomSheet 等临时路由。
  bool handleDesktopEscape() {
    if (!mounted) return false;
    if (_isDatePickerVisible) {
      setState(() => _isDatePickerVisible = false);
      return true;
    }
    if (_isBrushMode ||
        _selectionStart != null ||
        _selectionEnd != null ||
        _isBrushPointerDown) {
      _leaveBrushAndClearSelection();
      return true;
    }
    return false;
  }

  void _showKeyboardShortcutHelp() {
    if (mounted) DesktopShortcutSettingsScreen.open(context);
  }

  void _clearSelection() {
    _selectionStart = null;
    _selectionEnd = null;
    _selectionDate = null;
    _syncSelectionPreview();
  }

  /// 切日期 / 选日期前的统一收尾：退出刷子模式并清掉待分配的时间选择。
  void _leaveBrushAndClearSelection() {
    if (!mounted) return;
    setState(() {
      _brushCategoryId = null;
      _brushSubLabel = null;
      _endBrushStroke();
      _selectionStart = null;
      _selectionEnd = null;
      _selectionDate = null;
    });
    _syncSelectionPreview();
  }

  void _showDatePicker() {
    setState(() => _isDatePickerVisible = true);
  }

  void _onTemplateTap(ScheduleTemplate template, TimeProvider provider) {
    if (provider.hasTemplateConflictWithCurrentDay(template.id)) {
      _showApplyTemplateDialog(template, provider);
    } else {
      provider.applyTemplate(template.id, ApplyTemplateMode.fillEmptyOnly);
    }
  }

  void _onCopyYesterday(TimeProvider provider) {
    if (!provider.hasYesterdayToCopy) {
      showAppSnackBar(
        context,
        '昨天没有可复制的记录',
        duration: const Duration(seconds: 2),
      );
      return;
    }
    if (provider.hasCopyYesterdayConflict()) {
      _showCopyYesterdayDialog(provider);
    } else {
      provider.copyFromYesterday();
    }
  }

  void _showCopyYesterdayDialog(TimeProvider provider) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('复制昨天安排'),
        content: const Text('当天部分时段已有不同记录，请选择复制方式：'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () {
              provider.copyFromYesterday(mode: ApplyTemplateMode.fillEmptyOnly);
              Navigator.pop(context);
            },
            child: const Text('仅填充空白'),
          ),
          ElevatedButton(
            onPressed: () {
              provider.copyFromYesterday(mode: ApplyTemplateMode.replaceAll);
              Navigator.pop(context);
            },
            child: const Text('覆盖全天'),
          ),
        ],
      ),
    );
  }

  void _showApplyTemplateDialog(
      ScheduleTemplate template, TimeProvider provider) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('套用「${template.name}」'),
        content: const Text('当天部分时段已有不同记录，请选择套用方式：'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () {
              provider.applyTemplate(
                  template.id, ApplyTemplateMode.fillEmptyOnly);
              Navigator.pop(context);
            },
            child: const Text('仅填充空白'),
          ),
          ElevatedButton(
            onPressed: () {
              provider.applyTemplate(template.id, ApplyTemplateMode.replaceAll);
              Navigator.pop(context);
            },
            child: const Text('覆盖全天'),
          ),
        ],
      ),
    );
  }

  void _showTemplateManageSheet(TimeProvider provider) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: AppRadius.rCard),
      ),
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (context, setSheetState) {
            final colorScheme = Theme.of(context).colorScheme;
            final templates = provider.templates;
            return SafeArea(
              child: Padding(
                padding: EdgeInsets.only(
                  bottom: MediaQuery.of(context).viewInsets.bottom,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 16, 8, 8),
                      child: Row(
                        children: [
                          Text(
                            '模板管理',
                            style: AppText.pageTitle.copyWith(
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const Spacer(),
                          IconButton(
                            tooltip: '关闭',
                            icon: const Icon(Icons.close),
                            onPressed: () => Navigator.pop(context),
                          ),
                        ],
                      ),
                    ),
                    if (templates.isEmpty)
                      Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          '暂无模板，可从今日记录保存',
                          style: TextStyle(color: colorScheme.onSurfaceVariant),
                        ),
                      )
                    else
                      ConstrainedBox(
                        constraints: BoxConstraints(
                          maxHeight: MediaQuery.of(context).size.height * 0.4,
                        ),
                        child: ListView.separated(
                          shrinkWrap: true,
                          itemCount: templates.length,
                          separatorBuilder: (_, __) => const Divider(height: 1),
                          itemBuilder: (context, index) {
                            final t = templates[index];
                            return ListTile(
                              title: Text(t.name),
                              subtitle: Text('共 ${t.slots.length} 格'),
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  IconButton(
                                    tooltip: '重命名模板',
                                    icon: const Icon(Icons.edit_outlined,
                                        size: 20),
                                    onPressed: () {
                                      _showRenameTemplateDialog(
                                        t,
                                        provider,
                                        onRenamed: () => setSheetState(() {}),
                                      );
                                    },
                                  ),
                                  IconButton(
                                    tooltip: '删除模板',
                                    icon: Icon(Icons.delete_outline,
                                        size: 20,
                                        color: AppSemanticColors.readableOn(
                                            AppSemanticColors.danger,
                                            AppSurfaces.of(context).card)),
                                    onPressed: () {
                                      _deleteTemplate(
                                        t,
                                        provider,
                                        onDeleted: () => setSheetState(() {}),
                                      );
                                    },
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                      ),
                    Padding(
                      padding: const EdgeInsets.all(16),
                      child: SizedBox(
                        width: double.infinity,
                        child: ElevatedButton.icon(
                          style: ElevatedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(vertical: 12),
                          ),
                          icon: const Icon(Icons.save_alt),
                          label: const Text('从今日保存新模板'),
                          onPressed: () {
                            _showSaveTemplateDialog(
                              provider,
                              onSaved: () => setSheetState(() {}),
                            );
                          },
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  void _showSaveTemplateDialog(TimeProvider provider, {VoidCallback? onSaved}) {
    final nameController = TextEditingController();

    showDialog(
      context: context,
      // 输入类弹窗不响应遮罩点击：键盘弹起后弹窗上移、上方遮罩变大，
      // 手滑点到就会连输入一起丢掉。
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: const Text('保存为模板'),
        content: TextField(
          controller: nameController,
          onTapOutside: dismissKeyboardOnTapOutside,
          decoration: const InputDecoration(
            hintText: '例如：周一、工作日',
          ),
          autofocus: true,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          ElevatedButton(
            onPressed: () {
              final ok =
                  provider.saveTemplateFromCurrentDay(nameController.text);
              Navigator.pop(context);
              if (!ok) {
                showAppSnackBar(
                  this.context,
                  '今天还没有可保存的记录',
                  duration: const Duration(seconds: 2),
                );
              } else {
                onSaved?.call();
              }
            },
            child: const Text('保存'),
          ),
        ],
      ),
    ).whenComplete(() => nameController.dispose());
  }

  void _showRenameTemplateDialog(
    ScheduleTemplate template,
    TimeProvider provider, {
    VoidCallback? onRenamed,
  }) {
    final nameController = TextEditingController(text: template.name);

    showDialog(
      context: context,
      // 输入类弹窗不响应遮罩点击：键盘弹起后弹窗上移、上方遮罩变大，
      // 手滑点到就会连输入一起丢掉。
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: const Text('重命名模板'),
        content: TextField(
          controller: nameController,
          onTapOutside: dismissKeyboardOnTapOutside,
          autofocus: true,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          ElevatedButton(
            onPressed: () {
              provider.renameTemplate(template.id, nameController.text);
              Navigator.pop(context);
              onRenamed?.call();
            },
            child: const Text('保存'),
          ),
        ],
      ),
    ).whenComplete(() => nameController.dispose());
  }

  /// 即时删除模板，提示条提供撤销入口（模板为纯本机数据，可直接恢复）。
  void _deleteTemplate(
    ScheduleTemplate template,
    TimeProvider provider, {
    VoidCallback? onDeleted,
  }) {
    provider.deleteTemplate(template.id);
    onDeleted?.call();
    showAppUndoSnackBar(
      context,
      message: '已删除模板“${template.name}”',
      identityToken: AppIdentityService.identityStamp,
      onUndo: () async {
        if (!provider.undoDeleteTemplate(template)) {
          throw StateError('模板已被重建，无法撤销');
        }
      },
    );
  }

  /// 即时删除分类，提示条提供撤销入口。
  ///
  /// 删除会级联移除引用该分类的目标，撤销时一并恢复（以 updatedAt
  /// 提到当前时间的方式胜过远端墓碑）。
  void _deleteCategory(
      BuildContext context, int index, Category cat, TimeProvider provider) {
    final snapshot = provider.deleteCategory(index);
    if (snapshot == null) return;
    playHaptic(context, HapticStrength.light);
    final hasCascade = snapshot.cascadeDeletedTargets.isNotEmpty;
    showAppUndoSnackBar(
      context,
      message: hasCascade ? '已删除“${cat.name}”及其关联目标' : '已删除“${cat.name}”',
      identityToken: AppIdentityService.identityStamp,
      onUndo: () async {
        if (!provider.undoDeleteCategory(snapshot)) {
          throw StateError('分类已重建，无法撤销');
        }
      },
    );
  }

  void _showCategoryContextMenu(
      Offset position, int index, Category cat, TimeProvider provider) async {
    final action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(
        position.dx,
        position.dy,
        MediaQuery.sizeOf(context).width - position.dx,
        MediaQuery.sizeOf(context).height - position.dy,
      ),
      items: [
        const PopupMenuItem(value: 'edit', child: Text('编辑事件')),
        PopupMenuItem(
          value: 'toggle',
          child:
              Text(provider.getCategoryExpandState(cat.id) ? '折叠子事件' : '展开子事件'),
        ),
        if (cat.name != TimeProvider.temporaryCategoryName)
          const PopupMenuItem(
            value: 'archive',
            child: Text('归档事件'),
          ),
        if (cat.name != TimeProvider.temporaryCategoryName)
          PopupMenuItem(
            value: 'delete',
            child: Text('删除事件',
                style: TextStyle(
                    color: AppSemanticColors.readableOn(
                        AppSemanticColors.danger,
                        AppSurfaces.of(context).card))),
          ),
      ],
    );
    if (!mounted) return;
    switch (action) {
      case 'edit':
        _showCategoryDialog(context, provider, index: index, existingCat: cat);
      case 'toggle':
        provider.setCategoryExpandState(
            cat.id, !provider.getCategoryExpandState(cat.id));
      case 'archive':
        if (provider.setCategoryArchived(cat.id, true)) {
          if (_brushCategoryId == cat.id) _leaveBrushAndClearSelection();
          showAppSnackBar(context, '已归档「${cat.name}」');
        }
      case 'delete':
        _deleteCategory(context, index, cat, provider);
    }
  }
}

/// Windows 的中文与数字会命中不同字体回退，TextDecoration.underline
/// 可能按字体段落画出高低不齐的线。按整行基线统一绘制可保持下划线水平。
class _WindowsDateNavLabel extends StatelessWidget {
  final String text;
  final Color underlineColor;

  const _WindowsDateNavLabel({
    required this.text,
    required this.underlineColor,
  });

  @override
  Widget build(BuildContext context) {
    final defaultStyle = DefaultTextStyle.of(context);
    final textStyle = defaultStyle.style.copyWith(
      decoration: TextDecoration.none,
    );
    final textDirection = Directionality.of(context);
    final textScaler = MediaQuery.textScalerOf(context);

    return CustomPaint(
      foregroundPainter: _DateNavUnderlinePainter(
        text: text,
        textStyle: textStyle,
        textDirection: textDirection,
        textScaler: textScaler,
        color: underlineColor,
      ),
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: textStyle,
      ),
    );
  }
}

class _DateNavUnderlinePainter extends CustomPainter {
  final String text;
  final TextStyle textStyle;
  final TextDirection textDirection;
  final TextScaler textScaler;
  final Color color;

  const _DateNavUnderlinePainter({
    required this.text,
    required this.textStyle,
    required this.textDirection,
    required this.textScaler,
    required this.color,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final textPainter = TextPainter(
      text: TextSpan(text: text, style: textStyle),
      textDirection: textDirection,
      textScaler: textScaler,
      maxLines: 1,
      ellipsis: '\u2026',
    )..layout(maxWidth: size.width);

    final lineMetrics = textPainter.computeLineMetrics();
    if (lineMetrics.isNotEmpty) {
      final line = lineMetrics.first;
      final underlineY = (line.baseline + 1.5).clamp(0.0, size.height);
      final underlineWidth = line.width.clamp(0.0, size.width);
      canvas.drawLine(
        Offset(0, underlineY),
        Offset(underlineWidth, underlineY),
        Paint()
          ..color = color
          ..strokeWidth = 1
          ..strokeCap = StrokeCap.butt,
      );
    }
    textPainter.dispose();
  }

  @override
  bool shouldRepaint(_DateNavUnderlinePainter oldDelegate) =>
      text != oldDelegate.text ||
      textStyle != oldDelegate.textStyle ||
      textDirection != oldDelegate.textDirection ||
      textScaler != oldDelegate.textScaler ||
      color != oldDelegate.color;
}

/// Windows 三列布局中单个日期列：接收父页面统一的拖选/高亮状态，并与共享时间轴联动滚动。
/// Windows 三列视图下的单列日期头：显示日期 + 星期，今天的列高亮。
class _DayHeader extends StatelessWidget {
  final DateTime date;

  const _DayHeader({required this.date});

  bool get _isToday {
    final now = DateTime.now();
    return now.year == date.year &&
        now.month == date.month &&
        now.day == date.day;
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final today = _isToday;
    final pageSurface = AppSurfaces.of(context).page;
    // primary 压在 12% primary 淡底上要压深才够对比
    final todayBg =
        AppSemanticColors.tint(colorScheme.primary, pageSurface, 0.12);
    final onTodayBg =
        AppSemanticColors.onTint(colorScheme.primary, pageSurface, alpha: 0.12);
    return SizedBox(
      height: _kDayHeaderHeight,
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 2, vertical: 4),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: today ? todayBg : null,
          borderRadius: AppRadius.badgeAll,
        ),
        child: Text(
          '${date.month}月${date.day}日 ${_kWeekdayLabels[date.weekday - 1]}',
          style: AppText.caption.copyWith(
            fontWeight: today ? FontWeight.bold : FontWeight.w500,
            color: today ? onTodayBg : colorScheme.onSurfaceVariant,
          ),
          overflow: TextOverflow.ellipsis,
        ),
      ),
    );
  }
}

/// 待分配选区（不可变）：拖选期间只驱动网格高亮，不参与业务判断。
class _SlotSelection {
  const _SlotSelection({this.start, this.end, this.date});

  static const none = _SlotSelection();

  final int? start;
  final int? end;
  final DateTime? date;

  /// 只比年月日：选区日期可能带时分秒（来自 provider 的 currentDate），
  /// 用 `DateTime ==` 会把同一天判成两个选区，白白多通知一次网格重建。
  bool sameAs(_SlotSelection other) {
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
class _BrushStrokePreview {
  const _BrushStrokePreview({this.date, this.indices = const <int>{}});

  static const none = _BrushStrokePreview();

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

class _DayGrid extends StatefulWidget {
  final DateTime date;
  final ScrollController timeAxisController;

  /// 待分配选区：由父页面统一持有，逐列判断是否落在本列日期上。
  final ValueListenable<_SlotSelection> selection;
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
  final ValueListenable<_BrushStrokePreview> brushPreview;

  /// 测试注入的时钟，继续往下透传给「现在」标记。
  final DateTime Function()? clock;
  final void Function(DateTime date, int index) onBrushIndexDown;
  final void Function(DateTime date, int index) onBrushIndexMove;
  final void Function(DateTime date) onBrushEnd;
  final void Function(DateTime date) onBrushCancel;

  const _DayGrid({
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
  State<_DayGrid> createState() => _DayGridState();
}

class _DayGridState extends State<_DayGrid> {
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
  void didUpdateWidget(covariant _DayGrid oldWidget) {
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
      rowExtent: AppSizes.gridRow,
      topPadding: AppSpacing.sm,
    );

    double gridWidth = box.size.width;
    int col = (localOffset.dx / (gridWidth / 6)).floor().clamp(0, 5);

    return row * 6 + col;
  }

  void _handleSelect(Offset globalPosition,
      {bool isClick = false, bool isStart = false}) {
    final currentIndex = _calculateIndex(globalPosition);
    final current = widget.selection.value;
    final selection = DesktopSelection(
      start: current.start,
      end: current.end,
    );
    final isSelectionForThisDate =
        current.date != null && selection.appliesTo(current.date!, widget.date);

    if (isClick &&
        isSelectionForThisDate &&
        selection.isSingleCellAt(currentIndex)) {
      widget.onSelectionCleared();
      return;
    }

    final startIndex = isStart || isClick
        ? currentIndex
        : (isSelectionForThisDate && current.start != null
            ? current.start!
            : currentIndex);
    widget.onSelectionChanged(widget.date, startIndex, currentIndex);
  }

  /// 父页面持有的选区是否落在本列日期上；不是则本列不画高亮。
  _SlotSelection? get _selectionForThisDate {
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

/// 展开/折叠按钮，通过记录按下位置过滤拖动手势
class _ExpandButton extends StatefulWidget {
  final bool isExpanded;
  final VoidCallback onTap;

  const _ExpandButton({required this.isExpanded, required this.onTap});

  @override
  State<_ExpandButton> createState() => _ExpandButtonState();
}

class _ExpandButtonState extends State<_ExpandButton> {
  Offset? _downPosition;

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (event) => _downPosition = event.position,
      onPointerUp: (event) {
        if (_downPosition != null) {
          final distance = (event.position - _downPosition!).distance;
          if (distance < 10.0) {
            widget.onTap();
          }
        }
        _downPosition = null;
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
        child: Icon(
          widget.isExpanded ? Icons.expand_less : Icons.expand_more,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
          size: 16,
        ),
      ),
    );
  }
}

/// 可排序的 Chip Wrap 组件
/// 支持自动换行 + 拖动排序动画
class _ReorderableChipWrap extends StatefulWidget {
  final List<String> items;
  final Color color;
  final Function(int oldIndex, int newIndex) onReorder;
  final Function(String item, int index) onTap;
  final Function(String item, int index)? onSecondaryTap;

  const _ReorderableChipWrap({
    required this.items,
    required this.color,
    required this.onReorder,
    required this.onTap,
    this.onSecondaryTap,
  });

  @override
  State<_ReorderableChipWrap> createState() => _ReorderableChipWrapState();
}

class _ReorderableChipWrapState extends State<_ReorderableChipWrap> {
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
