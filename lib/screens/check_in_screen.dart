import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../models/check_in_goal.dart';
import '../models/check_in_record.dart';
import '../models/check_in_view_filter.dart';
import '../models/known_google_users.dart';
import '../models/sync_center_state.dart';
import '../providers/desktop_layout_provider.dart';
import '../services/app_identity_service.dart';
import '../services/check_in_reminder_service.dart';
import '../services/check_in_sync_service.dart';
import '../services/sync_center_service.dart';
import '../theme/app_semantic_colors.dart';
import '../theme/app_theme.dart';
import '../theme/app_tokens.dart';
import '../widgets/day_change_boundary.dart';
import '../widgets/desktop_shortcut_host.dart';
import '../utils/app_snack_bar.dart';
import '../utils/check_in_goal_order.dart';
import '../utils/platform_features.dart';
import '../widgets/check_in_goal_board.dart';
import '../widgets/check_in_map_preview.dart';
import '../widgets/check_in_photo_sheet.dart';
import '../widgets/motion_transitions.dart';
import '../widgets/sync_status_button.dart';
import 'add_check_in_goal_screen.dart';
import 'check_in_archive_screen.dart';
import 'check_in_detail_screen.dart';
import 'check_in_map_screen.dart';
import 'sync_center_screen.dart';

class CheckInScreen extends StatefulWidget {
  const CheckInScreen({super.key});

  @override
  State<CheckInScreen> createState() => _CheckInScreenState();
}

class _CheckInScreenState extends State<CheckInScreen> {
  /// 本次新增、需要播放一次入场动画的打卡目标。
  String? _enteringId;

  late final CheckInSyncService _sync;
  CheckInViewFilter _filter = CheckInViewFilter.all;
  late final StreamSubscription<void> _identitySubscription;

  /// 同步中心「拉取远端」结束的通知；页面据此重读本地存储。
  StreamSubscription<SyncModule>? _pullCompletedSubscription;

  @override
  void initState() {
    super.initState();
    // 打卡同步结果直接写入全局同步状态中心，同步中心无需重新同步即可
    // 看到最近一次成功时间。Provider 不存在时（页面级测试）允许为空。
    _sync = CheckInSyncService(
      statusCoordinator: context.read<SyncStatusCoordinator?>(),
    );
    // 同步中心的拉取跑在它自己的服务实例上，只写本地存储：不订阅这个信号，
    // 页面会一直用旧副本渲染。
    _pullCompletedSubscription = context
        .read<SyncCenterController?>()
        ?.pullCompleted
        .where((module) => module == SyncModule.checkIn)
        .listen((_) => unawaited(_reloadFromLocal()));
    _identitySubscription = AppIdentityService.changes.listen((_) {
      if (mounted) setState(() {});
    });
    _load();
  }

  @override
  void dispose() {
    _pullCompletedSubscription?.cancel();
    _identitySubscription.cancel();
    super.dispose();
  }

  /// 重读被同步中心写入的本地打卡数据。
  Future<void> _reloadFromLocal() async {
    await _sync.reloadLocal();
    if (!mounted) return;
    setState(() {});
    // 目标列表是提醒的权威来源：拉取可能带来别的设备删掉的目标，
    // 这里和 [_load] 一样顺手清一次失效提醒。
    unawaited(
        CheckInReminderService.reconcile(allGoals: _allGoals, force: true));
  }

  Future<void> _load() async {
    setState(() {});
    await _sync.initialize(silent: false);
    if (mounted) setState(() {});
    // 目标列表是提醒的权威来源：刷新冗余的目标名/日期/归档状态，
    // 并清掉那些目标已不存在的提醒（另一端删了目标并同步过来时唯一的清理时机）。
    unawaited(
        CheckInReminderService.reconcile(allGoals: _allGoals, force: true));
  }

  String? get _currentUserId => _sync.currentUser?.id;

  List<CheckInGoal> get _allGoals => _sync.goalsWithRecords;

  List<CheckInGoal> get _filteredGoals {
    final visibleGoals = _allGoals.where((g) => g.isVisibleInMainList).toList();
    switch (_filter) {
      case CheckInViewFilter.all:
        return visibleGoals;
      case CheckInViewFilter.guaiGuai:
        return visibleGoals
            .where((g) => g.isOwnedBy(
                  '',
                  email: KnownGoogleUsers.guaiGuaiEmail,
                ))
            .toList();
      case CheckInViewFilter.jingJing:
        return visibleGoals
            .where((g) => g.isOwnedBy(
                  '',
                  email: KnownGoogleUsers.jingJingEmail,
                ))
            .toList();
    }
  }

  List<CheckInGoal> get _archivedGoals =>
      _allGoals.where((g) => g.isArchived).toList();

  int get _archivedCount => _archivedGoals.length;

  List<CheckInRecord> get _filteredRecords {
    final records = _allGoals.expand((g) => g.records);
    switch (_filter) {
      case CheckInViewFilter.all:
        return records.toList();
      case CheckInViewFilter.guaiGuai:
      case CheckInViewFilter.jingJing:
        return records
            .where((r) => r.belongsTo(
                  '',
                  _filter == CheckInViewFilter.guaiGuai
                      ? KnownGoogleUsers.guaiGuaiEmail
                      : KnownGoogleUsers.jingJingEmail,
                ))
            .toList();
    }
  }

  int get _todaySelectedCheckedCount {
    return _filteredGoals
        .where((g) => g.isCompletedTodayBy(g.ownerId, email: g.ownerEmail))
        .length;
  }

  int get _selectedGoalCount => _filteredGoals.length;

  void _showMessage(String msg) {
    if (!mounted) return;
    showAppSnackBar(context, msg);
  }

  void _openSyncCenter() {
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) =>
            const SyncCenterScreen(initialModule: SyncModule.checkIn),
      ),
    );
  }

  Future<void> _openAddGoal() async {
    if (!_sync.hasIdentity) {
      _showMessage('请先在「我的」中选择身份或完成 Google 登录');
      return;
    }
    final result = await Navigator.push<CheckInGoal>(
      context,
      MaterialPageRoute(builder: (_) => const AddCheckInGoalScreen()),
    );
    if (result == null) return;

    final saveResult = await _sync.saveGoal(result);
    if (!mounted) return;
    setState(() => _enteringId = saveResult.success ? result.id : null);
    _showMessage(
      saveResult.success ? '目标已保存并同步' : (saveResult.error ?? '保存失败'),
    );
  }

  Future<void> _openDetail(CheckInGoal goal) async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => CheckInDetailScreen(goal: goal, syncService: _sync),
      ),
    );
    if (mounted) setState(() {});
  }

  Future<void> _quickCheckIn(CheckInGoal goal) async {
    if (!_sync.hasIdentity) {
      _showMessage('请先选择身份或完成 Google 登录');
      return;
    }
    final userId = _currentUserId;
    if (userId == null) {
      _showMessage('无法获取用户信息，请重新登录');
      return;
    }
    if (!goal.isOwnedBy(userId, email: _sync.currentUser?.email)) {
      _showMessage('只能在自己的目标下打卡');
      return;
    }

    final ok = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => CheckInPhotoSheet(goal: goal, syncService: _sync),
    );
    if (ok == true && mounted) {
      setState(() {});
      _showMessage('「${goal.name}」打卡成功');
    }
  }

  Future<void> _backfillCheckIn(CheckInGoal goal) async {
    if (!_sync.hasIdentity) {
      _showMessage('请先选择身份或完成 Google 登录');
      return;
    }
    final userId = _currentUserId;
    if (userId == null) {
      _showMessage('无法获取用户信息，请重新登录');
      return;
    }
    if (!goal.isOwnedBy(userId, email: _sync.currentUser?.email)) {
      _showMessage('只能在自己的目标下打卡');
      return;
    }

    // 先选日期，再选时间，然后打卡
    final pickedDate = await showDatePicker(
      context: context,
      // 补打卡只能选过去的日期，避免误选今天导致当天重复打卡
      initialDate: DateTime.now().subtract(const Duration(days: 1)),
      firstDate: DateTime(2024),
      lastDate: DateTime.now().subtract(const Duration(days: 1)),
      locale: const Locale('zh'),
    );
    if (pickedDate == null || !mounted) return;

    final pickedTime = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.now(),
    );
    if (pickedTime == null || !mounted) return;

    final backfillDt = DateTime(
      pickedDate.year,
      pickedDate.month,
      pickedDate.day,
      pickedTime.hour,
      pickedTime.minute,
    );

    final ok = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => CheckInPhotoSheet(
        goal: goal,
        syncService: _sync,
        initialDate: backfillDt,
      ),
    );
    if (ok == true && mounted) {
      setState(() {});
      _showMessage('「${goal.name}」补打卡成功');
    }
  }

  @override
  Widget build(BuildContext context) => DayChangeBoundary(
        // 「今日打卡」按 build 时的自然日计算，跨日后重建即可。
        builder: (_) => DesktopShortcutHost(
          autofocus: true,
          onNewItem: () => unawaited(_openAddGoal()),
          isAvailable: (_) => !_sync.loading && !_sync.syncing,
          child: _buildPage(context),
        ),
      );

  Widget _buildPage(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: const Text('打卡'),
        centerTitle: true,
        actions: [
          SyncStatusButton(
            modules: const [SyncModule.checkIn],
            onPressed: _openSyncCenter,
          ),
          IconButton(
            icon: const Icon(Icons.add),
            tooltip: desktopShortcutTooltip(
                context, '添加打卡目标', DesktopShortcutActionType.newItem),
            onPressed: _openAddGoal,
          ),
        ],
      ),
      body: _sync.loading
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                if (!_sync.hasIdentity) _buildSignInBanner(colorScheme),
                _buildFilterBar(colorScheme),
                Expanded(
                  child: _buildBody(colorScheme),
                ),
              ],
            ),
    );
  }

  Widget _buildSignInBanner(ColorScheme colorScheme) {
    final manualMode = AppIdentityService.isManualMode;
    return MaterialBanner(
      content: Text(
        manualMode
            ? '请在「我的」中选择“乖乖”或“晶晶”后使用打卡'
            : '完成 Google 登录后即可识别身份（乖乖/晶晶），并与对方互相看到打卡',
      ),
      leading: Icon(Icons.account_circle, color: colorScheme.primary),
      actions: [
        TextButton(
          onPressed: () => _showMessage(
            manualMode ? '请在底部「我的」→ 设置抽屉中选择身份' : '请在底部「我的」→ 设置抽屉中连接 Google',
          ),
          child: const Text('设置'),
        ),
      ],
    );
  }

  Widget _buildFilterBar(ColorScheme colorScheme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: SegmentedButton<CheckInViewFilter>(
        segments: CheckInViewFilter.values
            .map(
              (f) => ButtonSegment(
                value: f,
                label: Text(f.label),
              ),
            )
            .toList(),
        selected: {_filter},
        onSelectionChanged: (s) => setState(() => _filter = s.first),
      ),
    );
  }

  Widget _buildBody(ColorScheme colorScheme) {
    final records = _filteredRecords;
    final userId = _currentUserId;
    final layout = context.watch<DesktopLayoutProvider?>();
    final orderedGoals = _sortGoalsByOrder(_filteredGoals, layout);
    final notStartedGoals =
        orderedGoals.where((goal) => goal.isNotStarted).toList();
    final startedGoals =
        orderedGoals.where((goal) => !goal.isNotStarted).toList();

    Widget buildList({required bool desktop}) {
      return ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: [
          _buildSummaryCard(colorScheme, records.length),
          const SizedBox(height: 16),
          _buildMapSection(
            colorScheme,
            records,
            height: desktop ? AppSizes.desktopCheckInMapHeight : 220,
          ),
          const SizedBox(height: 20),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                '${_filter.label}的打卡目标',
                style: AppText.sectionTitle.copyWith(
                  fontWeight: FontWeight.bold,
                  color: colorScheme.onSurface,
                ),
              ),
              if (_filter != CheckInViewFilter.all)
                Text(
                  '今日 $_todaySelectedCheckedCount/$_selectedGoalCount',
                  style: AppText.caption.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 12),
          if (_filteredGoals.isEmpty)
            _buildGoalsEmptyHint(colorScheme)
          else ...[
            if (notStartedGoals.isNotEmpty) ...[
              _buildGoalGroupLabel('未开始', colorScheme, desktop: desktop),
              if (desktop)
                _buildGoalBoard(notStartedGoals, colorScheme, userId)
              else
                ..._buildGoalCards(notStartedGoals, colorScheme, userId),
            ],
            if (startedGoals.isNotEmpty) ...[
              if (notStartedGoals.isNotEmpty) const SizedBox(height: 4),
              if (notStartedGoals.isNotEmpty)
                _buildGoalGroupLabel('进行中', colorScheme, desktop: desktop),
              if (desktop)
                _buildGoalBoard(startedGoals, colorScheme, userId)
              else
                ..._buildGoalCards(startedGoals, colorScheme, userId),
            ],
          ],
          if (_archivedCount > 0) ...[
            const SizedBox(height: 16),
            _buildArchiveEntry(colorScheme),
          ],
        ],
      );
    }

    if (!isDesktopPlatform) {
      // 移动端保持满宽单列，渲染路径与改造前一致。
      return buildList(desktop: false);
    }
    // 桌面端内容限宽居中；卡片宽度档位与排布由 CheckInGoalBoard 决定。
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          maxWidth: AppSizes.desktopCheckInContentMaxWidth,
        ),
        child: buildList(desktop: true),
      ),
    );
  }

  /// 移动端：逐张单列排列。
  List<Widget> _buildGoalCards(
    List<CheckInGoal> goals,
    ColorScheme colorScheme,
    String? userId,
  ) {
    return [
      for (final goal in goals) _buildGoalCard(goal, colorScheme, userId),
    ];
  }

  /// 桌面端：同组目标放进排布板，可拖动排序、拖底边调高。
  Widget _buildGoalBoard(
    List<CheckInGoal> goals,
    ColorScheme colorScheme,
    String? userId,
  ) {
    final layout = context.read<DesktopLayoutProvider?>();
    return CheckInGoalBoard(
      goals: goals,
      groupId: goals.first.isNotStarted ? 'notStarted' : 'started',
      widthOf: (goal) =>
          layout?.checkInWidthFor(goal.id) ?? CheckInGoalCardWidth.half,
      heightOf: (goal) => layout?.checkInHeightFor(goal.id),
      onReorder: (draggedId, targetId) {
        unawaited(_handleGoalReorder(draggedId, targetId));
      },
      onHeightCommitted: (goal, height) {
        unawaited(_handleGoalHeight(goal, height));
      },
      tileBuilder: (context, goal, {required dragHandle, double? minHeight}) {
        return _buildGoalCard(
          goal,
          colorScheme,
          userId,
          dragHandle: dragHandle,
          minHeight: minHeight,
        );
      },
    );
  }

  /// 按本机保存的顺序排序；没记录过的目标保持原有（名称）顺序排在后面。
  List<CheckInGoal> _sortGoalsByOrder(
    List<CheckInGoal> goals,
    DesktopLayoutProvider? layout,
  ) {
    final order = layout?.checkInOrder ?? const <String>[];
    if (order.isEmpty) return goals;
    final rank = <String, int>{
      for (var i = 0; i < order.length; i++) order[i]: i,
    };
    final sorted = goals.where((goal) => rank.containsKey(goal.id)).toList()
      ..sort((a, b) => rank[a.id]!.compareTo(rank[b.id]!));
    return [
      ...sorted,
      ...goals.where((goal) => !rank.containsKey(goal.id)),
    ];
  }

  Future<void> _handleGoalReorder(String draggedId, String targetId) async {
    final layout = context.read<DesktopLayoutProvider?>();
    if (layout == null) return;
    // 用全部可见目标算顺序，避免在「晶晶」筛选下排序时把乖乖的目标挤出列表。
    final ids = _sortGoalsByOrder(
      _allGoals.where((goal) => goal.isVisibleInMainList).toList(),
      layout,
    ).map((goal) => goal.id).toList();
    final next = moveCheckInGoalToSlot(
      ids,
      draggedId: draggedId,
      targetId: targetId,
    );
    if (next == null) return;
    try {
      await layout.reorderCheckInGoals(next);
    } on Object {
      _showMessage('保存排序失败，请重试');
    }
    if (mounted) setState(() {});
  }

  Future<void> _handleGoalHeight(CheckInGoal goal, double? height) async {
    final layout = context.read<DesktopLayoutProvider?>();
    if (layout == null) return;
    try {
      await layout.setCheckInGoalHeight(goal.id, height);
    } on Object {
      _showMessage('保存卡片高度失败，请重试');
    }
    if (mounted) setState(() {});
  }

  Future<void> _setGoalCardWidth(
    CheckInGoal goal,
    CheckInGoalCardWidth width,
  ) async {
    final layout = context.read<DesktopLayoutProvider?>();
    if (layout == null) return;
    try {
      await layout.setCheckInGoalWidth(goal.id, width);
    } on Object {
      _showMessage('保存卡片宽度失败，请重试');
    }
    if (mounted) setState(() {});
  }

  Future<void> _resetGoalLayout() async {
    final layout = context.read<DesktopLayoutProvider?>();
    if (layout == null) return;
    try {
      await layout.resetCheckInGoalLayout();
    } on Object {
      _showMessage('重置卡片布局失败，请重试');
    }
    if (mounted) setState(() {});
  }

  /// 右键卡片：切换宽度档位、恢复高度、重置全部。
  Future<void> _showGoalCardMenu(
    CheckInGoal goal,
    TapDownDetails details,
  ) async {
    final layout = context.read<DesktopLayoutProvider?>();
    if (layout == null) return;
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final position = overlay.globalToLocal(details.globalPosition);
    final width = layout.checkInWidthFor(goal.id);
    final action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
        Rect.fromLTWH(position.dx, position.dy, 0, 0),
        Offset.zero & overlay.size,
      ),
      items: [
        _goalMenuEntry(
          'half',
          '半栏（一行两张）',
          selected: width == CheckInGoalCardWidth.half,
        ),
        _goalMenuEntry(
          'full',
          '整行',
          selected: width == CheckInGoalCardWidth.full,
        ),
        const PopupMenuDivider(),
        PopupMenuItem<String>(
          value: 'resetHeight',
          enabled: layout.checkInHeightFor(goal.id) != null,
          child: const Text('恢复默认高度'),
        ),
        const PopupMenuDivider(),
        const PopupMenuItem<String>(
          value: 'resetAll',
          child: Text('重置所有卡片大小与排序'),
        ),
      ],
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'half':
        await _setGoalCardWidth(goal, CheckInGoalCardWidth.half);
      case 'full':
        await _setGoalCardWidth(goal, CheckInGoalCardWidth.full);
      case 'resetHeight':
        await _handleGoalHeight(goal, null);
      case 'resetAll':
        await _resetGoalLayout();
    }
  }

  PopupMenuItem<String> _goalMenuEntry(
    String value,
    String label, {
    required bool selected,
  }) {
    return PopupMenuItem<String>(
      value: value,
      child: Row(
        children: [
          SizedBox(
            width: 24,
            child: selected ? const Icon(Icons.check, size: 16) : null,
          ),
          Text(label),
        ],
      ),
    );
  }

  Widget _buildGoalGroupLabel(
    String label,
    ColorScheme colorScheme, {
    bool desktop = false,
  }) {
    final title = Text(
      label,
      style: AppText.body.copyWith(
        fontWeight: FontWeight.w600,
        color: colorScheme.onSurfaceVariant,
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 8),
      child: desktop
          ? Row(
              children: [
                title,
                const SizedBox(width: AppSpacing.sm),
                Text(
                  '拖动卡片排序 · 右键调整大小',
                  style: AppText.caption.copyWith(
                    color: colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
                  ),
                ),
              ],
            )
          : title,
    );
  }

  Widget _buildGoalsEmptyHint(ColorScheme colorScheme) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 24),
      child: Center(
        child: Column(
          children: [
            Icon(Icons.check_circle_outline,
                size: 48,
                color: colorScheme.onSurfaceVariant.withValues(alpha: 0.45)),
            const SizedBox(height: 12),
            Text(
              '${_filter.label}还没有打卡目标',
              style: TextStyle(color: colorScheme.onSurfaceVariant),
            ),
            if (_filter == CheckInViewFilter.all) ...[
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: _openAddGoal,
                icon: const Icon(Icons.add),
                label: const Text('创建打卡目标'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildArchiveEntry(ColorScheme colorScheme) {
    return InkWell(
      borderRadius: AppRadius.controlAll,
      onTap: () async {
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => CheckInArchiveScreen(syncService: _sync),
          ),
        );
        if (mounted) setState(() {});
      },
      // 归档计数 chip 的底是 onSurfaceVariant 淡涂 10%，文字色按涂后的底取
      child: Builder(builder: (context) {
        final pageSurface = AppSurfaces.of(context).page;
        final archivedChipBg = AppSemanticColors.tint(
            colorScheme.onSurfaceVariant, pageSurface, 0.1);
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          decoration: BoxDecoration(
            color: colorScheme.surfaceContainerLow,
            borderRadius: AppRadius.controlAll,
          ),
          child: Row(
            children: [
              Icon(Icons.archive,
                  size: 20, color: colorScheme.onSurfaceVariant),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  '已归档的目标',
                  style: AppText.body.copyWith(
                    color: colorScheme.onSurface,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  // 计数 chip 的底是 onSurfaceVariant 淡涂 10%，
                  // 文字色按涂后的底重算（同色淡底规则）。
                  color: archivedChipBg,
                  borderRadius: AppRadius.controlAll,
                ),
                child: Text(
                  '$_archivedCount',
                  style: AppText.caption.copyWith(
                    color: AppSemanticColors.onTint(
                        colorScheme.onSurfaceVariant, pageSurface,
                        alpha: 0.1),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Icon(Icons.chevron_right,
                  size: 20, color: colorScheme.onSurfaceVariant),
            ],
          ),
        );
      }),
    );
  }

  Widget _buildSummaryCard(ColorScheme colorScheme, int recordCount) {
    final selectedGoals = _filteredGoals;
    final maxStreak = selectedGoals.isEmpty
        ? 0
        : selectedGoals
            .map(
              (g) => g.streakDaysFor(g.ownerId, email: g.ownerEmail),
            )
            .fold(0, (a, b) => a > b ? a : b);

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        // 统计卡片统一用 primaryContainer，浅色/深色同一套，不再各写一套绿
        gradient: LinearGradient(
          colors: [
            context.wallpaperFill(colorScheme.primaryContainer),
            context.wallpaperFill(Color.lerp(
              colorScheme.primaryContainer,
              colorScheme.primary,
              0.35,
            )!),
          ],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: AppRadius.sheetAll,
      ),
      child: Row(
        children: [
          Expanded(
            child: _SummaryItem(
              label: '打卡次数',
              value: '$recordCount',
              unit: '次',
              textColor: colorScheme.onPrimaryContainer,
            ),
          ),
          _divider(colorScheme),
          Expanded(
            child: _SummaryItem(
              label: '最长连续',
              value: '$maxStreak',
              unit: '天',
              textColor: colorScheme.onPrimaryContainer,
            ),
          ),
          _divider(colorScheme),
          Expanded(
            child: _SummaryItem(
              label: '目标数',
              value: '${_filteredGoals.length}',
              unit: '个',
              textColor: colorScheme.onPrimaryContainer,
            ),
          ),
        ],
      ),
    );
  }

  Widget _divider(ColorScheme colorScheme) {
    return Container(
      width: 1,
      height: 40,
      color: colorScheme.onPrimaryContainer.withValues(alpha: 0.3),
    );
  }

  Widget _buildMapSection(
    ColorScheme colorScheme,
    List<CheckInRecord> records, {
    double height = 220,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              '打卡地图',
              style: AppText.sectionTitle.copyWith(
                fontWeight: FontWeight.bold,
                color: colorScheme.onSurface,
              ),
            ),
            TextButton(
              onPressed: () async {
                await Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => CheckInMapScreen(
                      goals: _allGoals,
                      syncService: _sync,
                      initialFilter: _filter,
                    ),
                  ),
                );
                if (mounted) setState(() {});
              },
              child: const Text('查看全部'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        CheckInMapPreview(
          records: records,
          height: height,
          onTap: () async {
            await Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => CheckInMapScreen(
                  goals: _allGoals,
                  syncService: _sync,
                  initialFilter: _filter,
                ),
              ),
            );
            if (mounted) setState(() {});
          },
        ),
      ],
    );
  }

  Widget _buildGoalCard(
    CheckInGoal goal,
    ColorScheme colorScheme,
    String? userId, {
    Widget? dragHandle,
    double? minHeight,
  }) {
    // 深色下的压暗规则收敛在 AppSemanticColorAdaptation 里
    final cardColor = context.adaptSemanticColor(goal.color);
    // 背景启用时卡片填充变半透明；文字色仍按不透明的 cardColor 算
    final cardFill = context.adaptSemanticFill(goal.color);
    final onCardColor = AppSemanticColors.onColor(cardColor);
    final mutedColor = onCardColor.withValues(alpha: 0.75);
    // 「打卡」按钮与「已打卡」徽标都是"把前景色淡涂一层当底"的做法。
    // 底被淡涂之后，对比度就不再等于 onCardColor vs cardColor ——
    // 在 onColor 的黑白切换点附近，淡涂白色会把底提亮到白字只剩 3.6:1。
    // 所以文字色一律按**涂后的那个底**重算。
    final quickActionBg = AppSemanticColors.tint(onCardColor, cardColor, 0.15);
    // 图标块的底同样是 onCardColor 淡涂，图标色要按涂后的底重算
    final iconChipBg = AppSemanticColors.tint(onCardColor, cardColor, 0.15);
    final isMine = userId != null &&
        goal.isOwnedBy(userId, email: _sync.currentUser?.email);
    final checked = userId != null &&
        goal.isCompletedTodayBy(userId, email: _sync.currentUser?.email);
    final canCheckIn = isMine && !goal.isNotStarted;
    // “全部”只改变目标列表，不应把每个目标的进度改成全用户聚合。
    // 目标卡始终按目标所有者统计，并同时传入 email 兼容手动/Google 两种 id。
    final progressUserId = goal.ownerId;
    final progressUserEmail = goal.ownerEmail;

    return ListItemEntrance(
      playing: _enteringId == goal.id,
      onEnd: () {
        if (_enteringId != goal.id) return;
        setState(() => _enteringId = null);
      },
      child: Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Material(
          color: cardFill,
          borderRadius: AppRadius.cardAll,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => _openDetail(goal),
            onSecondaryTapDown: isDesktopPlatform
                ? (details) => _showGoalCardMenu(goal, details)
                : null,
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: minHeight ?? 0),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  // 拖高之后三块内容（标题 / 进度 / 底部按钮）均匀铺开；
                  // 没有自定义高度时退回顶部对齐，和原来一致。
                  mainAxisAlignment: minHeight == null
                      ? MainAxisAlignment.start
                      : MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 44,
                          height: 44,
                          decoration: BoxDecoration(
                            color: iconChipBg,
                            borderRadius: AppRadius.controlAll,
                          ),
                          child: Icon(goal.icon,
                              color: AppSemanticColors.onColor(iconChipBg),
                              size: 24),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(goal.name,
                                  style: AppText.sectionTitle.copyWith(
                                    fontWeight: FontWeight.bold,
                                    color: onCardColor,
                                  )),
                              Text(
                                isMine
                                    ? goal.description
                                    : '${goal.ownerLabel} 的目标',
                                style:
                                    AppText.caption.copyWith(color: mutedColor),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ),
                        ),
                        if (dragHandle != null) dragHandle,
                        if (goal.isNotStarted)
                          _badge('未开始', Icons.schedule, onCardColor, cardColor)
                        else if (checked)
                          _badge('已打卡', Icons.check, onCardColor, cardColor),
                      ],
                    ),
                    if (minHeight == null) const SizedBox(height: 14),
                    Row(
                      children: [
                        Expanded(
                          child: ClipRRect(
                            borderRadius: AppRadius.gridAll,
                            child: LinearProgressIndicator(
                              value: goal.progressFor(
                                progressUserId,
                                email: progressUserEmail,
                              ),
                              minHeight: 6,
                              backgroundColor:
                                  onCardColor.withValues(alpha: 0.2),
                              valueColor:
                                  AlwaysStoppedAnimation<Color>(onCardColor),
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Text(
                          '${goal.currentPeriodCountFor(
                            progressUserId,
                            email: progressUserEmail,
                          )}/${goal.targetCount}',
                          style: AppText.caption.copyWith(
                            fontWeight: FontWeight.w600,
                            color: onCardColor,
                          ),
                        ),
                      ],
                    ),
                    if (minHeight == null) const SizedBox(height: 10),
                    Row(
                      children: [
                        Icon(Icons.local_fire_department,
                            size: 14, color: mutedColor),
                        const SizedBox(width: 4),
                        Text(
                          '连续 ${goal.streakDaysFor(
                            progressUserId,
                            email: progressUserEmail,
                          )} 天',
                          style: AppText.caption.copyWith(color: mutedColor),
                        ),
                        const Spacer(),
                        // 补打卡 — 已开始的自己的目标始终显示，不受当天是否已打卡影响
                        if (canCheckIn) ...[
                          TextButton(
                            onPressed: () => _backfillCheckIn(goal),
                            style: TextButton.styleFrom(
                              foregroundColor:
                                  onCardColor.withValues(alpha: 0.7),
                              shape: RoundedRectangleBorder(
                                  borderRadius: AppRadius.sheetAll),
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 10),
                            ),
                            child: const Text('补打卡', style: AppText.caption),
                          ),
                        ],
                        // 打卡 — 不做次数限制，自己的目标随时可打
                        if (canCheckIn) ...[
                          const SizedBox(width: 4),
                          TextButton.icon(
                            onPressed: () => _quickCheckIn(goal),
                            style: TextButton.styleFrom(
                              foregroundColor:
                                  AppSemanticColors.onColor(quickActionBg),
                              backgroundColor: quickActionBg,
                              shape: RoundedRectangleBorder(
                                  borderRadius: AppRadius.sheetAll),
                            ),
                            icon: Icon(
                              supportsCameraCapture
                                  ? Icons.camera_alt
                                  : Icons.photo_library_outlined,
                              size: 16,
                            ),
                            label: const Text('打卡', style: AppText.caption),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 目标卡上的「已打卡」徽标。
  ///
  /// [color] 是卡片的前景色（黑或白），[surface] 是卡片底色。
  /// 徽标底是 [color] 淡涂 20% 的结果，所以图标/文字必须按**涂后的底**重算，
  /// 不能继续用 [color]。
  Widget _badge(String text, IconData icon, Color color, Color surface) {
    final bg = AppSemanticColors.tint(color, surface, 0.2);
    final fg = AppSemanticColors.onColor(bg);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: AppRadius.sheetAll,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: fg),
          const SizedBox(width: 4),
          Text(text,
              style: AppText.caption.copyWith(
                fontWeight: FontWeight.w600,
                color: fg,
              )),
        ],
      ),
    );
  }
}

class _SummaryItem extends StatelessWidget {
  const _SummaryItem({
    required this.label,
    required this.value,
    required this.unit,
    required this.textColor,
  });

  final String label;
  final String value;
  final String unit;
  final Color textColor;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Text(label,
            style: AppText.caption.copyWith(
              color: textColor.withValues(alpha: 0.8),
            )),
        const SizedBox(height: 4),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Text(value,
                style: AppText.display.copyWith(
                  fontWeight: FontWeight.bold,
                  color: textColor,
                )),
            const SizedBox(width: 2),
            Text(unit,
                style: AppText.caption.copyWith(
                  color: textColor.withValues(alpha: 0.8),
                )),
          ],
        ),
      ],
    );
  }
}
