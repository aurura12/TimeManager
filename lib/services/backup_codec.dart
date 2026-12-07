import '../utils/schedule_date_key.dart';

// 备份 JSON 的校验原语与上限常量。
//
// 这里只做「形状校验 + 数量上限」：不认识业务含义，也不碰 Provider 状态。
// 解析编排（分类规范化、id 重映射、槽位落表）仍由 TimeProvider 负责，
// 因为那部分依赖它自己的分类状态。

/// 备份格式版本；导入时拒绝比它更新的文件。
const int backupVersion = 2;

/// Upper bounds for user-selected backup files and decoded collections.
/// They are deliberately generous compared with normal exports while
/// preventing malformed input from consuming unbounded memory/CPU.
const int maxBackupStringLength = 4096;
const int maxBackupNestingDepth = 12;
const int maxBackupCollectionEntries = 100000;
const int maxBackupEntityCount = 10000;
const int maxBackupDays = 100000;
const int maxBackupSlotsPerDay = 144;
const int maxBackupTotalSlotEntries = 500000;

List<dynamic> backupList(
  Map<String, dynamic> data,
  String key,
  String path,
) {
  final value = data[key];
  if (value == null) return const <dynamic>[];
  if (value is! List) invalidBackup(path, '必须是数组');
  return value;
}

Map<String, dynamic> backupMap(dynamic value, String path) {
  if (value is! Map) invalidBackup(path, '必须是对象');
  return Map<String, dynamic>.from(value);
}

Never invalidBackup(String path, String message) {
  throw FormatException('备份文件$path$message');
}

void checkBackupCount(int count, int max, String path) {
  if (count > max) invalidBackup(path, '数量超过限制（最多 $max 项）');
}

void validateBackupTree(dynamic value, String path, int depth) {
  if (depth > maxBackupNestingDepth) {
    invalidBackup(path, '嵌套层级超过限制');
  }
  if (value is String) {
    if (value.length > maxBackupStringLength) {
      invalidBackup(path, '字符串长度超过限制');
    }
    return;
  }
  if (value is List) {
    checkBackupCount(value.length, maxBackupCollectionEntries, path);
    for (var i = 0; i < value.length; i++) {
      validateBackupTree(value[i], '$path[$i]', depth + 1);
    }
    return;
  }
  if (value is Map) {
    checkBackupCount(value.length, maxBackupCollectionEntries, path);
    for (final entry in value.entries) {
      if (entry.key is! String) invalidBackup(path, '对象键必须是字符串');
      validateBackupTree(
        entry.value,
        '$path.${entry.key}',
        depth + 1,
      );
    }
  }
}

bool isBackupNumber(dynamic value) {
  if (value is num) return value.toDouble().isFinite;
  if (value is String) {
    final parsed = num.tryParse(value.trim());
    return parsed != null && parsed.toDouble().isFinite;
  }
  return false;
}

bool isBackupWholeNumber(dynamic value) {
  if (value is int) return true;
  if (value is num) {
    return value.toDouble().isFinite && value == value.toInt();
  }
  if (value is String) return int.tryParse(value.trim()) != null;
  return false;
}

int? backupInt(dynamic value) {
  if (!isBackupNumber(value)) return null;
  if (value is num) return value.toInt();
  return num.tryParse((value as String).trim())?.toInt();
}

void validateOptionalString(
  Map<String, dynamic> map,
  String key,
  String path,
) {
  if (!map.containsKey(key) || map[key] == null) return;
  if (map[key] is! String) invalidBackup('$path.$key', '必须是字符串');
}

void validateOptionalNumber(
  Map<String, dynamic> map,
  String key,
  String path,
) {
  if (!map.containsKey(key) || map[key] == null) return;
  if (!isBackupNumber(map[key])) invalidBackup('$path.$key', '必须是数字');
}

void validateOptionalBool(
  Map<String, dynamic> map,
  String key,
  String path,
) {
  if (!map.containsKey(key) || map[key] == null) return;
  if (map[key] is! bool) invalidBackup('$path.$key', '必须是布尔值');
}

void validateOptionalStringList(
  Map<String, dynamic> map,
  String key,
  String path,
) {
  if (!map.containsKey(key) || map[key] == null) return;
  final value = map[key];
  if (value is! List) invalidBackup('$path.$key', '必须是字符串数组');
  checkBackupCount(value.length, maxBackupCollectionEntries, '$path.$key');
  for (var i = 0; i < value.length; i++) {
    if (value[i] is! String) {
      invalidBackup('$path.$key[$i]', '必须是字符串');
    }
  }
}

void validateCategoryMap(Map<String, dynamic> map, String path) {
  validateOptionalString(map, 'id', path);
  validateOptionalString(map, 'name', path);
  validateOptionalNumber(map, 'color', path);
  validateOptionalStringList(map, 'subCategories', path);
  validateOptionalStringList(map, 'hiddenSubCategories', path);
  validateOptionalBool(map, 'archived', path);
  validateOptionalNumber(map, 'updatedAt', path);
}

void validateDeletedRelationMap(Map<String, dynamic> map, String path) {
  for (final key in ['categoryId', 'parentName', 'eventName']) {
    if (map[key] is! String) invalidBackup('$path.$key', '必须是字符串');
  }
  if (map['isParentEvent'] is! bool) {
    invalidBackup('$path.isParentEvent', '必须是布尔值');
  }
  if (!isBackupNumber(map['deletedAt'])) {
    invalidBackup('$path.deletedAt', '必须是数字');
  }
}

void validateTargetMap(Map<String, dynamic> map, String path) {
  for (final key in [
    'id',
    'name',
    'categoryId',
    'period',
    'compareType',
    'targetTime',
    'startTime',
    'endTime',
  ]) {
    validateOptionalString(map, key, path);
  }
  for (final key in [
    'type',
    'color',
    'durationHours',
    'frequencyCount',
    'updatedAt',
  ]) {
    validateOptionalNumber(map, key, path);
  }
}

void validateTemplateMap(Map<String, dynamic> map, String path) {
  validateOptionalString(map, 'id', path);
  validateOptionalString(map, 'name', path);
  validateOptionalNumber(map, 'createdAt', path);
  if (!map.containsKey('slots') || map['slots'] == null) return;
  final rawSlots = map['slots'];
  if (rawSlots is! List) invalidBackup('$path.slots', '必须是数组');
  checkBackupCount(rawSlots.length, maxBackupSlotsPerDay, '$path.slots');
  for (var i = 0; i < rawSlots.length; i++) {
    final slotPath = '$path.slots[$i]';
    final slot = backupMap(rawSlots[i], slotPath);
    validateOptionalNumber(slot, 'i', slotPath);
    validateOptionalString(slot, 'l', slotPath);
    validateOptionalString(slot, 'cid', slotPath);
    validateOptionalNumber(slot, 'c', slotPath);
  }
}

void validateDailySlots(
  Map<String, dynamic> slotsJson,
  String path,
) {
  var totalEntries = 0;
  for (final entry in slotsJson.entries) {
    final dayPath = '$path.${entry.key}';
    validateBackupDateKey(entry.key, dayPath);
    final rawSlots = entry.value;
    if (rawSlots is! List) invalidBackup(dayPath, '必须是数组，不能按空数组导入');
    checkBackupCount(
      rawSlots.length,
      maxBackupSlotsPerDay,
      dayPath,
    );
    totalEntries += rawSlots.length;
    if (totalEntries > maxBackupTotalSlotEntries) {
      invalidBackup(path, '时间块总数量超过限制');
    }
    final indexes = <int>{};
    for (var i = 0; i < rawSlots.length; i++) {
      final slotPath = '$dayPath[$i]';
      final slot = backupMap(rawSlots[i], slotPath);
      if (!slot.containsKey('i') || !isBackupWholeNumber(slot['i'])) {
        invalidBackup('$slotPath.i', '必须是整数');
      }
      final index = backupInt(slot['i']);
      if (index == null || index < 0 || index >= 144) {
        invalidBackup('$slotPath.i', '必须在 0 到 143 之间');
      }
      if (!indexes.add(index)) {
        invalidBackup('$slotPath.i', '同一天内不能重复');
      }
      validateOptionalString(slot, 'l', slotPath);
      validateOptionalString(slot, 'cid', slotPath);
      validateOptionalString(slot, 'eid', slotPath);
      validateOptionalNumber(slot, 'c', slotPath);
      validateOptionalNumber(slot, 'ts', slotPath);
      validateOptionalBool(slot, 'fc', slotPath);
      validateOptionalBool(slot, 'del', slotPath);
    }
  }
}

String validateBackupDateKey(dynamic value, String path) {
  if (value is! String) invalidBackup(path, '日期键必须是字符串');
  final parts = value.split('-');
  if (parts.length != 3) invalidBackup(path, '日期格式无效');
  final year = int.tryParse(parts[0]);
  final month = int.tryParse(parts[1]);
  final day = int.tryParse(parts[2]);
  if (year == null || month == null || day == null) {
    invalidBackup(path, '日期格式无效');
  }
  if (year < 1 || year > 9999 || month < 1 || month > 12) {
    invalidBackup(path, '日期范围无效');
  }
  final date = DateTime(year, month, day);
  if (date.year != year || date.month != month || date.day != day) {
    invalidBackup(path, '日期范围无效');
  }
  return normalizeScheduleDateKey(value);
}

Set<String> parseBackupDateList(
  Map<String, dynamic> data,
  String key,
  String path,
) {
  final raw = backupList(data, key, path);
  checkBackupCount(raw.length, maxBackupCollectionEntries, path);
  final result = <String>{};
  for (var i = 0; i < raw.length; i++) {
    result.add(validateBackupDateKey(raw[i], '$path[$i]'));
  }
  return result;
}

/// 解析备份里的待同步身份归属。
///
/// 旧备份没有这个字段 → 返回空，那些日期恢复后按"归属未知"处理（不参与
/// 后台自动补推，只能手动全量同步）——fail-closed 是有意的，不能猜身份。
Map<String, Set<String>> parseBackupGiteeOwners(Map<String, dynamic> data) {
  const path = '.pendingGiteeSyncOwners';
  final raw = data['pendingGiteeSyncOwners'];
  if (raw == null) return <String, Set<String>>{};
  if (raw is! Map) invalidBackup(path, '必须是对象');
  checkBackupCount(raw.length, maxBackupCollectionEntries, path);
  final result = <String, Set<String>>{};
  raw.forEach((key, value) {
    final dateKey = validateBackupDateKey(key, path);
    final codes = value is List ? value : <Object?>[value];
    final owners = <String>{};
    for (final code in codes) {
      if (code is! String || code.trim().isEmpty) {
        invalidBackup('$path.$dateKey', '身份标识必须是非空字符串');
      }
      owners.add(code);
    }
    if (owners.isNotEmpty) result[dateKey] = owners;
  });
  return result;
}

/// 「临时」是首页的快捷入口分类，**只在本机存在**：不进入同步文档，
/// 避免新设备把本地默认/临时分类推到远端覆盖真实数据。
