import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../models/time_slot.dart';
import '../services/schedule_day_merge.dart';
import '../services/schedule_day_store.dart';
import '../services/schedule_editor.dart';
import '../theme/app_semantic_colors.dart';
import '../utils/schedule_view_dates.dart';
import '../utils/schedule_date_key.dart';

/// 远程视图缓存条目：只存校验过的远端原始 entries，不做过期判定。
class RemoteViewCacheEntry {
  const RemoteViewCacheEntry({
    required this.entries,
    required this.fetchedAt,
  });

  final List<Map<String, dynamic>> entries;
  final DateTime fetchedAt;
}

/// 查看对方日程需要的宿主门禁与动作。
class RemoteViewEffects {
  const RemoteViewEffects({
    required this.isDisposed,
    required this.isScheduleIdentityReady,
    required this.initializationFailed,
    required this.hasSelectedScheduleUser,
    required this.scheduleUserCode,
    required this.currentDate,
    required this.desktopView,
    required this.dateKeyOf,
    required this.hasScheduleSyncInFlight,
    required this.overwriteInProgress,
    required this.overwriteCleanupInProgress,
    required this.overwriteJournalCleanupPending,
    required this.identityMutationInProgress,
    required this.addScheduleStatus,
    required this.notify,
    required this.markAllSlotsDirty,
    required this.setAllSlotsDirty,
    required this.invalidateStatisticsCache,
    required this.saveForTransition,
    required this.bumpPullRevision,
    required this.cancelScheduleGiteeTimer,
    required this.cancelGoogleDebounce,
    required this.pullScheduleFromGitee,
  });

  final bool Function() isDisposed;
  final bool Function() isScheduleIdentityReady;
  final bool Function() initializationFailed;
  final bool Function() hasSelectedScheduleUser;
  final String Function() scheduleUserCode;
  final DateTime Function() currentDate;
  final bool Function() desktopView;
  final String Function(DateTime date) dateKeyOf;
  final bool Function() hasScheduleSyncInFlight;
  final bool Function() overwriteInProgress;
  final bool Function() overwriteCleanupInProgress;
  final bool Function() overwriteJournalCleanupPending;
  final bool Function() identityMutationInProgress;
  final void Function(String message) addScheduleStatus;
  final void Function() notify;
  final void Function() markAllSlotsDirty;
  final void Function(bool value) setAllSlotsDirty;
  final void Function() invalidateStatisticsCache;
  final Future<bool> Function(int epoch) saveForTransition;
  final int Function() bumpPullRevision;
  final void Function() cancelScheduleGiteeTimer;
  final void Function() cancelGoogleDebounce;
  final Future<bool> Function({
    String? userCode,
    DateTime? date,
    int? requestRevision,
    bool allowRemoteViewTransition,
    bool showProgress,
  }) pullScheduleFromGitee;
}

/// 查看对方日程的切换流程、本地备份恢复与远端缓存。
///
/// 视图状态由本类持有，门面用同名桥接给同步门禁与身份切换复用；
/// 跨关注点动作经 [RemoteViewEffects] 注入，协调器不认识 TimeProvider。
class RemoteViewCoordinator {
  RemoteViewCoordinator({
    required this.effects,
    required this.days,
    required this.editor,
    required this.cacheMaxDays,
  });

  final RemoteViewEffects effects;
  final ScheduleDayStore days;
  final ScheduleEditor editor;
  final int cacheMaxDays;

  bool enabled = false;
  final Map<String, String> backup = {};
  bool transitionInProgress = false;
  int transitionEpoch = 0;
  final Map<String, Map<String, RemoteViewCacheEntry>> cache = {};

  int get cacheEntryCount =>
      cache.values.fold(0, (sum, byDate) => sum + byDate.length);

  String get _otherCode => effects.scheduleUserCode() == 'g' ? 'j' : 'g';

  /// 远程视图覆盖的日期：Windows 三列（选中日 ±1 天），安卓仅选中日。
  List<DateTime> get dates => scheduleDatesForView(
        effects.currentDate(),
        desktop: effects.desktopView(),
      );

  void clearCache() => cache.clear();

  /// 备份一天的本地数据（仅首次，避免覆盖已备份的本地快照）并清空当天槽位。
  void backupAndClearDay(String dateKey) {
    if (!backup.containsKey(dateKey)) {
      final localSlots = days[dateKey] ?? ScheduleDayStore.emptyDay();
      backup[dateKey] = json.encode(ScheduleDayStore.encodeDay(localSlots));
    }
    ScheduleDayStore.clearDay(days.ensure(dateKey));
  }

  /// 命中缓存则套用并返回 true；无缓存返回 false。
  bool applyCacheEntryIfPresent(String code, String dateKey) {
    final entry = cache[code]?[dateKey];
    if (entry == null) return false;
    final daySlots = days.ensure(dateKey);
    final merged = mergeScheduleSlots(
      localEntries: ScheduleDayStore.encodeDay(daySlots),
      remoteEntries: entry.entries,
    );
    ScheduleDayStore.applyEntries(daySlots, merged);
    return true;
  }

  /// 写入缓存。只缓存「对方」（code 不等于当前身份）；深拷贝条目；超上限淘汰最旧。
  void storeCacheEntry(
    String code,
    String dateKey,
    List<Map<String, dynamic>> entries,
  ) {
    if (effects.hasSelectedScheduleUser() &&
        code == effects.scheduleUserCode()) {
      return;
    }
    final byDate = cache.putIfAbsent(code, () => {});
    byDate[dateKey] = RemoteViewCacheEntry(
      entries: entries.map((e) => Map<String, dynamic>.from(e)).toList(),
      fetchedAt: DateTime.now(),
    );
    if (cacheMaxDays > 0 && byDate.length > cacheMaxDays) {
      String? oldestKey;
      DateTime? oldestAt;
      byDate.forEach((key, value) {
        if (oldestAt == null || value.fetchedAt.isBefore(oldestAt!)) {
          oldestAt = value.fetchedAt;
          oldestKey = key;
        }
      });
      if (oldestKey != null) byDate.remove(oldestKey);
    }
  }

  void restoreRemoteViewSlots(
    List<String> backupKeys,
    Map<String, List<TimeSlot>> snapshots,
    Set<String> existingKeys,
  ) {
    for (final dk in backupKeys) {
      final snapshot = snapshots[dk];
      if (snapshot != null) {
        days[dk] = editor.copySlots(snapshot);
      } else if (!existingKeys.contains(dk)) {
        days.remove(dk);
      }
    }
    // The local restore has not been persisted. Keep the next close attempt
    // responsible for writing it, while the remote view remains read-only.
    effects.setAllSlotsDirty(true);
    effects.invalidateStatisticsCache();
  }

  /// 切换查看对方日程。打开时显示纯远端数据；关闭时恢复本地数据。
  Future<void> toggleRemoteScheduleView() async {
    if (!_canStartTransition()) return;
    final selectedUserCode = effects.scheduleUserCode();
    final epoch = ++transitionEpoch;
    transitionInProgress = true;
    bool stillValid() =>
        !effects.isDisposed() &&
        transitionInProgress &&
        transitionEpoch == epoch &&
        effects.hasSelectedScheduleUser() &&
        effects.scheduleUserCode() == selectedUserCode &&
        !effects.overwriteInProgress() &&
        !effects.overwriteCleanupInProgress() &&
        !effects.overwriteJournalCleanupPending();

    try {
      final requestRevision = effects.bumpPullRevision();
      if (enabled) {
        // 关闭：按备份过的日期逐一恢复本地数据
        final backupKeys = backup.keys.toList();
        final remoteSlotsBeforeRestore = <String, List<TimeSlot>>{};
        final remoteSlotKeys = <String>{};
        for (final dk in backupKeys) {
          final existing = days[dk];
          if (existing == null) continue;
          remoteSlotKeys.add(dk);
          remoteSlotsBeforeRestore[dk] = editor.copySlots(existing);
        }
        for (final dk in backupKeys) {
          final slots = days[dk] ?? ScheduleDayStore.emptyDay();
          final parsed = parseScheduleContent(backup[dk]);
          ScheduleDayStore.clearDay(slots, clearModifiedAt: true);
          for (final map in parsed.slots) {
            final idx = parseLooseInt(map['i']);
            if (idx == null) continue;
            if (idx < 0 || idx >= slots.length) continue;
            if (map['del'] == true) {
              // 删除墓碑：恢复为删除状态，避免被当成"空 label 的已记录槽"
              slots[idx].isFromCalendar = map['fc'] == true;
              final delTs = parseLooseInt(map['ts']);
              if (delTs != null && delTs > 0) {
                slots[idx].deletedAt =
                    DateTime.fromMillisecondsSinceEpoch(delTs);
              }
              continue;
            }
            final label = map['l']?.toString();
            if (label == null || label.isEmpty) {
              // 与其它加载路径一致：无标签 live 条目按删除意图还原。
              final delTs = parseLooseInt(map['ts']);
              slots[idx].deletedAt = DateTime.fromMillisecondsSinceEpoch(
                (delTs != null && delTs > 0)
                    ? delTs
                    : DateTime.now().millisecondsSinceEpoch,
              );
              if (map['fc'] == true) slots[idx].isFromCalendar = true;
              continue;
            }
            slots[idx].recorded = true;
            slots[idx].label = label;
            slots[idx].categoryId = map['cid']?.toString();
            if (map['c'] != null) {
              final colorVal = parseLooseInt(map['c']);
              if (colorVal != null) {
                slots[idx].color = AppSemanticColors.opaque(Color(colorVal));
              }
            }
            if (map['fc'] == true) slots[idx].isFromCalendar = true;
            if (map['eid'] != null) {
              slots[idx].calendarEventId = map['eid']?.toString();
            }
            final ts = parseLooseInt(map['ts']);
            if (ts != null && ts > 0) {
              slots[idx].modifiedAt = DateTime.fromMillisecondsSinceEpoch(ts);
            }
          }
        }
        if (backupKeys.isNotEmpty) {
          effects.markAllSlotsDirty();
          final saved = await effects.saveForTransition(epoch);
          if (!stillValid() || !saved) {
            restoreRemoteViewSlots(
              backupKeys,
              remoteSlotsBeforeRestore,
              remoteSlotKeys,
            );
            if (!effects.isDisposed()) effects.notify();
            return;
          }
        }
        if (!stillValid()) return;
        backup.clear();
        enabled = false;
      } else {
        // 打开：备份本地，清空日期，拉取纯远端数据
        // 注意顺序很重要：先取消待处理同步 → 保存当前数据 → 再切换视图
        effects.cancelScheduleGiteeTimer();
        effects.cancelGoogleDebounce();
        final saved = await effects.saveForTransition(epoch);
        if (!stillValid() ||
            !saved ||
            effects.initializationFailed() ||
            effects.overwriteJournalCleanupPending()) {
          return;
        }

        final visibleDates = dates;
        for (final d in visibleDates) {
          backupAndClearDay(effects.dateKeyOf(d));
        }
        effects.markAllSlotsDirty();
        if (!stillValid()) return;

        // 提前标记远程视图状态，避免 pullScheduleFromGitee 误保存到本地缓存。
        enabled = true;

        // 先在同步段内套用缓存（若有）并立刻通知，使网格秒显。
        var appliedFromCache = false;
        for (final d in visibleDates) {
          if (applyCacheEntryIfPresent(_otherCode, effects.dateKeyOf(d))) {
            appliedFromCache = true;
          }
        }
        if (appliedFromCache) effects.notify();

        for (final d in visibleDates) {
          if (!stillValid() ||
              effects.initializationFailed() ||
              effects.overwriteJournalCleanupPending()) {
            return;
          }
          await effects.pullScheduleFromGitee(
            userCode: _otherCode,
            date: d,
            requestRevision: requestRevision,
            allowRemoteViewTransition: true,
          );
          if (!stillValid() ||
              effects.initializationFailed() ||
              effects.overwriteJournalCleanupPending()) {
            return;
          }
        }
        // 拉取后不保存到本地持久化——由提前设置的 enabled 保证。
      }
      if (stillValid()) effects.notify();
    } finally {
      if (transitionEpoch == epoch) transitionInProgress = false;
    }
  }

  bool _canStartTransition() {
    if (!effects.isScheduleIdentityReady() ||
        transitionInProgress ||
        effects.overwriteInProgress() ||
        effects.overwriteCleanupInProgress() ||
        effects.overwriteJournalCleanupPending() ||
        effects.identityMutationInProgress()) {
      return false;
    }
    if (!effects.hasSelectedScheduleUser()) {
      effects.addScheduleStatus('请先选择身份');
      return false;
    }
    if (effects.hasScheduleSyncInFlight()) {
      effects.addScheduleStatus('已有日程同步任务，远程视图切换已忽略');
      return false;
    }
    return true;
  }

  /// 远程视图期间切换日期：备份并记录缓存，随后逐日刷新最新。
  void pullRemoteViewSchedules({
    int? requestRevision,
    bool showProgress = true,
  }) {
    final visibleDates = dates;
    for (final d in visibleDates) {
      final dateKey = effects.dateKeyOf(d);
      // 备份必须对所有可见日期无条件执行，否则关闭时无法还原本地数据。
      backupAndClearDay(dateKey);
      applyCacheEntryIfPresent(_otherCode, dateKey);
    }
    effects.markAllSlotsDirty();
    effects.notify();
    // 无论是否命中缓存，都对全部可见日期各刷新一次最新。
    for (final d in visibleDates) {
      unawaited(effects.pullScheduleFromGitee(
        userCode: _otherCode,
        date: d,
        requestRevision: requestRevision,
        allowRemoteViewTransition: true,
        showProgress: showProgress,
      ));
    }
  }
}
