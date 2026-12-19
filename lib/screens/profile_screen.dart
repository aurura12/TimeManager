import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:fl_chart/fl_chart.dart';
import '../models/daily_statistics.dart';
import '../models/main_tab_id.dart';
import '../models/sync_center_state.dart';
import '../providers/main_tab_provider.dart';
import '../widgets/profile_settings_drawer.dart';
import '../widgets/calendar_sync_status_badge.dart';
import '../widgets/day_change_boundary.dart';
import '../widgets/main_tab_activity.dart';
import '../widgets/main_tab_navigation.dart';
import '../contracts/statistics_query.dart';
import '../utils/platform_features.dart';
import 'event_detail_screen.dart';
import 'sync_center_screen.dart';

import '../theme/app_semantic_colors.dart';
import '../theme/app_theme.dart';
import '../theme/app_tokens.dart';

enum _DeletedEventDisplayMode { grouped, separate, hidden }

enum _StatisticsFilterAction {
  allEvents,
  parentSummary,
  showDeletedInParent,
  hideDeletedInParent,
  groupDeleted,
  separateDeleted,
  hideDeletedInAll,
}

class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key, this.onOpenHiddenTab});

  final ValueChanged<MainTabId>? onOpenHiddenTab;

  @override
  State<ProfileScreen> createState() => ProfileScreenState();
}

class ProfileScreenState extends State<ProfileScreen>
    with SingleTickerProviderStateMixin {
  final _scaffoldKey = GlobalKey<ScaffoldState>();

  void openSettings() => _scaffoldKey.currentState?.openDrawer();

  bool closeSettings() {
    if (_scaffoldKey.currentState?.isDrawerOpen != true) return false;
    _scaffoldKey.currentState!.closeDrawer();
    return true;
  }

  late TabController _tabController;
  int _groupValue = 0; // 0: 列表, 1: 饼图
  int _touchedIndex = -1;
  bool _showParentOnly = false; // false: 全部事件, true: 只显示父事件
  bool _showDeletedEvents = true;
  bool _groupDeletedEvents = true; // 全部事件视图中是否合并已删除标签
  Widget? _lastBuiltPage;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 4, vsync: this);
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => DayChangeBoundary(
        // 「今天 / 最近一月」与趋势都按 build 时的自然日计算，跨日后重建即可。
        builder: (_) => _buildPage(context),
      );

  Widget _buildPage(BuildContext context) {
    // IndexedStack 保留页面状态；隐藏时复用上次内容，回来再读取最新统计。
    if (!MainTabActivity.isActiveOf(context)) {
      return _lastBuiltPage ?? const SizedBox.shrink();
    }
    final provider = context.watch<StatisticsQuery>();
    final tabs = context.watch<MainTabProvider>();
    final hiddenTabs =
        tabs.order.where(tabs.hiddenTabs.contains).toList(growable: false);
    final showMore = hiddenTabs.isNotEmpty && widget.onOpenHiddenTab != null;
    final colorScheme = Theme.of(context).colorScheme;
    final wallpaperTheme = AppWallpaperTheme.of(context);
    final desktop = isDesktopPlatform;

    return _lastBuiltPage = Scaffold(
      key: _scaffoldKey,
      backgroundColor:
          wallpaperTheme.enabled ? Colors.transparent : colorScheme.surface,
      drawer: ProfileSettingsDrawer(
        width: desktop ? AppSizes.desktopSettingsDrawerWidth : null,
        onChanged: () => setState(() {}),
      ),
      appBar: AppBar(
        leadingWidth: showMore ? AppSizes.minTapTarget * 2 : null,
        leading: Row(
          children: [
            SizedBox(
              width: AppSizes.minTapTarget,
              // 桌面上侧栏已经负责导航，汉堡容易被当成导航按钮；
              // 这里打开的其实是设置抽屉，所以换成齿轮。
              child: desktop
                  ? IconButton(
                      tooltip: '设置',
                      icon: const Icon(Icons.settings_outlined),
                      onPressed: openSettings,
                    )
                  : const DrawerButton(),
            ),
            if (showMore)
              SizedBox(
                width: AppSizes.minTapTarget,
                child: PopupMenuButton<MainTabId>(
                  tooltip: '更多功能',
                  icon: const Icon(Icons.apps_outlined),
                  position: PopupMenuPosition.under,
                  onSelected: widget.onOpenHiddenTab,
                  itemBuilder: (context) => [
                    const PopupMenuItem<MainTabId>(
                      enabled: false,
                      child: Text('更多功能', style: AppText.sectionTitle),
                    ),
                    for (final tab in hiddenTabs)
                      PopupMenuItem(
                        key: ValueKey('hidden-main-tab-${tab.id}'),
                        value: tab,
                        child: Row(
                          children: [
                            Icon(tab.icon),
                            const SizedBox(width: AppSpacing.md),
                            Flexible(child: Text(tab.label)),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
          ],
        ),
        title: Text(
          "个人中心",
          style: TextStyle(
            color: colorScheme.onSurface,
            fontWeight: FontWeight.bold,
          ),
        ),
        backgroundColor: wallpaperTheme.enabled
            ? AppSurfaces.of(context).panel
            : Colors.transparent,
        elevation: 0,
        centerTitle: !desktop,
        actions: [
          // 该徽章只反映 Google 日历同步，桌面端本就关闭 Google 同步，不再展示。
          if (!isDesktopPlatform)
            CalendarSyncStatusBadge(
              onNotLoggedIn: openSettings,
              onOpenSyncCenter: () => Navigator.of(context).push<void>(
                MaterialPageRoute<void>(
                  builder: (_) => const SyncCenterScreen(
                    initialModule: SyncModule.googleCalendar,
                  ),
                ),
              ),
            ),
        ],
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          // 断点必须用内容宽度：页面在侧栏右侧的 Expanded 里，
          // MediaQuery 报的仍是整窗宽度（窗口 1000 + 侧栏 176 = 内容 824）。
          final wide = desktop &&
              constraints.maxWidth >=
                  AppSizes.desktopProfileTwoColumnBreakpoint;
          return Align(
            alignment: Alignment.topCenter,
            // 始终套限宽容器：跨档位切换时只改 maxWidth，ListView 不被替换，
            // 滚动位置得以保留。桌面以外 maxWidth 传 infinity，等于不生效。
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: desktop
                    ? AppSizes.desktopContentMaxWidth
                    : double.infinity,
              ),
              child: ListView(
                padding: desktop
                    ? const EdgeInsets.symmetric(
                        horizontal: AppSpacing.xl,
                        vertical: AppSpacing.lg,
                      )
                    : const EdgeInsets.symmetric(
                        horizontal: AppSpacing.pageHorizontal,
                        vertical: AppSpacing.sm,
                      ),
                children: wide
                    ? _buildDesktopBody(provider)
                    : _buildStackedBody(provider),
              ),
            ),
          );
        },
      ),
    );
  }

  /// 单列：手机版与桌面窄档共用，顺序与手机版一致。
  List<Widget> _buildStackedBody(StatisticsQuery provider) {
    final tabIndex = _tabController.index;
    return [
      _buildTrendChart(provider),
      const SizedBox(height: AppSpacing.block),
      _buildCustomTabBar(),
      const SizedBox(height: AppSpacing.block),
      _buildSummaryCards(provider, tabIndex),
      const SizedBox(height: AppSpacing.block),
      _buildStatisticsHeader(),
      const SizedBox(height: AppSpacing.sm),
      _buildStatisticsFilters(),
      const SizedBox(height: AppSpacing.sm),
      _groupValue == 0
          ? _buildDetailList(provider, tabIndex)
          : _buildPieChart(provider, tabIndex),
      const SizedBox(height: AppSpacing.xl),
    ];
  }

  /// 宽档：时段选择收窄左对齐，趋势图与概览卡并排，统计区保持整宽。
  List<Widget> _buildDesktopBody(StatisticsQuery provider) {
    final tabIndex = _tabController.index;
    return [
      Align(
        alignment: Alignment.centerLeft,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            maxWidth: AppSizes.desktopProfilePeriodWidth,
          ),
          child: _buildCustomTabBar(),
        ),
      ),
      const SizedBox(height: AppSpacing.block),
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: _buildTrendChart(
              provider,
              height: AppSizes.desktopProfileTrendChartHeight,
            ),
          ),
          const SizedBox(width: AppSpacing.xl),
          SizedBox(
            width: AppSizes.desktopProfileSummaryWidth,
            height: AppSizes.desktopProfileTrendChartHeight,
            child: _buildSummaryCards(provider, tabIndex, stacked: true),
          ),
        ],
      ),
      const SizedBox(height: AppSpacing.xl),
      _buildStatisticsHeader(),
      const SizedBox(height: AppSpacing.sm),
      _buildStatisticsFilters(),
      const SizedBox(height: AppSpacing.sm),
      _groupValue == 0
          ? _buildDetailList(provider, tabIndex)
          : _buildPieChart(provider, tabIndex),
      const SizedBox(height: AppSpacing.xl),
    ];
  }

  Widget _buildStatisticsHeader() {
    final colorScheme = Theme.of(context).colorScheme;

    return Row(
      children: [
        Expanded(
          child: Text(
            '分类统计',
            style: AppText.sectionTitle.copyWith(
              color: colorScheme.onSurface,
            ),
          ),
        ),
        Semantics(
          label: '统计展示方式',
          child: SegmentedButton<int>(
            segments: const [
              ButtonSegment<int>(
                value: 0,
                label: Text('列表'),
                icon: Icon(Icons.table_chart_outlined),
                tooltip: '列表视图',
              ),
              ButtonSegment<int>(
                value: 1,
                label: Text('饼图'),
                icon: Icon(Icons.pie_chart_outline),
                tooltip: '饼图视图',
              ),
            ],
            selected: {_groupValue},
            showSelectedIcon: false,
            onSelectionChanged: (selection) {
              if (selection.isEmpty) return;
              setState(() {
                _groupValue = selection.first;
                _touchedIndex = -1;
              });
            },
          ),
        ),
      ],
    );
  }

  Widget _buildStatisticsFilters() {
    return Align(
      alignment: Alignment.centerRight,
      child: Wrap(
        alignment: WrapAlignment.end,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: AppSpacing.sm,
        runSpacing: AppSpacing.xs,
        children: [
          _buildEventHierarchyControl(),
          _buildDeletedEventControl(),
        ],
      ),
    );
  }

  Widget _buildEventHierarchyControl() {
    final surfaces = AppSurfaces.of(context);

    return PopupMenuButton<_StatisticsFilterAction>(
      tooltip: '统计层级',
      padding: EdgeInsets.zero,
      position: PopupMenuPosition.under,
      offset: const Offset(0, AppSpacing.xs),
      constraints: const BoxConstraints(
        minWidth: 260,
        maxWidth: 320,
      ),
      shape: const RoundedRectangleBorder(
        borderRadius: AppRadius.cardAll,
      ),
      borderRadius: AppRadius.controlAll,
      color: surfaces.card,
      onSelected: _onStatisticsFilterActionSelected,
      itemBuilder: (context) => [
        _buildFilterMenuHeader('统计层级'),
        _buildFilterMenuItem(
          action: _StatisticsFilterAction.allEvents,
          label: '全部事件',
          description: '父事件和子事件分别显示',
          selected: !_showParentOnly,
        ),
        _buildFilterMenuItem(
          action: _StatisticsFilterAction.parentSummary,
          label: '父事件汇总',
          description: '将子事件合并到所属父事件',
          selected: _showParentOnly,
        ),
      ],
      child: _buildStatisticsFilterControl(
        prefix: '层级',
        value: _showParentOnly ? '父事件汇总' : '全部事件',
      ),
    );
  }

  Widget _buildDeletedEventControl() {
    final surfaces = AppSurfaces.of(context);
    final menuItems = <PopupMenuEntry<_StatisticsFilterAction>>[
      _buildFilterMenuHeader('已删除事件'),
      if (_showParentOnly) ...[
        _buildFilterMenuItem(
          action: _StatisticsFilterAction.showDeletedInParent,
          label: '显示',
          description: '计入“已删除”汇总',
          selected: _showDeletedEvents,
        ),
        _buildFilterMenuItem(
          action: _StatisticsFilterAction.hideDeletedInParent,
          label: '不显示',
          description: '从统计结果中排除',
          selected: !_showDeletedEvents,
        ),
      ] else ...[
        _buildFilterMenuItem(
          action: _StatisticsFilterAction.groupDeleted,
          label: '合并显示',
          description: '所有已删除事件合并为“已删除”',
          selected:
              _deletedEventDisplayMode == _DeletedEventDisplayMode.grouped,
        ),
        _buildFilterMenuItem(
          action: _StatisticsFilterAction.separateDeleted,
          label: '独立显示',
          description: '保留原事件名称，分别列出',
          selected:
              _deletedEventDisplayMode == _DeletedEventDisplayMode.separate,
        ),
        _buildFilterMenuItem(
          action: _StatisticsFilterAction.hideDeletedInAll,
          label: '不显示',
          description: '从统计结果中排除',
          selected: _deletedEventDisplayMode == _DeletedEventDisplayMode.hidden,
        ),
      ],
    ];

    return PopupMenuButton<_StatisticsFilterAction>(
      tooltip: '已删除事件',
      padding: EdgeInsets.zero,
      position: PopupMenuPosition.under,
      offset: const Offset(0, AppSpacing.xs),
      constraints: const BoxConstraints(
        minWidth: 260,
        maxWidth: 320,
      ),
      shape: const RoundedRectangleBorder(
        borderRadius: AppRadius.cardAll,
      ),
      borderRadius: AppRadius.controlAll,
      color: surfaces.card,
      onSelected: _onStatisticsFilterActionSelected,
      itemBuilder: (context) => menuItems,
      child: _buildStatisticsFilterControl(
        prefix: '删除',
        value: _showParentOnly
            ? (_showDeletedEvents ? '显示' : '不显示')
            : switch (_deletedEventDisplayMode) {
                _DeletedEventDisplayMode.grouped => '合并显示',
                _DeletedEventDisplayMode.separate => '独立显示',
                _DeletedEventDisplayMode.hidden => '不显示',
              },
        compact: true,
      ),
    );
  }

  Widget _buildStatisticsFilterControl({
    required String prefix,
    required String value,
    bool compact = false,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    final surfaces = AppSurfaces.of(context);

    return Container(
      height: AppSizes.button,
      padding: EdgeInsets.symmetric(
        horizontal: compact ? AppSpacing.xs : AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: surfaces.subtle,
        borderRadius: AppRadius.controlAll,
        border: Border.all(color: surfaces.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: '$prefix：',
                  style: AppText.caption.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
                TextSpan(
                  text: value,
                  style: AppText.button.copyWith(
                    color: colorScheme.onSurface,
                  ),
                ),
              ],
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(width: AppSpacing.xs),
          Icon(
            Icons.keyboard_arrow_down_rounded,
            size: 18,
            color: colorScheme.onSurfaceVariant,
          ),
        ],
      ),
    );
  }

  _DeletedEventDisplayMode get _deletedEventDisplayMode {
    if (!_showDeletedEvents) return _DeletedEventDisplayMode.hidden;
    return _groupDeletedEvents
        ? _DeletedEventDisplayMode.grouped
        : _DeletedEventDisplayMode.separate;
  }

  PopupMenuItem<_StatisticsFilterAction> _buildFilterMenuHeader(String label) {
    final colorScheme = Theme.of(context).colorScheme;
    return PopupMenuItem<_StatisticsFilterAction>(
      enabled: false,
      height: AppSizes.button,
      child: Text(
        label,
        style: AppText.caption.copyWith(
          color: colorScheme.primary,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  PopupMenuItem<_StatisticsFilterAction> _buildFilterMenuItem({
    required _StatisticsFilterAction action,
    required String label,
    required String description,
    required bool selected,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    return PopupMenuItem<_StatisticsFilterAction>(
      value: action,
      child: Row(
        children: [
          Icon(
            selected
                ? Icons.radio_button_checked
                : Icons.radio_button_unchecked,
            size: 20,
            color:
                selected ? colorScheme.primary : colorScheme.onSurfaceVariant,
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: AppText.body.copyWith(
                    color: colorScheme.onSurface,
                  ),
                ),
                Text(
                  description,
                  style: AppText.caption.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  void _onStatisticsFilterActionSelected(_StatisticsFilterAction action) {
    setState(() {
      switch (action) {
        case _StatisticsFilterAction.allEvents:
          _showParentOnly = false;
        case _StatisticsFilterAction.parentSummary:
          _showParentOnly = true;
        case _StatisticsFilterAction.showDeletedInParent:
          _showDeletedEvents = true;
        case _StatisticsFilterAction.hideDeletedInParent:
          _showDeletedEvents = false;
        case _StatisticsFilterAction.groupDeleted:
          _showDeletedEvents = true;
          _groupDeletedEvents = true;
        case _StatisticsFilterAction.separateDeleted:
          _showDeletedEvents = true;
          _groupDeletedEvents = false;
        case _StatisticsFilterAction.hideDeletedInAll:
          _showDeletedEvents = false;
      }
    });
  }

  // 核心：双曲线折线图组件
  Widget _buildTrendChart(
    StatisticsQuery provider, {
    double height = AppSizes.profileTrendChartHeight,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    final daily = _computeDaily30(provider); // 一次遍历，两条曲线共用
    return Container(
      height: height,
      padding: const EdgeInsets.fromLTRB(10, 20, 20, 10),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerLowest,
        borderRadius: AppRadius.sheetAll,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 10,
          )
        ],
      ),
      child: Column(
        children: [
          Text(
            '近 30 天趋势（固定范围）',
            style: AppText.body.copyWith(
              fontWeight: FontWeight.bold,
              color: colorScheme.onSurface,
            ),
          ),
          const SizedBox(height: 15),
          Expanded(
            child: LineChart(
              LineChartData(
                minY: 0,
                gridData: const FlGridData(show: false),
                titlesData: FlTitlesData(
                  show: true,
                  rightTitles: const AxisTitles(
                      sideTitles: SideTitles(showTitles: false)),
                  topTitles: const AxisTitles(
                      sideTitles: SideTitles(showTitles: false)),
                  leftTitles: const AxisTitles(
                      sideTitles: SideTitles(showTitles: false)),
                  // 底部显示中文日期
                  bottomTitles: AxisTitles(
                    sideTitles: SideTitles(
                      showTitles: true,
                      reservedSize: 22,
                      interval: 5,
                      getTitlesWidget: (value, meta) {
                        final now = DateTime.now();
                        final index = value.toInt();
                        final date =
                            DateTime(now.year, now.month, now.day - 30 + index);
                        return Padding(
                          padding: const EdgeInsets.only(top: 8.0),
                          child: Text('${date.day}日',
                              style: AppText.badge.copyWith(
                                fontWeight: FontWeight.normal,
                                color: colorScheme.onSurfaceVariant,
                              )),
                        );
                      },
                    ),
                  ),
                ),
                borderData: FlBorderData(show: false),
                lineBarsData: [
                  // 曲线 1: 投入时间 (绿色)
                  LineChartBarData(
                    spots: _generateTimeSpots(daily), // 真实数据点
                    isCurved: false,
                    color: AppSemanticColors.brand,
                    barWidth: 3,
                    dotData: const FlDotData(show: false),
                    belowBarData: BarAreaData(
                        show: true,
                        color: AppSemanticColors.brand.withValues(alpha: 0.1)),
                  ),
                  // 曲线 2: 事件数量 (橙色)
                  LineChartBarData(
                    spots: _generateCountSpots(daily), // 真实数据点
                    isCurved: false,
                    color: AppSemanticColors.warning,
                    barWidth: 3,
                    dotData: const FlDotData(show: false),
                    belowBarData: BarAreaData(
                        show: true,
                        color:
                            AppSemanticColors.warning.withValues(alpha: 0.05)),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
          // 图例
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _buildLegend(AppSemanticColors.brand, "投入时长(h)"),
              const SizedBox(width: 20),
              _buildLegend(AppSemanticColors.warning, "事件数量"),
            ],
          )
        ],
      ),
    );
  }

  Widget _buildLegend(Color color, String text) {
    final colorScheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        Container(
            width: 10,
            height: 10,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
        const SizedBox(width: 4),
        Text(
          text,
          style: AppText.badge.copyWith(
              fontWeight: FontWeight.normal,
              color: colorScheme.onSurfaceVariant),
        ),
      ],
    );
  }

  // 自定义 TabBar 样式
  Widget _buildCustomTabBar() {
    final colorScheme = Theme.of(context).colorScheme;
    return Container(
      height: AppSizes.tabBar,
      // 如果 TabBar 放在过窄的容器里，可以尝试稍微调大外层宽度或减小 padding
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        // 背景启用时跟随「界面不透明度」；High 档主题里保持不透明（见 app_theme 注释）
        color: context.wallpaperFill(colorScheme.surfaceContainerHigh),
        borderRadius: AppRadius.cardAll,
      ),
      child: TabBar(
        controller: _tabController,
        // 1. 关闭滚动，确保 TabBar 整体填满 Container，滑块在内部滑动
        isScrollable: false,

        // 2. 将指示器设置为 tab，这样白色块会填满整个选项区域，滑动感更强
        indicatorSize: TabBarIndicatorSize.tab,

        // 3. 移除默认的底部横线
        dividerColor: Colors.transparent,

        indicator: BoxDecoration(
          color: colorScheme.surfaceContainerLowest,
          borderRadius: AppRadius.controlAll,
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.06),
              blurRadius: 5,
            )
          ],
        ),
        // 品牌绿直接当文字色在白底只有约 2.2:1、在 surfaceContainerHigh 上更低。
        // 这里按"选中块所在的更差底面"取可读版本，保持色相但压到 ≥4.5:1。
        labelColor: AppSemanticColors.readableOn(
            AppSemanticColors.brand, colorScheme.surfaceContainerHigh),
        unselectedLabelColor: colorScheme.onSurfaceVariant,
        labelStyle: AppText.caption.copyWith(
          fontWeight: FontWeight.bold,
          height: 1.1, // 微调行高，防止文字偏下
        ),

        // 4. 关键：将 labelPadding 设为极小值，给文字留出最大空间
        labelPadding: const EdgeInsets.symmetric(horizontal: 2),

        tabs: [
          for (final label in const ['今天', '最近一周', '最近一月', '总览'])
            Tab(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(label, maxLines: 1),
              ),
            ),
        ],
        onTap: (index) => setState(() {}),
      ),
    );
  }

  // 概览卡片
  Widget _buildSummaryCards(
    StatisticsQuery provider,
    int tabIndex, {
    bool stacked = false,
  }) {
    final stats = _getDataByTab(provider, tabIndex);
    double totalHours = stats.values.fold(0, (sum, item) => sum + item);
    final hoursCard = _statCard(
        "总投入/小时", totalHours.toStringAsFixed(1), AppSemanticColors.brand);
    final countCard =
        _statCard("涉及项目数", stats.length.toString(), AppSemanticColors.info);

    // 宽档：两张卡竖排在趋势图右侧，与外层固定 280 高对齐。
    if (stacked) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: hoursCard),
          const SizedBox(height: AppSpacing.md),
          Expanded(child: countCard),
        ],
      );
    }

    return Row(
      children: [
        Expanded(child: hoursCard),
        const SizedBox(width: AppSpacing.lg),
        Expanded(child: countCard),
      ],
    );
  }

  Widget _statCard(String label, String value, Color color) {
    final colorScheme = Theme.of(context).colorScheme;
    // 不返回 Expanded：窄档在 Row 里用、宽档在 Column 里用，包法由调用方决定。
    return Container(
      padding: AppSpacing.cardComfortable,
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerLowest,
        borderRadius: AppRadius.sheetAll,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(value,
                style: AppText.display.copyWith(
                  fontWeight: FontWeight.bold,
                  color: colorScheme.onSurface,
                  letterSpacing: -1,
                )),
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              Container(
                  width: 8,
                  height: 8,
                  decoration:
                      BoxDecoration(color: color, shape: BoxShape.circle)),
              const SizedBox(width: AppSpacing.xs),
              Flexible(
                child: Text(label,
                    style: AppText.caption.copyWith(
                      fontWeight: FontWeight.w500,
                      color: colorScheme.onSurfaceVariant,
                    )),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // 详细列表
  Widget _buildDetailList(StatisticsQuery provider, int tabIndex) {
    final colorScheme = Theme.of(context).colorScheme;
    final rawStats = _getDataByTab(provider, tabIndex);
    // 将 Map 转换为 List 并按时长(value)降序排序
    final stats = rawStats.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    double total = stats.fold(0, (sum, item) => sum + item.value);

    if (stats.isEmpty) {
      return Center(
          child: Text("本时段暂无记录",
              style: TextStyle(color: colorScheme.onSurfaceVariant)));
    }

    return Container(
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerLowest,
        borderRadius: AppRadius.sheetAll,
      ),
      child: ListView.separated(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        itemCount: stats.length,
        separatorBuilder: (context, index) =>
            Divider(height: 1, color: colorScheme.outlineVariant),
        itemBuilder: (context, index) {
          final entry = stats[index];
          String key = entry.key;
          double val = entry.value;
          double percent = (val / total) * 100;
          Color itemColor = AppSemanticColors.chartAt(index);

          return Material(
            color: Colors.transparent,
            child: ListTile(
              dense: true,
              // 桌面指针划过的反馈：Material 3 默认有一层很淡的叠色，
              // 这里显式给一档，保证浅色卡片上也看得出来。
              hoverColor: colorScheme.onSurface.withValues(alpha: 0.06),
              onTap: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (context) => EventDetailScreen(
                      eventName: key,
                      tabIndex: tabIndex,
                      groupDeleted: _groupDeletedEvents,
                      includeDeleted: _showDeletedEvents,
                    ),
                  ),
                );
              },
              leading: Container(
                width: 12,
                height: 12,
                decoration: BoxDecoration(
                    color: itemColor.withValues(alpha: 0.6),
                    shape: BoxShape.circle),
              ),
              title: Text(key,
                  style: AppText.body.copyWith(
                    fontWeight: FontWeight.bold,
                    color: colorScheme.onSurface,
                  )),
              subtitle: Text("占比 ${percent.toStringAsFixed(1)}%",
                  style: AppText.caption.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  )),
              trailing: Text("${val.toStringAsFixed(2)} h",
                  style: AppText.sectionTitle.copyWith(
                    fontWeight: FontWeight.w900,
                    color: colorScheme.onSurface,
                  )),
            ),
          );
        },
      ),
    );
  }

  // 饼状图统计
  Widget _buildPieChart(StatisticsQuery provider, int tabIndex) {
    final colorScheme = Theme.of(context).colorScheme;
    final rawStats = _getDataByTab(provider, tabIndex);
    final stats = rawStats.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    double total = stats.fold(0, (sum, item) => sum + item.value);

    if (stats.isEmpty) {
      return Center(
          child: Text("本时段暂无记录",
              style: TextStyle(color: colorScheme.onSurfaceVariant)));
    }

    final chart = Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerLowest,
        borderRadius: AppRadius.sheetAll,
      ),
      child: Column(
        children: [
          SizedBox(
            height: 260,
            child: PieChart(
              PieChartData(
                pieTouchData: PieTouchData(
                  touchCallback: (FlTouchEvent event, pieTouchResponse) {
                    final touchedSection = pieTouchResponse?.touchedSection;
                    setState(() {
                      if (!event.isInterestedForInteractions ||
                          touchedSection == null) {
                        if (event is FlTapUpEvent) {
                          _touchedIndex = -1;
                        }
                        return;
                      }
                      _touchedIndex = touchedSection.touchedSectionIndex;
                    });

                    if (event is FlTapUpEvent && touchedSection != null) {
                      final index = touchedSection.touchedSectionIndex;
                      if (index >= 0 && index < stats.length) {
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (context) => EventDetailScreen(
                              eventName: stats[index].key,
                              tabIndex: tabIndex,
                              groupDeleted: _groupDeletedEvents,
                              includeDeleted: _showDeletedEvents,
                            ),
                          ),
                        );
                      }
                    }
                  },
                ),
                sectionsSpace: 2,
                centerSpaceRadius: 40,
                sections: List.generate(stats.length, (i) {
                  final entry = stats[i];
                  final color = AppSemanticColors.chartAt(i);
                  final percentage = (entry.value / total * 100);
                  final isTouched = i == _touchedIndex;
                  final double fontSize = isTouched ? 14.0 : 12.0;
                  final double radius = isTouched ? 60.0 : 50.0;

                  return PieChartSectionData(
                    color: color,
                    value: entry.value,
                    title: isTouched
                        ? '${entry.key}\n${percentage.toStringAsFixed(1)}%'
                        : (percentage < 5
                            ? ''
                            : '${percentage.toStringAsFixed(1)}%'),
                    radius: radius,
                    titlePositionPercentageOffset: isTouched ? 1.5 : 0.5,
                    titleStyle: TextStyle(
                        fontSize: fontSize,
                        fontWeight: FontWeight.bold,
                        color: isTouched
                            ? colorScheme.onSurface
                            : AppSemanticColors.onColor(color)),
                  );
                }),
              ),
            ),
          ),
          const SizedBox(height: 20),
          // 图例
          Wrap(
            spacing: 16,
            runSpacing: 8,
            alignment: WrapAlignment.center,
            children: List.generate(stats.length, (i) {
              final entry = stats[i];
              final color = AppSemanticColors.chartAt(i);
              return Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 10,
                    height: 10,
                    decoration:
                        BoxDecoration(color: color, shape: BoxShape.circle),
                  ),
                  const SizedBox(width: 4),
                  Text(entry.key,
                      style: AppText.caption.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      )),
                ],
              );
            }),
          ),
        ],
      ),
    );
    if (!isDesktopPlatform) return chart;
    // 饼图不需要横向空间，桌面上限宽居中，避免图例被拉成一长条。
    return Align(
      alignment: Alignment.center,
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          maxWidth: AppSizes.desktopProfilePieMaxWidth,
        ),
        child: chart,
      ),
    );
  }

  // 获取数据方法保持不变
  Map<String, double> _getDataByTab(StatisticsQuery provider, int index) {
    DateTime now = DateTime.now();
    DateTime start;
    if (index == 0) {
      start = DateTime(now.year, now.month, now.day);
    } else if (index == 1) {
      // 与「最近一月」的 30 天口径一致：含今天共 7 个自然日。
      start = now.subtract(const Duration(days: 6));
    } else if (index == 2) {
      // 近一月：取上个月的同一天；若该日不存在（如 3/31 → 2 月只有 28/29 天），
      // 取上个月最后一天，避免 DateTime 归一化导致窗口错位
      final lastMonthLastDay = DateTime(now.year, now.month, 0);
      start = now.day <= lastMonthLastDay.day
          ? DateTime(now.year, now.month - 1, now.day)
          : lastMonthLastDay;
    } else {
      // 「总览」从最早有记录的自然日开始，不把年份写死；
      // 没有任何记录时用今天，区间为空、统计自然为 0。
      final earliest = provider.earliestRecordedDay;
      final today = DateTime(now.year, now.month, now.day);
      start = earliest != null && !earliest.isAfter(now) ? earliest : today;
    }
    return _showParentOnly
        ? provider.getParentStatistics(
            start,
            now,
            includeDeleted: _showDeletedEvents,
          )
        : provider.getStatisticsWithTemporaryGrouped(
            start,
            now,
            groupDeleted: _groupDeletedEvents,
            includeDeleted: _showDeletedEvents,
          );
  }

  // 趋势使用独立缓存，不替换分类统计当前日期区间的缓存。
  List<DailyStatistics> _computeDaily30(StatisticsQuery provider) {
    final now = DateTime.now();
    return provider.getDailyStatistics(
      DateTime(now.year, now.month, now.day - 29),
      DateTime(now.year, now.month, now.day),
    );
  }

  // 获取最近30天每天的 [时长] 数据点
  List<FlSpot> _generateTimeSpots(List<({double hours, int count})> daily) {
    return List.generate(
      30,
      (i) => FlSpot(i + 1.0, double.parse(daily[i].hours.toStringAsFixed(1))),
    );
  }

  // 获取最近30天每天的 [事件数量] 数据点
  List<FlSpot> _generateCountSpots(List<({double hours, int count})> daily) {
    return List.generate(30, (i) => FlSpot(i + 1.0, daily[i].count.toDouble()));
  }
}