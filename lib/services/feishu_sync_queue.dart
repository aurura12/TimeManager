import 'dart:async';

import '../models/diary_kind.dart';
import '../models/time_slot.dart';
import 'app_log_service.dart';
import 'feishu_calendar_log.dart';
import 'feishu_calendar_sync_service.dart';
import 'feishu_credentials_store.dart';
import 'feishu_oauth_service.dart';

/// 飞书推送队列：待推日期、失败重试、授权失效停推，以及防抖/重试定时器。
///
/// TimeProvider 只负责提供「当前身份」「某天的槽位」「是否已销毁」这些判定，
/// 队列状态本身住在这里，落盘走 [FeishuCredentialStore]。
///
/// 为什么要单独一个类：这堆状态之间互相牵连（在途日期必须并回待推集合再落盘，
/// 授权失效时必须保留磁盘日期但不能让内存队列空转），放在 Provider 里只能靠注释
/// 维持正确性，拆出来后时序逻辑可以单独测。
class FeishuSyncQueue {
  FeishuSyncQueue({
    required FeishuCalendarSyncService pusher,
    required AppLogService log,
    required DiaryKind? Function() currentKind,
    required List<TimeSlot>? Function(String dateKey) slotsForDate,
    required bool Function() isAlive,
    required bool Function() remoteViewEnabled,
    required void Function() onStateChanged,
    Duration debounce = const Duration(seconds: 3),
    Duration retryDelay = const Duration(minutes: 1),
  })  : _pusher = pusher,
        _log = log,
        _currentKind = currentKind,
        _slotsForDate = slotsForDate,
        _isAlive = isAlive,
        _remoteViewEnabled = remoteViewEnabled,
        _onStateChanged = onStateChanged,
        _debounce = debounce,
        _retryDelay = retryDelay;

  final FeishuCalendarSyncService _pusher;
  final AppLogService _log;
  final DiaryKind? Function() _currentKind;
  final List<TimeSlot>? Function(String dateKey) _slotsForDate;
  final bool Function() _isAlive;
  final bool Function() _remoteViewEnabled;
  final void Function() _onStateChanged;
  final Duration _debounce;
  final Duration _retryDelay;

  Timer? _calendarTimer;
  final Set<String> _pendingDateKeys = {};

  /// 上一轮推送失败（网络类，非授权失效）的日期，等 [_retryDelay] 后再推。
  /// 失败后必须保留：否则那条编辑在飞书上永久丢失，只能等下次再编辑那天。
  final Set<String> _retryDateKeys = {};
  Timer? _retryTimer;

  /// 正在推送的日期。它们已经不在待推集合里，落盘时必须并回来，否则这一轮
  /// flush 期间新排队的编辑会把它们的磁盘记录冲掉，进程被杀就永久丢失。
  final Set<String> _inFlightDateKeys = {};
  bool _syncing = false;
  int _generation = 0;
  bool? _autoSyncCache;

  /// 授权失效（含令牌缺权限）后停推，直到重新授权 / 重启 / 切身份。
  /// 停推期间不能把待推日期写空，否则那些日期再也补不回来。
  bool _authLost = false;

  /// 上一次记录过的“跳过推送”原因。手动批量同步占线时这个入口每 3 秒进一次，
  /// 只在原因变化时写日志，否则运行日志会被重复行淹没。
  String? _skipLogReason;

  /// 每个待推日期的入队原因。批量开始日志只汇总一次原因，避免分类改名等
  /// 批量操作把几百行“入队”日志塞进运行日志。
  final Map<String, String> _enqueueReasons = {};

  /// 落盘用的完整待推集合：在途 + 新排队 + 等待重试。
  Set<String> get _pendingForDisk => {
        ..._inFlightDateKeys,
        ..._pendingDateKeys,
        ..._retryDateKeys,
      };

  /// 自动同步开关；null 表示还没从本地读过。
  bool get autoSyncEnabled => _autoSyncCache ?? false;

  /// 是否有日期在等推送（含在途与待重试）。
  bool get hasPending => _pendingForDisk.isNotEmpty;

  void dispose() {
    _calendarTimer?.cancel();
    _calendarTimer = null;
    _retryTimer?.cancel();
    _retryTimer = null;
  }

  /// 切身份时清空队列，与 [TimeProvider] 的其它身份级状态同步重置。
  void resetForIdentityChange() {
    _generation++;
    _calendarTimer?.cancel();
    _calendarTimer = null;
    _retryTimer?.cancel();
    _retryTimer = null;
    _pendingDateKeys.clear();
    _retryDateKeys.clear();
    _inFlightDateKeys.clear();
    _autoSyncCache = null;
    _authLost = false;
  }

  Future<void> setEnabled(bool enabled) async {
    final droppedPending = enabled ? 0 : _pendingForDisk.length;
    _autoSyncCache = enabled;
    final kind = _currentKind();
    if (kind != null) {
      await FeishuCredentialStore.saveAutoSync(kind, enabled);
      // 开关也写进同步仓库：另一台设备第一次打开时直接继承，不用再拨一次。
      unawaited(_publishAutoSync(kind, enabled));
    }
    if (enabled) {
      _authLost = false;
      _scheduleFlush();
    } else {
      _calendarTimer?.cancel();
      _calendarTimer = null;
      _retryTimer?.cancel();
      _retryTimer = null;
      _pendingDateKeys.clear();
      _retryDateKeys.clear();
      _inFlightDateKeys.clear();
      _enqueueReasons.clear();
      _generation++;
    }
    feishuLog(
      '飞书自动同步${enabled ? '已开启' : '已关闭'}'
      '（身份 ${kind?.code ?? '未选'}）'
      '${droppedPending > 0 ? '，丢弃 $droppedPending 天待推' : ''}',
    );
    _onStateChanged();
  }

  Future<void> _publishAutoSync(DiaryKind kind, bool enabled) async {
    try {
      await FeishuOAuthService().publishAutoSync(kind, enabled);
    } catch (e, stackTrace) {
      // 只影响另一台设备能不能继承开关，本机照常同步。
      feishuLogWarning(
        '飞书自动同步开关没能写进同步仓库',
        error: e,
        stackTrace: stackTrace,
      );
    }
  }

  /// 设置页从同步仓库拉回授权后调用：本机缓存可能还是旧值（另一台设备
  /// 开着自动同步时本机刚继承过来），重新读一遍，变成开着就补上待推日期。
  Future<void> refreshFromStore() async {
    final kind = _currentKind();
    if (kind == null || !_isAlive()) return;
    final bool enabled;
    try {
      enabled = await FeishuCredentialStore.loadAutoSync(kind);
    } catch (_) {
      return;
    }
    if (!_isAlive() || _autoSyncCache == enabled) return;
    _autoSyncCache = enabled;
    if (enabled) {
      _authLost = false;
      await resumeAfterAuth();
    }
    if (_isAlive()) _onStateChanged();
  }

  /// 重新授权成功后调用：解除停推，把磁盘上留着的待推日期重新排上。
  Future<void> resumeAfterAuth() async {
    _authLost = false;
    _skipLogReason = null;
    final kind = _currentKind();
    if (kind == null) return;
    final stored = await FeishuCredentialStore.loadPendingDates(kind);
    if (stored.isNotEmpty) {
      _pendingDateKeys.addAll(stored);
      feishuLog('飞书授权恢复：重新排队 ${stored.length} 天待推');
    }
    if (_pendingDateKeys.isNotEmpty) _scheduleFlush();
  }

  /// 本地编辑后排队；真正推送在 [_debounce] 之后。
  void markPending(String dateKey, {String reason = '本地编辑'}) {
    if (!_isAlive() || _currentKind() == null) return;
    if (_autoSyncCache == false) return;
    final wasEmpty = _pendingDateKeys.isEmpty;
    _enqueueReasons[dateKey] = reason;
    final added = _pendingDateKeys.add(dateKey);
    if (added && wasEmpty) {
      feishuLog(
        '飞书待推入队 $dateKey（$reason），队列 ${_pendingDateKeys.length} 天',
      );
    }
    if (wasEmpty) {
      // 只在新一轮排队时落盘，避免连续拖拽时反复写偏好设置。
      // 写完整集合而不是这一个日期：否则会把正在推送的那批日期从磁盘上抹掉。
      final kind = _currentKind();
      if (kind != null) {
        unawaited(
          FeishuCredentialStore.savePendingDates(kind, _pendingForDisk),
        );
      }
    }
    _scheduleFlush();
  }

  /// 远端内容真的改动了本地时，把这一天重新排进飞书待推队列。
  ///
  /// 飞书是「全天镜像」：本地快照缺某条日程就会把它当孤儿删掉。另一台设备的
  /// 修改只能从同步仓库拉回来；拉回来不补推，飞书就会一直缺着（或一直留着
  /// 已删的日程）。每次远端落地都触发一次幂等重推，多设备才能最终收敛。
  void markPendingAfterRemoteApply(String dateKey) {
    if (_remoteViewEnabled()) return;
    markPending(dateKey, reason: '远端合并');
  }

  void _scheduleFlush() {
    _calendarTimer?.cancel();
    _calendarTimer = Timer(_debounce, () {
      _calendarTimer = null;
      unawaited(_flush());
    });
  }

  /// 把排队的日期推到飞书。同一时刻只跑一个；期间新来的编辑会再排一轮。
  Future<void> _flush() async {
    try {
      await _flushUnsafe();
    } catch (e, stackTrace) {
      // 测试环境没有偏好设置/钥匙串插件，或网络层异常：不能让它冒成未捕获异常。
      _log.warning(
        '飞书自动同步失败',
        source: 'feishu_calendar',
        error: e,
        stackTrace: stackTrace,
      );
    }
  }

  /// 跳过推送的原因只在变化时记一条：手动同步占线时这里每 3 秒会进来一次。
  void _logSkip(String reason) {
    if (_skipLogReason == reason) return;
    _skipLogReason = reason;
    feishuLog('飞书自动推送跳过：$reason');
  }

  Future<void> _flushUnsafe() async {
    if (!_isAlive() || _syncing) return;
    if (_authLost) {
      _logSkip('授权已失效，等待重新授权');
      return;
    }
    final kind = _currentKind();
    if (kind == null || _pendingDateKeys.isEmpty) return;
    _autoSyncCache ??= await FeishuCredentialStore.loadAutoSync(kind);
    if (_autoSyncCache != true) {
      final dropped = _pendingForDisk.length;
      _pendingDateKeys.clear();
      _retryDateKeys.clear();
      if (dropped > 0) {
        _logSkip('自动同步开关已关闭，丢弃 $dropped 天待推');
      }
      return;
    }
    if (await FeishuCredentialStore.loadTokens(kind) == null) {
      // 本机还没授权：同一身份的其它设备授权过就直接继承，不必先打开设置页。
      final tokenResult = await FeishuOAuthService().ensureAccessToken(kind);
      if (tokenResult.tokens == null) {
        _logSkip('拿不到飞书令牌：${tokenResult.error ?? '本机未授权'}');
        return;
      }
    }
    if (!_isAlive()) return;
    if (_pusher.syncing) {
      // 手动全量同步正在进行，等它结束再推，避免两边同时建出重复日程。
      _logSkip('手动批量同步进行中，等它结束再推');
      _scheduleFlush();
      return;
    }

    _syncing = true;
    _skipLogReason = null;
    final startedAt = DateTime.now();
    final generation = _generation;
    final dates = _pendingDateKeys.toList()..sort();
    _pendingDateKeys.clear();
    _inFlightDateKeys.addAll(dates);
    final failed = <String>[];
    var succeeded = 0;
    var skippedNoSlots = 0;
    final reasonCounts = <String, int>{};
    for (final key in dates) {
      final reason = _enqueueReasons.remove(key) ?? '离线补推';
      reasonCounts.update(reason, (value) => value + 1, ifAbsent: () => 1);
    }
    feishuLog(
      '飞书自动推送开始：${dates.length} 天（身份 ${kind.code}）'
      '，入队原因 ${reasonCounts.entries.map((e) => '${e.key} ${e.value}').join('、')}',
    );
    await FeishuCredentialStore.savePendingDates(kind, _pendingForDisk);
    try {
      for (final dateKey in dates) {
        if (!_isAlive() || generation != _generation) break;
        final date = _parseDateKey(dateKey);
        final slots = _slotsForDate(dateKey);
        if (date == null || slots == null) {
          skippedNoSlots++;
          continue;
        }
        final outcome = await _pusher.syncDay(
          kind: kind,
          date: date,
          slots: slots,
        );
        if (outcome.success) {
          succeeded++;
        } else {
          feishuLogWarning(
            '飞书自动同步失败：$dateKey · ${outcome.message ?? '未知原因'}',
          );
          if (outcome.needReauth) {
            _pauseAfterAuthLoss();
            break;
          }
          // 网络类失败：不能把日期丢掉，否则那天的编辑在飞书上永久缺失。
          failed.add(dateKey);
        }
      }
    } finally {
      _syncing = false;
      _inFlightDateKeys.clear();
      // 这一轮已经推完（或被打断），磁盘上留还没推的日期与等待重试的日期。
      // 授权失效时内存队列已清空，写盘会把待补推的日期抹掉，必须跳过。
      if (_isAlive() && !_authLost) {
        _retryDateKeys.addAll(failed);
        await FeishuCredentialStore.savePendingDates(kind, _pendingForDisk);
      }
    }
    if (!_authLost) {
      feishuLog(
        '飞书自动推送结束：成功 $succeeded/${dates.length} 天'
        '${failed.isEmpty ? '' : '，失败 ${failed.length} 天'}'
        '${skippedNoSlots > 0 ? '，无数据跳过 $skippedNoSlots 天' : ''}'
        '，耗时 ${DateTime.now().difference(startedAt).inSeconds}s',
      );
    }
    if (!_authLost && failed.isNotEmpty) {
      feishuLog(
        '飞书自动推送等待重试：${failed.length} 天'
        '（${_retryDelay.inSeconds}s 后）',
      );
      _scheduleRetry();
    }
    if (!_authLost && _pendingDateKeys.isNotEmpty) {
      _scheduleFlush();
    }
  }

  /// 推送失败后延迟重投。
  ///
  /// 不用 3 秒防抖重试：网络持续不可用时每 3 秒打一次接口没有意义，还会
  /// 反复唤醒。固定间隔重试，期间新的编辑仍走正常的 3 秒队列。
  void _scheduleRetry() {
    if (!_isAlive()) return;
    _retryTimer?.cancel();
    _retryTimer = Timer(_retryDelay, () {
      _retryTimer = null;
      if (!_isAlive() || _authLost) return;
      if (_retryDateKeys.isEmpty) return;
      _pendingDateKeys.addAll(_retryDateKeys);
      _retryDateKeys.clear();
      unawaited(_flush());
    });
  }

  /// 回前台时补一次：取消定时器等，把待重试的日期并回待推队列。
  void requeueRetriesAndFlush() {
    if (!_isAlive() || _authLost) return;
    _retryTimer?.cancel();
    _retryTimer = null;
    _pendingDateKeys.addAll(_retryDateKeys);
    _retryDateKeys.clear();
    if (_pendingDateKeys.isNotEmpty) _scheduleFlush();
  }

  /// 启动时的飞书自检。
  ///
  /// 顺序很重要：先把同一身份在仓库里的授权（含自动同步开关）继承下来，
  /// 否则本机第一次运行时会因为「没有令牌 / 开关是关的」把待推日期丢掉。
  Future<void> bootstrap() async {
    final kind = _currentKind();
    if (kind == null) return;
    try {
      if (await FeishuCredentialStore.loadTokens(kind) == null) {
        final adopted = await FeishuOAuthService().syncFromRemote(kind);
        if (adopted) feishuLog('启动时从同步仓库继承了飞书授权');
      }
    } catch (e, stackTrace) {
      feishuLogWarning(
        '启动时继承飞书授权失败',
        error: e,
        stackTrace: stackTrace,
      );
    }
    await _restorePendingDates();
    await _keepTokenAlive();
  }

  /// App 启动时补推上次没推成功的日期。
  Future<void> _restorePendingDates() async {
    final kind = _currentKind();
    if (kind == null) return;
    try {
      _autoSyncCache = await FeishuCredentialStore.loadAutoSync(kind);
      if (_autoSyncCache != true) return;
      final stored = await FeishuCredentialStore.loadPendingDates(kind);
      if (stored.isEmpty) return;
      _authLost = false;
      _pendingDateKeys.addAll(stored);
      feishuLog('启动时恢复飞书待推：${stored.length} 天');
      _scheduleFlush();
    } catch (e, stackTrace) {
      feishuLogWarning(
        '读取飞书待同步日期失败',
        error: e,
        stackTrace: stackTrace,
      );
    }
  }

  /// 启动时检查一次飞书授权：access token 快过期就刷新，顺带续 30 天窗口。
  ///
  /// 不做网络请求以外的事；离线或插件不可用时静默跳过，下次启动再试。
  Future<void> _keepTokenAlive() async {
    final kind = _currentKind();
    if (kind == null) return;
    try {
      if (await FeishuCredentialStore.loadTokens(kind) == null) return;
      final result = await FeishuOAuthService().ensureAccessToken(kind);
      // 只有真的需要重新授权才清队列；网络失败留给下次启动重试。
      if (result.tokens == null && result.needReauth) {
        _pauseAfterAuthLoss();
      }
    } catch (e, stackTrace) {
      feishuLogWarning(
        '飞书授权续期失败（不影响其它同步）',
        error: e,
        stackTrace: stackTrace,
      );
    }
  }

  /// 授权失效（含令牌缺权限）时暂停推送。
  ///
  /// 只清内存队列，避免 3 秒重试空转；**磁盘上的待推日期必须保留**——
  /// 重新授权后还要靠它们补推，写空就永久丢失（权限类失败尤其常见）。
  /// 不动自动同步开关本身：重新授权后不用重启 App 就能继续同步，
  /// 期间新编辑会正常重新排队，只是推不上去。
  void _pauseAfterAuthLoss() {
    final kept = _pendingForDisk.length;
    _authLost = true;
    _pendingDateKeys.clear();
    _retryDateKeys.clear();
    _inFlightDateKeys.clear();
    _enqueueReasons.clear();
    feishuLog('飞书推送暂停：授权失效（$kept 天待推已保留在本地）');
    if (_isAlive()) _onStateChanged();
  }

  static DateTime? _parseDateKey(String key) {
    final parts = key.split('-');
    if (parts.length != 3) return null;
    final year = int.tryParse(parts[0]);
    final month = int.tryParse(parts[1]);
    final day = int.tryParse(parts[2]);
    if (year == null || month == null || day == null) return null;
    return DateTime(year, month, day);
  }
}
