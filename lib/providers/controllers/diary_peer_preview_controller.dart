import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../models/diary_kind.dart';
import '../../models/diary_remote_results.dart';
import '../../utils/diary_markdown.dart';
import '../../utils/diary_remote_path_utils.dart';

/// 只读栏当前展示的内容来源。
enum DiaryPeerPreviewStatus {
  idle,
  loading,

  /// 拿到的云端最新正文。
  remote,

  /// 本机有还没上传的修改，直接展示本机版本。
  localPending,

  /// 云端暂时用不了，退回本机已有内容。
  localOnly,

  /// 确认这一天没有可显示的正文。
  empty,

  /// 同一天匹配到多篇文件，无法自动挑一篇。
  ambiguous,

  /// 没有可展示的内容，可以重试。
  unavailable,
}

@immutable
class DiaryPeerPreviewSnapshot {
  const DiaryPeerPreviewSnapshot._({
    required this.status,
    this.body = '',
    this.message,
    this.canRetry = false,
  });

  static const idle = DiaryPeerPreviewSnapshot._(
    status: DiaryPeerPreviewStatus.idle,
  );
  static const loading = DiaryPeerPreviewSnapshot._(
    status: DiaryPeerPreviewStatus.loading,
  );

  final DiaryPeerPreviewStatus status;
  final String body;

  /// 来源说明或空/错误态的提示文案。
  final String? message;
  final bool canRetry;

  bool get hasContent =>
      body.trim().isNotEmpty &&
      (status == DiaryPeerPreviewStatus.remote ||
          status == DiaryPeerPreviewStatus.localPending ||
          status == DiaryPeerPreviewStatus.localOnly);
}

/// 只读栏的数据读取器：只产出展示快照，不写草稿、基线、待上传标记或冲突。
///
/// 依赖都收窄成回调：读本地草稿与待上传标记、读远端清单、拉单篇正文。页面负责
/// 把现有存储和远端索引接进来；这里不关心它们的具体实现，也不会触发上传。
class DiaryPeerPreviewController extends ChangeNotifier {
  DiaryPeerPreviewController({
    required Future<String?> Function() loadToken,
    required Future<String?> Function(DiaryKind kind, DateTime date) loadDraft,
    required Future<bool> Function(DiaryKind kind, DateTime date) isPending,
    required Future<List<String>?> Function({required bool forceRefresh})
        loadPaths,
    required Future<DiaryGiteePullResult> Function(String path) pull,
    required String? Function(DiaryKind kind, DateTime date) pinnedPath,
  })  : _loadToken = loadToken,
        _loadDraft = loadDraft,
        _isPending = isPending,
        _loadPaths = loadPaths,
        _pull = pull,
        _pinnedPath = pinnedPath;

  final Future<String?> Function() _loadToken;
  final Future<String?> Function(DiaryKind kind, DateTime date) _loadDraft;
  final Future<bool> Function(DiaryKind kind, DateTime date) _isPending;
  final Future<List<String>?> Function({required bool forceRefresh}) _loadPaths;
  final Future<DiaryGiteePullResult> Function(String path) _pull;
  final String? Function(DiaryKind kind, DateTime date) _pinnedPath;

  DiaryPeerPreviewSnapshot _snapshot = DiaryPeerPreviewSnapshot.idle;
  DiaryPeerPreviewSnapshot get snapshot => _snapshot;

  DiaryKind? _kind;
  DateTime? _date;
  int _requestId = 0;
  bool _disposed = false;

  /// 开始看某个身份某一天的日记；目标没变且已有内容时不重复拉取。
  void show(DiaryKind kind, DateTime date) {
    final day = DateTime(date.year, date.month, date.day);
    if (_kind == kind &&
        _date == day &&
        _snapshot.status != DiaryPeerPreviewStatus.idle) {
      return;
    }
    _kind = kind;
    _date = day;
    _startLoad();
  }

  /// 用户点「刷新 / 重试」：不管缓存，重新对一次云端。
  void refresh() {
    if (_kind == null || _date == null) return;
    _startLoad(forceRefresh: true);
  }

  /// 关掉并排时调用：在途结果作废，清空展示内容。
  void hide() {
    _requestId++;
    _kind = null;
    _date = null;
    _emit(DiaryPeerPreviewSnapshot.idle);
  }

  void _startLoad({bool forceRefresh = false}) {
    final kind = _kind;
    final date = _date;
    if (kind == null || date == null) return;
    final requestId = ++_requestId;
    // 调用方不等待结果，这里自己吞掉异常并保留失败态；已经切走或关掉的旧请求
    // 出了错也不能再改写当前画面。
    _load(requestId, kind, date, forceRefresh: forceRefresh).catchError((_) {
      if (!_disposed && requestId == _requestId) {
        _emit(const DiaryPeerPreviewSnapshot._(
          status: DiaryPeerPreviewStatus.unavailable,
          message: '读取这篇日记时出了点问题，请重试',
          canRetry: true,
        ));
      }
    });
  }

  Future<void> _load(
    int requestId,
    DiaryKind kind,
    DateTime date, {
    required bool forceRefresh,
  }) async {
    bool stale() => _disposed || requestId != _requestId;
    _emit(DiaryPeerPreviewSnapshot.loading);

    final token = (await _loadToken())?.trim() ?? '';
    if (stale()) return;
    final pending = await _isPending(kind, date);
    if (stale()) return;
    final local = await _loadDraft(kind, date);
    if (stale()) return;
    final hasLocal = local != null && local.trim().isNotEmpty;

    // 本机还没上传的版本优先：那才是这台设备刚写下的内容，不能被旧的云端版盖住。
    if (pending) {
      _emit(DiaryPeerPreviewSnapshot._(
        status: DiaryPeerPreviewStatus.localPending,
        body: local ?? '',
        message: '本机有未上传的修改',
        canRetry: token.isNotEmpty,
      ));
      return;
    }

    if (token.isEmpty) {
      _emitLocalOrEmpty(
        hasLocal: hasLocal,
        local: local,
        note: '未连接云端，显示本机内容',
        emptyMessage: '未连接云端，本机也没有这一天的日记',
      );
      return;
    }

    var paths = await _loadPaths(forceRefresh: forceRefresh);
    if (stale()) return;
    if (paths == null) {
      _emitLocalOrEmpty(
        hasLocal: hasLocal,
        local: local,
        note: '网络不可用，显示本机内容',
        emptyMessage: '云端日记暂时读不到，请重试',
        canRetryEmpty: true,
      );
      return;
    }

    var resolved = resolveDiaryRemotePath(
      paths: paths,
      kind: kind,
      date: date,
      pinnedPath: _pinnedPath(kind, date),
    );
    if (resolved.path == null && !resolved.ambiguous && !forceRefresh) {
      // 缓存清单可能刚好还没收录新日记，再看一次最新清单；只多试这一次。
      paths = await _loadPaths(forceRefresh: true);
      if (stale()) return;
      if (paths != null) {
        resolved = resolveDiaryRemotePath(
          paths: paths,
          kind: kind,
          date: date,
          pinnedPath: _pinnedPath(kind, date),
        );
      }
    }
    if (resolved.ambiguous) {
      _emit(DiaryPeerPreviewSnapshot._(
        status: DiaryPeerPreviewStatus.ambiguous,
        message: '这一天有多篇日记文件，无法确定显示哪一篇',
        canRetry: true,
      ));
      return;
    }

    final remotePath = resolved.path;
    if (remotePath == null) {
      _emitLocalOrEmpty(
        hasLocal: hasLocal,
        local: local,
        note: '尚未上传到云端，显示本机内容',
        emptyMessage: '这一天还没有日记',
      );
      return;
    }

    final result = await _pull(remotePath);
    if (stale()) return;
    if (!result.success) {
      _emitLocalOrEmpty(
        hasLocal: hasLocal,
        local: local,
        note: '网络不可用，显示本机内容',
        emptyMessage: '云端日记暂时读不到，请重试',
        canRetryEmpty: true,
      );
      return;
    }

    final body = stripDiaryFrontMatter(result.content ?? '');
    if (body.trim().isEmpty) {
      _emit(const DiaryPeerPreviewSnapshot._(
        status: DiaryPeerPreviewStatus.empty,
        message: '这一天还没有日记',
      ));
      return;
    }
    _emit(DiaryPeerPreviewSnapshot._(
      status: DiaryPeerPreviewStatus.remote,
      body: body,
      message: '来自云端',
      canRetry: true,
    ));
  }

  void _emitLocalOrEmpty({
    required bool hasLocal,
    required String? local,
    required String note,
    required String emptyMessage,
    bool canRetryEmpty = false,
  }) {
    if (hasLocal) {
      _emit(DiaryPeerPreviewSnapshot._(
        status: DiaryPeerPreviewStatus.localOnly,
        body: local!,
        message: note,
        canRetry: true,
      ));
      return;
    }
    _emit(DiaryPeerPreviewSnapshot._(
      status: canRetryEmpty
          ? DiaryPeerPreviewStatus.unavailable
          : DiaryPeerPreviewStatus.empty,
      message: emptyMessage,
      canRetry: canRetryEmpty,
    ));
  }

  void _emit(DiaryPeerPreviewSnapshot next) {
    if (_disposed || _snapshot == next) return;
    _snapshot = next;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _requestId++;
    super.dispose();
  }
}
