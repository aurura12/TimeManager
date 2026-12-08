import 'package:flutter/foundation.dart';

import 'local_store.dart';
import 'schedule_overwrite_journal.dart';

/// 整份日程覆盖的日志事务：prepared → 写快照 → committed → 清理。
///
/// 只认偏好存储与回调，不认识 Provider。清理没做完时 [cleanupPending] 会
/// 一直拦着普通保存，直到下一次成功清理或启动恢复，避免把 committed 日志
/// 覆盖成一份「既不能回滚也不能确认」的数据。
class ScheduleOverwriteTransaction {
  ScheduleOverwriteTransaction({
    required this.openStore,
    required this.journalKey,
    required this.isAlive,
    this.hasInitializationFailed,
    this.onSnapshotWrite,
    this.onJournalPhase,
    this.onAmbiguousState,
    this.onError,
    this.onStatus,
    this.removeJournalOverride,
  });

  final Future<LocalStore> Function() openStore;
  final String journalKey;
  final bool Function() isAlive;
  final bool Function()? hasInitializationFailed;
  final void Function(String key)? onSnapshotWrite;
  final void Function(String phase)? onJournalPhase;

  /// 无法判定磁盘处于哪一侧时的上报入口（通常落到初始化失败）。
  final void Function(String message)? onAmbiguousState;
  final void Function(String message, Object error, StackTrace stackTrace)?
      onError;

  /// 面向用户的同步状态提示。
  final void Function(String message)? onStatus;
  final Future<bool> Function()? removeJournalOverride;

  /// 提交日志还欠一次清理；为 true 时普通保存必须先停下来重试。
  bool cleanupPending = false;

  /// 普通保存前的清理重试；未欠清理时直接放行。
  Future<bool> prepare() async {
    if (!cleanupPending) return true;
    try {
      final prefs = await openStore();
      if (!_canContinue()) return false;
      final encoded = prefs.getString(journalKey);
      if (encoded == null) {
        cleanupPending = false;
        return true;
      }
      final journal = ScheduleOverwriteJournal.fromEncoded(encoded);
      if (journal == null ||
          journal.phase != ScheduleOverwriteJournal.committed ||
          !_preferencesMatch(prefs, journal.after)) {
        onAmbiguousState?.call('覆盖日程提交日志与本地数据不一致');
        return false;
      }
      if (!await _removeJournal(prefs)) {
        onStatus?.call('覆盖日程清理未完成，已暂停本地保存');
        return false;
      }
      if (!_canContinue()) return false;
      cleanupPending = false;
      return true;
    } catch (e, stackTrace) {
      debugPrint('覆盖日程提交日志重试清理失败: $e');
      onError?.call('覆盖日程提交日志重试清理失败', e, stackTrace);
      onStatus?.call('覆盖日程清理未完成，已暂停本地保存');
      return false;
    }
  }

  /// 写入覆盖候选：失败时整组恢复旧值，不做部分保留。
  Future<bool> writeSnapshot(
    Map<String, Object?> replacement, {
    required bool Function() isStillValid,
  }) async {
    if (!isStillValid()) return false;
    final prefs = await openStore();
    if (!isStillValid()) return false;

    final previous = _capture(prefs, replacement.keys);
    final replacementSnapshot = SchedulePreferencesSnapshot(replacement);
    final preparedJournal = ScheduleOverwriteJournal(
      phase: ScheduleOverwriteJournal.prepared,
      before: previous,
      after: replacementSnapshot,
    );
    var journalWritten = false;

    Future<void> rollbackOrBlock(ScheduleOverwriteJournal journal) async {
      if (!isAlive()) return;
      if (!await _rollback(prefs, journal)) {
        onAmbiguousState?.call('覆盖日程回滚无法确认本地数据，请重启应用恢复');
      }
    }

    try {
      // 日志写入本身也可能「抛错但已落盘」，先标记再 await，失败一律补偿。
      journalWritten = true;
      if (!await _writeJournal(prefs, preparedJournal)) {
        await rollbackOrBlock(preparedJournal);
        return false;
      }
      for (final entry in replacement.entries) {
        if (!isStillValid()) {
          await rollbackOrBlock(preparedJournal);
          return false;
        }
        if (!await _writePreference(prefs, entry.key, entry.value) ||
            !isStillValid()) {
          await rollbackOrBlock(preparedJournal);
          return false;
        }
      }
      if (!isStillValid() ||
          !_preferencesMatch(prefs, replacementSnapshot)) {
        await rollbackOrBlock(preparedJournal);
        return false;
      }

      // committed 标记要在内存替换之前落盘：这之后进程被杀必须保留新快照，
      // 不能让启动恢复把旧值写回来。
      final committedJournal = preparedJournal.withPhase(
        ScheduleOverwriteJournal.committed,
      );
      if (!await _writeJournal(prefs, committedJournal)) {
        await rollbackOrBlock(preparedJournal);
        return false;
      }
      onJournalPhase?.call(ScheduleOverwriteJournal.committed);
      if (!isStillValid()) {
        await rollbackOrBlock(committedJournal);
        return false;
      }

      // committed 日志留到调用方把同一份快照发布进内存之后再清。
      return true;
    } catch (e, stackTrace) {
      debugPrint('覆盖快照写入失败: $e');
      onError?.call('覆盖快照写入失败', e, stackTrace);
    }

    if (journalWritten) {
      final journal = ScheduleOverwriteJournal.fromEncoded(
        prefs.getString(journalKey) ?? '',
      );
      if (journal != null) {
        await rollbackOrBlock(journal);
      }
    }
    return false;
  }

  /// 提交后清理日志；清不掉就保留 committed 日志等启动恢复。
  Future<bool> finalize({bool Function()? isStillValid}) async {
    if (!isAlive()) return false;
    LocalStore? prefs;
    ScheduleOverwriteJournal? journal;
    try {
      prefs = await openStore();
      if (!isAlive()) return false;
      if (hasInitializationFailed?.call() ?? false) {
        cleanupPending = true;
        return false;
      }
      final encoded = prefs.getString(journalKey);
      if (encoded == null) return true;
      journal = ScheduleOverwriteJournal.fromEncoded(encoded);
      if (journal == null ||
          journal.phase != ScheduleOverwriteJournal.committed ||
          !_preferencesMatch(prefs, journal.after)) {
        debugPrint('覆盖快照提交日志无法验证，保留日志供启动恢复');
        onAmbiguousState?.call('覆盖日程提交日志与本地数据不一致');
        return false;
      }
      if (isStillValid != null && !isStillValid()) {
        cleanupPending = true;
        return false;
      }
      final removed = await _removeJournal(prefs);
      if (!isAlive()) return false;
      if (!removed) {
        cleanupPending = true;
        if (!await _retainJournal(prefs, journal)) {
          onAmbiguousState?.call('覆盖日程提交日志无法保留，请重启应用恢复');
        }
        debugPrint('覆盖快照提交后无法清理日志，保留 committed 日志');
        return false;
      }
      // 删除过程中可能已经拒绝了新的编辑请求；键确实没了就不能再重建日志，
      // 否则会留下一份既无法回滚也无法确认的数据。
      if (isStillValid != null && !isStillValid()) {
        cleanupPending = false;
        return false;
      }
      cleanupPending = false;
      return true;
    } catch (e, stackTrace) {
      debugPrint('覆盖快照提交后清理日志失败，保留 committed 日志: $e');
      onError?.call('覆盖快照提交后清理日志失败，保留 committed 日志', e, stackTrace);
      if (!isAlive()) return false;
      cleanupPending = true;
      if (prefs != null && journal != null) {
        if (!await _retainJournal(prefs, journal)) {
          onAmbiguousState?.call('覆盖日程提交日志无法保留，请重启应用恢复');
        }
      }
      return false;
    }
  }

  /// 提交后回滚：只处理仍在磁盘上的 committed 日志。
  Future<bool> rollbackCommitted() async {
    if (!isAlive()) return false;
    try {
      final prefs = await openStore();
      if (!isAlive()) return false;
      final encoded = prefs.getString(journalKey);
      if (encoded == null) return false;
      final journal = ScheduleOverwriteJournal.fromEncoded(encoded);
      if (journal == null ||
          journal.phase != ScheduleOverwriteJournal.committed ||
          !_preferencesMatch(prefs, journal.after)) {
        return false;
      }
      final rolledBack = await _rollback(prefs, journal);
      if (!isAlive()) return false;
      if (!rolledBack) {
        onAmbiguousState?.call('覆盖日程回滚无法确认本地数据，请重启应用恢复');
      }
      return rolledBack;
    } catch (e, stackTrace) {
      debugPrint('覆盖快照提交后回滚失败: $e');
      onError?.call('覆盖快照提交后回滚失败', e, stackTrace);
      return false;
    }
  }

  /// 启动恢复：prepared 回滚旧值，committed 只做校验后清理。
  Future<void> recover(LocalStore prefs) async {
    if (!isAlive()) return;
    final encoded = prefs.getString(journalKey);
    if (encoded == null) return;
    final journal = ScheduleOverwriteJournal.fromEncoded(encoded);
    if (journal == null) {
      throw StateError('覆盖日程恢复日志格式无效');
    }

    if (journal.phase == ScheduleOverwriteJournal.committed) {
      if (!_preferencesMatch(prefs, journal.after)) {
        throw StateError('覆盖日程已提交日志与磁盘快照不一致');
      }
    } else if (!await _restore(prefs, journal.before)) {
      throw StateError('覆盖日程恢复日志无法恢复');
    }
    if (!isAlive()) return;
    if (!await prefs.remove(journalKey) || prefs.containsKey(journalKey)) {
      throw StateError('覆盖日程恢复日志无法清理');
    }
  }

  bool _canContinue() =>
      isAlive() && !(hasInitializationFailed?.call() ?? false);

  Future<bool> _writeJournal(
    LocalStore prefs,
    ScheduleOverwriteJournal journal,
  ) async {
    final encoded = journal.encode();
    final written = await prefs.setString(journalKey, encoded);
    if (!isAlive()) return false;
    return written && prefs.getString(journalKey) == encoded;
  }

  bool _preferencesMatch(
    LocalStore prefs,
    SchedulePreferencesSnapshot snapshot,
  ) {
    return snapshot.values.entries.every(
      (entry) => _valuesEqual(prefs.get(entry.key), entry.value),
    );
  }

  Future<bool> _rollback(
    LocalStore prefs,
    ScheduleOverwriteJournal journal,
  ) async {
    final prepared = journal.phase == ScheduleOverwriteJournal.prepared
        ? journal
        : journal.withPhase(ScheduleOverwriteJournal.prepared);
    try {
      if (journal.phase == ScheduleOverwriteJournal.committed &&
          !_preferencesMatch(prefs, journal.after)) {
        debugPrint('覆盖快照回滚前发现磁盘已不是 committed 快照，保留恢复日志');
        return false;
      }
      // committed 标记可见时绝不先写回旧值：进程若在这中间停下，启动时还
      // 得知道应该恢复旧值。
      if (!await _writeJournal(prefs, prepared)) {
        return false;
      }
      if (!await _restore(prefs, prepared.before)) {
        debugPrint('覆盖快照回滚失败，保留恢复日志');
        return false;
      }
      if (!_preferencesMatch(prefs, prepared.before)) {
        debugPrint('覆盖快照回滚后磁盘校验失败，保留恢复日志');
        return false;
      }
      final removed = await prefs.remove(journalKey);
      if (!removed || prefs.containsKey(journalKey)) {
        debugPrint('覆盖快照恢复后无法清理恢复日志');
        return false;
      }
      return true;
    } catch (e, stackTrace) {
      debugPrint('覆盖快照回滚失败: $e');
      onError?.call('覆盖快照回滚失败', e, stackTrace);
      return false;
    }
  }

  Future<bool> _retainJournal(
    LocalStore prefs,
    ScheduleOverwriteJournal journal,
  ) async {
    try {
      return await _writeJournal(prefs, journal);
    } catch (e, stackTrace) {
      debugPrint('覆盖快照提交日志保留失败: $e');
      onError?.call('覆盖快照提交日志保留失败', e, stackTrace);
      return false;
    }
  }

  Future<bool> _removeJournal(LocalStore prefs) async {
    final removed = removeJournalOverride == null
        ? await prefs.remove(journalKey)
        : await removeJournalOverride!();
    return removed && !prefs.containsKey(journalKey);
  }

  SchedulePreferencesSnapshot _capture(
    LocalStore prefs,
    Iterable<String> keys,
  ) {
    final values = <String, Object?>{};
    for (final key in keys) {
      final value = prefs.get(key);
      values[key] = value is List ? List<Object?>.from(value) : value;
    }
    return SchedulePreferencesSnapshot(values);
  }

  Future<bool> _writePreference(
    LocalStore prefs,
    String key,
    Object? value,
  ) async {
    final written = switch (value) {
      String value => await prefs.setString(key, value),
      List<Object?> value => await prefs.setStringList(key, value.cast<String>()),
      _ => false,
    };
    if (!isAlive()) return false;
    if (written) onSnapshotWrite?.call(key);
    return written && _valuesEqual(prefs.get(key), value);
  }

  Future<bool> _restore(
    LocalStore prefs,
    SchedulePreferencesSnapshot snapshot,
  ) async {
    var restored = true;
    for (final entry in snapshot.values.entries) {
      if (!isAlive()) return false;
      try {
        final didRestore = entry.value == null
            ? await prefs.remove(entry.key)
            : await _writePreference(prefs, entry.key, entry.value);
        if (!isAlive()) return false;
        if (!didRestore || !_valuesEqual(prefs.get(entry.key), entry.value)) {
          restored = false;
        }
      } catch (e, stackTrace) {
        debugPrint('恢复覆盖快照 ${entry.key} 失败: $e');
        onError?.call('恢复覆盖快照失败（${entry.key}）', e, stackTrace);
        restored = false;
      }
    }
    return restored;
  }

  bool _valuesEqual(Object? left, Object? right) {
    if (left is List && right is List) {
      if (left.length != right.length) return false;
      for (var index = 0; index < left.length; index++) {
        if (left[index] != right[index]) return false;
      }
      return true;
    }
    return left == right;
  }
}
