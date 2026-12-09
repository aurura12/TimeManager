import 'dart:async';

import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/sync_center_state.dart';
import '../../models/travel_record.dart';
import '../../services/diary_local_store.dart';
import '../../services/sync_operation_lock.dart';
import '../../services/sync_status_coordinator.dart';
import '../../services/travel_gitee_service.dart';
import '../../services/travel_local_store.dart';

/// 一次保存尝试的结果。
enum TravelSaveResult {
  /// 用户取消了覆盖，或校验没通过：文档没有变化。
  cancelled,

  /// 文档已改且落盘成功。
  saved,

  /// 文档已改，但落盘失败：界面可以显示新内容，重启会回滚。
  saveFailed,
}

/// 出行页的数据与同步层。
///
/// 出行记录的新增/删除/撤销、本地落盘、远端拉取推送与冲突判定原来全写在
/// _TravelScreenState 里，和选中日期、日历月份、动画标记混在一个类里。
/// 现在这些数据操作只在这里：页面负责选日期、弹窗和提示条，数据怎么变、
/// 什么时候推远端由本控制器决定。
class TravelPageController extends ChangeNotifier {
  TravelPageController({
    SyncStatusCoordinator? statusCoordinator,
    void Function(String message)? onMessage,
    Stream<SyncModule>? pullCompleted,
  })  : _statusCoordinator = statusCoordinator,
        _onMessage = onMessage {
    // 同步中心的拉取跑在它自己的服务实例上，只写本地存储：不订阅这个信号，
    // 页面会一直用旧副本渲染，改动后的推送又会被判成内容冲突而中止。
    _pullCompletedSubscription = pullCompleted
        ?.where((module) => module == SyncModule.travel)
        .listen((_) => unawaited(reloadFromLocal()));
  }

  final SyncStatusCoordinator? _statusCoordinator;
  final void Function(String message)? _onMessage;
  StreamSubscription<SyncModule>? _pullCompletedSubscription;

  TravelRecordsDocument _document = const TravelRecordsDocument(records: []);
  String? _token;
  bool _loading = true;
  bool _processing = false;
  bool _disposed = false;

  TravelRecordsDocument get document => _document;
  bool get loading => _loading;
  bool get processing => _processing;

  Set<String> get recordDateKeys =>
      _document.records.map((e) => e.dateKey).toSet();

  /// 统一把日期压到当天零点。
  static DateTime normalize(DateTime date) =>
      DateTime(date.year, date.month, date.day);

  TravelRecord? recordForDate(DateTime date) {
    final key = DateFormat('yyyy-MM-dd').format(date);
    for (final record in _document.records) {
      if (record.dateKey == key) return record;
    }
    return null;
  }

  /// 首次加载：读本地草稿，再自动拉一次远端。
  Future<void> loadInitial() async {
    _token = await defaultDiaryLocalStore.loadToken();
    final local = await TravelLocalStore.loadDraft();
    if (local != null && local.trim().isNotEmpty) {
      try {
        _document = TravelRecordsDocument.fromMarkdown(local);
      } catch (_) {
        _document = const TravelRecordsDocument(records: []);
      }
    }
    _loading = false;
    _notify();
    await pull();
  }

  /// 重读本地存储里的出行记录。
  ///
  /// 走同一把同步锁，避免和页面自己的推送 / 拉取交错。
  Future<void> reloadFromLocal() async {
    final document = await SyncOperationLock.instance.run(
      SyncModule.travel,
      () async {
        final raw = await TravelLocalStore.loadDraft();
        if (raw == null || raw.trim().isEmpty) {
          return const TravelRecordsDocument(records: []);
        }
        try {
          return TravelRecordsDocument.fromMarkdown(raw);
        } catch (_) {
          // 坏格式不覆盖内存，保留当前可用数据（与 loadInitial 一致）。
          return null;
        }
      },
    );
    if (_disposed || document == null) return;
    _document = document;
    _notify();
  }

  /// 新增或编辑一条记录。
  ///
  /// [confirmOverwrite] 只在目标日期已有别的记录时调用，界面据此弹覆盖确认。
  Future<TravelSaveResult> saveRecord({
    required DateTime date,
    required String location,
    required String event,
    DateTime? previousDate,
    Future<bool> Function({
      required TravelRecord existing,
      required TravelRecord replacement,
    })? confirmOverwrite,
  }) async {
    if (location.trim().isEmpty) {
      _message('地点不能为空');
      return TravelSaveResult.cancelled;
    }
    final normalizedDate = normalize(date);
    final dateKey = DateFormat('yyyy-MM-dd').format(normalizedDate);
    final record = TravelRecord(
      date: normalizedDate,
      location: location.trim(),
      event: event.trim(),
      updatedAt: _nextRecordVersion(dateKey),
    );

    final previousDateKey = previousDate == null
        ? null
        : DateFormat('yyyy-MM-dd').format(normalize(previousDate));
    final existingTarget = recordForDate(normalizedDate);
    if (existingTarget != null && existingTarget.dateKey != previousDateKey) {
      final confirmed = await confirmOverwrite?.call(
        existing: existingTarget,
        replacement: record,
      );
      if (confirmed != true) return TravelSaveResult.cancelled;
    }

    _document = previousDateKey == null
        ? _document.upsert(record)
        : _document.replaceDate(
            previousDateKey: previousDateKey,
            record: record,
          );
    _notify();
    if (!await _saveDraft()) return TravelSaveResult.saveFailed;
    _markTravelPending();
    return TravelSaveResult.saved;
  }

  /// 删除某天的记录；成功返回被删掉的那条（供撤销用），失败返回 null。
  ///
  /// 先只改内存，落盘失败时回滚，避免界面显示已删除、重启后又出现。
  Future<TravelRecord?> deleteRecord(DateTime date) async {
    if (_processing) return null;
    final record = recordForDate(normalize(date));
    if (record == null) return null;

    final previousDocument = _document;
    _document = _document.deleteByDate(record.date);
    _notify();
    if (!await _saveDraft()) {
      _document = previousDocument;
      _notify();
      return null;
    }
    _markTravelPending();
    return record;
  }

  /// 撤销删除：放回原记录并立即推送。
  ///
  /// 该日期已经被写入新记录时撤销失效，返回 false。
  Future<bool> restoreRecord(TravelRecord record) async {
    if (recordForDate(record.date) != null) return false;
    // upsert 自带墓碑仲裁：updatedAt <= 墓碑时自动盖成 deletedAt+1，
    // 恢复后的记录在与远端文档合并时能胜过旧墓碑。
    _document = _document.upsert(record);
    _notify();
    if (!await _saveDraft()) return false;
    _markTravelPending();
    await push();
    return true;
  }

  /// 自动拉取远端出行记录。
  ///
  /// 页面不再提供手动拉取：遇到本地独有日期 / 内容冲突时保持本地不变，
  /// 由同步中心的「拉取远端」（带确认）处理。
  Future<void> pull() {
    return SyncOperationLock.instance.run(SyncModule.travel, _pullInternal);
  }

  Future<void> push() {
    return SyncOperationLock.instance.run(SyncModule.travel, _pushInternal);
  }

  Future<void> _pullInternal() async {
    final token = (_token ?? '').trim();
    if (token.isEmpty) {
      _reportTravel(
        const SyncOperationResult.offline('出行远端未连接，本地记录会保留'),
      );
      return;
    }
    _processing = true;
    _notify();
    final result = await TravelGiteeService.pullFile(
      token: _token!,
      path: TravelRecordsDocument.filePath,
    );
    if (_disposed) return;
    if (result.success) {
      try {
        final doc = TravelRecordsDocument.fromMarkdown(result.content!);
        // 远端缺了本地已有的日期、或同日期内容不同：保持本地不变，
        // 交给同步中心的「拉取远端」让用户确认后再覆盖。
        final localOnly = _localOnlyDateKeys(doc);
        final conflicting = _document.conflictingDateKeys(doc);
        // 本地版本更新的日期也算待上传改动，自动拉取不能覆盖。
        final localAhead = _document.localAheadDateKeys(doc);
        if (localOnly.isNotEmpty ||
            conflicting.isNotEmpty ||
            localAhead.isNotEmpty) {
          _processing = false;
          _notify();
          return;
        }
        final merged = _document.mergeRemotePreservingLocalDeletions(doc);
        final previous = _document;
        _document = merged;
        if (!await _saveDraft()) {
          _document = previous;
          _notify();
          _reportTravel(const SyncOperationResult.failed(
            '出行拉取失败：本地保存失败，请检查存储空间后重试',
            pendingDownloadCount: 1,
          ));
          _processing = false;
          _notify();
          return;
        }
        final stillPending = merged.toSyncPayload() != doc.toSyncPayload();
        _reportTravel(
          stillPending
              ? const SyncOperationResult.pending(
                  '已拉取远端记录，但本地仍有删除/新增待上传',
                  pendingUploadCount: 1,
                )
              : const SyncOperationResult.success(message: '出行记录已拉取'),
        );
      } catch (e) {
        _reportTravel(SyncOperationResult.failed('解析远端出行记录失败：$e'));
      }
      _processing = false;
      _notify();
      return;
    }
    _processing = false;
    _notify();
    if (result.notFound) {
      _reportTravel(
        _document.records.isEmpty && _document.deletedDateKeys.isEmpty
            ? const SyncOperationResult.success(message: '远端暂无出行记录文件')
            : const SyncOperationResult.pending(
                '远端暂无出行记录文件，本地记录待上传',
                pendingUploadCount: 1,
              ),
      );
      return;
    }
    _reportTravel(
      SyncOperationResult.failed(
          '出行同步失败：${result.error ?? '拉取失败'}'),
    );
  }

  Future<void> _pushInternal() async {
    if (!_ensureTokenForPush()) {
      _reportTravel(
        const SyncOperationResult.offline(
          '出行远端未连接，本地记录会保留',
          pendingUploadCount: 1,
        ),
      );
      return;
    }
    _processing = true;
    _notify();
    if (!await _saveDraft()) {
      _reportTravel(const SyncOperationResult.failed(
        '出行同步未开始：本地保存失败，请检查存储空间后重试',
        pendingUploadCount: 1,
      ));
      _processing = false;
      _notify();
      return;
    }

    // 先读远端：读不到就中止，绝不用本地内容覆盖一个未知状态的远端。
    final pullResult = await TravelGiteeService.pullFile(
      token: _token!,
      path: TravelRecordsDocument.filePath,
    );
    if (_disposed) return;
    TravelRecordsDocument? remoteDocument;
    if (!pullResult.success && !pullResult.notFound) {
      _processing = false;
      _notify();
      _message('远端读取失败，已中止同步：${pullResult.error ?? '未知错误'}');
      _reportTravel(
        SyncOperationResult.failed(
          '出行同步失败：${pullResult.error ?? '远端记录不可读'}',
          pendingUploadCount: 1,
        ),
      );
      return;
    }
    if (pullResult.success && pullResult.content != null) {
      try {
        final remote = TravelRecordsDocument.fromMarkdown(pullResult.content!);
        remoteDocument = remote;
        final conflicting = _document.conflictingDateKeys(remote);
        if (conflicting.isNotEmpty) {
          final tombstoneConflicts =
              _document.tombstoneConflictDateKeys(remote);
          _processing = false;
          _notify();
          final preview = conflicting.take(5).join('、');
          final suffix = conflicting.length > 5 ? ' 等' : '';
          _message(tombstoneConflicts.isNotEmpty
              ? '本地重新记录与远端删除标记存在版本冲突（$preview$suffix），'
                  '已中止同步，请先执行「拉取」并确认处理'
              : '本地与远端同日记录内容不同（$preview$suffix），'
                  '已中止同步，请先执行「拉取」并确认覆盖');
          _reportTravel(
            SyncOperationResult.conflict(
              '本地与远端出行记录存在内容冲突，请先在出行页确认',
              conflictCount: conflicting.length,
              details: conflicting.take(10).toList(growable: false),
            ),
          );
          return;
        }
      } catch (_) {
        _processing = false;
        _notify();
        _message('远端记录格式无法解析，已中止同步以保护远端数据');
        _reportTravel(
          const SyncOperationResult.failed(
            '出行同步失败：远端记录格式无法解析',
            pendingUploadCount: 1,
          ),
        );
        return;
      }
    }

    final remoteSha = pullResult.success ? pullResult.sha : null;
    final remoteWasNotFound = pullResult.notFound;
    final outgoing = remoteDocument == null
        ? _document
        : _document.preparePush(remoteDocument);
    final content = outgoing.toMarkdown();
    if (remoteDocument != null &&
        outgoing.toSyncPayload() == remoteDocument.toSyncPayload()) {
      final previous = _document;
      _document = outgoing;
      final saved = await _saveDraft();
      if (!saved) _document = previous;
      _notify();
      _processing = false;
      _notify();
      if (!saved) {
        _reportTravel(const SyncOperationResult.failed(
          '出行记录已与远端一致，但本地保存失败，请检查存储空间后重试',
          pendingDownloadCount: 1,
        ));
        return;
      }
      _message('已确认与远端一致，无需重复提交');
      _reportTravel(
        const SyncOperationResult.success(message: '出行记录已确认同步'),
      );
      return;
    }
    final latest = outgoing.records.isEmpty ? null : outgoing.records.first;
    final result = await TravelGiteeService.pushFile(
      token: _token!,
      path: TravelRecordsDocument.filePath,
      content: content,
      commitMessage: latest == null
          ? 'travel: update'
          : 'travel: update ${latest.dateKey} ${latest.location}',
      expectedSha: remoteSha,
      expectNotFound: remoteWasNotFound,
    );
    if (_disposed) return;
    if (result.success) {
      final previous = _document;
      _document = outgoing;
      final saved = await _saveDraft();
      if (!saved) _document = previous;
      _notify();
      _processing = false;
      _notify();
      if (!saved) {
        _reportTravel(const SyncOperationResult.failed(
          '远端已同步，但本地保存失败，请检查存储空间后重试',
          pendingDownloadCount: 1,
        ));
        return;
      }
      _message(result.created ? '同步成功（已新建远端文件）' : '同步成功');
      _reportTravel(
        SyncOperationResult.success(
          message: result.created ? '出行记录已同步（新建远端文件）' : '出行记录已同步',
        ),
      );
      return;
    }
    _processing = false;
    _notify();
    _message(result.error ?? '同步失败');
    _reportTravel(
      SyncOperationResult.failed(
        '出行同步失败：${result.error ?? '远端写入失败'}',
        pendingUploadCount: 1,
      ),
    );
  }

  int _nextRecordVersion(String dateKey) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final deletedAt = _document.deletedAtByDate[dateKey];
    if (deletedAt == null || now > deletedAt) return now;
    // 防止系统时钟回拨或同一毫秒内重新新增，确保复活版本严格晚于
    // tombstone，而不是在下一次同步时再次被判定为删除。
    return deletedAt + 1;
  }

  /// 本地有、远端没有的日期。
  Set<String> _localOnlyDateKeys(TravelRecordsDocument remote) =>
      recordDateKeys
          .difference(remote.records.map((e) => e.dateKey).toSet())
          .difference(remote.deletedDateKeys);

  /// 落盘成功返回 true；失败时提示用户，避免「界面已改、重启回滚」。
  Future<bool> _saveDraft() async {
    final saved = await TravelLocalStore.saveDraft(_document.toMarkdown());
    if (!saved) _message('本地保存失败，请检查存储空间后重试');
    return saved;
  }

  bool _ensureTokenForPush() {
    final token = (_token ?? '').trim();
    if (token.isNotEmpty) return true;
    _message('未配置当前平台同步 Token，请先配置日记模块 token');
    return false;
  }

  void _reportTravel(SyncOperationResult result, {String source = '出行页'}) {
    _statusCoordinator?.report(
      SyncModule.travel,
      result,
      scope: SyncStatusCoordinator.defaultScopeFor(SyncModule.travel),
      source: source,
    );
  }

  void _markTravelPending() {
    _statusCoordinator?.markPending(
      SyncModule.travel,
      uploadCount: 1,
      message: '有出行记录待上传',
      scope: SyncStatusCoordinator.defaultScopeFor(SyncModule.travel),
      source: '出行页',
    );
  }

  void _message(String text) => _onMessage?.call(text);

  void _notify() {
    if (_disposed) return;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _pullCompletedSubscription?.cancel();
    super.dispose();
  }
}
