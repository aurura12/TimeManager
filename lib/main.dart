import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:time_manager/providers/theme_mode_provider.dart';
import 'package:time_manager/providers/background_image_provider.dart';
import 'app/app_recovery.dart';
import 'app/time_manager_app.dart';
import 'app/error_handling.dart';
import 'app/error_reference.dart';
import 'providers/main_tab_provider.dart';
import 'providers/now_marker_provider.dart';
import 'providers/event_label_style_provider.dart';
import 'providers/haptics_provider.dart';
import 'providers/on_this_day_popup_provider.dart';
import 'providers/desktop_shortcut_provider.dart';
import 'providers/desktop_layout_provider.dart';
import 'providers/menu_bar_provider.dart';
import 'package:time_manager/theme/app_theme.dart';
import 'providers/adapters/sync_center_provider_adapter.dart';
import 'contracts/backup_actions.dart';
import 'contracts/category_actions.dart';
import 'contracts/category_sidebar_view.dart';
import 'contracts/event_history_query.dart';
import 'contracts/identity_actions.dart';
import 'contracts/app_identity_query.dart';
import 'contracts/check_in_reminder_port.dart';
import 'contracts/diary_reminder_port.dart';
import 'contracts/time_block_reminder_port.dart';
import 'contracts/feishu_credentials.dart';
import 'contracts/google_account.dart';
import 'contracts/diary_local_storage.dart';
import 'contracts/diary_search_index.dart';
import 'contracts/log_sink.dart';
import 'contracts/schedule_actions.dart';
import 'contracts/schedule_query.dart';
import 'contracts/settings_status_view.dart';
import 'contracts/shell_status_view.dart';
import 'contracts/statistics_query.dart';
import 'contracts/sync_actions.dart';
import 'contracts/update_gateway.dart';
import 'contracts/sync_status_view.dart';
import 'contracts/target_actions.dart';
import 'contracts/template_actions.dart';
import 'providers/adapters/time_provider_search_source.dart';
import 'providers/time_provider.dart';
import 'providers/wake_up_provider.dart';
import 'services/diary_local_store.dart';
import 'services/app_identity_query_adapter.dart';
import 'services/check_in_reminder_adapter.dart';
import 'services/diary_reminder_adapter.dart';
import 'services/time_block_reminder_adapter.dart';
import 'services/feishu_credential_adapter.dart';
import 'services/google_account_adapter.dart';
import 'services/update_gateway_adapter.dart';
import 'services/diary_search_service.dart';
import 'services/wake_up_sync_dependencies.dart';
import 'services/app_log_service.dart';
import 'services/check_in_reminder_service.dart';
import 'services/diary_reminder_diagnostics.dart';
import 'services/diary_reminder_service.dart';
import 'services/feishu_calendar_sync_service.dart';
import 'services/sync_center_service.dart';
import 'services/time_block_reminder_service.dart';
import 'services/windows_legacy_preferences_migration.dart';










/// 根层 Esc 只允许关闭真正可关闭的顶层弹层。
///
/// 页面路由（例如添加/编辑表单）即使可以 pop，也不能被这个快捷键
/// 当作临时弹层关闭；输入框中的 Esc 因此不会静默丢弃整页表单。
bool isDismissiblePopupRoute(Route<dynamic>? route) {
  return route is PopupRoute && route.isCurrent && route.barrierDismissible;
}





void _runStartupFailurePage({
  required AppLogService service,
  required Object error,
  required StackTrace stackTrace,
  required StartupRetryCallback retryStartup,
}) {
  final code = buildErrorReferenceCode(
    scope: 'STARTUP',
    error: error,
    stackTrace: stackTrace,
  );
  service.error(
    '应用启动失败 [$code]',
    source: 'startup',
    error: error,
    stackTrace: stackTrace,
  );
  final retryController = StartupRecoveryController(retryStartup);
  runApp(
    MaterialApp(
      theme: AppTheme.light(),
      home: SafeErrorPage(
        kind: SafeErrorPageKind.startup,
        errorCode: code,
        onReload: () => unawaited(retryController.retry()),
      ),
    ),
  );
}

Future<void> _initializeAndRunApplication({
  required AppLogService appLogService,
  required AppRecoveryController recoveryController,
}) async {
  final migrationResult = await WindowsLegacyPreferencesMigration().migrate();
  if (migrationResult.didMigrate) {
    debugPrint(
      'Windows legacy preferences migrated: '
      '${migrationResult.migratedKeyCount} keys',
    );
  } else if (migrationResult.status == WindowsLegacyMigrationStatus.failed) {
    final code = buildErrorReferenceCode(
      scope: 'MIGRATE',
      error: migrationResult.error ?? StateError('migration failed'),
    );
    appLogService.error(
      'Windows legacy preferences migration failed [$code]',
      source: 'startup',
      error: migrationResult.error,
    );
  }

  try {
    await appLogService.initialize();
  } catch (error, stackTrace) {
    final code = buildErrorReferenceCode(
      scope: 'LOG',
      error: error,
      stackTrace: stackTrace,
    );
    appLogService.error(
      '应用日志初始化失败 [$code]',
      source: 'startup',
      error: error,
      stackTrace: stackTrace,
    );
  }
  HttpOverrides.global = StableHttpOverrides();

  // 提醒（仅 Android）。原生事件导入必须在 AppLogService.initialize() 之后，
  // 触发过程的日志才会出现在「运行日志」里。fire-and-forget：
  // 提醒出任何问题都不得阻塞启动。
  if (Platform.isAndroid) {
    unawaited(() async {
      try {
        await DiaryReminderDiagnostics.importPendingEvents();
      } catch (error, stackTrace) {
        appLogService.error(
          '原生提醒日志导入失败',
          source: DiaryReminderService.logSource,
          error: error,
          stackTrace: stackTrace,
        );
      }
      try {
        await DiaryReminderService.initialize();
      } catch (error, stackTrace) {
        appLogService.error(
          '写日记提醒初始化失败',
          source: DiaryReminderService.logSource,
          error: error,
          stackTrace: stackTrace,
        );
      }
      try {
        await CheckInReminderService.initialize();
      } catch (error, stackTrace) {
        appLogService.error(
          '打卡提醒初始化失败',
          source: CheckInReminderService.logSource,
          error: error,
          stackTrace: stackTrace,
        );
      }
      try {
        // 只初始化插件、通道与身份订阅；真正排程等首份时间块数据就绪。
        await TimeBlockReminderService.initialize();
      } catch (error, stackTrace) {
        appLogService.error(
          '时间块提醒初始化失败',
          source: TimeBlockReminderService.logSource,
          error: error,
          stackTrace: stackTrace,
        );
      }
    }());
  }

  // 飞书同步是「日程 → 飞书」的唯一出口，由应用持有一份，
  // 通过 Provider 分发给 TimeProvider 和设置页，不再用全局单例。
  final feishuCalendarSync = FeishuCalendarSyncService();

  // 菜单栏常驻：先完成状态对账再建首帧，避免主界面先在 400 宽的
  // 面板窗口里布局一次。失败时 provider 内部会回退并强制显示主窗口。
  final menuBarProvider = MenuBarProvider();
  try {
    await menuBarProvider.ready.timeout(const Duration(seconds: 2));
  } on Object {
    // ready 自己已兜底，这里只防极端情况下卡住启动。
  }

  runApp(
    MultiProvider(
      providers: [
        // 日志出口与日志页的只读查询共用同一个实例。
        Provider<LogSink>.value(value: appLogService),
        ListenableProvider<AppLogQuery>.value(value: appLogService),
        // 日记本地存储无状态，全进程共用一个实例即可。
        Provider<AppIdentityQuery>.value(value: const AppIdentityQueryAdapter()),
        Provider<FeishuCredentialPort>.value(value: const FeishuCredentialAdapter()),
        Provider<GoogleAccount>.value(value: const GoogleAccountAdapter()),
        Provider<UpdateGateway>.value(value: const UpdateGatewayAdapter()),
        Provider<DiaryReminderPort>.value(value: const DiaryReminderAdapter()),
        Provider<TimeBlockReminderPort>.value(
          value: const TimeBlockReminderAdapter(),
        ),
        Provider<CheckInReminderPort>.value(
          value: const CheckInReminderAdapter(),
        ),
        Provider<DiaryLocalStorage>.value(value: defaultDiaryLocalStore),
        // 日记索引必须全进程共享：日记页、搜索页、那年今日读同一份缓存。
        Provider<DiarySearchIndex>.value(value: defaultDiarySearchService),
        // 应用级共享实例：飞书同步带进度状态，必须全局唯一。
        Provider<FeishuCalendarSyncService>.value(value: feishuCalendarSync),
        // 所有同步入口（同步中心、日程页、出行页、日记页、打卡、后台自动
        // 同步）共用同一个状态中心，避免各自维护一份状态。
        ChangeNotifierProvider<SyncStatusCoordinator>(
          create: (context) => SyncStatusCoordinator(),
        ),
        // 日程门面由 _TimeProviderScope 持有，只把 contracts/ 下的窄接口
        // 挂进树：页面拿不到 TimeProvider，也就调不到别的域。
        // 起床同步不依赖目标页是否打开或显示，隐藏该标签时仍能跨端同步。
        ChangeNotifierProvider<WakeUpProvider>(
          lazy: false,
          create: (context) => WakeUpProvider(
            syncDependencies: WakeUpSyncDependencies.production(),
            statusCoordinator: context.read<SyncStatusCoordinator>(),
          ),
        ),
        ChangeNotifierProvider(create: (context) => ThemeModeProvider()),
        ChangeNotifierProvider(create: (_) => MainTabProvider()),
        // 注册成可空泛型：没有注入该 Provider 的宿主（部分测试）读到 null 并回落默认两行，
        // 不会因为缺 Provider 直接抛异常。
        ChangeNotifierProvider<EventLabelStyleProvider?>(
          create: (_) => EventLabelStyleProvider(),
        ),
        // 同样用可空泛型：没有注册的宿主（部分测试）按默认显示处理。
        ChangeNotifierProvider<NowMarkerProvider?>(
          create: (_) => NowMarkerProvider(),
        ),
        // 触感开关同理用可空泛型：缺 Provider 的宿主按默认开启处理。
        ChangeNotifierProvider<HapticsProvider?>(
          create: (_) => HapticsProvider(),
        ),
        // 「那年今日」自动弹出开关同理可空：缺 Provider 时按默认自动弹出。
        ChangeNotifierProvider<OnThisDayPopupProvider?>(
          create: (_) => OnThisDayPopupProvider(),
        ),
        ChangeNotifierProvider(create: (_) => DesktopShortcutProvider()),
        ChangeNotifierProvider(create: (_) => DesktopLayoutProvider()),
        // 用可空泛型注册：缺 Provider 的宿主（部分测试）读 null 并当作
        // 「没有菜单栏模式」，不会因为缺 Provider 直接抛异常。
        ChangeNotifierProvider<MenuBarProvider?>.value(value: menuBarProvider),
        ChangeNotifierProvider<BackgroundImageProvider>(
          create: (_) {
            final provider = BackgroundImageProvider();
            unawaited(provider.initialize());
            return provider;
          },
        ),
      ],
      child: _TimeProviderScope(
        feishuSyncService: feishuCalendarSync,
        child: AppRecoveryBoundary(
          controller: recoveryController,
          child: const TimeManagerApp(),
        ),
      ),
    ),
  );
}

Future<void> _startApplication({
  required AppLogService appLogService,
  required AppRecoveryController recoveryController,
}) async {
  try {
    await _initializeAndRunApplication(
      appLogService: appLogService,
      recoveryController: recoveryController,
    );
  } catch (error, stackTrace) {
    _runStartupFailurePage(
      service: appLogService,
      error: error,
      stackTrace: stackTrace,
      retryStartup: () => _startApplication(
        appLogService: appLogService,
        recoveryController: recoveryController,
      ),
    );
  }
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final appLogService = AppLogService.instance;
  final recoveryController = AppRecoveryController();
  installGlobalLogErrorHandlers(appLogService);
  installSafeErrorWidgetBuilder(
    service: appLogService,
    recoveryController: recoveryController,
  );

  await _startApplication(
    appLogService: appLogService,
    recoveryController: recoveryController,
  );
}


/// 日程门面的组合根。
///
/// TimeProvider 实现了十几个契约，直接挂进树等于把整个 App 的读写能力
/// 交给任意一处 `context.read`。这里由 State 持有实例，只把 contracts/
/// 下的窄接口注册给页面：新增能力必须先在 contracts/ 里声明，再在这里
/// 注册，页面才不会因为「顺手拿到门面」而越过自己该管的那一域。
class _TimeProviderScope extends StatefulWidget {
  const _TimeProviderScope({
    required this.feishuSyncService,
    required this.child,
  });

  final FeishuCalendarSyncService feishuSyncService;
  final Widget child;

  @override
  State<_TimeProviderScope> createState() => _TimeProviderScopeState();
}

class _TimeProviderScopeState extends State<_TimeProviderScope> {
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
          ),
        ),
      ],
      child: widget.child,
    );
  }
}


