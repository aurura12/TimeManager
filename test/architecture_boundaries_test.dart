import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 源码守卫：保持单向依赖。
///
/// screens/widgets → providers → services → models
/// 服务层一旦回头 import Provider，编排逻辑就再也无法脱离状态层测试。
/// 需要宿主状态时，在 providers/adapters/ 下写适配器，把能力传进服务。
void main() {
  final servicesDir = Directory('lib/services');
  final modelsDir = Directory('lib/models');

  List<File> dartFilesIn(Directory dir) => dir
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('.dart'))
      .toList();

  /// 取出文件里所有 import/export 的目标。
  Iterable<String> dependencyTargets(File file) => file
      .readAsLinesSync()
      .where((line) =>
          line.trimLeft().startsWith('import ') ||
          line.trimLeft().startsWith("export "))
      .toList();

  test('服务层不得依赖 providers', () {
    final violations = <String>[];
    for (final file in dartFilesIn(servicesDir)) {
      for (final line in dependencyTargets(file)) {
        if (line.contains("providers/") ||
            line.contains('package:time_manager/providers')) {
          violations.add('${file.path}: $line');
        }
      }
    }
    expect(
      violations,
      isEmpty,
      reason: '服务层不允许依赖表现层，请把 Provider 相关逻辑放到 lib/providers/adapters/：\n'
          '${violations.join('\n')}',
    );
  });

  test('服务层不得依赖 screens 或 widgets', () {
    final violations = <String>[];
    for (final file in dartFilesIn(servicesDir)) {
      for (final line in dependencyTargets(file)) {
        if (line.contains('screens/') ||
            line.contains('widgets/') ||
            line.contains('package:time_manager/screens') ||
            line.contains('package:time_manager/widgets')) {
          violations.add('${file.path}: $line');
        }
      }
    }
    expect(
      violations,
      isEmpty,
      reason: '服务层只依赖 models/contracts，页面构建由宿主注入：\n'
          '${violations.join('\n')}',
    );
  });

  test('providers 不得依赖 screens 或 widgets', () {
    final violations = <String>[];
    for (final file in dartFilesIn(Directory('lib/providers'))) {
      for (final line in dependencyTargets(file)) {
        if (line.contains('screens/') ||
            line.contains('widgets/') ||
            line.contains('package:time_manager/screens') ||
            line.contains('package:time_manager/widgets')) {
          violations.add('${file.path}: $line');
        }
      }
    }
    expect(
      violations,
      isEmpty,
      reason: '表现层状态不得反向依赖页面或组件：\n${violations.join('\n')}',
    );
  });

  test('widgets 不得依赖 screens（历史例外见 allowlist）', () {
    const legacyWidgetScreenImports = {
      'lib/widgets/profile_settings_drawer.dart',
      'lib/widgets/wake_up_card.dart',
    };
    final violations = <String>[];
    for (final file in dartFilesIn(Directory('lib/widgets'))) {
      final path = file.path.replaceAll('\\', '/');
      if (legacyWidgetScreenImports.contains(path)) continue;
      for (final line in dependencyTargets(file)) {
        if (line.contains('screens/') ||
            line.contains('package:time_manager/screens')) {
          violations.add('${file.path}: $line');
        }
      }
    }
    expect(
      violations,
      isEmpty,
      reason: '组件只接收回调，不直接打开页面：\n${violations.join('\n')}',
    );
  });

  test('模型层不得依赖 services 或 providers', () {
    final violations = <String>[];
    for (final file in dartFilesIn(modelsDir)) {
      for (final line in dependencyTargets(file)) {
        if (line.contains("services/") ||
            line.contains("providers/") ||
            line.contains('package:time_manager/services') ||
            line.contains('package:time_manager/providers')) {
          violations.add('${file.path}: $line');
        }
      }
    }
    expect(
      violations,
      isEmpty,
      reason: '模型层必须是最底层的纯数据，不允许依赖服务或表现层：\n'
          '${violations.join('\n')}',
    );
  });

  test('TimeProvider 不得直接依赖 shared_preferences', () {
    // 其余轻量 Provider（主题、布局等）尚未迁移到 LocalStore，先只守住日程
    // 主状态；它们迁完后再把范围扩到整个 lib/providers。
    final file = File('lib/providers/time_provider.dart');
    final violations = dependencyTargets(file)
        .where((line) => line.contains('shared_preferences'))
        .toList();
    expect(
      violations,
      isEmpty,
      reason: '状态层必须经由 LocalStore 端口持久化，不能直接依赖具体实现：\n'
          '${violations.join('\n')}',
    );
  });

  test('槽位存储不得把内部 map 暴露出去', () {
    final file = File('lib/services/schedule_day_store.dart');
    expect(file.existsSync(), isTrue);
    final leaks = file
        .readAsLinesSync()
        .where((line) =>
            line.contains('Map<String, List<TimeSlot>> get ') ||
            line.contains('Map<String, List<TimeSlot>> get'))
        .toList();
    expect(
      leaks,
      isEmpty,
      reason: '结构变更只能走 ensure/remove/replaceAll，读只能走 operator[] 与 '
          'dateKeys/days/entries：\n${leaks.join('\n')}',
    );
  });

  test('Provider 不再自己持有 StreamController', () {
    final source = File('lib/providers/time_provider.dart').readAsStringSync();
    expect(
      source.contains('StreamController<'),
      isFalse,
      reason: '状态与进度播报应交给 ScheduleSyncReporter 之类的服务，'
          'Provider 只转发流',
    );
  });

  test('时间块网格只依赖 ScheduleQuery，不再引用 TimeProvider', () {
    final source = File('lib/widgets/time_grid.dart').readAsStringSync();
    expect(
      source.contains('TimeProvider'),
      isFalse,
      reason: '网格只该通过 contracts/schedule_query.dart 暴露的读取接口取数据',
    );
    expect(
      source.contains('contracts/schedule_query.dart'),
      isTrue,
    );
  });

  test('目标统计卡片只依赖 TargetStatsQuery，不再引用 TimeProvider', () {
    final source =
        File('lib/widgets/target_stats_section.dart').readAsStringSync();
    expect(
      source.contains('TimeProvider'),
      isFalse,
      reason: '统计卡片只该通过 contracts/target_stats_query.dart 暴露的读取接口取数',
    );
    expect(
      source.contains('contracts/target_stats_query.dart'),
      isTrue,
    );

    final calendarSource =
        File('lib/widgets/target_calendar_day.dart').readAsStringSync();
    expect(
      calendarSource.contains('TimeProvider'),
      isFalse,
      reason: '日期明细弹层与统计卡片共用同一读取接口，不再依赖整个 Provider',
    );
  });

  test('分类侧栏与模板条只依赖 CategorySidebarView', () {
    final sidebar =
        File('lib/widgets/home/category_sidebar.dart').readAsStringSync();
    final templateBar = File('lib/widgets/template_bar.dart').readAsStringSync();
    expect(
      sidebar.contains('TimeProvider'),
      isFalse,
      reason: '侧栏只该通过 contracts/category_sidebar_view.dart 取数据与回传交互',
    );
    expect(
      sidebar.contains('contracts/category_sidebar_view.dart'),
      isTrue,
    );
    expect(
      templateBar.contains('TimeProvider'),
      isFalse,
      reason: '模板条只接收模板列表，不该持有整个 Provider',
    );
  });

  test('门面不再实现契约，读视图由 read_views 提供', () {
    final source = File('lib/providers/time_provider.dart').readAsStringSync();
    expect(
      RegExp(r'class TimeProvider[\s\S]{0,80}?implements').hasMatch(source),
      isFalse,
      reason: 'TimeProvider 只持有状态与协调器；契约由 read_views、控制器与动作面实现',
    );

    final views = File('lib/providers/read_views.dart').readAsStringSync();
    expect(views,
        contains('class ScheduleQueryView extends _ReadView implements ScheduleQuery'));
    expect(
        views,
        contains(
            'class SyncStatusViewImpl extends _ReadView implements SyncStatusView'));
    expect(
        views,
        contains(
            'class ShellStatusViewImpl extends _ReadView implements ShellStatusView'));
  });

  test('域 controller 不得依赖门面、页面或组件', () {
    final controllerDir = Directory('lib/providers/controllers');
    expect(controllerDir.existsSync(), isTrue);
    final violations = <String>[];
    for (final file in dartFilesIn(controllerDir)) {
      for (final line in dependencyTargets(file)) {
        if (line.contains('providers/time_provider.dart') ||
            line.contains('screens/') ||
            line.contains('widgets/')) {
          violations.add('${file.path}: $line');
        }
      }
    }
    expect(
      violations,
      isEmpty,
      reason: 'controller 只能依赖 models/services/contracts，'
          '跨域能力请通过 domain_effects 注入：\n${violations.join('\n')}',
    );
  });

  test('域 controller 只拿到本域状态视图，不直接读别的域', () {
    final expectations = <String, ({String view, List<String> forbidden})>{
      'category_controller.dart': (
        view: 'CategoryStateView',
        forbidden: [
          'state.days',
          'state.target',
          'state.template',
          'state.editor',
          'state.pending',
        ],
      ),
      'schedule_edit_controller.dart': (
        view: 'ScheduleStateView',
        forbidden: [
          'state.category',
          'state.target',
          'state.template',
          'state.pending',
        ],
      ),
      'target_controller.dart': (
        view: 'TargetStateView',
        forbidden: [
          'state.days',
          'state.category',
          'state.template',
          'state.editor',
          'state.pending',
        ],
      ),
      'template_controller.dart': (
        view: 'TemplateStateView',
        forbidden: [
          'state.days',
          'state.target',
          'state.editor',
          'state.pending',
        ],
      ),
    };
    for (final entry in expectations.entries) {
      final source = File(
        'lib/providers/controllers/${entry.key}',
      ).readAsStringSync();
      expect(
        source,
        contains(entry.value.view),
        reason: '${entry.key} 的 state 必须收窄到本域视图',
      );
      expect(
        source,
        isNot(contains('ScheduleDomainState')),
        reason: '${entry.key} 不得再持有完整共享状态容器',
      );
      for (final forbidden in entry.value.forbidden) {
        expect(
          source,
          isNot(contains(forbidden)),
          reason: '${entry.key} 不得直接读别的域：$forbidden，请走 effects 端口',
        );
      }
    }

    final shared = File(
      'lib/providers/controllers/domain_state.dart',
    ).readAsStringSync();
    for (final view in [
      'CategoryStateView',
      'ScheduleStateView',
      'TargetStateView',
      'TemplateStateView',
    ]) {
      expect(shared, contains(view), reason: '共享状态需要实现窄视图 $view');
    }
  });

  test('统计投影只经只读日程视图取数', () {
    final source = File(
      'lib/providers/controllers/statistics_controller.dart',
    ).readAsStringSync();
    expect(
      source,
      contains('ScheduleReadView'),
      reason: '统计只能拿只读日程视图，不应接触可变共享状态',
    );
    expect(source, isNot(contains('state.')), reason: '统计域不应持有共享状态');

    final readView = File('lib/services/schedule_read_view.dart').readAsStringSync();
    expect(
      readView,
      isNot(contains('void ')),
      reason: '只读视图不能出现写入口',
    );
  });

  test('身份切换由协调器持有，门面只做桥接与转发', () {
    final facade = File('lib/providers/time_provider.dart').readAsStringSync();
    expect(
      facade,
      isNot(contains('Future<void> setScheduleUser(DiaryKind kind) async {')),
      reason: '身份切换流程应留在 ScheduleIdentityCoordinator',
    );
    expect(facade, contains('ScheduleIdentityCoordinator'));

    final coordinator = File(
      'lib/providers/identity_coordinator.dart',
    ).readAsStringSync();
    expect(coordinator, contains('setScheduleUser'));
    expect(
      coordinator,
      isNot(contains('time_provider.dart')),
      reason: '协调器不得反向依赖门面，跨关注点动作走 effects',
    );
  });

  test('同步入口编排由协调器持有，门面只转发', () {
    final facade = File('lib/providers/time_provider.dart').readAsStringSync();
    expect(
      facade,
      isNot(contains('Future<void> onAppBackgrounded() async {')),
      reason: '前后台补推与同步分发应留在 ScheduleSyncCoordinator',
    );
    expect(facade, contains('ScheduleSyncCoordinator'));

    final coordinator = File(
      'lib/providers/sync_coordinator.dart',
    ).readAsStringSync();
    expect(coordinator, contains('syncModuleForCenter'));
    expect(
      coordinator,
      isNot(contains('time_provider.dart')),
      reason: '协调器不得反向依赖门面，同步实现走 effects',
    );
  });

  test('Google 推送与导入拆成两个协调器，门面只转发', () {
    final facade = File('lib/providers/time_provider.dart').readAsStringSync();
    expect(
      facade,
      isNot(
        contains('Future<SyncOperationResult?> synchronizeCalendar({bool delay = false}) async {'),
      ),
      reason: 'Google 同步流程应留在 GoogleCalendarSyncCoordinator',
    );
    expect(facade, contains('GoogleCalendarSyncCoordinator'));
    expect(facade, contains('GoogleImportCoordinator'));

    final file = File(
      'lib/providers/google_calendar_sync_coordinator.dart',
    ).readAsStringSync();
    expect(file, contains('synchronizeAllPendingCalendars'));
    expect(file, contains('class GoogleImportCoordinator'));
    expect(file, contains('dismissCalendarImportAt'));
    expect(
      file,
      isNot(contains('time_provider.dart')),
      reason: '协调器不得反向依赖门面',
    );
    // 推送类不再持有拉取/导入方法：它们只出现在导入类里。
    final syncClass = file.substring(
      file.indexOf('class GoogleCalendarSyncCoordinator'),
      file.indexOf('class GoogleImportCoordinator'),
    );
    expect(syncClass, isNot(contains('dismissCalendarImportAt')));
    expect(syncClass, isNot(contains('Future<bool> pullGoogleCalendarForDate(')));
  });

  test('推送拆成待同步队列与推送执行，门面只转发', () {
    final facade = File('lib/providers/time_provider.dart').readAsStringSync();
    expect(
      facade,
      isNot(contains('Future<bool> _flushPendingScheduleGiteeSync() async {')),
      reason: '推送流程应留在 GiteeSchedulePushCoordinator',
    );
    expect(facade, contains('GiteeSchedulePushCoordinator'));
    expect(facade, contains('SchedulePushQueue'));

    final runner = File(
      'lib/providers/gitee_schedule_push_coordinator.dart',
    ).readAsStringSync();
    final queue = File('lib/providers/schedule_push_queue.dart').readAsStringSync();
    expect(runner, contains('syncScheduleToGitee'));
    expect(queue, contains('markPending'));
    expect(queue, contains('clearPendingForDate'));
    expect(queue, isNot(contains('Timer(')), reason: '队列只存状态，不排定时器');
    expect(queue, isNot(contains('syncScheduleToGitee')));
    for (final source in [runner, queue]) {
      expect(
        source,
        isNot(contains('time_provider.dart')),
        reason: '协调器不得反向依赖门面',
      );
    }
    final ports = RegExp(r'\bthis\.(\w+)')
        .allMatches(queue.substring(
          queue.indexOf('class PushQueueEffects'),
          queue.indexOf('\n}', queue.indexOf('class PushQueueEffects')),
        ))
        .length;
    expect(ports, lessThanOrEqualTo(20), reason: '队列端口不应继续膨胀');
  });

  test('批量同步拆成状态检查与全量同步，门面只转发', () {
    final facade = File('lib/providers/time_provider.dart').readAsStringSync();
    expect(
      facade,
      isNot(contains('Future<SyncOperationResult> _checkScheduleSyncState() async {')),
      reason: '状态检查应留在 ScheduleSyncStateChecker',
    );
    expect(facade, contains('ScheduleSyncStateChecker'));
    expect(facade, contains('ScheduleBulkCoordinator'));

    final checker =
        File('lib/providers/schedule_sync_state_checker.dart').readAsStringSync();
    final bulk =
        File('lib/providers/schedule_bulk_coordinator.dart').readAsStringSync();
    expect(checker, contains('checkScheduleSyncState'));
    expect(checker, isNot(contains('pullAllSchedulesFromGitee')));
    expect(bulk, contains('pullAllSchedulesFromGitee'));
    expect(bulk, contains('syncAllSchedulesToGitee'));
    for (final source in [checker, bulk]) {
      expect(
        source,
        isNot(contains('time_provider.dart')),
        reason: '协调器不得反向依赖门面',
      );
    }
    expect(
      File('lib/providers/gitee_schedule_batch_coordinator.dart').existsSync(),
      isFalse,
      reason: '旧的批量同步合并文件已被状态检查与全量同步取代',
    );
  });

  test('日程覆盖拉取由协调器持有，门面只转发', () {
    final facade = File('lib/providers/time_provider.dart').readAsStringSync();
    expect(
      facade,
      isNot(contains('Future<bool> overwriteAllSchedulesFromGitee() async {')),
      reason: '覆盖拉取事务应留在 GiteeScheduleOverwriteCoordinator',
    );
    expect(facade, contains('_giteeOverwrite.dayPull.pullScheduleFromGitee'));
    expect(facade, contains('GiteeScheduleOverwriteCoordinator'));

    final coordinator = File(
      'lib/providers/gitee_schedule_overwrite_coordinator.dart',
    ).readAsStringSync();
    expect(coordinator, contains('overwriteAllSchedulesFromGitee'));
    expect(coordinator, contains('class ScheduleDayPullCoordinator'));
    expect(coordinator, contains('pullScheduleDay'));
    expect(
      coordinator,
      isNot(contains('time_provider.dart')),
      reason: '协调器不得反向依赖门面',
    );
    // 覆盖事务不再包含单日拉取实现。
    final overwriteClass = coordinator.substring(
      0,
      coordinator.indexOf('class ScheduleDayPullCoordinator'),
    );
    expect(overwriteClass, isNot(contains('Future<bool> pullScheduleFromGitee(')));
  });

  test('远程视图拆成缓存与切换协调器，门面只转发', () {
    final facade = File('lib/providers/time_provider.dart').readAsStringSync();
    expect(
      facade,
      isNot(contains('Future<void> toggleRemoteScheduleView() async {')),
      reason: '远程视图切换流程应留在 RemoteViewToggleCoordinator',
    );
    expect(facade, contains('RemoteViewToggleCoordinator'));
    expect(facade, contains('RemoteViewCache'));

    final toggle =
        File('lib/providers/remote_view_toggle_coordinator.dart').readAsStringSync();
    final cache = File('lib/providers/remote_view_cache.dart').readAsStringSync();
    expect(toggle, contains('toggleRemoteScheduleView'));
    expect(toggle, contains('pullRemoteViewSchedules'));
    expect(cache, contains('applyCacheEntryIfPresent'));
    expect(cache, isNot(contains('toggleRemoteScheduleView')));
    for (final source in [toggle, cache]) {
      expect(
        source,
        isNot(contains('time_provider.dart')),
        reason: '协调器不得反向依赖门面',
      );
    }
    expect(
      File('lib/providers/remote_view_coordinator.dart').existsSync(),
      isFalse,
      reason: '旧的远程视图合并文件已被缓存与切换两个实现取代',
    );
  });

  test('远程视图的端口不超过 25 个', () {
    for (final entry in {
      'lib/providers/remote_view_toggle_coordinator.dart':
          'RemoteViewToggleEffects',
      'lib/providers/remote_view_cache.dart': 'RemoteViewCacheEffects',
    }.entries) {
      final source = File(entry.key).readAsStringSync();
      final start = source.indexOf('class ${entry.value}');
      final end = source.indexOf('\n}', start);
      final body = source.substring(start, end);
      final ports = RegExp(r'\bthis\.(\w+)').allMatches(body).length;
      expect(
        ports,
        lessThanOrEqualTo(25),
        reason: '${entry.value} 有 $ports 个端口，超过 25 个应再按职责拆',
      );
    }
  });

  test('目标与分类同步各自独立成协调器，门面只转发', () {
    final facade = File('lib/providers/time_provider.dart').readAsStringSync();
    expect(
      facade,
      isNot(contains('bool _applyMergedCategories(')),
      reason: '分类合并写回应留在 CategorySyncCoordinator',
    );
    expect(facade, isNot(contains('_applyMergedTargets(')));
    expect(facade, contains('TargetSyncCoordinator'));
    expect(facade, contains('CategorySyncCoordinator'));

    final target = File('lib/providers/target_sync_coordinator.dart').readAsStringSync();
    final category =
        File('lib/providers/category_sync_coordinator.dart').readAsStringSync();
    expect(target, contains('syncTargets'));
    expect(target, contains('pullTargets'));
    expect(category, contains('syncCategories'));
    expect(category, contains('pullCategoriesResult'));
    for (final source in [target, category]) {
      expect(
        source,
        isNot(contains('time_provider.dart')),
        reason: '协调器不得反向依赖门面',
      );
    }
    expect(
      File('lib/providers/catalog_sync_coordinator.dart').existsSync(),
      isFalse,
      reason: '旧的 38 端口合并协调器已被两个职责单一的实现取代',
    );
  });

  test('目标 / 分类同步的端口不超过 25 个', () {
    for (final entry in {
      'lib/providers/target_sync_coordinator.dart': 'TargetSyncEffects',
      'lib/providers/category_sync_coordinator.dart': 'CategorySyncEffects',
    }.entries) {
      final source = File(entry.key).readAsStringSync();
      final start = source.indexOf('class ${entry.value}');
      final end = source.indexOf('\n}', start);
      final body = source.substring(start, end);
      final ports = RegExp(r'\bthis\.(\w+)').allMatches(body).length;
      expect(
        ports,
        lessThanOrEqualTo(25),
        reason: '${entry.value} 有 $ports 个端口，超过 25 个应再按职责拆',
      );
    }
  });

  test('本地加载保存由服务持有，门面只转发', () {
    final facade = File('lib/providers/time_provider.dart').readAsStringSync();
    expect(
      facade,
      isNot(contains('Future<void> _loadData() async {')),
      reason: '加载流程应留在 SchedulePersistenceService',
    );
    expect(
      facade,
      isNot(contains('Future<bool> _saveDataImpl(')),
      reason: '保存计划组装应留在服务',
    );
    expect(facade, contains('SchedulePersistenceService'));

    final service = File(
      'lib/services/schedule_persistence_service.dart',
    ).readAsStringSync();
    expect(service, contains('Future<void> load()'));
    expect(service, contains('ScheduleSavePlan'));
    expect(
      service,
      isNot(contains('time_provider.dart')),
      reason: '服务不得反向依赖门面',
    );
  });

  test('飞书同步包装由协调器持有，门面只转发', () {
    final facade = File('lib/providers/time_provider.dart').readAsStringSync();
    expect(
      facade,
      isNot(contains(
        'Future<FeishuSyncSummary?> syncFeishuRecentDays({int days = 7}) async {',
      )),
      reason: '飞书补同步实现应留在 FeishuSyncCoordinator',
    );
    expect(facade, contains('FeishuSyncCoordinator'));

    final coordinator = File(
      'lib/providers/feishu_sync_coordinator.dart',
    ).readAsStringSync();
    expect(coordinator, contains('syncRecentDays'));
    expect(
      coordinator,
      isNot(contains('time_provider.dart')),
      reason: '协调器不得反向依赖门面',
    );
  });

  test('前台刷新拆成跨日推进与自动刷新，门面只转发', () {
    final facade = File('lib/providers/time_provider.dart').readAsStringSync();
    expect(
      facade,
      isNot(contains('Future<bool> _runScheduleBackgroundRefresh() async {')),
      reason: '后台轻量刷新应留在 AutoRefreshCoordinator',
    );
    expect(
      facade,
      isNot(contains('bool advanceToTodayIfNeeded({DateTime? now}) {')),
      reason: '跨日推进应留在 DayBoundaryCoordinator',
    );
    expect(facade, contains('DayBoundaryCoordinator'));
    expect(facade, contains('AutoRefreshCoordinator'));

    final day =
        File('lib/providers/day_boundary_coordinator.dart').readAsStringSync();
    final auto =
        File('lib/providers/auto_refresh_coordinator.dart').readAsStringSync();
    expect(day, contains('advanceToTodayIfNeeded'));
    expect(auto, contains('refreshSchedulesFromRemote'));
    for (final source in [day, auto]) {
      expect(
        source,
        isNot(contains('time_provider.dart')),
        reason: '协调器不得反向依赖门面',
      );
    }
    expect(
      File('lib/providers/foreground_refresh_coordinator.dart').existsSync(),
      isFalse,
      reason: '旧的前台刷新合并文件已被两个职责单一的实现取代',
    );
  });

  test('跨日推进端口 ≤25，自动刷新端口 ≤40', () {
    for (final entry in {
      'lib/providers/day_boundary_coordinator.dart': ('DayBoundaryEffects', 25),
      'lib/providers/auto_refresh_coordinator.dart': ('AutoRefreshEffects', 40),
    }.entries) {
      final source = File(entry.key).readAsStringSync();
      final start = source.indexOf('class ${entry.value.$1}');
      final end = source.indexOf('\n}', start);
      final body = source.substring(start, end);
      final ports = RegExp(r'\bthis\.(\w+)').allMatches(body).length;
      expect(
        ports,
        lessThanOrEqualTo(entry.value.$2),
        reason: '${entry.value.$1} 有 $ports 个端口，超过 ${entry.value.$2} 个应再按职责拆',
      );
    }
  });

  test('日程编辑 controller 不自带通知通道', () {
    final controller = File(
      'lib/providers/controllers/schedule_edit_controller.dart',
    ).readAsStringSync();
    expect(
      controller.contains('extends ChangeNotifier'),
      isFalse,
      reason: '通知统一走 effects.notify；自带通道会与门面转发叠成双发',
    );

    final provider = File('lib/providers/time_provider.dart').readAsStringSync();
    expect(
      provider.contains('_edit.addListener'),
      isFalse,
      reason: '门面不得再对编辑 controller 转发通知，否则同一编辑会通知两次',
    );
  });
  test('契约层只依赖 foundation 与 models', () {
    final violations = <String>[];
    for (final file in Directory('lib/contracts').listSync().whereType<File>()) {
      if (!file.path.endsWith('.dart')) continue;
      for (final line in file.readAsLinesSync()) {
        final trimmed = line.trimLeft();
        if (!trimmed.startsWith('import ') && !trimmed.startsWith('export ')) {
          continue;
        }
        if (trimmed.contains('package:flutter/foundation.dart')) continue;
        if (trimmed.contains("'../models/")) continue;
        violations.add('${file.path}: $trimmed');
      }
    }
    expect(
      violations,
      isEmpty,
      reason: '契约层只允许依赖 foundation 与 models：\n${violations.join('\n')}',
    );
  });

  test('读视图不出现 setter', () {
    final violations = <String>[];
    for (final file in Directory('lib/contracts').listSync().whereType<File>()) {
      final name = file.path.split('/').last;
      if (!name.endsWith('_view.dart') && !name.endsWith('_query.dart')) {
        continue;
      }
      for (final line in file.readAsLinesSync()) {
        if (RegExp(r'^\s+set\s+[A-Za-z_]').hasMatch(line)) {
          violations.add('${file.path}: ${line.trim()}');
        }
      }
    }
    expect(
      violations,
      isEmpty,
      reason: '读视图必须只读，写入口请放进 *_actions.dart：\n${violations.join('\n')}',
    );
  });

  test('读视图成员不超过 12 个', () {
    for (final file in Directory('lib/contracts').listSync().whereType<File>()) {
      final name = file.path.split('/').last;
      if (!name.endsWith('_view.dart') && !name.endsWith('_query.dart')) {
        continue;
      }
      final members = file
          .readAsLinesSync()
          .where((line) =>
              RegExp(r'^  [A-Za-z_].*;\s*$').hasMatch(line) &&
              !line.trimLeft().startsWith('//'))
          .length;
      expect(
        members,
        lessThanOrEqualTo(12),
        reason: '$name 有 $members 个成员，超过 12 个就是新的上帝接口',
      );
    }
  });

  test('界面层不再 import 门面', () {
    final violations = <String>[];
    for (final root in ['lib/screens', 'lib/widgets']) {
      for (final file in Directory(root).listSync(recursive: true)) {
        if (file is! File || !file.path.endsWith('.dart')) continue;
        for (final line in file.readAsLinesSync()) {
          final trimmed = line.trimLeft();
          if (!trimmed.startsWith('import ')) continue;
          if (trimmed.contains('providers/time_provider.dart') ||
              trimmed.contains('package:time_manager/providers/time_provider.dart')) {
            violations.add('${file.path}: $trimmed');
          }
        }
      }
    }
    expect(
      violations,
      isEmpty,
      reason: '界面层只能依赖 contracts 下的窄接口，不能直接拿门面：\n${violations.join('\n')}',
    );
  });

  test('更新服务不再自己弹窗', () {
    final source = File('lib/services/update_service.dart').readAsStringSync();
    expect(source, isNot(contains('showDialog(')));
    expect(source, isNot(contains('BuildContext')));
    final dialogs = File('lib/widgets/profile/update_dialogs.dart');
    expect(dialogs.existsSync(), isTrue);
    expect(dialogs.readAsStringSync(), contains('UpdateDownloadingDialog'));
  });

  test('身份协调器按持久化 / Google 开关拆开', () {
    final facade = File('lib/providers/time_provider.dart').readAsStringSync();
    expect(facade, contains('_identity.persistence.migrateLegacyDataToNamespace'));

    // Google 开关走同步动作面，最终仍落到 GoogleSettingsCoordinator。
    final syncActions =
        File('lib/providers/sync_actions_facade.dart').readAsStringSync();
    expect(syncActions, contains('googleSettings.setGoogleCalendarSyncEnabled'));

    final file =
        File('lib/providers/identity_coordinator.dart').readAsStringSync();
    expect(file, contains('class IdentityPersistenceCoordinator'));
    expect(file, contains('class GoogleSettingsCoordinator'));
    expect(
      file,
      isNot(contains('time_provider.dart')),
      reason: '身份协调器不得反向依赖门面',
    );
  });

  test('日记的状态、会话与文件树各自独立', () {
    expect(File('lib/utils/diary_status_presenter.dart').existsSync(), isTrue);
    expect(
      File('lib/providers/controllers/diary_session_controller.dart').existsSync(),
      isTrue,
    );
    expect(
      File('lib/providers/controllers/diary_file_tree_controller.dart').existsSync(),
      isTrue,
    );
    final screen = File('lib/screens/diary_screen.dart').readAsStringSync();
    expect(screen, isNot(contains('DiaryGiteeService')));
    expect(screen, contains('_session.switchTo'));
  });

  test('目标 365 天活动统计只在 service 层计算', () {
    final widget =
        File('lib/widgets/target_stats_section.dart').readAsStringSync();
    expect(
      widget,
      isNot(contains('i < 365')),
      reason: '连续区间、星期分布与频率矩阵应由 TargetStatsService 一次算完，'
          '界面只负责渲染',
    );
    expect(widget, contains('getTargetActivityStats'));

    final service =
        File('lib/services/target_stats_service.dart').readAsStringSync();
    expect(service, contains('TargetActivityStats activityStats'));
  });

  test('界面层不再直接访问三个提醒服务', () {
    const bannedImports = [
      'services/diary_reminder_service.dart',
      'services/time_block_reminder_service.dart',
      'services/check_in_reminder_service.dart',
    ];
    const bannedSymbols = [
      'DiaryReminderService.',
      'TimeBlockReminderService.',
      'CheckInReminderService.',
    ];
    final violations = <String>[];
    for (final root in ['lib/screens', 'lib/widgets']) {
      for (final file in Directory(root).listSync(recursive: true)) {
        if (file is! File || !file.path.endsWith('.dart')) continue;
        final source = file.readAsStringSync();
        for (final line in source.split('\n')) {
          for (final banned in bannedImports) {
            if (line.contains('import') && line.contains(banned)) {
              violations.add('${file.path}: ${line.trim()}');
            }
          }
          for (final banned in bannedSymbols) {
            if (line.contains(banned)) {
              violations.add('${file.path}: ${line.trim()}');
            }
          }
        }
      }
    }
    expect(
      violations,
      isEmpty,
      reason: '提醒能力走 contracts 下的三个提醒端口，由注入获得：\n'
          '${violations.join('\n')}',
    );
  });

  test('界面层不再直接访问飞书凭据 / Google 会话 / 更新服务', () {
    const bannedImports = [
      'services/feishu_credentials_store.dart',
      'services/google_calendar_service.dart',
      'services/update_service.dart',
    ];
    const bannedSymbols = [
      'FeishuCredentialStore.',
      'GoogleCalendarService.',
      'UpdateService.',
    ];
    final violations = <String>[];
    for (final root in ['lib/screens', 'lib/widgets']) {
      for (final file in Directory(root).listSync(recursive: true)) {
        if (file is! File || !file.path.endsWith('.dart')) continue;
        final source = file.readAsStringSync();
        for (final line in source.split('\n')) {
          for (final banned in bannedImports) {
            if (line.contains('import') && line.contains(banned)) {
              violations.add('${file.path}: ${line.trim()}');
            }
          }
          for (final banned in bannedSymbols) {
            if (line.contains(banned)) {
              violations.add('${file.path}: ${line.trim()}');
            }
          }
        }
      }
    }
    expect(
      violations,
      isEmpty,
      reason: '设置页改走 contracts 下的飞书凭据 / Google 账号 / 更新端口：\n'
          '${violations.join('\n')}',
    );
  });

  test('界面层只读身份走 AppIdentityQuery 端口', () {
    final violations = <String>[];
    for (final root in ['lib/screens', 'lib/widgets']) {
      for (final file in Directory(root).listSync(recursive: true)) {
        if (file is! File || !file.path.endsWith('.dart')) continue;
        final source = file.readAsStringSync();
        if (source.contains('services/app_identity_service.dart')) {
          violations.add('${file.path}: import app_identity_service.dart');
        }
        for (final line in source.split('\n')) {
          if (line.contains('AppIdentityService.')) {
            violations.add('${file.path}: ${line.trim()}');
          }
        }
      }
    }
    expect(
      violations,
      isEmpty,
      reason: '身份读取走 contracts/app_identity_query.dart，由注入获得：\n'
          '${violations.join('\n')}',
    );
  });

  test('界面层不再直接访问日记搜索索引', () {
    final violations = <String>[];
    for (final root in ['lib/screens', 'lib/widgets']) {
      for (final file in Directory(root).listSync(recursive: true)) {
        if (file is! File || !file.path.endsWith('.dart')) continue;
        final source = file.readAsStringSync();
        if (source.contains('services/diary_search_service.dart')) {
          violations.add('${file.path}: import diary_search_service.dart');
        }
        for (final line in source.split('\n')) {
          if (line.contains('DiarySearchService.')) {
            violations.add('${file.path}: ${line.trim()}');
          }
        }
      }
    }
    expect(
      violations,
      isEmpty,
      reason: '日记索引走 contracts/diary_search_index.dart，由注入获得：\n'
          '${violations.join('\n')}',
    );
  });

  test('界面层不再直接访问日记本地存储', () {
    final violations = <String>[];
    for (final root in ['lib/screens', 'lib/widgets']) {
      for (final file in Directory(root).listSync(recursive: true)) {
        if (file is! File || !file.path.endsWith('.dart')) continue;
        final source = file.readAsStringSync();
        if (source.contains('services/diary_local_store.dart')) {
          violations.add('${file.path}: import diary_local_store.dart');
        }
        for (final line in source.split('\n')) {
          if (line.contains('DiaryLocalStore.')) {
            violations.add('${file.path}: ${line.trim()}');
          }
        }
      }
    }
    expect(
      violations,
      isEmpty,
      reason: '日记本地读写走 contracts/diary_local_storage.dart，由注入获得：\n'
          '${violations.join('\n')}',
    );
  });

  test('界面层不再直接访问全局日志单例', () {
    final violations = <String>[];
    for (final root in ['lib/screens', 'lib/widgets']) {
      for (final file in Directory(root).listSync(recursive: true)) {
        if (file is! File || !file.path.endsWith('.dart')) continue;
        for (final line in file.readAsLinesSync()) {
          if (line.contains('AppLogService.instance')) {
            violations.add('${file.path}: ${line.trim()}');
          }
        }
      }
    }
    expect(
      violations,
      isEmpty,
      reason: '日志写入走 contracts/log_sink.dart 的 LogSink，由注入获得：\n'
          '${violations.join('\n')}',
    );
  });

  test('页面与组件不得引用 TimeProvider 门面', () {
    // 门面实现了十多个契约，任何一处拿到它都等于拿到全 App 的读写能力。
    // 页面只能按需读取 contracts/ 下的窄接口，依赖面才看得见、也才守得住。
    final violations = <String>[];
    for (final root in ['lib/screens', 'lib/widgets']) {
      for (final file in Directory(root).listSync(recursive: true)) {
        if (file is! File || !file.path.endsWith('.dart')) continue;
        for (final line in file.readAsLinesSync()) {
          final trimmed = line.trimLeft();
          if (trimmed.startsWith('//') || trimmed.startsWith('*')) continue;
          if (RegExp(r'\bTimeProvider\b').hasMatch(line)) {
            violations.add('${file.path}: ${line.trim()}');
          }
        }
      }
    }
    expect(
      violations,
      isEmpty,
      reason: '请改读 contracts/ 下的窄接口，或经 providers/adapters 注入：\n'
          '${violations.join('\n')}',
    );
  });

}