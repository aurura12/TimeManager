import 'schedule_sync_manifest_store.dart';
import 'schedule_day_merge.dart';
import 'schedule_sync_dependencies.dart';

/// 单日检查结果：要么报错，要么告诉调用方「远端是否更权威」「现在是欠推还是欠拉」。
class ScheduleCheckDateResult {
  const ScheduleCheckDateResult({
    this.error,
    this.pendingKind,
    this.remoteAuthoritativeEntries,
    this.remoteSha,
  });

  final String? error;
  final String? pendingKind;
  final List<Map<String, dynamic>>? remoteAuthoritativeEntries;
  final String? remoteSha;
}

/// 判断这一天是否需要拉正文检查。
///
/// 命中任一条件就值得拉：没有基线、上次报错、远端有无发生变化、本地指纹变了、
/// 或者这一天从来没进过基线（新出现的日期）。
bool scheduleCheckNeedsInspection({
  required String dateKey,
  required ScheduleSyncManifest? previousManifest,
  required Set<String> remoteDates,
  required Map<String, String> remoteShaByDate,
  required Map<String, List<Map<String, dynamic>>> localEntriesByDate,
}) {
  if (previousManifest == null) return true;
  if (previousManifest.pendingKinds[dateKey] == 'error') return true;

  final hadRemote = previousManifest.remoteDates.contains(dateKey);
  final hasRemote = remoteDates.contains(dateKey);
  if (hadRemote != hasRemote) return true;
  if (hasRemote &&
      previousManifest.remoteShaByDate[dateKey] != remoteShaByDate[dateKey]) {
    return true;
  }

  final currentFingerprint = scheduleEntriesFingerprint(
    localEntriesByDate[dateKey] ?? const [],
  );
  if (previousManifest.localFingerprintByDate[dateKey] != currentFingerprint) {
    return true;
  }

  final wasKnown = previousManifest.remoteDates.contains(dateKey) ||
      previousManifest.localFingerprintByDate.containsKey(dateKey) ||
      previousManifest.pendingKinds.containsKey(dateKey);
  return !wasKnown;
}

/// 拉取并比对单独一天的远端内容。
///
/// 不写本地、不上传：只回答「远端有没有比本地新的内容」「这一天是不是欠推」。
/// 真正落地由调用方决定，检查阶段保持零副作用。
Future<ScheduleCheckDateResult> checkScheduleDate({
  required ScheduleSyncDependencies dependencies,
  required String token,
  required String userCode,
  required String dateKey,
  required Set<String> remoteDates,
  required Map<String, String> remoteShaByDate,
  required List<Map<String, dynamic>> localEntries,
}) async {
  List<Map<String, dynamic>> remoteEntries = const [];
  String? remoteSha;
  if (remoteDates.contains(dateKey)) {
    final pullResult = await dependencies.pullDay(
      token: token,
      dateKey: dateKey,
      userCode: userCode,
    );
    if (pullResult.notFound) {
      return const ScheduleCheckDateResult(
        error: '远端文件在检查过程中消失，请重试',
      );
    }
    if (!pullResult.success || pullResult.content == null) {
      return ScheduleCheckDateResult(
        error: pullResult.error ?? '远端日程读取失败',
      );
    }
    final parsed = parseScheduleContent(pullResult.content);
    if (!parsed.isValid) {
      return ScheduleCheckDateResult(
        error: parsed.error ?? '远端日程格式异常',
      );
    }
    remoteEntries = parsed.slots;
    remoteSha = pullResult.sha ?? remoteShaByDate[dateKey];
  }

  final merged = mergeScheduleSlots(
    localEntries: localEntries,
    remoteEntries: remoteEntries,
  );
  if (scheduleSlotsEquivalent(merged, remoteEntries)) {
    return ScheduleCheckDateResult(
      remoteAuthoritativeEntries:
          scheduleSlotsEquivalent(merged, localEntries) ? null : merged,
      remoteSha: remoteSha,
    );
  }
  return ScheduleCheckDateResult(
    pendingKind: 'upload',
    remoteSha: remoteSha,
  );
}

/// 需要把远端内容覆盖到本地的日期。
class ScheduleCheckApply {
  const ScheduleCheckApply({required this.dateKey, required this.entries});

  final String dateKey;
  final List<Map<String, dynamic>> entries;
}

/// 一次状态检查的落地计划。
///
/// 把「检查结果 + 检查期间本地是否又被编辑」翻译成需要执行的副作用清单：
/// 哪些日期要标欠推、哪些要清欠推、哪些要用远端内容覆盖、哪些无法确认。
/// 分支判断集中在这里，调用方只负责执行 I/O，便于单独测这些边界。
class ScheduleCheckPlan {
  const ScheduleCheckPlan({
    required this.pendingKinds,
    required this.pendingUploadDates,
    required this.clearPendingDates,
    required this.applyEntries,
    required this.failures,
    required this.remoteShaByDate,
  });

  /// 检查结束后要写入同步基线的「日期 → 欠同步种类」。
  final Map<String, String> pendingKinds;

  /// 需要标记为待上传的日期（本地新编辑抢先、或远端落后）。
  final List<String> pendingUploadDates;

  /// 已确认一致、可以解除待上传标记的日期。
  final List<String> clearPendingDates;

  /// 需要把远端内容写回本地的日期。
  final List<ScheduleCheckApply> applyEntries;

  /// 无法确认的日期（形如「2026-01-01：原因」）。
  final List<String> failures;

  /// 合并了本次检查结果后的远端 SHA 表，供写入基线。
  final Map<String, String> remoteShaByDate;

  bool get localChanged => applyEntries.isNotEmpty;
}

/// 根据检查结果算出落地计划。
///
/// [stillPendingDates] 是检查过程中新产生的待同步日期：用户可能刚编辑了新
/// 日期，本次检查不能覆盖它的缓存事实，只能保守地记成欠推。
ScheduleCheckPlan planScheduleCheckOutcome({
  required List<String> inspectOrder,
  required Map<String, ScheduleCheckDateResult> inspected,
  required Map<String, String> previousPendingKinds,
  required Set<String> knownDates,
  required Map<String, int> revisionsAtStart,
  required Map<String, int> currentRevisions,
  required Set<String> stillPendingDates,
  required Map<String, String> remoteShaByDate,
  required Set<String> remoteDates,
}) {
  final pendingKinds = <String, String>{...previousPendingKinds}
    ..removeWhere((dateKey, _) => !knownDates.contains(dateKey));
  final pendingUploadDates = <String>[];
  final clearPendingDates = <String>[];
  final applyEntries = <ScheduleCheckApply>[];
  final failures = <String>[];
  final shaByDate = <String, String>{...remoteShaByDate};

  for (final dateKey in inspectOrder) {
    final result = inspected[dateKey];
    if (result == null) continue;
    pendingKinds.remove(dateKey);
    if (result.error != null) {
      pendingKinds[dateKey] = 'error';
      failures.add('$dateKey：${result.error}');
      continue;
    }

    final revisionChanged =
        (currentRevisions[dateKey] ?? 0) != (revisionsAtStart[dateKey] ?? 0);
    if (revisionChanged) {
      pendingKinds[dateKey] = 'upload';
      pendingUploadDates.add(dateKey);
      continue;
    }

    if (result.pendingKind != null) {
      pendingKinds[dateKey] = result.pendingKind!;
      pendingUploadDates.add(dateKey);
      continue;
    }

    final entries = result.remoteAuthoritativeEntries;
    if (entries != null) {
      applyEntries.add(ScheduleCheckApply(dateKey: dateKey, entries: entries));
    }
    clearPendingDates.add(dateKey);
    if (result.remoteSha != null && remoteDates.contains(dateKey)) {
      shaByDate[dateKey] = result.remoteSha!;
    }
  }

  for (final dateKey in stillPendingDates) {
    pendingKinds.putIfAbsent(dateKey, () => 'upload');
  }

  return ScheduleCheckPlan(
    pendingKinds: pendingKinds,
    pendingUploadDates: pendingUploadDates,
    clearPendingDates: clearPendingDates,
    applyEntries: applyEntries,
    failures: failures,
    remoteShaByDate: shaByDate,
  );
}

/// 单日检查的调用约定：给定日期与本地载荷，返回远端比对结果。
typedef ScheduleDateChecker = Future<ScheduleCheckDateResult> Function(
  String dateKey,
  List<Map<String, dynamic>> localEntries,
);

/// 批量检查的结果。[cancelled] 为 true 时只完成了部分日期。
class ScheduleInspectionOutcome {
  const ScheduleInspectionOutcome({
    required this.results,
    required this.cancelled,
  });

  final Map<String, ScheduleCheckDateResult> results;
  final bool cancelled;
}

/// 按批次并发检查若干日期。
///
/// Contents API 自身也限制并发为 4；按批次读取，避免一次打开同步中心就创建
/// 大量请求，同时保留并发效率。批次之间检查 [canContinue]：身份切换或失焦
/// 时立即停下，把已完成的结果原样返回，由调用方决定是否采用。
Future<ScheduleInspectionOutcome> inspectScheduleDates({
  required List<String> dateKeys,
  required Map<String, List<Map<String, dynamic>>> localEntriesByDate,
  required ScheduleDateChecker checkDate,
  bool Function()? canContinue,
  int batchSize = 4,
}) async {
  final results = <String, ScheduleCheckDateResult>{};
  for (var offset = 0; offset < dateKeys.length; offset += batchSize) {
    if (canContinue != null && !canContinue()) {
      return ScheduleInspectionOutcome(results: results, cancelled: true);
    }
    final batch = dateKeys.skip(offset).take(batchSize);
    final batchResults = await Future.wait(
      batch.map(
        (dateKey) => checkDate(
          dateKey,
          localEntriesByDate[dateKey] ?? const [],
        ),
      ),
    );
    for (var index = 0; index < batchResults.length; index++) {
      results[dateKeys[offset + index]] = batchResults[index];
    }
  }
  return ScheduleInspectionOutcome(results: results, cancelled: false);
}
