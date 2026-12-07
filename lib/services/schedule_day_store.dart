import 'package:material_ui/material_ui.dart';

import '../models/time_slot.dart';
import '../theme/app_semantic_colors.dart';
import '../utils/schedule_date_key.dart';

/// 每日时间块的存储。
///
/// 负责「一天有 144 个槽位」这件事：怎么生成、怎么从 JSON 读写、存在哪个
/// 日期键下。调用方通过它访问槽位，不再自己拼 map 或逐字段解析——
/// 之前远端合并、备份导入、本地载入各有一份写入规则，容易互相漏字段。
///
/// 这里只做数据与编解码，脏标记、同步标记、落盘时机仍由 TimeProvider 决定。
class ScheduleDayStore {
  final Map<String, List<TimeSlot>> _days = {};

  /// 生成一天 144 个空白槽位。
  static List<TimeSlot> emptyDay() {
    return List.generate(144, (index) {
      final hour = index ~/ 6;
      final minute10 = index % 6;
      return TimeSlot(hour: hour, minute10: minute10, recorded: false);
    });
  }

  int get length => _days.length;
  bool get isEmpty => _days.isEmpty;
  Iterable<String> get dateKeys => _days.keys;
  Iterable<List<TimeSlot>> get days => _days.values;
  Iterable<MapEntry<String, List<TimeSlot>>> get entries => _days.entries;

  List<TimeSlot>? operator [](String dateKey) => _days[dateKey];

  void operator []=(String dateKey, List<TimeSlot> slots) {
    _days[dateKey] = slots;
  }

  List<TimeSlot>? remove(String dateKey) => _days.remove(dateKey);
  void clear() => _days.clear();
  bool containsKey(String dateKey) => _days.containsKey(dateKey);

  void forEach(void Function(String dateKey, List<TimeSlot> slots) action) {
    _days.forEach(action);
  }

  /// 整体换掉所有日期（身份切换、远端覆盖、备份恢复）。
  void replaceAll(Map<String, List<TimeSlot>> next) {
    _days
      ..clear()
      ..addAll(next);
  }

  /// 取某天的槽位，没有就生成一张空表并放入存储。
  List<TimeSlot> ensure(String dateKey) => _days.putIfAbsent(dateKey, emptyDay);

  /// 把所有有内容的日期编码成同步载荷（空日期不出现）。
  ///
  /// 传 [onlyDates] 时只处理这些日期——后台轮询只看可见日期，没必要序列化
  /// 整份历史。日期键会先规范化，旧格式（不补零）也会归到同一键下。
  Map<String, List<Map<String, dynamic>>> encodedDays({
    Set<String>? onlyDates,
  }) {
    final result = <String, List<Map<String, dynamic>>>{};
    for (final entry in _days.entries) {
      final dateKey = normalizeScheduleDateKey(entry.key);
      if (onlyDates != null && !onlyDates.contains(dateKey)) continue;
      final serialized = encodeDay(entry.value);
      if (serialized.isNotEmpty) result[dateKey] = serialized;
    }
    return result;
  }

  /// 分类改名后同步更新槽位标签，返回改动过的日期集合。
  ///
  /// 只改属于该分类、且标签命中改名映射的槽位；修改时间 +1ms 表示「本机见过
  /// 的版本」，未拉取到的远端新编辑仍然凭更大的 ts 胜出。
  Set<String> renameCategoryLabels(
    String categoryId,
    Map<String, String> renames,
  ) {
    final changedDates = <String>{};
    if (renames.isEmpty) return changedDates;
    for (final entry in _days.entries) {
      var changed = false;
      for (final slot in entry.value) {
        final newLabel = renames[slot.label];
        if (slot.categoryId == categoryId && newLabel != null) {
          slot.label = newLabel;
          final previous = slot.modifiedAt?.millisecondsSinceEpoch ?? 0;
          slot.modifiedAt = DateTime.fromMillisecondsSinceEpoch(previous + 1);
          changed = true;
        }
      }
      if (changed) changedDates.add(entry.key);
    }
    return changedDates;
  }

  /// 把每一格的分类引用按 [resolve] 重映射；返回是否真的改过。
  ///
  /// 分类 id 迁移、合并后的引用修复都走这里，避免调用方直接遍历裸 map。
  bool remapCategoryIds(String? Function(String? current) resolve) {
    var changed = false;
    for (final daySlots in _days.values) {
      for (final slot in daySlots) {
        final mapped = resolve(slot.categoryId);
        if (mapped != slot.categoryId) {
          slot.categoryId = mapped;
          changed = true;
        }
      }
    }
    return changed;
  }

  /// 最早一条有内容的记录所在日期。
  DateTime? earliestRecordedDay() => earliestRecordedDayIn(_days);

  /// [earliestRecordedDay] 的纯函数版本，供仍以 map 传入的旧调用点使用。
  static DateTime? earliestRecordedDayIn(
    Map<String, List<TimeSlot>> days,
  ) {
    DateTime? earliest;
    for (final entry in days.entries) {
      var hasRecord = false;
      for (final slot in entry.value) {
        if (slot.recorded && slot.label != null) {
          hasRecord = true;
          break;
        }
      }
      if (!hasRecord) continue;
      final day = _dayFromDateKey(entry.key);
      if (day == null) continue;
      if (earliest == null || day.isBefore(earliest)) earliest = day;
    }
    return earliest;
  }

  /// 解析 yyyy-M-d / yyyy-MM-dd 形式的日期键，坏键返回 null。
  static DateTime? _dayFromDateKey(String key) {
    final parts = normalizeScheduleDateKey(key).split('-');
    if (parts.length != 3) return null;
    final year = int.tryParse(parts[0]);
    final month = int.tryParse(parts[1]);
    final day = int.tryParse(parts[2]);
    if (year == null || month == null || day == null) return null;
    return DateTime(year, month, day);
  }

  /// 编码一天的记录。
  ///
  /// 删除墓碑要跟着传播；无内容的「已记录」槽绝不能作为 live entry 写出
  /// （避免 l:null 空标签再次传播），按删除意图写墓碑。
  static List<Map<String, dynamic>> encodeDay(
    List<TimeSlot> slotList, {
    bool excludeCalendar = false,
  }) {
    final recorded = <Map<String, dynamic>>[];
    for (var index = 0; index < slotList.length; index++) {
      final slot = slotList[index];
      if (slot.deletedAt != null) {
        final entry = <String, dynamic>{
          'i': index,
          'del': true,
          'ts': slot.deletedAt!.millisecondsSinceEpoch,
        };
        if (slot.isFromCalendar) entry['fc'] = true;
        recorded.add(entry);
        continue;
      }
      if (!slot.recorded) continue;
      if (excludeCalendar && slot.isFromCalendar) continue;
      final label = slot.label;
      if (label == null || label.isEmpty) {
        // 序列化保持无副作用，不就地改动内存中的槽位状态。
        final tomb = <String, dynamic>{
          'i': index,
          'del': true,
          'ts': slot.modifiedAt?.millisecondsSinceEpoch ??
              DateTime.now().millisecondsSinceEpoch,
        };
        if (slot.isFromCalendar) tomb['fc'] = true;
        recorded.add(tomb);
        continue;
      }
      final entry = <String, dynamic>{
        'i': index,
        'l': label,
        'c': slot.color?.toARGB32(),
      };
      if (slot.modifiedAt != null) {
        entry['ts'] = slot.modifiedAt!.millisecondsSinceEpoch;
      }
      if (slot.categoryId != null && slot.categoryId!.isNotEmpty) {
        entry['cid'] = slot.categoryId;
      }
      if (slot.isFromCalendar) entry['fc'] = true;
      if (slot.calendarEventId != null) {
        entry['eid'] = slot.calendarEventId;
      }
      recorded.add(entry);
    }
    return recorded;
  }

  /// 解析每日时间块 JSON 并写入自己。
  ///
  /// 返回发生过「坏数据迁移」的日期集合，详见 [decodeInto]。
  Set<String> loadDays(
    Map<String, dynamic> slotsJson, {
    void Function(String message, Object error, StackTrace stack)? onError,
  }) =>
      decodeInto(_days, slotsJson, strict: false, onError: onError);

  /// 解析每日时间块 JSON 并写入 [target]。
  ///
  /// 返回发生过「坏数据迁移」的日期集合：历史上被旧版 APK 写成空标签
  /// live 条目（`l:null`/空串）的记录会被还原为删除状态，保证再次导出时
  /// 产出 `del:true` 墓碑。调用方据此把这些日期标脏重写。
  ///
  /// 逐天解析：单天数据损坏只跳过该天，不影响其余日期。否则一次异常会让
  /// 其后的所有日期都无法载入内存，下一次保存即把它们从磁盘抹掉。
  static Set<String> decodeInto(
    Map<String, List<TimeSlot>> target,
    Map<String, dynamic> slotsJson, {
    bool strict = false,
    void Function(String message, Object error, StackTrace stack)? onError,
  }) {
    final migratedDates = <String>{};
    for (final entry in slotsJson.entries) {
      final rawKey = entry.key;
      final value = entry.value;
      try {
        final dateKey = normalizeScheduleDateKey(rawKey);
        // 若同一日期同时存在旧格式和新格式 key，合并两份数据（不丢失任一槽位）
        final existing = target[dateKey];
        final daySlots = existing ?? emptyDay();
        for (final item in value is List ? value : const <dynamic>[]) {
          if (item is! Map) continue;
          final map = Map<String, dynamic>.from(item);
          final index = parseLooseInt(map['i']);
          if (index == null) continue;
          if (index < 0 || index >= daySlots.length) continue;
          if (map['del'] == true) {
            // 删除墓碑：槽位保持清空，仅恢复删除时间
            daySlots[index].isFromCalendar = map['fc'] == true;
            final delTs = parseLooseInt(map['ts']);
            if (delTs != null && delTs > 0) {
              daySlots[index].deletedAt =
                  DateTime.fromMillisecondsSinceEpoch(delTs);
            }
            continue;
          }
          final label = map['l']?.toString();
          if (label == null || label.isEmpty) {
            // 历史坏数据迁移：无标签的 live 条目本质是"删除意图"（旧版 APK
            // 无法识别 del:true 墓碑、将其误写成空标签存活条目所致）。
            daySlots[index].recorded = false;
            daySlots[index].categoryId = null;
            daySlots[index].color = null;
            daySlots[index].calendarEventId = null;
            if (map['fc'] == true) daySlots[index].isFromCalendar = true;
            final ts = parseLooseInt(map['ts']);
            final delMs = (ts != null && ts > 0)
                ? ts
                : DateTime.now().millisecondsSinceEpoch;
            daySlots[index].deletedAt =
                DateTime.fromMillisecondsSinceEpoch(delMs);
            migratedDates.add(dateKey);
            continue;
          }
          daySlots[index].recorded = true;
          daySlots[index].label = label;
          daySlots[index].categoryId = map['cid']?.toString();
          if (map['c'] != null) {
            final colorValue = parseLooseInt(map['c']);
            if (colorValue != null) {
              daySlots[index].color =
                  AppSemanticColors.opaque(Color(colorValue));
            }
          }
          if (map['fc'] == true) daySlots[index].isFromCalendar = true;
          if (map['eid'] != null) {
            daySlots[index].calendarEventId = map['eid']?.toString();
          }
          final modifiedTs = parseLooseInt(map['ts']);
          if (modifiedTs != null && modifiedTs > 0) {
            daySlots[index].modifiedAt =
                DateTime.fromMillisecondsSinceEpoch(modifiedTs);
          }
        }
        target[dateKey] = daySlots;
      } catch (e, stackTrace) {
        if (strict) {
          if (e is FormatException) rethrow;
          throw FormatException('备份文件$rawKey时间块内容无效');
        }
        onError?.call('加载时间块数据出错（$rawKey）', e, stackTrace);
      }
    }
    return migratedDates;
  }

  /// 用一组同步条目整体替换一天的内容（先清空再逐条写入）。
  ///
  /// 与 [loadDays] 的区别：这里不保留原有槽位，用于「远端内容覆盖本地」和
  /// 「合并结果落表」；空标签的 live 条目按删除意图处理，绝不落成
  /// 「已记录但无内容」的槽位。
  static void applyEntries(
    List<TimeSlot> slots,
    List<Map<String, dynamic>> entries,
  ) {
    for (final slot in slots) {
      slot.recorded = false;
      slot.label = null;
      slot.categoryId = null;
      slot.color = null;
      slot.isFromCalendar = false;
      slot.calendarEventId = null;
      slot.modifiedAt = null;
      slot.deletedAt = null;
    }
    for (final entry in entries) {
      final index = parseLooseInt(entry['i']);
      if (index == null || index < 0 || index >= slots.length) continue;
      final slot = slots[index];
      if (entry['del'] == true) {
        // 删除墓碑：槽位保持清空，仅记录删除时间
        slot.isFromCalendar = entry['fc'] == true;
        final delTs = parseLooseInt(entry['ts']);
        if (delTs != null && delTs > 0) {
          slot.deletedAt = DateTime.fromMillisecondsSinceEpoch(delTs);
        }
        continue;
      }
      final label = entry['l']?.toString();
      if (label == null || label.isEmpty) {
        // 深度防御：无标签的 live 条目按删除意图处理。
        final ts = parseLooseInt(entry['ts']);
        final delMs =
            (ts != null && ts > 0) ? ts : DateTime.now().millisecondsSinceEpoch;
        slot.deletedAt = DateTime.fromMillisecondsSinceEpoch(delMs);
        if (entry['fc'] == true) slot.isFromCalendar = true;
        continue;
      }
      slot.recorded = true;
      slot.label = label;
      slot.categoryId = entry['cid']?.toString();
      final colorValue = parseLooseInt(entry['c']);
      if (colorValue != null) {
        slot.color = AppSemanticColors.opaque(Color(colorValue));
      }
      if (entry['fc'] == true) slot.isFromCalendar = true;
      if (entry['eid'] != null) {
        slot.calendarEventId = entry['eid']?.toString();
      }
      final ts = parseLooseInt(entry['ts']);
      if (ts != null && ts > 0) {
        slot.modifiedAt = DateTime.fromMillisecondsSinceEpoch(ts);
      }
    }
  }

  /// 清空一天的所有槽位（不写墓碑、不改记录时间之外的时间戳）。
  static void clearDay(List<TimeSlot> slots, {bool clearModifiedAt = false}) {
    for (final slot in slots) {
      slot.recorded = false;
      slot.label = null;
      slot.categoryId = null;
      slot.color = null;
      slot.isFromCalendar = false;
      slot.calendarEventId = null;
      slot.deletedAt = null;
      if (clearModifiedAt) slot.modifiedAt = null;
    }
  }
}
