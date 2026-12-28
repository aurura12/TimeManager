import 'package:flutter/foundation.dart'
    show ChangeNotifier, Listenable, VoidCallback;

import '../contracts/category_sidebar_view.dart';
import '../contracts/event_history_query.dart';
import '../contracts/schedule_query.dart';
import '../contracts/settings_status_view.dart';
import '../contracts/shell_status_view.dart';
import '../contracts/statistics_query.dart';
import '../contracts/sync_status_view.dart';
import '../contracts/target_stats_query.dart';
import '../models/category.dart';
import '../models/daily_statistics.dart';
import '../models/deleted_event_relation.dart';
import '../models/diary_kind.dart';
import '../models/event_history_item.dart';
import '../models/schedule_sync_progress.dart';
import '../models/schedule_template.dart';
import '../models/target.dart';
import '../models/target_activity_stats.dart';
import '../models/target_progress.dart';
import '../models/time_slot.dart';
import '../services/schedule_sync_reporter.dart';
import 'controllers/category_controller.dart';
import 'controllers/schedule_edit_controller.dart';
import 'controllers/statistics_controller.dart';
import 'controllers/target_controller.dart';
import 'controllers/template_controller.dart';
import 'identity_coordinator.dart';

/// 读视图的公共基类。
///
/// 视图不持有状态：数据全部来自各域控制器，通知仍由门面的广播转发，
/// 这样页面依旧只订阅「一个契约 + 一份通知」，但实现不再是门面本身。
abstract class _ReadView extends ChangeNotifier {
  _ReadView(Listenable source) : _source = source {
    _listener = notifyListeners;
    _source.addListener(_listener);
  }

  final Listenable _source;
  late final VoidCallback _listener;

  @override
  void dispose() {
    _source.removeListener(_listener);
    super.dispose();
  }
}

/// 时间块网格的读取视图。
class ScheduleQueryView extends _ReadView implements ScheduleQuery {
  ScheduleQueryView(
    super.source, {
    required ScheduleEditController edit,
    required DateTime Function() currentDate,
    required int Function() slotsRevision,
    required List<Category> Function() categories,
    required String? Function() blockedReason,
    required Future<Map<String, List<TimeSlot>>> Function(DateTime, int)
        loadOtherSchedule,
  })  : _edit = edit,
        _currentDate = currentDate,
        _slotsRevision = slotsRevision,
        _categories = categories,
        _blockedReason = blockedReason,
        _loadOtherSchedule = loadOtherSchedule;

  final ScheduleEditController _edit;
  final DateTime Function() _currentDate;
  final int Function() _slotsRevision;
  final List<Category> Function() _categories;
  final String? Function() _blockedReason;
  final Future<Map<String, List<TimeSlot>>> Function(DateTime, int)
      _loadOtherSchedule;

  @override
  Future<Map<String, List<TimeSlot>>> loadOtherSchedule(
          DateTime start, int days) =>
      _loadOtherSchedule(start, days);

  @override
  int get slotsRevision => _slotsRevision();

  @override
  DateTime get currentDate => _currentDate();

  @override
  List<TimeSlot> get slots => _edit.slots;

  @override
  List<TimeSlot> slotsForDate(DateTime date) => _edit.slotsForDate(date);

  @override
  List<Category> get categories => _categories();

  @override
  bool get canUndo => _edit.canUndo;

  @override
  bool get canRedo => _edit.canRedo;

  @override
  List<TimeSlot>? getSlotsForDate(String dateKey) =>
      _edit.getSlotsForDate(dateKey);

  @override
  String? get scheduleEditBlockedReason => _blockedReason();
}

/// 分类侧栏的读取视图：分类树来自分类控制器，模板条来自模板控制器。
class CategorySidebarViewImpl extends _ReadView implements CategorySidebarView {
  CategorySidebarViewImpl(
    super.source, {
    required this.category,
    required this.template,
  });

  final CategoryController category;
  final TemplateController template;

  @override
  List<Category> get activeCategories => category.activeCategories;

  @override
  List<Category> get archivedCategories => category.archivedCategories;

  @override
  List<Category> get categories => category.categories;

  @override
  List<ScheduleTemplate> get templates => template.templates;

  @override
  bool getCategoryExpandState(String categoryId) =>
      category.getCategoryExpandState(categoryId);

  @override
  void setCategoryExpandState(String categoryId, bool isExpanded) =>
      category.setCategoryExpandState(categoryId, isExpanded);

  @override
  int get categoriesRevision => category.categoriesRevision;

  @override
  int get templatesRevision => template.templatesRevision;

  @override
  void reorderCategories(int oldIndex, int newIndex) =>
      category.reorderCategories(oldIndex, newIndex);
}

/// 同步状态徽标与横幅的读取视图。
class SyncStatusViewImpl extends _ReadView implements SyncStatusView {
  SyncStatusViewImpl(
    super.source, {
    required this.reporter,
    required Set<String> Function() pendingDates,
    required bool Function() remoteViewEnabled,
    required bool Function() googleCalendarEnabled,
  })  : _pendingDates = pendingDates,
        _remoteViewEnabled = remoteViewEnabled,
        _googleCalendarEnabled = googleCalendarEnabled;

  final ScheduleSyncReporter reporter;
  final Set<String> Function() _pendingDates;
  final bool Function() _remoteViewEnabled;
  final bool Function() _googleCalendarEnabled;

  @override
  Stream<String> get syncStatusStream => reporter.statusStream;

  @override
  ScheduleSyncProgress? get scheduleSyncProgress => reporter.progress;

  @override
  Set<String> get pendingSyncDates => _pendingDates();

  @override
  bool get hasPendingSync => pendingSyncDates.isNotEmpty;

  @override
  bool get isRemoteViewEnabled => _remoteViewEnabled();

  @override
  bool get googleCalendarSyncEnabled => _googleCalendarEnabled();

  @override
  Stream<String> get scheduleGiteeSyncStream => reporter.scheduleStatusStream;
}

/// 应用外壳的加载与故障状态视图。
class ShellStatusViewImpl extends _ReadView implements ShellStatusView {
  ShellStatusViewImpl(
    super.source, {
    required bool Function() isInitialLoadFinished,
    required bool Function() isSyncStateReady,
    required bool Function() hasInitializationFailure,
    required String? Function() initializationFailureMessage,
    required bool Function() hasLocalSaveFailure,
    required String? Function() localSaveFailureMessage,
    required bool Function() isTimeBlockReminderSourceReady,
  })  : _isInitialLoadFinished = isInitialLoadFinished,
        _isSyncStateReady = isSyncStateReady,
        _hasInitializationFailure = hasInitializationFailure,
        _initializationFailureMessage = initializationFailureMessage,
        _hasLocalSaveFailure = hasLocalSaveFailure,
        _localSaveFailureMessage = localSaveFailureMessage,
        _isTimeBlockReminderSourceReady = isTimeBlockReminderSourceReady;

  final bool Function() _isInitialLoadFinished;
  final bool Function() _isSyncStateReady;
  final bool Function() _hasInitializationFailure;
  final String? Function() _initializationFailureMessage;
  final bool Function() _hasLocalSaveFailure;
  final String? Function() _localSaveFailureMessage;
  final bool Function() _isTimeBlockReminderSourceReady;

  @override
  bool get isInitialLoadFinished => _isInitialLoadFinished();

  @override
  bool get isSyncStateReady => _isSyncStateReady();

  @override
  bool get hasInitializationFailure => _hasInitializationFailure();

  @override
  String? get initializationFailureMessage => _initializationFailureMessage();

  @override
  bool get hasLocalSaveFailure => _hasLocalSaveFailure();

  @override
  String? get localSaveFailureMessage => _localSaveFailureMessage();

  @override
  bool get isTimeBlockReminderSourceReady => _isTimeBlockReminderSourceReady();
}

/// 设置抽屉的身份与同步摘要视图。
class SettingsStatusViewImpl extends _ReadView implements SettingsStatusView {
  SettingsStatusViewImpl(
    super.source, {
    required this.identity,
    required Set<String> Function() pendingDates,
  }) : _pendingDates = pendingDates;

  final ScheduleIdentityCoordinator identity;
  final Set<String> Function() _pendingDates;

  @override
  bool get hasPendingSync => pendingSyncDates.isNotEmpty;

  @override
  Set<String> get pendingSyncDates => _pendingDates();

  @override
  bool get isManualIdentityMode => identity.isManualMode;

  @override
  bool get isGoogleIdentityMode => identity.isGoogleMode;

  @override
  bool get hasSelectedScheduleUser => identity.hasSelectedUser;

  @override
  DiaryKind get scheduleUser => identity.user;

  @override
  String get scheduleUserCode => identity.user.code;

  @override
  bool get googleCalendarSyncEnabled => identity.canSyncToGoogle;
}

/// 统计页与词云的只读聚合视图。
class StatisticsQueryView extends _ReadView implements StatisticsQuery {
  StatisticsQueryView(super.source, {required this.stats});

  final StatisticsController stats;

  @override
  Map<String, double> getStatistics(DateTime start, DateTime end) =>
      stats.getStatistics(start, end);

  @override
  Map<String, double> getParentStatistics(DateTime start, DateTime end,
          {bool includeDeleted = true}) =>
      stats.getParentStatistics(start, end, includeDeleted: includeDeleted);

  @override
  Map<String, double> getStatisticsWithTemporaryGrouped(
    DateTime start,
    DateTime end, {
    bool groupDeleted = true,
    bool includeDeleted = true,
  }) =>
      stats.getStatisticsWithTemporaryGrouped(
        start,
        end,
        groupDeleted: groupDeleted,
        includeDeleted: includeDeleted,
      );

  @override
  List<DailyStatistics> getDailyStatistics(DateTime start, DateTime end) =>
      stats.getDailyStatistics(start, end);

  @override
  Map<String, int> getEventOccurrenceCounts(DateTime start, DateTime end) =>
      stats.getEventOccurrenceCounts(start, end);

  @override
  DateTime? get earliestRecordedDay => stats.earliestRecordedDay;
}

/// 目标统计卡片的读取视图。
class TargetStatsQueryView extends _ReadView implements TargetStatsQuery {
  TargetStatsQueryView(
    super.source, {
    required this.stats,
    required this.targetController,
  });

  final StatisticsController stats;
  final TargetController targetController;

  @override
  Target? targetById(String id) => targetController.targetById(id);

  @override
  double getTargetValueOnDate(Target target, DateTime date) =>
      stats.getTargetValueOnDate(target, date);

  @override
  TargetProgress getTargetProgress(Target target,
          {DateTime? date, DateTime? now}) =>
      stats.getTargetProgress(target, date: date, now: now);

  @override
  TargetProgress getTargetDayProgress(Target target, DateTime date,
          {DateTime? now}) =>
      stats.getTargetDayProgress(target, date, now: now);

  @override
  double getTargetAchievementRate(Target target, DateTime start, DateTime end,
          {DateTime? now}) =>
      stats.getTargetAchievementRate(target, start, end, now: now);

  @override
  Map<String, List<String>> getTargetHistory(Target target) =>
      stats.getTargetHistory(target);

  @override
  List<Target> get targets => targetController.targets;

  @override
  int getTargetPersistenceDays(Target target) =>
      stats.getTargetPersistenceDays(target);

  @override
  TargetActivityStats getTargetActivityStats(Target target, {DateTime? now}) =>
      stats.getTargetActivityStats(target, now: now);
}

/// 事件详情页的历史与删除关系视图。
class EventHistoryQueryView extends _ReadView implements EventHistoryQuery {
  EventHistoryQueryView(
    super.source, {
    required this.stats,
    required this.category,
  });

  final StatisticsController stats;
  final CategoryController category;

  @override
  Map<String, List<EventHistoryItem>> getEventHistory(
    String eventName,
    int tabIndex, {
    bool groupDeleted = true,
    bool includeDeleted = true,
  }) =>
      stats.getEventHistory(
        eventName,
        tabIndex,
        groupDeleted: groupDeleted,
        includeDeleted: includeDeleted,
      );

  @override
  bool isDeletedEventName(String eventName) =>
      category.isDeletedEventName(eventName);

  @override
  List<DeletedEventRelation> get deletedEventRelations =>
      category.deletedEventRelations;
}
