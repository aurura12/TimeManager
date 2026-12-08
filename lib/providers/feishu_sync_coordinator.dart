import '../models/diary_kind.dart';
import '../models/feishu_calendar_models.dart';
import '../models/time_slot.dart';
import '../services/app_log_service.dart';
import '../services/feishu_calendar_sync_service.dart';
import '../services/feishu_credentials_store.dart';
import '../services/feishu_sync_queue.dart';
import '../services/schedule_day_store.dart';

/// 飞书单向推送需要的宿主端口。
class FeishuSyncEffects {
  const FeishuSyncEffects({
    required this.currentKind,
    required this.currentDate,
    required this.dateKeyOf,
    required this.generateInitialSlots,
    required this.isAlive,
    required this.remoteViewEnabled,
    required this.onStateChanged,
  });

  final DiaryKind? Function() currentKind;
  final DateTime Function() currentDate;
  final String Function(DateTime date) dateKeyOf;
  final List<TimeSlot> Function() generateInitialSlots;
  final bool Function() isAlive;
  final bool Function() remoteViewEnabled;
  final void Function() onStateChanged;
}

/// 飞书日历同步的宿主包装：持有队列，转发状态，提供两个手动补同步入口。
///
/// 队列、失败重试、授权失效停推与启动自检都在 [FeishuSyncQueue] 里，
/// 本协调器只做接线与批量日期组装，不认识 TimeProvider。
class FeishuSyncCoordinator {
  FeishuSyncCoordinator({
    required this.effects,
    required this.pusher,
    required this.log,
    required this.days,
    required this.debounce,
    required this.retryDelay,
  }) {
    queue = FeishuSyncQueue(
      pusher: pusher,
      log: log,
      currentKind: effects.currentKind,
      slotsForDate: (dateKey) => days[dateKey],
      isAlive: effects.isAlive,
      remoteViewEnabled: effects.remoteViewEnabled,
      onStateChanged: effects.onStateChanged,
      debounce: debounce,
      retryDelay: retryDelay,
    );
  }

  final FeishuSyncEffects effects;
  final FeishuCalendarSyncService pusher;
  final AppLogService log;
  final ScheduleDayStore days;
  final Duration debounce;
  final Duration retryDelay;

  late final FeishuSyncQueue queue;

  bool get autoSyncEnabled => queue.autoSyncEnabled;

  Future<void> setEnabled(bool enabled) => queue.setEnabled(enabled);

  /// 设置页从同步仓库拉回授权后调用。
  Future<void> refreshFromStore() => queue.refreshFromStore();

  /// 重新授权成功后调用：解除停推，把磁盘上留着的待推日期重新排上。
  Future<void> resumeAfterAuth() => queue.resumeAfterAuth();

  /// 本地编辑后排队；真正推送由队列防抖后触发。
  void markPending(String dateKey, {String reason = '本地编辑'}) =>
      queue.markPending(dateKey, reason: reason);

  void markPendingAfterRemoteApply(String dateKey) =>
      queue.markPendingAfterRemoteApply(dateKey);

  Future<void> bootstrap() => queue.bootstrap();

  void resetForIdentityChange() => queue.resetForIdentityChange();

  void dispose() => queue.dispose();

  void requeueRetriesAndFlush() => queue.requeueRetriesAndFlush();

  /// 手动补同步最近 [days] 天（含今天）。
  Future<FeishuSyncSummary?> syncRecentDays({int days = 7}) async {
    final kind = effects.currentKind();
    if (kind == null) return null;
    final now = effects.currentDate();
    final today = DateTime(now.year, now.month, now.day);
    final slotsByDate = <String, List<TimeSlot>>{};
    for (var i = 0; i < days; i++) {
      final date = today.subtract(Duration(days: i));
      final key = effects.dateKeyOf(date);
      slotsByDate[key] = this.days[key] ?? effects.generateInitialSlots();
    }
    return pusher.syncDates(kind: kind, slotsByDate: slotsByDate);
  }

  /// 手动补同步所有有记录的日期，以及以前同步过、后来被清空的日期。
  Future<FeishuSyncSummary?> syncAllRecordedDays() async {
    final kind = effects.currentKind();
    if (kind == null) return null;
    final synced = (await FeishuCredentialStore.loadSyncedDates(kind)).toSet();
    final slotsByDate = <String, List<TimeSlot>>{};
    for (final key in <String>{...days.dateKeys, ...synced}) {
      final slots = days[key];
      if (slots == null) {
        slotsByDate[key] = effects.generateInitialSlots();
      } else if (synced.contains(key) || slots.any((slot) => slot.recorded)) {
        slotsByDate[key] = slots;
      }
    }
    if (slotsByDate.isEmpty) return null;
    return pusher.syncDates(kind: kind, slotsByDate: slotsByDate);
  }
}
