import 'package:flutter/foundation.dart';

import 'schedule_day_merge.dart';
import 'schedule_overwrite.dart';
import 'schedule_sync_manifest_store.dart';

// 日程同步基线（ScheduleSyncManifest）的写回。
//
// 基线只是加速用的缓存：它记录「上次跟远端对齐时远端 SHA 与本地指纹」，
// 让后台轮询能跳过没有变化的日期。写失败不影响同步正确性，下一轮会补上。

/// 覆盖拉取成功后按「本地 == 远端」的事实重建同步基线。
///
/// 不重建的话，旧基线的 SHA / 本地指纹必然对不上，下一轮轮询会把当前可见
/// 日期重新下载一遍（多一次正文请求 + 落盘 + UI 通知）。
Future<void> rebuildScheduleBaselineAfterOverwrite({
  required String userCode,
  required Map<String, String> pathShaMap,
  required Map<String, List<Map<String, dynamic>>> localEntriesByDate,
}) async {
  try {
    final remoteDates = <String>{};
    final remoteShaByDate = <String, String>{};
    pathShaMap.forEach((path, sha) {
      final dateKey = ScheduleOverwriteSnapshot.dateKeyFromCanonicalPath(
        path,
        userCode: userCode,
      );
      if (dateKey == null || sha.trim().isEmpty) return;
      remoteDates.add(dateKey);
      remoteShaByDate[dateKey] = sha;
    });
    await ScheduleSyncManifestStore.save(
      userCode,
      ScheduleSyncManifest(
        remoteDates: remoteDates,
        remoteShaByDate: remoteShaByDate,
        localFingerprintByDate: <String, String>{
          for (final dateKey in remoteDates)
            dateKey: scheduleEntriesFingerprint(
              localEntriesByDate[dateKey] ?? const [],
            ),
        },
        pendingKinds: const <String, String>{},
      ),
    );
  } catch (error) {
    debugPrint('覆盖拉取后重建同步基线失败: $error');
  }
}

/// 把一天的远端 SHA 与本地指纹写回 [ScheduleSyncManifest]，其余日期原样保留。
///
/// 只在推送/合并成功后调用，用来让后台轮询立刻知道「这一天已经和远端对齐」。
/// [remoteSha] 为 null（服务端没回传，或远端文件不存在）时移除该天记录，
/// 下一次轮询会重新确认一次，行为与没有基线时一致。
///
/// [revisionUnchanged] 是调用方在推送开始前记下的编辑版本号比对结果。若推送
/// 期间用户又改了这一天，就**不**更新本地指纹、也不清 `pendingKinds`——否则
/// 基线会把「尚未推送的新编辑」当成已对齐。远端 SHA 本身仍是事实，照常记录。
///
/// 版本判断与指纹取样由调用方在**读盘之后**同步执行，中间不能有 await：
/// 读盘期间用户可能刚好编辑了这一天，旧结论就过期了。
Future<void> recordScheduleBaselineForDate({
  required String userCode,
  required String dateKey,
  required String? remoteSha,
  required bool Function() revisionUnchanged,
  required List<Map<String, dynamic>> Function() serializeLocal,
}) async {
  try {
    final existing = await ScheduleSyncManifestStore.load(userCode);
    final localFingerprint = revisionUnchanged()
        ? scheduleEntriesFingerprint(serializeLocal())
        : null;
    final hasRemote = remoteSha != null && remoteSha.isNotEmpty;
    final remoteDates = <String>{...?existing?.remoteDates};
    final remoteShaByDate = <String, String>{...?existing?.remoteShaByDate};
    if (hasRemote) {
      remoteDates.add(dateKey);
      remoteShaByDate[dateKey] = remoteSha;
    } else {
      remoteDates.remove(dateKey);
      remoteShaByDate.remove(dateKey);
    }
    final localFingerprintByDate = <String, String>{
      ...?existing?.localFingerprintByDate,
    };
    final pendingKinds = <String, String>{...?existing?.pendingKinds};
    if (localFingerprint != null) {
      localFingerprintByDate[dateKey] = localFingerprint;
      pendingKinds.remove(dateKey);
    }
    await ScheduleSyncManifestStore.save(
      userCode,
      ScheduleSyncManifest(
        remoteDates: remoteDates,
        remoteShaByDate: remoteShaByDate,
        localFingerprintByDate: localFingerprintByDate,
        pendingKinds: pendingKinds,
      ),
    );
  } catch (error) {
    // 基线只是加速用的缓存：写失败不影响同步正确性，下次轮询会补上。
    debugPrint('日程同步基线回写失败: $error');
  }
}
