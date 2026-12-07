import 'dart:convert';

import 'schedule_day_merge.dart';

/// 推送失败的原因；调用方据此决定提示文案。
enum SchedulePushFailure {
  none,

  /// 远端内容非法（如 l:null 空标签），不能继续合并。
  invalidRemote,

  /// 合并结果非法，绝不能上传。
  invalidMerged,
}

/// 单日推送该做什么。
enum SchedulePushAction {
  /// 需要真正上传（内容与远端不同）。
  push,

  /// 不上传：远端已有相同内容，只可能把远端内容写回本地。
  writeBackOnly,
}

/// 单日推送计划。
class SchedulePushPlan {
  const SchedulePushPlan({
    required this.action,
    required this.failure,
    this.error,
    this.entries = const [],
    this.content,
  });

  final SchedulePushAction action;
  final SchedulePushFailure failure;
  final String? error;

  /// 要写入远端的槽位条目（[action] 为 push 时有效）。
  final List<Map<String, dynamic>> entries;

  /// 已包装成远端文件格式的正文（含 updated_at）。
  final String? content;
}

/// 根据本地条目与远端正文算出这次推送该怎么做。
///
/// 规则：远端非法则中止；合并结果非法则中止；合并结果与远端等价则不上传
/// （避免只刷新 updated_at 的无意义提交）。这里不碰网络与本地状态。
SchedulePushPlan planScheduleDayPush({
  required List<Map<String, dynamic>> localEntries,
  required String? remoteContent,
  int? nowMs,
}) {
  final remote = parseScheduleContent(remoteContent);
  if (!remote.isValid) {
    return SchedulePushPlan(
      action: SchedulePushAction.writeBackOnly,
      failure: SchedulePushFailure.invalidRemote,
      error: remote.error,
    );
  }

  final merged = scheduleEntriesForPush(
    localEntries: localEntries,
    remoteEntries: remote.slots,
  );
  final mergedError = scheduleDayEntriesError(merged);
  if (mergedError != null) {
    return SchedulePushPlan(
      action: SchedulePushAction.writeBackOnly,
      failure: SchedulePushFailure.invalidMerged,
      error: mergedError,
    );
  }

  if (scheduleSlotsEquivalent(merged, remote.slots)) {
    return SchedulePushPlan(
      action: SchedulePushAction.writeBackOnly,
      failure: SchedulePushFailure.none,
      entries: merged,
    );
  }

  return SchedulePushPlan(
    action: SchedulePushAction.push,
    failure: SchedulePushFailure.none,
    entries: merged,
    content: json.encode({
      'updated_at': nowMs ?? DateTime.now().millisecondsSinceEpoch,
      'slots': merged,
    }),
  );
}
