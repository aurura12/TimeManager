import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:time_manager/contracts/backup_actions.dart';
import 'package:time_manager/contracts/category_actions.dart';
import 'package:time_manager/contracts/category_sidebar_view.dart';
import 'package:time_manager/contracts/event_history_query.dart';
import 'package:time_manager/contracts/identity_actions.dart';
import 'package:time_manager/contracts/app_identity_query.dart';
import 'package:time_manager/contracts/check_in_reminder_port.dart';
import 'package:time_manager/contracts/diary_reminder_port.dart';
import 'package:time_manager/contracts/time_block_reminder_port.dart';
import 'package:time_manager/contracts/feishu_credentials.dart';
import 'package:time_manager/contracts/google_account.dart';
import 'package:time_manager/contracts/update_gateway.dart';
import 'package:time_manager/contracts/diary_local_storage.dart';
import 'package:time_manager/contracts/diary_reading_preferences.dart';
import 'package:time_manager/contracts/diary_search_index.dart';
import 'package:time_manager/contracts/log_sink.dart';
import 'package:time_manager/contracts/schedule_actions.dart';
import 'package:time_manager/contracts/schedule_query.dart';
import 'package:time_manager/contracts/settings_status_view.dart';
import 'package:time_manager/contracts/shell_status_view.dart';
import 'package:time_manager/contracts/statistics_query.dart';
import 'package:time_manager/contracts/sync_actions.dart';
import 'package:time_manager/contracts/sync_status_view.dart';
import 'package:time_manager/contracts/target_actions.dart';
import 'package:time_manager/contracts/target_stats_query.dart';
import 'package:time_manager/contracts/template_actions.dart';
import 'package:time_manager/providers/adapters/time_provider_search_source.dart';
import 'package:time_manager/providers/time_provider.dart';
import 'package:time_manager/services/diary_local_store.dart';
import 'package:time_manager/services/diary_reading_preferences_store.dart';
import 'package:time_manager/services/app_identity_query_adapter.dart';
import 'package:time_manager/services/check_in_reminder_adapter.dart';
import 'package:time_manager/services/diary_reminder_adapter.dart';
import 'package:time_manager/services/time_block_reminder_adapter.dart';
import 'package:time_manager/services/feishu_credential_adapter.dart';
import 'package:time_manager/services/google_account_adapter.dart';
import 'package:time_manager/services/update_gateway_adapter.dart';
import 'package:time_manager/services/diary_search_service.dart';

import 'fakes/fake_log_sink.dart';

/// 只注册契约、不接管门面生命周期。
///
/// 自己调用 provider.dispose 的测试用这个，避免双重释放。
Widget contractsFor(
  TimeProvider provider, {
  required Widget child,
  LogSink? logSink,
  AppLogQuery? appLogQuery,
}) =>
    MultiProvider(
      providers: [
        Provider<LogSink>.value(value: logSink ?? FakeLogSink()),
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
        Provider<DiaryReadingPreferences>.value(
          value: defaultDiaryReadingPreferences,
        ),
        Provider<DiarySearchIndex>.value(value: defaultDiarySearchService),
        ListenableProvider<AppLogQuery>.value(value: appLogQuery ?? FakeAppLogQuery()),
        ListenableProvider<ScheduleQuery>.value(value: provider.scheduleQuery),
        ListenableProvider<SyncStatusView>.value(value: provider.syncStatus),
        ListenableProvider<SettingsStatusView>.value(value: provider.settingsStatus),
        ListenableProvider<StatisticsQuery>.value(value: provider.statistics),
        ListenableProvider<EventHistoryQuery>.value(value: provider.eventHistory),
        ListenableProvider<ShellStatusView>.value(value: provider.shellStatus),
        ListenableProvider<TargetStatsQuery>.value(value: provider.targetStats),
        ListenableProvider<CategorySidebarView>.value(value: provider.categorySidebar),
        InheritedProvider<ScheduleActions>.value(value: provider.scheduleActions),
        InheritedProvider<CategoryActions>.value(value: provider.categoryActions),
        InheritedProvider<TemplateActions>.value(value: provider.templateActions),
        InheritedProvider<TargetActions>.value(value: provider.targetActions),
        InheritedProvider<SyncActions>.value(value: provider.syncActions),
        InheritedProvider<IdentityActions>.value(value: provider.identityActions),
        InheritedProvider<BackupActions>.value(value: provider.backupActions),
      Provider<TimeProviderSearchSource>.value(
        value: TimeProviderSearchSource(provider),
      ),
      ],
      child: child,
    );

/// 生产环境的完整宿主：注册契约，并由 widget 负责释放门面。
///
/// lazy: false 保证 create 立即执行，卸载时才会调用 dispose 释放防抖定时器。
Widget withContracts(
  TimeProvider provider,
  Widget child, {
  LogSink? logSink,
  AppLogQuery? appLogQuery,
}) =>
    ChangeNotifierProvider<TimeProvider>(
      lazy: false,
      create: (_) => provider,
      child: contractsFor(
        provider,
        child: child,
        logSink: logSink,
        appLogQuery: appLogQuery,
      ),
    );