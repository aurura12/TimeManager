import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'app/app_recovery.dart';
import 'app/time_manager_app.dart';
import 'app/app_providers.dart';
import 'app/time_provider_scope.dart';
import 'app/error_handling.dart';
import 'app/error_reference.dart';
import 'providers/menu_bar_provider.dart';
import 'package:time_manager/theme/app_theme.dart';
import 'services/app_log_service.dart';
import 'services/check_in_reminder_service.dart';
import 'services/diary_reminder_diagnostics.dart';
import 'services/diary_reminder_service.dart';
import 'services/feishu_calendar_sync_service.dart';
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
      providers: buildRootProviders(
        appLogService: appLogService,
        feishuCalendarSync: feishuCalendarSync,
        menuBarProvider: menuBarProvider,
      ),
      child: TimeProviderScope(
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
