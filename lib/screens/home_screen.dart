import 'dart:async';
import '../utils/platform_features.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../models/category.dart';
import '../models/schedule_template.dart';
import '../models/sync_center_state.dart';
import '../models/time_slot_resize.dart';
import '../contracts/category_actions.dart';
import '../models/category_labels.dart';
import '../contracts/category_sidebar_view.dart';
import '../contracts/schedule_actions.dart';
import '../contracts/schedule_query.dart';
import '../contracts/sync_actions.dart';
import '../contracts/sync_status_view.dart';
import '../contracts/template_actions.dart';
import '../providers/desktop_layout_provider.dart';
import '../theme/app_semantic_colors.dart';
import '../theme/app_theme.dart';
import '../theme/app_tokens.dart';
import '../widgets/day_change_boundary.dart';
import '../widgets/date_picker_panel.dart';
import '../widgets/desktop_shortcut_host.dart';
import '../widgets/motion_transitions.dart';
import '../widgets/home/category_edit_dialog.dart';
import '../widgets/home/template_actions.dart';
import '../widgets/home/category_sidebar.dart';
import '../widgets/home/home_app_bar.dart';
import '../widgets/home/day_grid.dart';
import '../widgets/home/day_header.dart';
import '../widgets/home/future_schedule_dialog.dart';
import '../widgets/time_grid.dart';
import '../widgets/voice_schedule_sheet.dart';
import 'archived_events_screen.dart';
import 'global_search_screen.dart';
import 'desktop_shortcut_settings_screen.dart';
import 'sync_center_screen.dart';
import '../models/global_search_result.dart';
import '../contracts/app_identity_query.dart';
import '../utils/app_snack_bar.dart';
import '../utils/haptics.dart';
import '../utils/keyboard_dismiss.dart';
import '../utils/local_day_range.dart';
import '../utils/menu_bar_summary.dart';
import '../utils/timeline_geometry.dart';

/// 首页需要的五个契约：读日程 / 读同步 / 读分类 / 写日程 / 写分类 / 写模板。
///
/// 用一个纯数据容器串起来，是为了让页面内原有的 `provider.xxx` 调用点
/// 只改前缀、不重排逻辑；容器本身不带状态，也不参与重建。
class _HomePorts {
  const _HomePorts({
    required this.query,
    required this.sync,
    required this.syncActions,
    required this.categoryView,
    required this.schedule,
    required this.categories,
    required this.templates,
  });

  final ScheduleQuery query;
  final SyncStatusView sync;
  final SyncActions syncActions;
  final CategorySidebarView categoryView;
  final ScheduleActions schedule;
  final CategoryActions categories;
  final TemplateActions templates;
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, this.clock, this.desktopLayoutOverride});

  @visibleForTesting
  final bool? desktopLayoutOverride;

  /// 测试注入的时钟；生产不传。
  final DateTime Function()? clock;

  @override
  State<HomeScreen> createState() => HomeScreenState();
}

class HomeScreenState extends State<HomeScreen> {
  late final AppIdentityQuery _identity = context.read<AppIdentityQuery>();
  final GlobalKey _gridKey = GlobalKey();
  // 左侧时间轴滚动；右侧网格跟随同步，自身不可滚动
  final ScrollController _scrollController = ScrollController();
  final ScrollController _gridScrollController = ScrollController();
  double? _categoryDragWidth;
  int _categoryResizeVersion = 0;
  StreamSubscription? _syncSubscription;
  late final _HomePorts _ports;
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
  bool _morningExpanded = false;

  bool get _desktop => widget.desktopLayoutOverride ?? isDesktopPlatform;
  double _rowExtent = AppSizes.gridRow;
  double get _timelinePadding =>
      _timelineLayout == TimelineLayout.mobileCompact ? 0 : AppSpacing.sm;

  TimelineLayout get _collapsedLayout =>
      _desktop ? TimelineLayout.compact : TimelineLayout.mobileCompact;

  TimelineLayout get _timelineLayout =>
      _morningExpanded ? TimelineLayout.hourly : _collapsedLayout;

  void _toggleMorning() {
    final oldLayout = _timelineLayout;
    final offset =
        _scrollController.hasClients ? _scrollController.offset : 0.0;
    final row =
        ((offset - _timelinePadding) / _rowExtent).clamp(0.0, double.infinity);
    final hours = oldLayout == TimelineLayout.hourly
        ? row
        : row < 1
            ? row * oldLayout.foldedHours
            : row + oldLayout.foldedHours - 1;
    _clearSelection();
    setState(() => _morningExpanded = !_morningExpanded);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final position = _scrollController.position;
      final target = offset <= _timelinePadding
          ? offset
          : _timelinePadding +
              _timelineLayout.rowPosition((hours * 60).round()) * _rowExtent;
      _scrollController.jumpTo(target.clamp(0.0, position.maxScrollExtent));
    });
  }

  bool get _isBrushMode => _brushCategoryId != null;

  /// 按 id 找当前刷子事件；事件可能在刷子模式开着时被删掉，找不到就返回 null。
  Category? _findBrushCategory(_HomePorts provider) {
    for (final category in provider.categoryView.categories) {
      if (category.id == _brushCategoryId) return category;
    }
    return null;
  }

  /// 刷子卡片上显示的当前事件名
  String _currentBrushLabel(_HomePorts provider) {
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
    _ports = _HomePorts(
      query: context.read<ScheduleQuery>(),
      sync: context.read<SyncStatusView>(),
      syncActions: context.read<SyncActions>(),
      categoryView: context.read<CategorySidebarView>(),
      schedule: context.read<ScheduleActions>(),
      categories: context.read<CategoryActions>(),
      templates: context.read<TemplateActions>(),
    );
    _observedDate = _ports.query.currentDate;
    _ports.query.addListener(_handleProviderDateChanged);
    _scrollController.addListener(_syncGridScroll);
    // 首帧先滚到「现在」，晚上打开不用再手动找位置。
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToCurrentTime());

    // 监听同步状态并显示提示
    _syncSubscription = _ports.sync.syncStatusStream.listen((message) {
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
    _ports.query.removeListener(_handleProviderDateChanged);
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
    final currentDate = _ports.query.currentDate;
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
      layout: _timelineLayout,
      minutesOfDay: minutesOfDayOf(_now),
      rowExtent: _rowExtent,
      topPadding: _timelinePadding,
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
      rowCount: _timelineLayout.rowCount,
      rowExtent: _rowExtent,
      topPadding: _timelinePadding,
    );

    return _timelineLayout.slotAt(row, localOffset.dx, box.size.width);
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
    final range = _selectionPreview.value.rangeForGesture(
      date,
      currentIndex,
      isClick: isClick,
      isStart: isStart,
      layout: _timelineLayout,
    );
    if (range == null) {
      _clearSelection();
      return;
    }
    _updateSelection(date, range.start, range.end);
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
    final provider = _ports;
    if (!provider.schedule.resizeTimeBlock(request)) return;
    if (!mounted) return;
    // 松手提交成功一次稍重的确认；被 stale 校验拒绝时不震
    playHaptic(context, HapticStrength.light);

    // 缩短可能把当前单选的那一格裁掉，别留下一个空白高亮格
    final index = _selectionStart;
    final selectionDate = _selectionDate;
    if (index == null ||
        _selectionEnd == null ||
        _timelineLayout.cellForSlot(index) !=
            _timelineLayout.cellForSlot(_selectionEnd!) ||
        selectionDate == null ||
        !_isSameDay(selectionDate, request.date)) {
      return;
    }
    final slots = provider.query.slotsForDate(request.date);
    final stillRecorded = _timelineLayout.slotsInCell(index).any(
        (i) => i < slots.length && slots[i].recorded && slots[i].label != null);
    if (!stillRecorded) _clearSelection();
  }

  /// 双击删除一格：即时执行，提示条提供撤销入口。
  /// 空格位 / 只读视图 / 覆盖事务进行中都不会真正删除，也不震。
  ///
  /// 刻意不弹「已删除 + 撤销」提示条：双击删一格是高频动作，每删一次都在
  /// 底部压一条提示很吵。要撤回用顶栏的撤销按钮 / Ctrl+Z，撤销栈照旧。
  void _removeSlot(int index, {DateTime? date}) {
    final provider = _ports;
    final layout = _timelineLayout;
    final end = layout.lastSlot(layout.cellForSlot(index));
    if (!provider.schedule.removeEventFromSlot(index, date: date, end: end)) {
      return;
    }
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
      final provider = _ports;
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
    // 三列各有自己的指针追踪，第二根手指也不能从相邻日期抢走这一笔。
    if (!_isBrushMode || _isBrushPointerDown) return;
    _isBrushPointerDown = true;
    _brushStrokeDate = date;
    _brushStrokeIndices = _timelineLayout.slotsInCell(index).toSet();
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
    _brushStrokeIndices = <int>{
      ..._brushStrokeIndices,
      ..._timelineLayout.slotsInCell(index),
    };
    _brushPreview.value = BrushStrokePreview(
      date: strokeDate,
      indices: _brushStrokeIndices,
    );
    // 每刷进新的一格一次「嗒」，同一格内移动不重复震
    playHaptic(context, HapticStrength.selection);
  }

  /// 松手一次性落数据：一次手势 = 一次 assignCategoryToSlots =
  /// 一条撤销记录 = 一次落盘/同步，不会按格子各存一次。
  void _finishBrushStroke(DateTime source) {
    final date = _brushStrokeDate;
    if (date == null || !_isSameDay(date, source)) return;

    final indices = Set<int>.from(_brushStrokeIndices);
    final subLabel = _brushSubLabel;

    setState(_endBrushStroke);

    if (indices.isEmpty) return;
    final provider = _ports;
    final category = _findBrushCategory(provider);
    if (category == null) return;
    provider.schedule.assignCategoryToSlots(
      indices,
      category,
      subLabel: subLabel,
      date: date,
    );
  }

  void _cancelBrushStroke(DateTime source) {
    final date = _brushStrokeDate;
    if (date == null || !_isSameDay(date, source)) return;
    setState(_endBrushStroke);
  }

  @override
  Widget build(BuildContext context) {
    final timeProvider = _ports;
    final currentDate =
        context.select<ScheduleQuery, DateTime>((p) => p.currentDate);
    final isRemoteViewEnabled =
        context.select<SyncStatusView, bool>((p) => p.isRemoteViewEnabled);
    final hasDetailedScheduleProgress = context
        .select<SyncStatusView, bool>((p) => p.scheduleSyncProgress != null);
    final colorScheme = Theme.of(context).colorScheme;
    final desktopLayout = context.watch<DesktopLayoutProvider?>();

    final syncProgress = StreamBuilder<String>(
      stream: timeProvider.sync.syncStatusStream,
      builder: (context, snapshot) {
        final status = snapshot.data ?? "IDLE";
        if (!hasDetailedScheduleProgress && status == "SYNCING") {
          return LinearProgressIndicator(
            backgroundColor: Colors.transparent,
            valueColor: AlwaysStoppedAnimation<Color>(colorScheme.primary),
            minHeight: 3,
          );
        }
        return const SizedBox(height: 3);
      },
    );

    final page = Scaffold(
      appBar: AppBar(
        // 底色、图标色、底部弱边框统一由主题给定，不再使用大面积橄榄绿
        titleSpacing: AppSpacing.sm,
        // 仅 Windows：切换日期的按钮居中；安卓保持默认左对齐
        centerTitle: _desktop,
        actionsPadding: EdgeInsets.only(
          right: _desktop ? AppSpacing.lg : AppSpacing.xs,
        ),
        title: HomeAppBarDateNav(
          date: currentDate,
          onPreviousDay: _goToPreviousDay,
          onNextDay: _goToNextDay,
          onTapDate: _showDatePicker,
        ),
        actions: [
          Selector<ScheduleQuery, ({bool undo, bool redo})>(
            selector: (_, query) => (undo: query.canUndo, redo: query.canRedo),
            builder: (_, history, __) => HomeAppBarActions(
              remoteViewEnabled: isRemoteViewEnabled,
              canUndo: history.undo,
              canRedo: history.redo,
              remoteSyncStream: timeProvider.sync.scheduleGiteeSyncStream,
              onSearch: _openGlobalSearch,
              onFutureSchedule: _showFutureSchedule,
              recordDayCount: desktopLayout?.recordDayCount,
              onRecordDayCountChanged: desktopLayout == null
                  ? null
                  : (count) async {
                      try {
                        await desktopLayout.setRecordDayCount(count);
                      } on Object {
                        if (context.mounted) {
                          showAppSnackBar(context, '保存显示天数失败，请重试');
                        }
                      }
                    },
              onUndo: timeProvider.schedule.undo,
              onRedo: timeProvider.schedule.redo,
              onToggleRemoteView: () {
                // 对方日程是只读的，刷子留在上面只会变成"拖了没反应"
                _leaveBrushAndClearSelection();
                timeProvider.syncActions.toggleRemoteScheduleView();
              },
              onKeyboardHelp: _showKeyboardShortcutHelp,
              onOpenSyncCenter: _openSyncCenter,
            ),
          ),
        ],
      ),
      body: Stack(
        children: [
          Column(
            children: [
              Expanded(
                child: LayoutBuilder(builder: (context, constraints) {
                  // 用扣除顶栏、导航栏和安全区后的实际高度，展开时恢复标准行高。
                  _rowExtent = _timelineLayout == TimelineLayout.mobileCompact
                      ? (constraints.maxHeight / _timelineLayout.rowCount)
                          .clamp(1.0, AppSizes.gridRow)
                      : AppSizes.gridRow;
                  final resizable = _desktop && desktopLayout != null;
                  final threeDays = (desktopLayout?.recordDayCount ?? 1) == 3 &&
                      constraints.maxWidth >=
                          AppSizes.desktopCalendarMinWidth +
                              AppSizes.categoryPanelMinWidth +
                              AppSpacing.sm;
                  final dates = [
                    if (threeDays) DateUtils.addDaysToDate(currentDate, -1),
                    currentDate,
                    if (threeDays) DateUtils.addDaysToDate(currentDate, 1),
                  ];
                  // 缩窗使落笔所在的列离开树时，原指针不再收到 up。
                  final stroke = _brushStrokeDate;
                  if (!threeDays &&
                      stroke != null &&
                      !_isSameDay(stroke, currentDate)) {
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (mounted) _cancelBrushStroke(stroke);
                    });
                  }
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
                      : _desktop
                          ? AppSizes.categoryPanelMinWidth
                          : AppSizes.phoneCategoryPanelWidth(
                              constraints.maxWidth);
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
                                  if (_desktop)
                                    const SizedBox(height: kDayHeaderHeight),
                                  Expanded(
                                    child: ListView.builder(
                                      key: const ValueKey('home-time-axis'),
                                      controller: _scrollController,
                                      padding: EdgeInsets.symmetric(
                                          vertical: _timelinePadding),
                                      itemCount: _timelineLayout.rowCount,
                                      itemExtent: _rowExtent,
                                      itemBuilder: (context, h) =>
                                          _buildTimeLabelRow(h),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (_desktop)
                              Expanded(
                                // 列头与三列网格一起淡入；左侧时间轴保持不动，
                                // 否则刻度与格子会在过渡期间错位。
                                child: ValueChangeTransition(
                                  value: currentDate,
                                  child: Column(
                                    children: [
                                      Row(
                                        children: [
                                          for (final date in dates) ...[
                                            if (date != dates.first)
                                              SizedBox(
                                                  width: AppSizes.dayGutter,
                                                  height: kDayHeaderHeight,
                                                  child: VerticalDivider(
                                                    width: AppSizes.dayGutter,
                                                    thickness:
                                                        AppSizes.dayDivider,
                                                    color: colorScheme.outline,
                                                  )),
                                            Expanded(
                                                child: _selectionBar(date,
                                                    singleDay: !threeDays)),
                                          ],
                                        ],
                                      ),
                                      Expanded(
                                        child: Row(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            for (final date in dates) ...[
                                              if (date != dates.first)
                                                VerticalDivider(
                                                    width: AppSizes.dayGutter,
                                                    thickness:
                                                        AppSizes.dayDivider,
                                                    color: colorScheme.outline),
                                              Expanded(
                                                key: ValueKey(date),
                                                child: DayGrid(
                                                  layout: _timelineLayout,
                                                  date: date,
                                                  clock: widget.clock,
                                                  brushMode: _isBrushMode,
                                                  brushPreview: _brushPreview,
                                                  onBrushIndexDown: _brushStart,
                                                  onBrushIndexMove:
                                                      _brushExtend,
                                                  onBrushEnd:
                                                      _finishBrushStroke,
                                                  onBrushCancel:
                                                      _cancelBrushStroke,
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
                                        layout: _timelineLayout,
                                        rowExtent: _rowExtent,
                                        verticalPadding: _timelinePadding,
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
                                            ? () =>
                                                _finishBrushStroke(currentDate)
                                            : null,
                                        onBrushPointerCancel: _isBrushMode
                                            ? () =>
                                                _cancelBrushStroke(currentDate)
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
                            CategorySidebarView,
                            ({
                              int categoriesRevision,
                              int templatesRevision,
                              DateTime currentDate
                            })>(
                          selector: (_, p) => (
                            categoriesRevision: p.categoriesRevision,
                            templatesRevision: p.templatesRevision,
                            currentDate: currentDate,
                          ),
                          builder: (context, data, _) => CategorySidebar(
                            provider: timeProvider.categoryView,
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
                              onCategoryContextMenu: (position, index,
                                      category) =>
                                  _showCategoryContextMenu(
                                      position, index, category, timeProvider),
                              onTemporaryEventTap: () =>
                                  _showTemporaryEventDialog(timeProvider),
                              onOpenArchived: () => Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (context) => ArchivedEventsScreen(
                                      view: timeProvider.categoryView,
                                      actions: timeProvider.categories),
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
                                query: timeProvider.query,
                                categories: timeProvider.categoryView,
                                actions: timeProvider.schedule,
                                baseDate: timeProvider.query.currentDate,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  );
                }),
              ),
              if (_desktop) syncProgress,
            ],
          ),
          // 手机同步时叠在首行上缘，避免为进度条常驻留白或改变选格坐标。
          if (!_desktop)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: IgnorePointer(child: syncProgress),
            ),
          if (!_desktop)
            Positioned(
              top: AppSpacing.sm,
              left: AppSpacing.sm,
              right: AppSpacing.sm,
              child: _mobileSelectionBar(currentDate),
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
                    maxWidth: _desktop ? 360 : double.infinity,
                  ),
                  child: DatePickerPanel(
                    initialDate: currentDate,
                    onDateSelected: (selected) {
                      _leaveBrushAndClearSelection();
                      timeProvider.schedule.goToDate(selected);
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
        onUndo: timeProvider.schedule.undo,
        onRedo: timeProvider.schedule.redo,
        isAvailable: (action) => switch (action) {
          DesktopShortcutActionType.undo => timeProvider.query.canUndo,
          DesktopShortcutActionType.redo => timeProvider.query.canRedo,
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
    _ports.schedule.advanceToTodayIfNeeded(now: today);
  }

  Widget _buildTimeLabelRow(int row) {
    final layout = _timelineLayout;
    final hour = layout.hourAtRow(row);
    if (row == 0) {
      return SizedBox(
        width: AppSizes.gridTimeAxis,
        height: _rowExtent,
        child: Tooltip(
          message:
              '${_morningExpanded ? '收起' : '展开'} 00:00–0${_collapsedLayout.foldedHours}:00',
          child: InkWell(
            onTap: _toggleMorning,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Flex(
                direction: _desktop ? Axis.vertical : Axis.horizontal,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    _morningExpanded ? '00:00' : (_desktop ? '00–06' : '00–05'),
                    style: AppText.gridLabel.copyWith(
                      color: Theme.of(context).colorScheme.primary,
                    ),
                  ),
                  Icon(
                    _morningExpanded ? Icons.expand_less : Icons.expand_more,
                    size: AppSpacing.block,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }
    return Container(
      width: AppSizes.gridTimeAxis,
      height: _rowExtent,
      alignment: Alignment.center,
      child: Text(
        "${hour.toString().padLeft(2, '0')}:00",
        style: AppText.gridLabel.copyWith(
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }

  Future<void> _showFutureSchedule() async {
    final other = _ports.sync.isRemoteViewEnabled;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => ListenableBuilder(
        listenable: _ports.sync,
        builder: (context, _) {
          if (other != _ports.sync.isRemoteViewEnabled) {
            return AlertDialog(
              content: const Text('日程视图已切换，请重新打开'),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: const Text('关闭'),
                ),
              ],
            );
          }
          return FutureScheduleDialog(
            query: _ports.query,
            now: _now,
            isOther: other,
            onSelect: (date, minutes) {
              Navigator.of(dialogContext).pop();
              _leaveBrushAndClearSelection();
              _ports.schedule.goToDate(date);
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (!mounted || !_scrollController.hasClients) return;
                final position = _scrollController.position;
                final target = timelineYForMinutes(
                  minutes,
                  rowExtent: _rowExtent,
                  topPadding: _timelinePadding,
                  layout: _timelineLayout,
                );
                _scrollController
                    .jumpTo(target.clamp(0.0, position.maxScrollExtent));
              });
            },
          );
        },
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

  void _assignCategory(Category cat, _HomePorts provider) {
    if (_selectionStart != null && _selectionEnd != null) {
      int s =
          _selectionStart! < _selectionEnd! ? _selectionStart! : _selectionEnd!;
      int e =
          _selectionStart! < _selectionEnd! ? _selectionEnd! : _selectionStart!;
      Set<int> rangeIndices = {};
      for (int i = s; i <= e; i++) {
        rangeIndices.add(i);
      }
      provider.schedule
          .assignCategoryToSlots(rangeIndices, cat, date: _selectionDate);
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

  void _assignSubCategory(Category cat, String subCat, _HomePorts provider) {
    if (_selectionStart != null && _selectionEnd != null) {
      int s =
          _selectionStart! < _selectionEnd! ? _selectionStart! : _selectionEnd!;
      int e =
          _selectionStart! < _selectionEnd! ? _selectionEnd! : _selectionStart!;
      Set<int> rangeIndices = {};
      for (int i = s; i <= e; i++) {
        rangeIndices.add(i);
      }
      provider.schedule.assignCategoryToSlots(rangeIndices, cat,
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

  void _showTemporaryEventDialog(_HomePorts provider) {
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
                if (name.isNotEmpty && name == deletedCategoryName) {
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

  void _showCategoryDialog(BuildContext context, _HomePorts provider,
      {int? index, Category? existingCat}) {
    showCategoryEditDialog(
      context,
      provider.categoryView,
      provider.categories,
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
    _ports.schedule.previousDay();
  }

  void _goToNextDay() {
    if (!mounted) return;
    _leaveBrushAndClearSelection();
    _ports.schedule.nextDay();
  }

  void _goToToday() {
    if (!mounted) return;
    _leaveBrushAndClearSelection();
    final now = DateTime.now();
    _ports.schedule.goToDate(DateTime(now.year, now.month, now.day));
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

  Widget _selectionBar(DateTime date, {bool singleDay = false}) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      height: kDayHeaderHeight,
      child: ValueListenableBuilder<SlotSelection>(
        valueListenable: _selectionPreview,
        builder: (context, selection, _) {
          final day = selection.date;
          final a = selection.start;
          final b = selection.end;
          if (day == null ||
              a == null ||
              b == null ||
              (!singleDay && !_isSameDay(day, date))) {
            return DayHeader(date: date);
          }
          final start = (a < b ? a : b) * 10;
          final end = ((a > b ? a : b) + 1) * 10;
          final prefix = '${day.month}/${day.day}  ';
          return ColoredBox(
            color: context.wallpaperFill(scheme.primaryContainer),
            child: Row(
              children: [
                const SizedBox(width: AppSpacing.xs),
                Expanded(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      '$prefix${formatMenuBarRange(start, end)} · ${formatMenuBarDuration(end - start)}',
                      style: AppText.caption
                          .copyWith(color: scheme.onPrimaryContainer),
                    ),
                  ),
                ),
                IconButton(
                  tooltip: '取消选择',
                  onPressed: _clearSelection,
                  icon: const Icon(Icons.close, size: AppSpacing.block),
                  color: scheme.onPrimaryContainer,
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  /// 手机端选中时间段后的浮动信息条：不占布局高度，避免空闲时留白，
  /// 也避免拖选过程中网格因插入一行而位移导致落点偏格。
  Widget _mobileSelectionBar(DateTime date) {
    return ValueListenableBuilder<SlotSelection>(
      valueListenable: _selectionPreview,
      builder: (context, selection, _) {
        final day = selection.date;
        final a = selection.start;
        final b = selection.end;
        if (day == null || a == null || b == null || !_isSameDay(day, date)) {
          return const SizedBox.shrink();
        }
        final scheme = Theme.of(context).colorScheme;
        final start = (a < b ? a : b) * 10;
        final end = ((a > b ? a : b) + 1) * 10;
        return Material(
          color: context.wallpaperFill(scheme.primaryContainer),
          borderRadius: AppRadius.cardAll,
          clipBehavior: Clip.antiAlias,
          elevation: 2,
          child: SizedBox(
            height: AppSizes.button,
            child: Row(
              children: [
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      '${formatMenuBarRange(start, end)} · ${formatMenuBarDuration(end - start)}',
                      style: AppText.caption
                          .copyWith(color: scheme.onPrimaryContainer),
                    ),
                  ),
                ),
                IconButton(
                  tooltip: '取消选择',
                  onPressed: _clearSelection,
                  icon: const Icon(Icons.close, size: AppSpacing.block),
                  color: scheme.onPrimaryContainer,
                ),
              ],
            ),
          ),
        );
      },
    );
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

  void _onTemplateTap(ScheduleTemplate template, _HomePorts provider) =>
      handleTemplateTap(context, template, provider.templates);

  void _onCopyYesterday(_HomePorts provider) =>
      handleCopyYesterday(context, provider.templates);

  void _showTemplateManageSheet(_HomePorts provider) => showTemplateManageSheet(
      context, provider.templates, provider.categoryView);

  /// 即时删除分类，提示条提供撤销入口。
  ///
  /// 删除会级联移除引用该分类的目标，撤销时一并恢复（以 updatedAt
  /// 提到当前时间的方式胜过远端墓碑）。
  void _deleteCategory(
      BuildContext context, int index, Category cat, _HomePorts provider) {
    final snapshot = provider.categories.deleteCategory(index);
    if (snapshot == null) return;
    playHaptic(context, HapticStrength.light);
    final hasCascade = snapshot.cascadeDeletedTargets.isNotEmpty;
    showAppUndoSnackBar(
      context,
      message: hasCascade ? '已删除“${cat.name}”及其关联目标' : '已删除“${cat.name}”',
      identityToken: _identity.identityStamp,
      onUndo: () async {
        if (!provider.categories.undoDeleteCategory(snapshot)) {
          throw StateError('分类已重建，无法撤销');
        }
      },
    );
  }

  void _showCategoryContextMenu(
      Offset position, int index, Category cat, _HomePorts provider) async {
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
          child: Text(provider.categoryView.getCategoryExpandState(cat.id)
              ? '折叠子事件'
              : '展开子事件'),
        ),
        if (cat.name != temporaryCategoryName)
          const PopupMenuItem(
            value: 'archive',
            child: Text('归档事件'),
          ),
        if (cat.name != temporaryCategoryName)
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
        provider.categoryView.setCategoryExpandState(
            cat.id, !provider.categoryView.getCategoryExpandState(cat.id));
      case 'archive':
        if (provider.categories.setCategoryArchived(cat.id, true)) {
          if (_brushCategoryId == cat.id) _leaveBrushAndClearSelection();
          showAppSnackBar(context, '已归档「${cat.name}」');
        }
      case 'delete':
        _deleteCategory(context, index, cat, provider);
    }
  }
}
