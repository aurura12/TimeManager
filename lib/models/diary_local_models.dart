import 'diary_kind.dart';

class DiaryLocalDraft {
  const DiaryLocalDraft({
    required this.kind,
    required this.date,
    required this.body,
    this.startedAt,
  });

  final DiaryKind kind;
  final DateTime date;
  final String body;
  final DateTime? startedAt;
}

/// 日记编辑器最近一次读取/写入的远端版本基线。
class DiaryRemoteBaseline {
  const DiaryRemoteBaseline({
    this.path,
    this.sha,
    required this.notFound,
  });

  final String? path;
  final String? sha;
  final bool notFound;
}
