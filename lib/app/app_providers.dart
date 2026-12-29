import 'package:provider/single_child_widget.dart';
import 'dart:async';
import 'package:provider/provider.dart';
import 'package:time_manager/providers/theme_mode_provider.dart';
import 'package:time_manager/providers/background_image_provider.dart';
import 'time_provider_scope.dart';
import '../providers/main_tab_provider.dart';
import '../providers/now_marker_provider.dart';
import '../providers/event_label_style_provider.dart';
import '../providers/haptics_provider.dart';
import '../providers/on_this_day_popup_provider.dart';
import '../providers/desktop_shortcut_provider.dart';
import '../providers/desktop_layout_provider.dart';
import '../providers/menu_bar_provider.dart';
import '../contracts/app_identity_query.dart';
import '../contracts/check_in_reminder_port.dart';
import '../contracts/diary_reminder_port.dart';
import '../contracts/time_block_reminder_port.dart';
import '../contracts/feishu_credentials.dart';
import '../contracts/google_account.dart';
import '../contracts/diary_local_storage.dart';
import '../contracts/diary_reading_preferences.dart';
import '../contracts/diary_search_index.dart';
import '../contracts/log_sink.dart';
import '../contracts/update_gateway.dart';
import '../providers/wake_up_provider.dart';
import '../providers/indulgence_provider.dart';
import '../services/diary_local_store.dart';
import '../services/diary_reading_preferences_store.dart';
import '../services/app_identity_query_adapter.dart';
import '../services/check_in_reminder_adapter.dart';
import '../services/diary_reminder_adapter.dart';
import '../services/time_block_reminder_adapter.dart';
import '../services/feishu_credential_adapter.dart';
import '../services/google_account_adapter.dart';
import '../services/update_gateway_adapter.dart';
import '../services/diary_search_service.dart';
import '../services/wake_up_sync_dependencies.dart';
import '../services/app_log_service.dart';
import '../services/feishu_calendar_sync_service.dart';
import '../services/sync_center_service.dart';

/// 根 Provider 清单：日志、端口适配器、全局单例与轻量状态。
///
/// 这些对象不依赖日程门面；门面自己的窄契约由 [TimeProviderScope] 注册。
List<SingleChildWidget> buildRootProviders({
  required AppLogService appLogService,
  required FeishuCalendarSyncService feishuCalendarSync,
  required MenuBarProvider menuBarProvider,
}) {
  return [
        // 日志出口与日志页的只读查询共用同一个实例。
        InheritedProvider<LogSink>.value(value: appLogService),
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
        Provider<DiaryReadingPreferences>.value(
          value: defaultDiaryReadingPreferences,
        ),
        // 日记索引必须全进程共享：日记页、搜索页、那年今日读同一份缓存。
        Provider<DiarySearchIndex>.value(value: defaultDiarySearchService),
        // 应用级共享实例：飞书同步带进度状态，必须全局唯一。
        ListenableProvider<FeishuCalendarSyncService>.value(value: feishuCalendarSync),
        // 所有同步入口（同步中心、日程页、出行页、日记页、打卡、后台自动
        // 同步）共用同一个状态中心，避免各自维护一份状态。
        ChangeNotifierProvider<SyncStatusCoordinator>(
          create: (context) => SyncStatusCoordinator(),
        ),
        // 日程门面由 TimeProviderScope 持有，只把 contracts/ 下的窄接口
        // 挂进树：页面拿不到 TimeProvider，也就调不到别的域。
        // 起床同步不依赖目标页是否打开或显示，隐藏该标签时仍能跨端同步。
        ChangeNotifierProvider<WakeUpProvider>(
          lazy: false,
          create: (context) => WakeUpProvider(
            syncDependencies: WakeUpSyncDependencies.production(),
            statusCoordinator: context.read<SyncStatusCoordinator>(),
          ),
        ),
        ChangeNotifierProvider<IndulgenceProvider>(
          lazy: false,
          create: (context) => IndulgenceProvider.production(
            context.read<SyncStatusCoordinator>(),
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
  ];
}
