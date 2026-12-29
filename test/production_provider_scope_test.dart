import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:time_manager/app/app_providers.dart';
import 'package:time_manager/app/time_provider_scope.dart';
import 'package:time_manager/contracts/app_identity_query.dart';
import 'package:time_manager/contracts/backup_actions.dart';
import 'package:time_manager/contracts/category_actions.dart';
import 'package:time_manager/contracts/category_sidebar_view.dart';
import 'package:time_manager/contracts/check_in_reminder_port.dart';
import 'package:time_manager/contracts/diary_local_storage.dart';
import 'package:time_manager/contracts/diary_reading_preferences.dart';
import 'package:time_manager/contracts/diary_reminder_port.dart';
import 'package:time_manager/contracts/diary_search_index.dart';
import 'package:time_manager/contracts/event_history_query.dart';
import 'package:time_manager/contracts/feishu_credentials.dart';
import 'package:time_manager/contracts/google_account.dart';
import 'package:time_manager/contracts/identity_actions.dart';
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
import 'package:time_manager/contracts/time_block_reminder_port.dart';
import 'package:time_manager/contracts/update_gateway.dart';
import 'package:time_manager/providers/adapters/time_provider_search_source.dart';
import 'package:time_manager/providers/background_image_provider.dart';
import 'package:time_manager/providers/desktop_layout_provider.dart';
import 'package:time_manager/providers/desktop_shortcut_provider.dart';
import 'package:time_manager/providers/event_label_style_provider.dart';
import 'package:time_manager/providers/haptics_provider.dart';
import 'package:time_manager/providers/main_tab_provider.dart';
import 'package:time_manager/providers/menu_bar_provider.dart';
import 'package:time_manager/providers/now_marker_provider.dart';
import 'package:time_manager/providers/on_this_day_popup_provider.dart';
import 'package:time_manager/providers/theme_mode_provider.dart';
import 'package:time_manager/providers/wake_up_provider.dart';
import 'package:time_manager/providers/indulgence_provider.dart';
import 'package:time_manager/services/app_log_service.dart';
import 'package:time_manager/services/feishu_calendar_sync_service.dart';
import 'package:time_manager/services/sync_center_service.dart';

/// 界面通过 context 读取的每一个类型，以及它在生产 Provider 树里的可空形态。
///
/// 页面只认 contracts，所以这份清单就是「生产树必须提供的全部契约」。
/// 新增契约时：先在 [TimeProviderScope] / [buildRootProviders] 注册，
/// 再把类型加到这里；下面的扫描用例会拦住只改页面、漏改注册的情况。
typedef _ContractCheck = (String, void Function(BuildContext context));

const List<_ContractCheck> _contractChecks = <_ContractCheck>[
  // 根 Provider：日志、端口适配器、全局单例与轻量状态。
  ('LogSink', _readLogSink),
  ('AppLogQuery', _readAppLogQuery),
  ('AppIdentityQuery', _readAppIdentityQuery),
  ('FeishuCredentialPort', _readFeishuCredentialPort),
  ('GoogleAccount', _readGoogleAccount),
  ('UpdateGateway', _readUpdateGateway),
  ('DiaryReminderPort', _readDiaryReminderPort),
  ('TimeBlockReminderPort', _readTimeBlockReminderPort),
  ('CheckInReminderPort', _readCheckInReminderPort),
  ('DiaryLocalStorage', _readDiaryLocalStorage),
  ('DiaryReadingPreferences', _readDiaryReadingPreferences),
  ('DiarySearchIndex', _readDiarySearchIndex),
  ('FeishuCalendarSyncService', _readFeishuCalendarSyncService),
  ('SyncStatusCoordinator', _readSyncStatusCoordinator),
  ('WakeUpProvider', _readWakeUpProvider),
  ('IndulgenceProvider', _readIndulgenceProvider),
  ('ThemeModeProvider', _readThemeModeProvider),
  ('MainTabProvider', _readMainTabProvider),
  ('EventLabelStyleProvider', _readEventLabelStyleProvider),
  ('NowMarkerProvider', _readNowMarkerProvider),
  ('HapticsProvider', _readHapticsProvider),
  ('OnThisDayPopupProvider', _readOnThisDayPopupProvider),
  ('DesktopShortcutProvider', _readDesktopShortcutProvider),
  ('DesktopLayoutProvider', _readDesktopLayoutProvider),
  ('MenuBarProvider', _readMenuBarProvider),
  ('BackgroundImageProvider', _readBackgroundImageProvider),
  // 门面拆分出来的读视图与动作面。
  ('ScheduleQuery', _readScheduleQuery),
  ('CategorySidebarView', _readCategorySidebarView),
  ('SyncStatusView', _readSyncStatusView),
  ('SettingsStatusView', _readSettingsStatusView),
  ('StatisticsQuery', _readStatisticsQuery),
  ('TargetStatsQuery', _readTargetStatsQuery),
  ('EventHistoryQuery', _readEventHistoryQuery),
  ('ShellStatusView', _readShellStatusView),
  ('ScheduleActions', _readScheduleActions),
  ('CategoryActions', _readCategoryActions),
  ('TemplateActions', _readTemplateActions),
  ('TargetActions', _readTargetActions),
  ('SyncActions', _readSyncActions),
  ('IdentityActions', _readIdentityActions),
  ('BackupActions', _readBackupActions),
  ('TimeProviderSearchSource', _readTimeProviderSearchSource),
  ('SyncCenterController', _readSyncCenterController),
];

/// 页面里用可空泛型读取的类型。
///
/// Provider 把作用域类型归一化成 `T?`，所以 `read<T>` 与 `read<T?>` 都能命中；
/// 这里逐个断言可空读取确实拿得到实例，避免页面静默走「没有这个能力」的分支。
typedef _OptionalCheck = (String, Object? Function(BuildContext context));

final List<_OptionalCheck> _optionalReadChecks = <_OptionalCheck>[
  ('DesktopLayoutProvider?', (c) => c.read<DesktopLayoutProvider?>()),
  ('DesktopShortcutProvider?', (c) => c.read<DesktopShortcutProvider?>()),
  ('SyncStatusCoordinator?', (c) => c.read<SyncStatusCoordinator?>()),
  ('SyncCenterController?', (c) => c.read<SyncCenterController?>()),
  ('WakeUpProvider?', (c) => c.read<WakeUpProvider?>()),
  ('IndulgenceProvider?', (c) => c.read<IndulgenceProvider?>()),
  ('MenuBarProvider?', (c) => c.read<MenuBarProvider?>()),
  ('HapticsProvider?', (c) => c.read<HapticsProvider?>()),
  ('EventLabelStyleProvider?', (c) => c.read<EventLabelStyleProvider?>()),
  ('NowMarkerProvider?', (c) => c.read<NowMarkerProvider?>()),
  ('OnThisDayPopupProvider?', (c) => c.read<OnThisDayPopupProvider?>()),
];
void _readLogSink(BuildContext c) => c.read<LogSink>();
void _readAppLogQuery(BuildContext c) => c.read<AppLogQuery>();
void _readAppIdentityQuery(BuildContext c) => c.read<AppIdentityQuery>();
void _readFeishuCredentialPort(BuildContext c) =>
    c.read<FeishuCredentialPort>();
void _readGoogleAccount(BuildContext c) => c.read<GoogleAccount>();
void _readUpdateGateway(BuildContext c) => c.read<UpdateGateway>();
void _readDiaryReminderPort(BuildContext c) => c.read<DiaryReminderPort>();
void _readTimeBlockReminderPort(BuildContext c) =>
    c.read<TimeBlockReminderPort>();
void _readCheckInReminderPort(BuildContext c) => c.read<CheckInReminderPort>();
void _readDiaryLocalStorage(BuildContext c) => c.read<DiaryLocalStorage>();
void _readDiaryReadingPreferences(BuildContext c) =>
    c.read<DiaryReadingPreferences>();
void _readDiarySearchIndex(BuildContext c) => c.read<DiarySearchIndex>();
void _readFeishuCalendarSyncService(BuildContext c) =>
    c.read<FeishuCalendarSyncService>();
void _readSyncStatusCoordinator(BuildContext c) =>
    c.read<SyncStatusCoordinator>();
void _readWakeUpProvider(BuildContext c) => c.read<WakeUpProvider>();
void _readIndulgenceProvider(BuildContext c) => c.read<IndulgenceProvider>();
void _readThemeModeProvider(BuildContext c) => c.read<ThemeModeProvider>();
void _readMainTabProvider(BuildContext c) => c.read<MainTabProvider>();
void _readEventLabelStyleProvider(BuildContext c) =>
    c.read<EventLabelStyleProvider?>();
void _readNowMarkerProvider(BuildContext c) => c.read<NowMarkerProvider?>();
void _readHapticsProvider(BuildContext c) => c.read<HapticsProvider?>();
void _readOnThisDayPopupProvider(BuildContext c) =>
    c.read<OnThisDayPopupProvider?>();
void _readDesktopShortcutProvider(BuildContext c) =>
    c.read<DesktopShortcutProvider>();
void _readDesktopLayoutProvider(BuildContext c) =>
    c.read<DesktopLayoutProvider>();
void _readMenuBarProvider(BuildContext c) => c.read<MenuBarProvider?>();
void _readBackgroundImageProvider(BuildContext c) =>
    c.read<BackgroundImageProvider>();
void _readScheduleQuery(BuildContext c) => c.read<ScheduleQuery>();
void _readCategorySidebarView(BuildContext c) => c.read<CategorySidebarView>();
void _readSyncStatusView(BuildContext c) => c.read<SyncStatusView>();
void _readSettingsStatusView(BuildContext c) => c.read<SettingsStatusView>();
void _readStatisticsQuery(BuildContext c) => c.read<StatisticsQuery>();
void _readTargetStatsQuery(BuildContext c) => c.read<TargetStatsQuery>();
void _readEventHistoryQuery(BuildContext c) => c.read<EventHistoryQuery>();
void _readShellStatusView(BuildContext c) => c.read<ShellStatusView>();
void _readScheduleActions(BuildContext c) => c.read<ScheduleActions>();
void _readCategoryActions(BuildContext c) => c.read<CategoryActions>();
void _readTemplateActions(BuildContext c) => c.read<TemplateActions>();
void _readTargetActions(BuildContext c) => c.read<TargetActions>();
void _readSyncActions(BuildContext c) => c.read<SyncActions>();
void _readIdentityActions(BuildContext c) => c.read<IdentityActions>();
void _readBackupActions(BuildContext c) => c.read<BackupActions>();
void _readTimeProviderSearchSource(BuildContext c) =>
    c.read<TimeProviderSearchSource>();
void _readSyncCenterController(BuildContext c) =>
    c.read<SyncCenterController>();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('生产 Provider 树能解析界面读取的全部契约', (tester) async {
    // LogSink 的实现是 ChangeNotifier，Provider 的调试检查会在 debug 下把它
    // 当成误用；生产是 release，检查不执行，这里只为了让守卫测试能跑。
    final previousDebugCheck = Provider.debugCheckInvalidValueType;
    Provider.debugCheckInvalidValueType = null;
    addTearDown(() => Provider.debugCheckInvalidValueType = previousDebugCheck);

    SharedPreferences.setMockInitialValues(<String, Object>{});

    final appLogService = AppLogService.instance;
    final feishuSyncService = FeishuCalendarSyncService();
    // 测试环境没有菜单栏通道：按「不支持」启动，_load 直接返回。
    final menuBarProvider = MenuBarProvider(macOSOverride: false);
    final missing = <String>[];

    await tester.pumpWidget(
      MultiProvider(
        providers: buildRootProviders(
          appLogService: appLogService,
          feishuCalendarSync: feishuSyncService,
          menuBarProvider: menuBarProvider,
        ),
        child: TimeProviderScope(
          feishuSyncService: feishuSyncService,
          child: Builder(
            builder: (context) {
              for (final check in _contractChecks) {
                try {
                  check.$2(context);
                } catch (_) {
                  missing.add(check.$1);
                }
              }
              for (final check in _optionalReadChecks) {
                try {
                  if (check.$2(context) == null) missing.add(check.$1);
                } catch (_) {
                  missing.add(check.$1);
                }
              }
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );
    await tester.pump();

    expect(
      missing,
      isEmpty,
      reason: '生产 Provider 树缺少：${missing.join('、')}。'
          '请在 TimeProviderScope 或 buildRootProviders 中注册对应契约。',
    );

    // 卸载会 dispose 门面，取消它启动的定时器，避免测试残留。
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('界面读取的契约类型都纳入了守卫清单', () {
    final guarded = _contractChecks.map((check) => check.$1).toSet();
    final found = <String>{};
    for (final entity in Directory('lib').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      found.addAll(_consumerTypes(entity.readAsStringSync()));
    }

    final unchecked = found.difference(guarded);
    expect(
      unchecked,
      isEmpty,
      reason: '发现未纳入守卫的契约：${unchecked.join('、')}。'
          '请先在生产 Provider 树注册，再把类型加入 _contractChecks。',
    );
  });
}

/// 收集一个文件里通过 context / Consumer / Selector 读取的契约类型名。
Set<String> _consumerTypes(String source) {
  final code = _stripComments(source);
  final types = <String>{};

  // context.read/watch/select 与 Provider.of：第一个泛型参数就是契约类型。
  for (final prefix in const <String>[
    'context.read<',
    'context.watch<',
    'context.select<',
    'Provider.of<',
    'Selector<',
  ]) {
    var index = code.indexOf(prefix);
    while (index >= 0) {
      final name = _identifierAt(code, index + prefix.length);
      if (name != null) types.add(name);
      index = code.indexOf(prefix, index + prefix.length);
    }
  }

  // Consumer / Consumer2 / Consumer3：全部泛型参数都是契约。
  for (final prefix in const <String>[
    'Consumer<',
    'Consumer2<',
    'Consumer3<'
  ]) {
    var index = code.indexOf(prefix);
    while (index >= 0) {
      types.addAll(_typeArguments(code, index + prefix.length));
      index = code.indexOf(prefix, index + prefix.length);
    }
  }

  return types;
}

/// 去掉行注释与块注释，避免文档里的示例被当成真实读取。
String _stripComments(String source) {
  const newline = 10;
  final buffer = StringBuffer();
  var index = 0;
  while (index < source.length) {
    if (source.startsWith('//', index)) {
      final end = source.indexOf(String.fromCharCode(newline), index);
      if (end < 0) break;
      index = end;
      continue;
    }
    if (source.startsWith('/*', index)) {
      final end = source.indexOf('*/', index + 2);
      if (end < 0) break;
      index = end + 2;
      continue;
    }
    buffer.write(source[index]);
    index++;
  }
  return buffer.toString();
}

String? _identifierAt(String code, int start) {
  var index = start;
  while (index < code.length && code[index].trim().isEmpty) {
    index++;
  }
  final match = RegExp(r'[A-Za-z_][A-Za-z0-9_]*').matchAsPrefix(code, index);
  return match?.group(0);
}

/// 取出尖括号里的顶层类型参数（不含嵌套泛型的内部逗号）。
List<String> _typeArguments(String code, int start) {
  final args = <String>[];
  final buffer = StringBuffer();
  var depth = 0;

  void flush() {
    final text = buffer.toString().trim();
    buffer.clear();
    if (text.isEmpty) return;
    final name = RegExp(r'^[A-Za-z_][A-Za-z0-9_]*').stringMatch(text);
    if (name != null) args.add(name);
  }

  for (var index = start; index < code.length; index++) {
    final char = code[index];
    if (char == '<') {
      depth++;
      buffer.write(char);
      continue;
    }
    if (char == '>') {
      if (depth == 0) {
        flush();
        break;
      }
      depth--;
      buffer.write(char);
      continue;
    }
    if (char == ',' && depth == 0) {
      flush();
      continue;
    }
    buffer.write(char);
  }
  return args;
}