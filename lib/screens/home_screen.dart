import 'dart:async';
import '../utils/platform_features.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../models/category.dart';
import '../models/schedule_template.dart';
import '../models/sync_center_state.dart';
import '../models/time_slot_resize.dart';
import '../providers/time_provider.dart';
import '../providers/desktop_layout_provider.dart';
import '../theme/app_semantic_colors.dart';
import '../theme/app_theme.dart';
import '../theme/app_tokens.dart';
import '../widgets/day_change_boundary.dart';
import '../widgets/date_picker_panel.dart';
import '../widgets/desktop_shortcut_host.dart';
import '../widgets/motion_transitions.dart';
import '../widgets/home/category_edit_dialog.dart';
import '../widgets/home/category_sidebar.dart';
import '../widgets/home/home_app_bar.dart';
import '../widgets/home/day_grid.dart';
import '../widgets/home/day_header.dart';
import '../widgets/time_grid.dart';
import '../widgets/voice_schedule_sheet.dart';
import 'archived_events_screen.dart';
import 'global_search_screen.dart';
import 'desktop_shortcut_settings_screen.dart';
import 'sync_center_screen.dart';
import '../models/global_search_result.dart';
import '../services/app_identity_service.dart';
import '../utils/app_snack_bar.dart';
import '../utils/haptics.dart';
import '../utils/keyboard_dismiss.dart';
import '../utils/local_day_range.dart';
import '../utils/timeline_geometry.dart';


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
  double? _categoryDragWidth;
  int _categoryResizeVersion = 0;
  StreamSubscription? _syncSubscription;
  late final TimeProvider _timeProvider;
  late DateTime _observedDate;

  /// 本次新增、需要播放一次入场动画的分类。
  String? _enteringCategoryId;

  // 当前选中待分配的范围（跨平台统一）。
  // Windows 双列下由各 DayGrid 上报其日期，安卓恒为当前日期。
  int? _selectionStart;
  int? _selectionEnd;
  DateTime? _selectionDate;

  /// 选区高亮的预览状态：拖选时只让网格层重建，不 setState 整页。
  final ValueNotifier<SlotSelection> _selectionPreview =
      ValueNotifier<SlotSelection>(SlotSelection.none);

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
  final ValueNotifier<BrushStrokePreview> _brushPreview =
      ValueNotifier<BrushStrokePreview>(BrushStrokePreview.none);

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
        ? SlotSelection.none
        : SlotSelection(start: start, end: end, date: date);
    if (next.sameAs(_selectionPreview.value)) return;
    _selectionPreview.value = next;
  }

  void _handleSelect(Offset globalPosition, DateTime date,
      {bool isClick = false, bool isStart = false}) {
    final currentIndex = _calculateIndex(globalPosition);

    if (isClick) {
      // --- 逻辑修复：点击切换 ---
      // 只有「点在自己那个日期、那一格上」才是取消；和桌面端 DayGrid 的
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
    _brushPreview.value = BrushStrokePreview.none;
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

  void _brushStart(DateTime date, int index) {
    if (!_isBrushMode) return;
    _isBrushPointerDown = true;
    _brushStrokeDate = date;
    _brushStrokeIndices = <int>{index};
    _brushPreview.value = BrushStrokePreview(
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
    _brushPreview.value = BrushStrokePreview(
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
        title: HomeAppBarDateNav(
          date: currentDate,
          onPreviousDay: _goToPreviousDay,
          onNextDay: _goToNextDay,
          onTapDate: _showDatePicker,
        ),
        actions: [
          HomeAppBarActions(
            remoteViewEnabled: isRemoteViewEnabled,
            canUndo: timeProvider.canUndo,
            canRedo: timeProvider.canRedo,
            remoteSyncStream: timeProvider.scheduleGiteeSyncStream,
            onSearch: _openGlobalSearch,
            onUndo: timeProvider.undo,
            onRedo: timeProvider.redo,
            onToggleRemoteView: () {
              // 对方日程是只读的，刷子留在上面只会变成"拖了没反应"
              _leaveBrushAndClearSelection();
              timeProvider.toggleRemoteScheduleView();
            },
            onKeyboardHelp: _showKeyboardShortcutHelp,
            onOpenSyncCenter: _openSyncCenter,
          ),
        ],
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
                                    const SizedBox(height: kDayHeaderHeight),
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
                                                  DayHeader(date: prevDate)),
                                          VerticalDivider(
                                            width: 1,
                                            thickness: 1,
                                            color: surfaces.joinDivider,
                                          ),
                                          Expanded(
                                              child: DayHeader(
                                                  date: currentDate)),
                                          VerticalDivider(
                                            width: 1,
                                            thickness: 1,
                                            color: surfaces.joinDivider,
                                          ),
                                          Expanded(
                                              child:
                                                  DayHeader(date: nextDate)),
                                        ],
                                      ),
                                      // 三列网格：昨天 / 今天 / 明天
                                      Expanded(
                                        child: Row(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Expanded(
                                              child: DayGrid(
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
                                              child: DayGrid(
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
                                              child: DayGrid(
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
                                      BrushStrokePreview>(
                                    valueListenable: _brushPreview,
                                    builder: (context, brush, _) =>
                                        ValueListenableBuilder<SlotSelection>(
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
                          builder: (context, data, _) => CategorySidebar(
                            provider: timeProvider,
                            brushMode: _isBrushMode,
                            brushLabel: _currentBrushLabel(timeProvider),
                            brushCategoryId: _brushCategoryId,
                            brushSubLabel: _brushSubLabel,
                            enteringCategoryId: _enteringCategoryId,
                            actions: CategorySidebarActions(
                              onAddCategory: () =>
                                  _showCategoryDialog(context, timeProvider),
                              onEditCategory: (category, index) =>
                                  _showCategoryDialog(context, timeProvider,
                                      index: index, existingCat: category),
                              onDeleteCategory: (index, category) =>
                                  _deleteCategory(
                                      context, index, category, timeProvider),
                              onCategoryTap: _handleCategoryTap,
                              onSubCategoryTap: (category, subLabel) =>
                                  _handleCategoryTap(category,
                                      subLabel: subLabel),
                              onCategoryContextMenu: (position, index, category) =>
                                  _showCategoryContextMenu(
                                      position, index, category, timeProvider),
                              onTemporaryEventTap: () =>
                                  _showTemporaryEventDialog(timeProvider),
                              onOpenArchived: () => Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (context) => ArchivedEventsScreen(
                                      provider: timeProvider),
                                ),
                              ),
                              onEnteringAnimationDone: _clearEnteringCategory,
                              onExitBrush: _exitBrushMode,
                              onTemplateTap: (template) =>
                                  _onTemplateTap(template, timeProvider),
                              onManageTemplates: () =>
                                  _showTemplateManageSheet(timeProvider),
                              onCopyYesterday: () =>
                                  _onCopyYesterday(timeProvider),
                              onVoiceInput: () => VoiceScheduleSheet.show(
                                context,
                                provider: timeProvider,
                                baseDate: timeProvider.currentDate,
                              ),
                            ),
                          ),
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

  /// 入场动画播完清掉标记，避免排序 / 重建时重复播。
  void _clearEnteringCategory(String? id) {
    if (id == null || _enteringCategoryId != id) return;
    setState(() => _enteringCategoryId = null);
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

  void _showCategoryDialog(BuildContext context, TimeProvider provider,
      {int? index, Category? existingCat}) {
    showCategoryEditDialog(
      context,
      provider,
      index: index,
      existingCategory: existingCat,
      onCategoryCreated: (categoryId) {
        if (!mounted) return;
        setState(() => _enteringCategoryId = categoryId);
      },
      // 归档的正是当前刷子目标时，刷子留在上面没有意义。
      onArchived: (category) {
        if (_brushCategoryId == category.id) _leaveBrushAndClearSelection();
      },
    );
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
