import '../utils/schedule_date_key.dart';
import 'schedule_day_merge.dart';

/// 生成日程差异描述的 commit message。
///
/// 对比旧数据（远端上的内容）与新数据，返回人类可读的变更摘要；没有变化时
/// 列出当天全部日程。纯字符串处理，不读本地状态。
String buildScheduleDiffMessage({
  required String userLabel,
  required String dateKey,
  required String? oldContent,
  required List<Map<String, dynamic>> newEntries,
}) {
  // 解析旧数据（兼容新对象格式与旧裸数组格式）
  final oldByIndex = <int, Map<String, dynamic>>{};
  if (oldContent != null && oldContent.isNotEmpty) {
    final old = parseScheduleContent(oldContent);
    for (final map in old.slots) {
      final index = parseLooseInt(map['i']);
      if (index == null) continue;
      oldByIndex[index] = map;
    }
  }

  final newByIndex = <int, Map<String, dynamic>>{};
  for (final entry in newEntries) {
    final index = parseLooseInt(entry['i']);
    if (index == null) continue;
    newByIndex[index] = entry;
  }

  final added = <({String label, int start, int end})>[];
  final deleted = <({String label, int start, int end})>[];
  final modified = <({String label, int start, int end, String oldLabel})>[];

  final addedEntries = <Map<String, dynamic>>[];
  final deletedEntries = <Map<String, dynamic>>[];
  final modifiedEntries = <Map<String, dynamic>>[];
  final modifiedOldLabels = <int, String>{};

  for (final index in newByIndex.keys) {
    final newEntry = newByIndex[index]!;
    if (newEntry['del'] == true) {
      // 墓碑：旧数据有此槽则视为「删除」，旧数据无则忽略（纯清理）
      if (oldByIndex.containsKey(index)) {
        deletedEntries.add(oldByIndex[index]!);
      }
      continue;
    }
    if (!oldByIndex.containsKey(index)) {
      addedEntries.add(newEntry);
    } else {
      final oldLabel = oldByIndex[index]!['l']?.toString() ?? '';
      final newLabel = newEntry['l']?.toString() ?? '';
      if (oldLabel != newLabel) {
        modifiedEntries.add(newEntry);
        modifiedOldLabels[index] = oldLabel;
      }
    }
  }
  for (final index in oldByIndex.keys) {
    if (!newByIndex.containsKey(index)) {
      deletedEntries.add(oldByIndex[index]!);
    }
  }

  added.addAll(_groupConsecutiveSlots(addedEntries));
  deleted.addAll(_groupConsecutiveSlots(deletedEntries));

  // 修改的条目需要单独处理：提取时带上旧标签
  if (modifiedEntries.isNotEmpty) {
    final modifiedSorted = List<Map<String, dynamic>>.from(modifiedEntries)
      ..sort((a, b) =>
          (parseLooseInt(a['i']) ?? 0).compareTo(parseLooseInt(b['i']) ?? 0));
    var start = parseLooseInt(modifiedSorted.first['i']) ?? 0;
    var prevOldLabel = modifiedOldLabels[start] ?? '';
    var prevNewLabel = modifiedSorted.first['l']?.toString() ?? '';
    var prevIndex = start;
    for (var i = 1; i < modifiedSorted.length; i++) {
      final curIndex = parseLooseInt(modifiedSorted[i]['i']) ?? 0;
      final curNewLabel = modifiedSorted[i]['l']?.toString() ?? '';
      final curOldLabel = modifiedOldLabels[curIndex] ?? '';
      // 如果新旧标签对不一致，不能合并
      if (curNewLabel != prevNewLabel ||
          curOldLabel != prevOldLabel ||
          curIndex != prevIndex + 1) {
        modified.add((
          label: prevNewLabel,
          start: start,
          end: prevIndex + 1,
          oldLabel: prevOldLabel,
        ));
        start = curIndex;
        prevNewLabel = curNewLabel;
        prevOldLabel = curOldLabel;
      }
      prevIndex = curIndex;
    }
    modified.add((
      label: prevNewLabel,
      start: start,
      end: prevIndex + 1,
      oldLabel: prevOldLabel,
    ));
  }

  String formatEvent(({String label, int start, int end}) event) {
    final timeStr = event.start == event.end - 1
        ? _slotIndexToTimeString(event.start)
        : '${_slotIndexToTimeString(event.start)}-${_slotIndexToTimeString(event.end)}';
    return '$timeStr ${event.label}';
  }

  String formatModified(
      ({String label, int start, int end, String oldLabel}) event) {
    final timeStr = event.start == event.end - 1
        ? _slotIndexToTimeString(event.start)
        : '${_slotIndexToTimeString(event.start)}-${_slotIndexToTimeString(event.end)}';
    return '$timeStr ${event.oldLabel} → ${event.label}';
  }

  final parts = <String>[];
  const maxDisplay = 3;

  if (added.isNotEmpty) {
    final items = added.take(maxDisplay).map(formatEvent).join(', ');
    final suffix = added.length > maxDisplay ? ' 等${added.length}条' : '';
    parts.add('新增: $items$suffix');
  }
  if (deleted.isNotEmpty) {
    final items = deleted.take(maxDisplay).map(formatEvent).join(', ');
    final suffix = deleted.length > maxDisplay ? ' 等${deleted.length}条' : '';
    parts.add('删除: $items$suffix');
  }
  if (modified.isNotEmpty) {
    final items = modified.take(maxDisplay).map(formatModified).join(', ');
    final suffix = modified.length > maxDisplay ? ' 等${modified.length}条' : '';
    parts.add('修改: $items$suffix');
  }

  if (parts.isEmpty) {
    // 无变化：列出当前所有日程（墓碑不参与展示）
    final allEvents = _groupConsecutiveSlots(
        newEntries.where((e) => e['del'] != true).toList());
    final lines = allEvents.take(5).map(formatEvent).toList();
    final suffix = allEvents.length > 5 ? ' 等${allEvents.length}条' : '';
    return '日程($userLabel): $dateKey\n${lines.join('\n')}$suffix';
  }

  return '日程($userLabel): $dateKey\n${parts.join('\n')}';
}

/// 将 slot 索引转换为 HH:mm 格式时间字符串。
String _slotIndexToTimeString(int index) {
  final hour = index ~/ 6;
  final minute = (index % 6) * 10;
  return '${hour.toString().padLeft(2, '0')}:${minute.toString().padLeft(2, '0')}';
}

/// 将按索引排序的条目分组为连续时间段（同标签相邻 slot 合并为一个事件）。
/// 返回 [{label, startIndex, endIndex}]，endIndex 为该段最后一个 slot 的 index + 1。
List<({String label, int start, int end})> _groupConsecutiveSlots(
  List<Map<String, dynamic>> entries,
) {
  if (entries.isEmpty) return [];
  final sorted = List<Map<String, dynamic>>.from(entries)
    ..sort((a, b) =>
        (parseLooseInt(a['i']) ?? 0).compareTo(parseLooseInt(b['i']) ?? 0));
  final result = <({String label, int start, int end})>[];
  var start = parseLooseInt(sorted.first['i']) ?? 0;
  var prevLabel = sorted.first['l']?.toString() ?? '';
  var prevIndex = start;
  for (var i = 1; i < sorted.length; i++) {
    final curIndex = parseLooseInt(sorted[i]['i']) ?? 0;
    final curLabel = sorted[i]['l']?.toString() ?? '';
    if (curLabel != prevLabel || curIndex != prevIndex + 1) {
      result.add((label: prevLabel, start: start, end: prevIndex + 1));
      start = curIndex;
      prevLabel = curLabel;
    }
    prevIndex = curIndex;
  }
  result.add((label: prevLabel, start: start, end: prevIndex + 1));
  return result;
}
