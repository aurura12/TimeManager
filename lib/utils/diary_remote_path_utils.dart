import 'package:intl/intl.dart';

import '../models/diary_kind.dart';

/// 远程日记路径的日期解析和排序工具。
DateTime? parseDiaryDateFromRemotePath(String path) {
  final separator = path.lastIndexOf('/');
  final fileName = separator >= 0 ? path.substring(separator + 1) : path;
  final match = RegExp(r'(\d{4})年(\d{1,2})月(\d{1,2})日').firstMatch(fileName);
  if (match == null) return null;

  final year = int.tryParse(match.group(1) ?? '');
  final month = int.tryParse(match.group(2) ?? '');
  final day = int.tryParse(match.group(3) ?? '');
  if (year == null || month == null || day == null) return null;

  final date = DateTime(year, month, day);
  if (date.year != year || date.month != month || date.day != day) {
    return null;
  }
  return date;
}

/// 文件名是否属于某个身份在指定日期写的那篇日记。
bool diaryRemotePathMatchesKindAndDate(
  String path,
  DiaryKind kind,
  DateTime date,
) {
  final fileName = path.split('/').last;
  if (!fileName.toLowerCase().endsWith('.md')) return false;
  if (!fileName.startsWith(kind == DiaryKind.g ? 'G' : 'J')) return false;
  return fileName.contains(DateFormat('yyyy年M月d日').format(date));
}

/// 在远端清单里挑出某个身份某一天的日记。
///
/// 同一天有多个文件时只认用户明确选过的 [pinnedPath]；否则不猜，交给调用方
/// 展示「有多篇文件」的提示。这里不读写任何控制器状态，可编辑栏和只读栏共用。
({String? path, bool ambiguous}) resolveDiaryRemotePath({
  required List<String> paths,
  required DiaryKind kind,
  required DateTime date,
  String? pinnedPath,
}) {
  final matched = paths
      .where((path) => diaryRemotePathMatchesKindAndDate(path, kind, date))
      .toList();
  if (matched.isEmpty) return (path: null, ambiguous: false);
  if (pinnedPath != null && matched.contains(pinnedPath)) {
    return (path: pinnedPath, ambiguous: false);
  }
  if (matched.length > 1) return (path: null, ambiguous: true);
  return (path: matched.first, ambiguous: false);
}

/// 按日记日期正序排列，最新日期在后。
int compareDiaryRemoteFilePaths(String a, String b) {
  final aDate = parseDiaryDateFromRemotePath(a);
  final bDate = parseDiaryDateFromRemotePath(b);
  if (aDate != null && bDate != null) {
    final dateOrder = aDate.compareTo(bDate);
    if (dateOrder != 0) return dateOrder;
  } else if (aDate != null) {
    return -1;
  } else if (bDate != null) {
    return 1;
  }

  final aName = a.substring(a.lastIndexOf('/') + 1);
  final bName = b.substring(b.lastIndexOf('/') + 1);
  final nameOrder = aName.compareTo(bName);
  return nameOrder != 0 ? nameOrder : a.compareTo(b);
}
