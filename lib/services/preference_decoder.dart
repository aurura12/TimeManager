import 'dart:convert';

import 'package:flutter/foundation.dart' show debugPrint;

import '../models/category.dart';
import '../models/deleted_event_relation.dart';
import '../models/schedule_template.dart';
import '../models/target.dart';
import '../utils/schedule_date_key.dart';

/// 加载本地偏好时的错误回调，保持与 Provider 原有诊断口径一致。
typedef PreferenceDecodeError = void Function(
  String message,
  Object error,
  StackTrace stackTrace,
);

class DecodedCategories {
  const DecodedCategories({
    required this.categories,
    required this.needsMigration,
  });

  final List<Category> categories;

  /// 有旧数据缺少 updatedAt，已在内存里补齐，下一次保存需要落盘。
  final bool needsMigration;
}

class DecodedTargets {
  const DecodedTargets({
    required this.targets,
    required this.needsMigration,
    required this.shouldReplace,
  });

  final List<Target> targets;
  final bool needsMigration;

  /// false 表示本次读取不能替换内存目标（全部条目解析失败时保留原值）。
  final bool shouldReplace;
}

/// 把本地偏好里的 JSON 字符串解码成领域对象。
///
/// 只做解析、迁移标记与错误上报，不接触 Provider 状态；加载失败时的取舍
/// （清空 / 保留原值 / 跳过单条）在这里固定下来，Provider 只负责赋值。
abstract final class PreferenceDecoder {
  static DecodedCategories categories(
    List<String>? raw, {
    required int nowMs,
    required PreferenceDecodeError onError,
  }) {
    if (raw == null || raw.isEmpty) {
      return const DecodedCategories(categories: [], needsMigration: false);
    }
    final parsed = <Category>[];
    var needsMigration = false;
    for (final str in raw) {
      try {
        var category =
            Category.fromJson(json.decode(str) as Map<String, dynamic>);
        // 旧数据没有时间戳：统一迁移为当前时间，避免首次同步两端同为 0 覆盖。
        if (category.updatedAt <= 0) {
          category = category.copyWith(updatedAt: nowMs);
          needsMigration = true;
        }
        parsed.add(category);
      } catch (error, stackTrace) {
        debugPrint('加载分类数据出错: $error');
        onError('加载分类数据出错', error, stackTrace);
      }
    }
    if (parsed.isEmpty) {
      // 全部条目都无法解析：回退为空列表，避免注入默认分类被同步推到远端。
      // 原始字符串仍留在磁盘上，必要时可人工恢复。
      onError(
        '分类数据全部解析失败，已回退为空列表（共 ${raw.length} 条）',
        StateError('categories 全部解析失败'),
        StackTrace.current,
      );
      return const DecodedCategories(categories: [], needsMigration: false);
    }
    return DecodedCategories(
      categories: parsed,
      needsMigration: needsMigration,
    );
  }

  /// 删除墓碑：id → 删除时间戳。
  static Map<String, int> deletedTimestamps(
    String? raw, {
    required String label,
    required PreferenceDecodeError onError,
  }) {
    final result = <String, int>{};
    if (raw == null) return result;
    try {
      final decoded = json.decode(raw);
      if (decoded is Map) {
        decoded.forEach((key, value) {
          final timestamp =
              value is num ? value.toInt() : int.tryParse(value.toString());
          if (key is String && timestamp != null && timestamp > 0) {
            result[key] = timestamp;
          }
        });
      }
    } catch (error, stackTrace) {
      onError('加载$label删除记录出错', error, stackTrace);
    }
    return result;
  }

  static List<DeletedEventRelation> deletedRelations(
    List<String>? raw, {
    required PreferenceDecodeError onError,
  }) {
    final result = <DeletedEventRelation>[];
    if (raw == null) return result;
    for (final encoded in raw) {
      try {
        final decoded = json.decode(encoded);
        if (decoded is Map) {
          result.add(
            DeletedEventRelation.fromJson(
              Map<String, dynamic>.from(decoded),
            ),
          );
        }
      } catch (error, stackTrace) {
        debugPrint('加载已删除事件关系出错: $error');
        onError('加载已删除事件关系出错', error, stackTrace);
      }
    }
    return result;
  }

  static DecodedTargets targets(
    List<String>? raw, {
    required int nowMs,
    required PreferenceDecodeError onError,
  }) {
    if (raw == null) {
      return const DecodedTargets(
        targets: [],
        needsMigration: false,
        shouldReplace: false,
      );
    }
    final parsed = <Target>[];
    var needsMigration = false;
    for (final str in raw) {
      try {
        var target = Target.fromJson(json.decode(str));
        if (target.updatedAt <= 0) {
          target = target.copyWith(updatedAt: nowMs);
          needsMigration = true;
        }
        parsed.add(target);
      } catch (error, stackTrace) {
        debugPrint('加载目标数据出错: $error');
        onError('加载目标数据出错', error, stackTrace);
      }
    }
    if (parsed.isNotEmpty || raw.isEmpty) {
      return DecodedTargets(
        targets: parsed,
        needsMigration: needsMigration,
        shouldReplace: true,
      );
    }
    // 全部条目都无法解析：保留内存中已加载的目标，绝不清空。
    onError(
      '目标数据全部解析失败，已保留原有目标（共 ${raw.length} 条）',
      StateError('targets 全部解析失败'),
      StackTrace.current,
    );
    return const DecodedTargets(
      targets: [],
      needsMigration: false,
      shouldReplace: false,
    );
  }

  /// 时间块顶层 JSON；解析失败返回 null，调用方不得清空现有日期。
  static Map<String, dynamic>? slots(
    String? raw, {
    required PreferenceDecodeError onError,
  }) {
    if (raw == null) return null;
    try {
      final decoded = json.decode(raw);
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
      onError(
        '加载时间块数据出错：顶层结构不是 Map（${decoded.runtimeType}）',
        StateError('daily_slots 顶层结构异常'),
        StackTrace.current,
      );
    } catch (error, stackTrace) {
      debugPrint('加载时间块数据出错: $error');
      onError('加载时间块数据出错', error, stackTrace);
    }
    return null;
  }

  /// 模板列表；null 表示顶层结构异常，调用方保留原模板。
  static List<ScheduleTemplate>? templates(
    String? raw, {
    required PreferenceDecodeError onError,
  }) {
    if (raw == null) return null;
    try {
      final decoded = json.decode(raw);
      if (decoded is! List) return null;
      final templates = <ScheduleTemplate>[];
      for (final entry in decoded) {
        if (entry is! Map) continue;
        try {
          templates.add(
            ScheduleTemplate.fromJson(Map<String, dynamic>.from(entry)),
          );
        } catch (error, stackTrace) {
          debugPrint('加载模板数据出错（已跳过单条）: $error');
          onError('加载模板数据出错', error, stackTrace);
        }
      }
      return templates;
    } catch (error, stackTrace) {
      debugPrint('加载模板数据出错: $error');
      onError('加载模板数据出错', error, stackTrace);
      return null;
    }
  }

  /// 已忽略的 Google 日历导入：日期键 → 事件 id 集合。
  static Map<String, Set<String>>? ignoredCalendarImports(
    String? raw, {
    required PreferenceDecodeError onError,
  }) {
    if (raw == null) return null;
    try {
      final decoded = json.decode(raw) as Map<String, dynamic>;
      final result = <String, Set<String>>{};
      decoded.forEach((dateKey, value) {
        final normalized = normalizeScheduleDateKey(dateKey);
        final set = result[normalized] ?? <String>{};
        set.addAll((value as List<dynamic>).cast<String>());
        result[normalized] = set;
      });
      return result;
    } catch (error, stackTrace) {
      debugPrint('加载忽略日历列表出错: $error');
      onError('加载忽略日历列表出错', error, stackTrace);
      return null;
    }
  }

  /// 待同步日期的身份归属；解析失败按「归属未知」处理，不抛错。
  static Map<String, Set<String>> pendingOwners(
    String? raw, {
    required Set<String> pendingDates,
  }) {
    final result = <String, Set<String>>{};
    if (raw == null || raw.trim().isEmpty) return result;
    try {
      final decoded = json.decode(raw);
      if (decoded is Map) {
        decoded.forEach((key, value) {
          final dateKey = normalizeScheduleDateKey(key.toString());
          // 只认仍在待同步队列里的日期；解析不出来的按「归属未知」处理。
          if (!pendingDates.contains(dateKey)) return;
          // 兼容两种编码：单个字符串，或身份集合。
          final codes = value is List
              ? value.map((item) => item?.toString() ?? '')
              : <String>[if (value != null) value.toString()];
          final owners = codes.where((code) => code.isNotEmpty).toSet();
          if (owners.isEmpty) return;
          result[dateKey] = owners;
        });
      }
    } catch (error) {
      debugPrint('待同步队列身份归属解析失败（按未知处理）: $error');
    }
    return result;
  }

  /// 分类展开状态；null 表示解析失败，调用方保留原值。
  static Map<String, bool>? categoryExpandStates(
    String? raw, {
    required PreferenceDecodeError onError,
  }) {
    if (raw == null) return null;
    try {
      final decoded = json.decode(raw) as Map<String, dynamic>;
      return decoded.map((key, value) => MapEntry(key, value as bool));
    } catch (error, stackTrace) {
      debugPrint('加载分类展开状态出错: $error');
      onError('加载分类展开状态出错', error, stackTrace);
      return null;
    }
  }
}
