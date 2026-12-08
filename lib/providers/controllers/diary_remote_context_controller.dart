import 'dart:async';

import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/diary_conflict.dart';
import '../../models/diary_kind.dart';
import '../../models/sync_center_state.dart';
import '../../services/diary_gitee_service.dart';
import '../../services/diary_local_store.dart';
import '../../services/diary_search_service.dart';
import '../../utils/diary_markdown.dart';
import '../controllers/diary_auto_push_scheduler.dart';
import '../controllers/diary_draft_controller.dart';
import '../controllers/diary_remote_index.dart';

/// 当前日记的远端上下文：找路径、拉最新内容、判断冲突、把远端版本落到本地。
///
/// 这段原来是日记页里的 `_refreshCurrentContextFromRemote`，九十多行里同时读
/// 脏标记、基线、编辑器正文，写冲突表和基线，还靠 `mounted` 判断页面还在不在。
/// 收进这里之后，页面只需要在切日/切身份时 [beginRequest]，后续的异步结果
/// 由 [isCurrent] 自然作废。
class DiaryRemoteContextController {
  DiaryRemoteContextController({
    required this.index,
    required this.draft,
    required this.autoPush,
    required this.kind,
    required this.date,
    required VoidCallback onChanged,
  }) : _onChanged = onChanged;

  final DiaryRemoteIndex index;
  final DiaryDraftController draft;
  final DiaryAutoPushScheduler autoPush;

  /// 当前分区与日期由页面持有，这里只按需读取，避免两份状态漂移。
  final DiaryKind Function() kind;
  final DateTime Function() date;

  final VoidCallback _onChanged;

  int _requestId = 0;
  bool _disposed = false;

  /// 按日期记录「远端已更新 + 本地未上传」的冲突，只存内存。
  final Map<String, DiaryConflictEntry> _conflicts = {};

  int get requestId => _requestId;

  Map<String, DiaryConflictEntry> get conflicts => _conflicts;

  /// 切日/切身份时递增，之前发出的异步结果据此作废。
  int beginRequest() => ++_requestId;

  bool isCurrent(int requestId) => !_disposed && requestId == _requestId;

  String contextKey() => contextKeyOf(kind(), date());

  DiaryConflictEntry? conflictFor(DiaryKind k, DateTime d) =>
      _conflicts[contextKeyOf(k, d)];

  DiaryConflictEntry? get currentConflict => _conflicts[contextKey()];

  void removeConflict(String key) {
    if (_conflicts.remove(key) != null) _onChanged();
  }

  /// 「身份+日期」的唯一键，与落盘基线共用同一格式。
  static String contextKeyOf(DiaryKind kind, DateTime date) {
    final d = DateTime(date.year, date.month, date.day);
    final month = d.month.toString().padLeft(2, '0');
    final day = d.day.toString().padLeft(2, '0');
    return '${kind.code}_${d.year}$month$day';
  }

  /// 找当前上下文对应的远端文件；同一天多个文件且用户没选过时返回 null。
  Future<String?> findPath({bool refresh = true}) async {
    var paths = index.paths;
    if (refresh || paths.isEmpty) {
      final fetched = await index.fetchSilently(forceRefresh: refresh);
      if (fetched != null) paths = fetched;
    }
    if (paths.isEmpty) return null;

    final matched = paths
        .where((p) => _matchesKindAndDate(p, kind(), date()))
        .toList();
    if (matched.isEmpty) return null;
    final pinned = index.contextPathOverrides[contextKey()];
    if (pinned != null && matched.contains(pinned)) {
      index.lastContextPathAmbiguous = false;
      return pinned;
    }
    if (matched.length > 1) {
      index.lastContextPathAmbiguous = true;
      return null;
    }
    index.lastContextPathAmbiguous = false;
    return matched.first;
  }

  /// 拉取当前上下文的远端内容并决定是覆盖编辑器还是记一条冲突。
  Future<void> refresh({required bool forcePathRefresh}) async {
    final token = (index.token ?? '').trim();
    if (token.isEmpty) return;
    final requestId = _requestId;
    if (!isCurrent(requestId)) return;

    var remotePath = await findPath(refresh: forcePathRefresh);
    if (!isCurrent(requestId)) return;
    if (remotePath == null && !forcePathRefresh) {
      // 缓存没命中时再强制刷新一次远程列表。
      remotePath = await findPath(refresh: true);
      if (!isCurrent(requestId)) return;
    }
    if (remotePath == null) {
      if (!index.lastContextPathAmbiguous && index.listingAvailable) {
        _setBaseline(path: null, sha: null, notFound: true);
      }
      return;
    }

    // 直接从远端拉取，避免陈旧搜索缓存覆盖新内容
    final result =
        await DiaryGiteeService.pullDiary(token: token, path: remotePath);
    if (!result.success) return;
    if (!isCurrent(requestId)) return;

    final key = contextKey();
    if (autoPush.isDirty) {
      // 本地还有未上传的修改时不能覆盖编辑器；但远端如果已经变了要立刻
      // 记录冲突（带远端正文），否则用户只会在下一次自动上传时才知道。
      // 没有基线（这一天从没成功对过远端）也算需要确认：自动上传那边同样
      // 会判成冲突，页面不给入口就永远处理不掉。
      final baseline = index.baselines[key];
      final remoteMatchesLocal = normalizeDiaryBody(result.content!) ==
          normalizeDiaryBody(draft.body.text);
      final remoteChanged = !remoteMatchesLocal &&
          (baseline == null ||
              baseline.notFound ||
              baseline.path != remotePath ||
              baseline.sha != result.sha);
      if (remoteChanged) {
        index.rememberPathSha(remotePath, result.sha!);
        _conflicts[key] = DiaryConflictEntry(
          kind: kind(),
          date: date(),
          remotePath: remotePath,
        );
        _onChanged();
        autoPush.report(SyncOperationResult.conflict(
          '远端日记已被其他设备更新，本地还有未上传的修改',
          conflictCount: 1,
          pendingUploadCount: 1,
          details: [remotePath],
        ));
        return;
      }
      if (baseline == null) {
        // 正文已经一致，只是从没记过基线：补一条，避免每次打开都重新比对。
        index.rememberPathSha(remotePath, result.sha!);
        _setBaseline(path: remotePath, sha: result.sha, notFound: false);
      }
      return;
    }

    if (_conflicts.remove(key) != null) _onChanged();
    index.rememberPathSha(remotePath, result.sha!);
    _setBaseline(path: remotePath, sha: result.sha, notFound: false);
    final raw = result.content!;

    if (autoPush.isDirty) return;
    draft.replaceBody(
      stripDiaryFrontMatter(raw),
      startedAt: _parseStartedAt(raw) ?? DateTime.now(),
    );
    index.contextPathOverrides[key] = remotePath;
    await draft.saveNow();
    await DiaryLocalStore.clearDraftPending(kind(), date());
    if (!isCurrent(requestId)) return;
    _onChanged();
  }

  /// 把一份远端内容应用到编辑器（采用远端、合并确认后复用）。
  Future<void> applyRemoteVersion({
    required String raw,
    required String path,
    required String sha,
  }) async {
    draft.replaceBody(
      stripDiaryFrontMatter(raw),
      startedAt: _parseStartedAt(raw) ?? DateTime.now(),
    );
    index.rememberPathSha(path, sha);
    _setBaseline(path: path, sha: sha, notFound: false);
    autoPush.setDirty(false);
    _conflicts.remove(contextKey());
    await draft.saveNow();
    await DiaryLocalStore.clearDraftPending(kind(), date());
    // 刷新搜索缓存并落盘，避免重启后读到旧内容。
    await DiarySearchService.updateCache(kind().code, date(), raw);
    _onChanged();
  }

  void _setBaseline({
    required String? path,
    required String? sha,
    required bool notFound,
  }) {
    unawaited(index.saveBaseline(
      key: contextKey(),
      kind: kind(),
      date: date(),
      path: path,
      sha: sha,
      notFound: notFound,
    ));
  }

  /// 从 front matter 的 date 行读起始时间。
  DateTime? _parseStartedAt(String markdown) {
    final match = RegExp(r'^---\n([\s\S]*?)\n---\n?', multiLine: false)
        .firstMatch(markdown);
    if (match == null) return null;
    final frontMatter = match.group(1) ?? '';
    final dateLine = RegExp(r'^date:\s*(.+)$', multiLine: true)
        .firstMatch(frontMatter)
        ?.group(1)
        ?.trim();
    if (dateLine == null || dateLine.isEmpty) return null;
    try {
      return DateFormat('yyyy-MM-dd HH:mm:ss').parseStrict(dateLine);
    } catch (_) {
      return DateTime.tryParse(dateLine);
    }
  }

  bool _matchesKindAndDate(String path, DiaryKind k, DateTime d) {
    final fileName = path.split('/').last;
    if (!fileName.toLowerCase().endsWith('.md')) return false;
    if (!fileName.startsWith(k == DiaryKind.g ? 'G' : 'J')) return false;
    return fileName.contains(DateFormat('yyyy年M月d日').format(d));
  }

  void dispose() {
    _disposed = true;
  }
}
