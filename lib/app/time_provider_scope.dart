import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../contracts/backup_actions.dart';
import '../contracts/category_actions.dart';
import '../contracts/category_sidebar_view.dart';
import '../contracts/event_history_query.dart';
import '../contracts/identity_actions.dart';
import '../contracts/schedule_actions.dart';
import '../contracts/schedule_query.dart';
import '../contracts/settings_status_view.dart';
import '../contracts/shell_status_view.dart';
import '../contracts/statistics_query.dart';
import '../contracts/sync_actions.dart';
import '../contracts/sync_status_view.dart';
import '../contracts/target_actions.dart';
import '../contracts/target_stats_query.dart';
import '../contracts/template_actions.dart';
import '../models/time_block_reminder.dart';
import '../providers/adapters/sync_center_provider_adapter.dart';
import '../providers/adapters/time_provider_search_source.dart';
import '../providers/time_provider.dart';
import '../providers/wake_up_provider.dart';
import '../providers/indulgence_provider.dart';
import '../services/feishu_calendar_sync_service.dart';
import '../services/sync_center_service.dart';
import '../services/time_block_reminder_service.dart';
import '../utils/local_day_range.dart';
import '../utils/time_block_reminder_plan.dart';

/// 时间块提醒的数据源：今天 + 未来两天。
///
/// 返回 null 表示数据尚未就绪（初始化中 / 身份切换 / 正在查看对方日程）：
/// 服务会原样保留现有排程，不能把「读不到」当成「没有事件」。
List<TimeBlockReminderDay>? timeBlockReminderDays(TimeProvider provider) {
  if (!provider.shellStatus.isInitialLoadFinished) return null;
  if (!provider.shellStatus.isTimeBlockReminderSourceReady) return null;
  final today = localDayOf(DateTime.now());
  return <TimeBlockReminderDay>[
    for (var offset = 0; offset < timeBlockReminderDayCount; offset++)
      TimeBlockReminderDay(
        date: today.add(Duration(days: offset)),
        slots: provider.scheduleQuery.getSlotsForDate(
              provider.scheduleActions.dateKeyFor(today.add(Duration(days: offset))),
            ) ??
            const [],
      ),
  ];
}
class TimeProviderScope extends StatefulWidget {
  const TimeProviderScope({
    required this.feishuSyncService,
    required this.child,
    super.key,
  });

  final FeishuCalendarSyncService feishuSyncService;
  final Widget child;

  @override
  State<TimeProviderScope> createState() => _TimeProviderScopeState();
}
class _TimeProviderScopeState extends State<TimeProviderScope> {
  late final TimeProvider _provider;

  @override
  void initState() {
    super.initState();
    _provider = TimeProvider(
      statusCoordinator: context.read<SyncStatusCoordinator>(),
      feishuSyncService: widget.feishuSyncService,
      // 前台每 60 秒做一次「只看远端 SHA」的日程增量拉取，
      // 远端与本地一致时不下载正文；切后台自动停止。
      scheduleAutoRefreshInterval: const Duration(seconds: 60),
      // 时间块提醒靠落盘提交回调重排，服务不反向依赖 Provider。
      onScheduleCommitted: TimeBlockReminderService.requestReconcile,
    );
    TimeBlockReminderService.attachScheduleSource(
      () => timeBlockReminderDays(_provider),
    );
  }

  @override
  void dispose() {
    _provider.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        // 时间块网格只需要读取槽位与分类，注册成独立窄接口。
        ListenableProvider<ScheduleQuery>.value(value: _provider.scheduleQuery),
        ListenableProvider<CategorySidebarView>.value(
          value: _provider.categorySidebar,
        ),
        // 其余读视图与动作面都指向同一个实例：组件只声明自己需要的切片，
        // 既不会被整页通知牵连，也拿不到别的模块的写能力。
        ListenableProvider<SyncStatusView>.value(value: _provider.syncStatus),
        ListenableProvider<SettingsStatusView>.value(value: _provider.settingsStatus),
        ListenableProvider<StatisticsQuery>.value(value: _provider.statistics),
        ListenableProvider<TargetStatsQuery>.value(value: _provider.targetStats),
        ListenableProvider<EventHistoryQuery>.value(value: _provider.eventHistory),
        ListenableProvider<ShellStatusView>.value(value: _provider.shellStatus),
        InheritedProvider<ScheduleActions>.value(value: _provider.scheduleActions),
        InheritedProvider<CategoryActions>.value(value: _provider.categoryActions),
        InheritedProvider<TemplateActions>.value(value: _provider.templateActions),
        InheritedProvider<TargetActions>.value(value: _provider.targetActions),
        InheritedProvider<SyncActions>.value(value: _provider.syncActions),
        InheritedProvider<IdentityActions>.value(value: _provider.identityActions),
        InheritedProvider<BackupActions>.value(value: _provider.backupActions),
        // 搜索页自己构造 UnifiedSearchService，适配器在这里注册一次。
        Provider<TimeProviderSearchSource>.value(
          value: TimeProviderSearchSource(_provider),
        ),
        ChangeNotifierProvider<SyncCenterController>(
          create: (context) => _provider.buildSyncCenterController(
            coordinator: context.read<SyncStatusCoordinator>(),
            wakeUpProvider: context.read<WakeUpProvider>(),
            indulgenceProvider: context.read<IndulgenceProvider>(),
          ),
        ),
      ],
      child: widget.child,
    );
  }
}



