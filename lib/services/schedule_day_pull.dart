import 'schedule_day_merge.dart';
import 'schedule_sync_dependencies.dart';

/// 单日拉取失败的原因，调用方据此决定日志与计数。
enum ScheduleDayPullFailure {
  /// 成功对账。
  none,

  /// 身份切换等导致中途取消，不算失败。
  cancelled,

  /// 远端没有这一天（可能被删除）。
  notFound,

  /// 请求失败或没有正文。
  requestFailed,

  /// 远端内容含非法记录，拒绝应用。
  invalidRemote,
}

/// 单日拉取 + 双向合并的结果。
///
/// 只做「取远端、解析、与本地合并、判断是否有变化」，不写本地、不标脏；
/// 由调用方在成功后自行落表并决定副作用。
class ScheduleDayPullResult {
  const ScheduleDayPullResult({
    required this.failure,
    this.error,
    this.sha,
    this.changed = false,
    this.mergedEntries = const [],
    this.remoteEntryCount = 0,
  });

  final ScheduleDayPullFailure failure;
  final String? error;
  final String? sha;
  final bool changed;
  final List<Map<String, dynamic>> mergedEntries;
  final int remoteEntryCount;

  bool get success => failure == ScheduleDayPullFailure.none;
}

/// 拉取某一天并与本地条目双向合并。
///
/// 合并规则与推送侧完全对称：union + 同槽 ts 大者胜。远端只是重新提交了
/// 等价内容时 [ScheduleDayPullResult.changed] 为 false，调用方不需要落盘。
Future<ScheduleDayPullResult> pullScheduleDayInto({
  required ScheduleSyncDependencies dependencies,
  required String token,
  required String dateKey,
  required String userCode,
  required List<Map<String, dynamic>> localEntries,
  bool Function()? canContinue,
}) async {
  bool cancelled() => canContinue != null && !canContinue();

  if (cancelled()) {
    return const ScheduleDayPullResult(
      failure: ScheduleDayPullFailure.cancelled,
    );
  }
  final result = await dependencies.pullDay(
    token: token,
    dateKey: dateKey,
    userCode: userCode,
  );
  // 身份变了就丢弃这一轮结果，避免写进另一个身份的命名空间。
  if (cancelled()) {
    return const ScheduleDayPullResult(
      failure: ScheduleDayPullFailure.cancelled,
    );
  }
  if (result.notFound) {
    return const ScheduleDayPullResult(
      failure: ScheduleDayPullFailure.notFound,
    );
  }
  if (!result.success || result.content == null) {
    return ScheduleDayPullResult(
      failure: ScheduleDayPullFailure.requestFailed,
      error: result.error,
    );
  }

  final remote = parseScheduleContent(result.content);
  if (!remote.isValid) {
    return ScheduleDayPullResult(
      failure: ScheduleDayPullFailure.invalidRemote,
      error: remote.error,
    );
  }

  final merged = mergeScheduleSlots(
    localEntries: localEntries,
    remoteEntries: remote.slots,
  );
  return ScheduleDayPullResult(
    failure: ScheduleDayPullFailure.none,
    sha: result.sha,
    changed: !scheduleSlotsEquivalent(merged, localEntries),
    mergedEntries: merged,
    remoteEntryCount: remote.slots.length,
  );
}
