import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:home_widget/home_widget.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:time_manager/providers/theme_mode_provider.dart';
import 'package:time_manager/providers/background_image_provider.dart';
import 'providers/main_tab_provider.dart';
import 'providers/now_marker_provider.dart';
import 'providers/event_label_style_provider.dart';
import 'providers/haptics_provider.dart';
import 'providers/on_this_day_popup_provider.dart';
import 'providers/desktop_shortcut_provider.dart';
import 'providers/desktop_layout_provider.dart';
import 'providers/menu_bar_provider.dart';
import 'package:time_manager/theme/app_semantic_colors.dart';
import 'package:time_manager/theme/app_scroll_behavior.dart';
import 'package:time_manager/theme/app_theme.dart';
import 'models/time_block_reminder.dart';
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
import 'package:time_manager/screens/main_screen.dart';
import 'screens/check_in_screen.dart';
import 'screens/diary_screen.dart';
import 'screens/global_search_screen.dart';
import 'services/app_log_service.dart';
import 'services/check_in_reminder_service.dart';
import 'services/diary_reminder_diagnostics.dart';
import 'services/diary_reminder_service.dart';
import 'screens/home_widget_action_screens.dart';
import 'services/home_widget_action_router.dart';
import 'services/home_widget_service.dart';
import 'services/reminder_platform.dart';
import 'services/feishu_calendar_sync_service.dart';
import 'services/sync_center_service.dart';
import 'services/time_block_reminder_service.dart';
import 'services/windows_legacy_preferences_migration.dart';
import 'utils/local_day_range.dart';
import 'utils/time_block_reminder_plan.dart';
import 'widgets/app_root_shell.dart';
import 'widgets/desktop_shortcut_host.dart';
import 'widgets/background_image_layer.dart';
import 'widgets/home_widget_appearance_sync.dart';

final GlobalKey<NavigatorState> rootNavigatorKey = GlobalKey<NavigatorState>();

/// 供时间块提醒读取「今天 + 未来两天」的槽位快照。
///
/// 返回 null 表示数据尚未就绪（初始化中 / 身份切换 / 正在查看对方日程）：
/// 服务会原样保留现有排程，不能把「读不到」当成「没有事件」。
List<TimeBlockReminderDay>? _timeBlockReminderDays(TimeProvider provider) {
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

enum SafeErrorPageKind {
  render,
  startup,
}

/// Controls a safe interface-only recovery after the application is running.
///
/// Bumping the generation recreates the current interface subtree while
/// retaining the existing provider instances. Startup recovery is handled by
/// [StartupRecoveryController] instead and performs a full startup attempt.
class AppRecoveryController extends ValueNotifier<int> {
  AppRecoveryController() : super(0);

  void reloadCurrentInterface() {
    value++;
  }
}

typedef StartupRetryCallback = Future<void> Function();

/// Runs a failed startup again without allowing duplicate concurrent attempts.
///
/// A retry is intentionally different from [AppRecoveryController]: it calls
/// the bootstrap callback, which recreates providers and reruns dependency
/// initialization instead of only rebuilding the error page.
class StartupRecoveryController {
  StartupRecoveryController(this._retryStartup);

  final StartupRetryCallback _retryStartup;
  bool _isRetrying = false;

  bool get isRetrying => _isRetrying;

  Future<void> retry() async {
    if (_isRetrying) return;
    _isRetrying = true;
    try {
      await _retryStartup();
    } finally {
      _isRetrying = false;
    }
  }
}

class AppRecoveryBoundary extends StatelessWidget {
  const AppRecoveryBoundary({
    required this.controller,
    required this.child,
    super.key,
  });

  final AppRecoveryController controller;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: controller,
      child: child,
      builder: (context, generation, child) {
        return KeyedSubtree(
          key: ValueKey<int>(generation),
          child: child!,
        );
      },
    );
  }
}

String safeErrorTitle(SafeErrorPageKind kind) {
  switch (kind) {
    case SafeErrorPageKind.render:
      return '页面暂时无法显示';
    case SafeErrorPageKind.startup:
      return '应用暂时无法启动';
  }
}

String safeErrorDescription(SafeErrorPageKind kind) {
  switch (kind) {
    case SafeErrorPageKind.render:
      return '问题详情已记录。你可以返回上一页，或重新加载当前界面。';
    case SafeErrorPageKind.startup:
      return '问题详情已记录。重新加载会重新执行应用启动和依赖初始化。';
  }
}

String _normalizedErrorScope(String scope) {
  final normalized = scope.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
  if (normalized.isEmpty) return 'ERR';
  return normalized.length > 8 ? normalized.substring(0, 8) : normalized;
}

int _errorFingerprint(String value) {
  var hash = 0x811C9DC5;
  for (final byte in utf8.encode(value)) {
    hash ^= byte;
    hash = (hash * 0x01000193) & 4294967295;
  }
  return hash;
}

/// Returns a short, non-sensitive identifier that can be searched in app logs.
///
/// The exception and stack trace are used only to derive the fingerprint. They
/// are never returned to the UI by this function.
String buildErrorReferenceCode({
  required String scope,
  required Object error,
  StackTrace? stackTrace,
}) {
  String errorText;
  try {
    errorText = error.toString();
  } catch (_) {
    errorText = error.runtimeType.toString();
  }
  final fingerprint = _errorFingerprint(
    '${_normalizedErrorScope(scope)}|$errorText|${stackTrace ?? ''}',
  ).toRadixString(16).toUpperCase().padLeft(8, '0');
  return '${_normalizedErrorScope(scope)}-$fingerprint';
}

String normalizeErrorReferenceCode(String value) {
  final normalized = value.trim().toUpperCase();
  final match = RegExp(r'^[A-Z][A-Z0-9]{0,7}-[0-9A-F]{8}$').firstMatch(
    normalized,
  );
  return match?.group(0) ?? 'ERR-00000000';
}

/// 根层 Esc 只允许关闭真正可关闭的顶层弹层。
///
/// 页面路由（例如添加/编辑表单）即使可以 pop，也不能被这个快捷键
/// 当作临时弹层关闭；输入框中的 Esc 因此不会静默丢弃整页表单。
bool isDismissiblePopupRoute(Route<dynamic>? route) {
  return route is PopupRoute && route.isCurrent && route.barrierDismissible;
}

class SafeErrorPage extends StatelessWidget {
  const SafeErrorPage({
    required this.kind,
    required this.errorCode,
    required this.onReload,
    super.key,
  });

  final SafeErrorPageKind kind;
  final String errorCode;
  final VoidCallback onReload;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final navigator = Navigator.maybeOf(context, rootNavigator: true);
    final canReturn = navigator?.canPop() ?? false;

    return Theme(
      data: theme,
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: Scaffold(
          body: SafeArea(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 480),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.error_outline,
                        size: 48,
                        color: AppSemanticColors.dangerDeep,
                      ),
                      const SizedBox(height: 16),
                      Text(
                        safeErrorTitle(kind),
                        textAlign: TextAlign.center,
                        style: theme.textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        safeErrorDescription(kind),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 12),
                      SelectableText(
                        '错误编号：${normalizeErrorReferenceCode(errorCode)}',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodySmall,
                      ),
                      const SizedBox(height: 20),
                      if (canReturn) ...[
                        OutlinedButton.icon(
                          onPressed: () {
                            final currentNavigator = Navigator.maybeOf(
                              context,
                              rootNavigator: true,
                            );
                            if (currentNavigator != null) {
                              unawaited(currentNavigator.maybePop());
                            }
                          },
                          icon: const Icon(Icons.arrow_back),
                          label: const Text('返回上一页'),
                        ),
                        const SizedBox(height: 8),
                      ],
                      ElevatedButton.icon(
                        onPressed: onReload,
                        icon: const Icon(Icons.refresh),
                        label: const Text('重新加载当前界面'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

void installSafeErrorWidgetBuilder({
  required AppLogService service,
  required AppRecoveryController recoveryController,
}) {
  ErrorWidget.builder = (details) {
    final code = buildErrorReferenceCode(
      scope: 'UI',
      error: details.exception,
      stackTrace: details.stack,
    );
    service.error(
      '界面渲染失败 [$code]',
      source: 'flutter_ui',
      error: details.exception,
      stackTrace: details.stack,
    );
    return SafeErrorPage(
      kind: SafeErrorPageKind.render,
      errorCode: code,
      onReload: recoveryController.reloadCurrentInterface,
    );
  };
}

/// 自定义 HttpOverrides，解决部分 Android 设备（特别是 MIUI）上
/// HttpClient 的 SSL 握手不稳定问题。
class _StableHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = super.createHttpClient(context);
    // 延长连接超时，避免弱网环境下的频繁超时
    client.connectionTimeout = const Duration(seconds: 20);
    // 延长空闲超时，减少连接断开后重新 SSL 握手
    client.idleTimeout = const Duration(seconds: 60);
    return client;
  }
}

void installGlobalLogErrorHandlers(AppLogService service) {
  FlutterError.onError = (details) {
    final code = buildErrorReferenceCode(
      scope: 'UI',
      error: details.exception,
      stackTrace: details.stack,
    );
    service.error(
      'Flutter 未捕获异常 [$code]',
      source: 'flutter',
      error: details.exception,
      stackTrace: details.stack,
    );
  };
  PlatformDispatcher.instance.onError = (error, stackTrace) {
    final code = buildErrorReferenceCode(
      scope: 'DART',
      error: error,
      stackTrace: stackTrace,
    );
    service.error(
      'Dart 未捕获异步异常 [$code]',
      source: 'dart',
      error: error,
      stackTrace: stackTrace,
    );
    return false;
  };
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
  HttpOverrides.global = _StableHttpOverrides();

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

class _RootRouteTracker extends NavigatorObserver {
  Route<dynamic>? _topRoute;

  Route<dynamic>? get topRoute => _topRoute;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _topRoute = route;
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _topRoute = previousRoute;
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (_topRoute == route) _topRoute = previousRoute;
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    if (_topRoute == oldRoute || oldRoute == null) _topRoute = newRoute;
  }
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
      () => _timeBlockReminderDays(_provider),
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

class TimeManagerApp extends StatefulWidget {
  const TimeManagerApp({super.key});

  @override
  State<TimeManagerApp> createState() => _TimeManagerAppState();
}

class _TimeManagerAppState extends State<TimeManagerApp> {
  StreamSubscription<Uri?>? _homeWidgetClicks;
  HomeWidgetActionRequest? _pendingHomeWidgetAction;
  bool _pendingDiaryReminderRoute = false;
  bool _pendingCheckInReminderRoute = false;
  DateTime? _pendingTimeBlockReminderDate;
  final _RootRouteTracker _rootRouteTracker = _RootRouteTracker();
  final _mainScreenKey = GlobalKey<MainScreenState>();
  static const _desktopCommands =
      MethodChannel('time_manager/desktop_commands');

  @override
  void initState() {
    super.initState();
    // 菜单栏「退出」要求先落盘再终止进程。
    final menuBar = context.read<MenuBarProvider?>();
    menuBar?.onQuitRequested = () async {
      await context.read<SyncActions>().onAppBackgrounded();
    };
    if (Platform.isMacOS) {
      _desktopCommands.setMethodCallHandler((call) async {
        if (call.method == 'openSettings') {
          _mainScreenKey.currentState?.openSettings();
        }
      });
    }
    // home_widget 只在 Android 注册小组件点击通道；其他平台不触碰该
    // platform channel，避免启动时出现 MissingPluginException。
    if (Platform.isAndroid) {
      _homeWidgetClicks = HomeWidget.widgetClicked.listen(
        _handleHomeWidgetUri,
        onError: (Object error, StackTrace stackTrace) {
          debugPrint('监听小组件动作失败: $error');
        },
      );
      WidgetsBinding.instance.addPostFrameCallback((_) {
        unawaited(_readInitialHomeWidgetUri());
      });

      // 提醒：绑定各自的点击路由并读取冷启动来源。
      // registerTapHandler 会补发「初始化早于本次绑定」时收到的点击；
      // 插件只能初始化一次，所以冷启动读取由 ReminderPlatform 统一负责。
      DiaryReminderService.bindTapHandler(_openDiaryFromReminder);
      CheckInReminderService.bindTapHandler(_openCheckInFromReminder);
      TimeBlockReminderService.bindTapHandler(_openTimeBlockFromReminder);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        unawaited(_readInitialReminderLaunch());
      });
    }
  }

  @override
  void dispose() {
    if (Platform.isMacOS) _desktopCommands.setMethodCallHandler(null);
    _homeWidgetClicks?.cancel();
    super.dispose();
  }

  Future<void> _readInitialHomeWidgetUri() async {
    try {
      final uri = await HomeWidget.initiallyLaunchedFromHomeWidget();
      if (mounted) _handleHomeWidgetUri(uri);
    } catch (error) {
      debugPrint('读取小组件启动动作失败: $error');
    }
  }

  void _handleHomeWidgetUri(Uri? uri) {
    final request = HomeWidgetService.parseActionUri(uri);
    if (request == null) return;

    _pendingHomeWidgetAction = request;
    _dispatchPendingHomeWidgetAction();
  }

  void _dispatchPendingHomeWidgetAction() {
    final request = _pendingHomeWidgetAction;
    if (request == null || !mounted) return;

    final navigator = rootNavigatorKey.currentState;
    if (navigator == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _dispatchPendingHomeWidgetAction();
      });
      return;
    }

    _pendingHomeWidgetAction = null;
    unawaited(
      HomeWidgetActionRouter.dispatch(
        navigator: navigator,
        request: request,
        onTodayRecords: () =>
            context.read<ScheduleActions>().goToDate(DateTime.now()),
        screenBuilder: buildHomeWidgetActionScreen,
      ),
    );
  }

  /// 通知冷启动跳转。两类提醒共用同一个入口，按 payload 分发到已注册的路由。
  Future<void> _readInitialReminderLaunch() async {
    try {
      await ReminderPlatform.handleColdStartNavigation();
    } catch (error, stackTrace) {
      AppLogService.instance.warning(
        '读取提醒启动动作失败',
        source: DiaryReminderService.logSource,
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  void _openDiaryFromReminder() {
    _pendingDiaryReminderRoute = true;
    _dispatchPendingDiaryReminderRoute();
  }

  /// 打卡提醒的点击落点。
  ///
  /// 刻意 push 打卡首页而不是某个目标的详情页：`CheckInScreen` 无参、自带
  /// `CheckInSyncService`，冷启动时也能直接打开；而详情页需要先异步查出目标并
  /// 自己构造 syncService，冷启动路径很容易失败。payload 里的 goalId 只用于
  /// 日志定位，不参与路由。
  void _openCheckInFromReminder(String? _) {
    _pendingCheckInReminderRoute = true;
    _dispatchPendingCheckInReminderRoute();
  }

  void _dispatchPendingCheckInReminderRoute() {
    if (!_pendingCheckInReminderRoute || !mounted) return;

    final navigator = rootNavigatorKey.currentState;
    if (navigator == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _dispatchPendingCheckInReminderRoute();
      });
      return;
    }

    _pendingCheckInReminderRoute = false;
    unawaited(navigator.push<void>(
      MaterialPageRoute<void>(
        settings: const RouteSettings(name: '/check-in-reminder'),
        builder: (_) => const CheckInScreen(),
      ),
    ));
  }

  /// 点通知后 push 一个独立的日记页路由，而不是切换底部 Tab。
  /// 与 HomeWidgetActionRouter 同一范式：返回时仍回到点通知前的页面，
  /// 也不需要给 MainScreen 的内部状态开口子。
  void _dispatchPendingDiaryReminderRoute() {
    if (!_pendingDiaryReminderRoute || !mounted) return;

    final navigator = rootNavigatorKey.currentState;
    if (navigator == null) {
      // 导航器还没就绪（冷启动时可能早于首帧），下一帧重试
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _dispatchPendingDiaryReminderRoute();
      });
      return;
    }

    _pendingDiaryReminderRoute = false;
    unawaited(navigator.push<void>(
      MaterialPageRoute<void>(
        settings: const RouteSettings(name: '/diary-reminder'),
        builder: (_) => const DiaryScreen(),
      ),
    ));
  }

  /// 时间块提醒的点击落点：切到「记录」页并跳到事件所在日期。
  void _openTimeBlockFromReminder(TimeBlockReminderTap tap) {
    final date = tap.date;
    if (date == null) return;
    _pendingTimeBlockReminderDate = date;
    _dispatchPendingTimeBlockReminderRoute();
  }

  void _dispatchPendingTimeBlockReminderRoute() {
    if (!mounted) return;
    final date = _pendingTimeBlockReminderDate;
    if (date == null) return;

    final navigator = rootNavigatorKey.currentState;
    if (navigator == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _dispatchPendingTimeBlockReminderRoute();
      });
      return;
    }

    _pendingTimeBlockReminderDate = null;
    // 点击可能发生在日记 / 搜索等 push 路由上：先回根路由再切 Tab。
    navigator.popUntil((route) => route.isFirst);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _mainScreenKey.currentState?.openRecordAtDate(date);
    });
  }

  @override
  Widget build(BuildContext context) {
    final themeSettings = context.watch<ThemeModeProvider>();
    final backgroundImage = context.watch<BackgroundImageProvider>();
    return MaterialApp(
      navigatorKey: rootNavigatorKey,
      // 桌面端给所有纵向列表挂常显滚动条；移动端不受影响。
      scrollBehavior: const AppScrollBehavior(),
      navigatorObservers: <NavigatorObserver>[_rootRouteTracker],
      theme: AppTheme.light(
        seedColor: themeSettings.themeColor,
        backgroundEnabled: backgroundImage.isActive,
        surfaceOpacity: backgroundImage.surfaceOpacity,
      ),
      darkTheme: AppTheme.dark(
        seedColor: themeSettings.themeColor,
        backgroundEnabled: backgroundImage.isActive,
        surfaceOpacity: backgroundImage.surfaceOpacity,
      ),
      themeMode: themeSettings.themeMode,
      // material_ui 自带的 delegates 已含 Cupertino 与 Widgets 两套，
      // 与 flutter_localizations 的旧三件套类型不兼容，不能混用。
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      supportedLocales: const [
        Locale('zh', 'CN'),
        Locale('en', 'US'),
      ],
      // 放在 Navigator 外层，保证 Dialog/BottomSheet 等临时路由也能用
      // Esc 关闭；HomeScreen 内层还会处理日期面板、刷子和时间选择。
      builder: (context, child) => DesktopShortcutHost(
        pageScoped: false,
        onOpenSettings: () => _mainScreenKey.currentState?.openSettings(),
        isAvailable: (action) {
          // 菜单栏面板或只剩图标时，快捷键不能作用到不可见的主界面。
          // Esc 例外：面板自身用 Esc 收起。
          final menuBar = context.read<MenuBarProvider?>();
          if (action != DesktopShortcutActionType.escape &&
              !(menuBar?.isMainSurfaceActive ?? true)) {
            return false;
          }
          return action == DesktopShortcutActionType.escape ||
              _rootRouteTracker.topRoute?.isFirst == true;
        },
        onOpenSearch: () {
          final navigator = rootNavigatorKey.currentState;
          if (navigator == null) return;
          navigator.push(
            MaterialPageRoute(
              settings: const RouteSettings(name: 'global-search'),
              builder: (_) => const GlobalSearchScreen(),
            ),
          );
        },
        onEscapeWithContext: (_) {
          final navigator = rootNavigatorKey.currentState;
          final topRoute = _rootRouteTracker.topRoute;
          if (navigator == null ||
              !navigator.canPop() ||
              !isDismissiblePopupRoute(topRoute)) {
            return false;
          }
          // 不以焦点所在路由作为关闭条件：部分弹层不会主动抢焦点，
          // 但只要顶层确实是可关闭 PopupRoute，Esc 就应保持可用。
          navigator.pop();
          return true;
        },
        child: HomeWidgetAppearanceSync(
          seedColor: themeSettings.themeColor,
          followsSystem: themeSettings.themeMode == ThemeMode.system,
          child: BackgroundImageLayer(
            child: child ?? const SizedBox.shrink(),
          ),
        ),
      ),
      home: AppRootShell(child: MainScreen(key: _mainScreenKey)),
    );
  }
}