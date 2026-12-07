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
