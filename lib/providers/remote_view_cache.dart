import '../services/schedule_day_merge.dart';
import '../services/schedule_day_store.dart';
import '../services/schedule_editor.dart';

/// 远程视图缓存条目：只存校验过的远端原始 entries，不做过期判定。
class RemoteViewCacheEntry {
  const RemoteViewCacheEntry({
    required this.entries,
    required this.fetchedAt,
  });

  final List<Map<String, dynamic>> entries;
  final DateTime fetchedAt;
}

/// 远程视图缓存需要的两个身份判定。
class RemoteViewCacheEffects {
  const RemoteViewCacheEffects({
    required this.hasSelectedScheduleUser,
    required this.scheduleUserCode,
  });

  final bool Function() hasSelectedScheduleUser;
  final String Function() scheduleUserCode;
}

/// 对方日程的内存缓存：按身份 + 日期存远端 entries，超上限淘汰最旧。
///
/// 只做「读缓存 / 写缓存 / 清空」三件事，切换事务与本地备份不在这里。
class RemoteViewCache {
  RemoteViewCache({
    required this.effects,
    required this.days,
    required this.editor,
    required this.cacheMaxDays,
  });

  final RemoteViewCacheEffects effects;
  final ScheduleDayStore days;
  final ScheduleEditor editor;
  final int cacheMaxDays;

  final Map<String, Map<String, RemoteViewCacheEntry>> cache = {};

  int get cacheEntryCount =>
      cache.values.fold(0, (sum, byDate) => sum + byDate.length);

  void clear() => cache.clear();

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
  void store(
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
}