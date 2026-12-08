import 'package:flutter_test/flutter_test.dart';
import 'package:time_manager/services/schedule_overwrite_journal.dart';
import 'package:time_manager/services/schedule_overwrite_transaction.dart';

import 'support/memory_local_store.dart';

ScheduleOverwriteTransaction _transaction(
  MemoryLocalStore store, {
  List<String>? phases,
  bool Function()? isAlive,
  void Function(String)? onAmbiguous,
  void Function(String)? onStatus,
  Future<bool> Function()? removeOverride,
}) =>
    ScheduleOverwriteTransaction(
      openStore: () async => store,
      journalKey: 'journal',
      isAlive: isAlive ?? () => true,
      onJournalPhase: phases?.add,
      onAmbiguousState: onAmbiguous,
      onStatus: onStatus,
      removeJournalOverride: removeOverride,
    );

class _FailOnceStore extends MemoryLocalStore {
  _FailOnceStore([Map<String, Object?>? initial]) : super(initial);

  bool failNext = true;

  @override
  Future<bool> setStringList(String key, List<String> value) async {
    if (key == 'pending_sync_dates' && failNext) {
      failNext = false;
      return false;
    }
    return super.setStringList(key, value);
  }
}

class _NoRemoveStore extends MemoryLocalStore {
  @override
  Future<bool> remove(String key) async => false;
}

void main() {
  test('成功写入后留下 committed 日志并通知阶段', () async {
    final store = MemoryLocalStore({
      'daily_slots': 'old',
      'pending_sync_dates': ['a'],
    });
    final phases = <String>[];
    final tx = _transaction(store, phases: phases);

    final ok = await tx.writeSnapshot(
      {
        'daily_slots': 'new',
        'pending_sync_dates': ['b'],
      },
      isStillValid: () => true,
    );

    expect(ok, isTrue);
    expect(store.getString('daily_slots'), 'new');
    expect(store.getStringList('pending_sync_dates'), ['b']);
    expect(phases, [ScheduleOverwriteJournal.committed]);
    expect(store.getString('journal'), contains('"phase":"committed"'));
  });

  test('写入失败时整组恢复旧值并清掉日志', () async {
    final store = _FailOnceStore({
      'daily_slots': 'old',
      'pending_sync_dates': ['a'],
    });
    final tx = _transaction(store);

    final ok = await tx.writeSnapshot(
      {
        'daily_slots': 'new',
        'pending_sync_dates': ['b'],
      },
      isStillValid: () => true,
    );

    expect(ok, isFalse);
    expect(store.getString('daily_slots'), 'old');
    expect(store.getStringList('pending_sync_dates'), ['a']);
    expect(store.containsKey('journal'), isFalse);
  });

  test('写入过程中失效也回滚，不把半套数据留在磁盘上', () async {
    final store = MemoryLocalStore({
      'daily_slots': 'old',
      'pending_sync_dates': ['a'],
    });
    // 前两次校验通过（入口 + 取存储后），开始写第一个键之前失效。
    var checks = 0;
    final tx = _transaction(
      store,
    );

    final ok = await tx.writeSnapshot(
      {
        'daily_slots': 'new',
        'pending_sync_dates': ['b'],
      },
      isStillValid: () => checks++ < 2,
    );

    expect(ok, isFalse);
    expect(store.getString('daily_slots'), 'old');
    expect(store.containsKey('journal'), isFalse);
  });

  test('finalize 清掉 committed 日志；清不掉则保留日志并暂停保存', () async {
    final store = MemoryLocalStore({'daily_slots': 'old'});
    final tx = _transaction(store);
    await tx.writeSnapshot(
      {'daily_slots': 'new'},
      isStillValid: () => true,
    );

    expect(store.containsKey('journal'), isTrue);
    expect(await tx.finalize(), isTrue);
    expect(store.containsKey('journal'), isFalse);
    expect(tx.cleanupPending, isFalse);

    final stuck = _NoRemoveStore();
    final tx2 = _transaction(stuck);
    final journal = ScheduleOverwriteJournal(
      phase: ScheduleOverwriteJournal.committed,
      before: const SchedulePreferencesSnapshot({'k': 'old'}),
      after: const SchedulePreferencesSnapshot({'k': 'new'}),
    );
    await stuck.setString('k', 'new');
    await stuck.setString('journal', journal.encode());

    expect(await tx2.finalize(), isFalse);
    expect(tx2.cleanupPending, isTrue);
    expect(stuck.getString('journal'), journal.encode());
  });

  test('prepare 重试清理欠账后放行保存', () async {
    final store = MemoryLocalStore();
    final tx = _transaction(store);
    final journal = ScheduleOverwriteJournal(
      phase: ScheduleOverwriteJournal.committed,
      before: const SchedulePreferencesSnapshot({'k': 'old'}),
      after: const SchedulePreferencesSnapshot({'k': 'new'}),
    );
    await store.setString('k', 'new');
    await store.setString('journal', journal.encode());
    tx.cleanupPending = true;

    expect(await tx.prepare(), isTrue);
    expect(tx.cleanupPending, isFalse);
    expect(store.containsKey('journal'), isFalse);
  });

  test('prepare 发现日志与磁盘不一致时拒绝保存并上报', () async {
    final store = MemoryLocalStore();
    final tx = _transaction(store);
    final journal = ScheduleOverwriteJournal(
      phase: ScheduleOverwriteJournal.committed,
      before: const SchedulePreferencesSnapshot({'k': 'old'}),
      after: const SchedulePreferencesSnapshot({'k': 'new'}),
    );
    await store.setString('k', 'other');
    await store.setString('journal', journal.encode());
    tx.cleanupPending = true;
    final messages = <String>[];

    final txWithReport = _transaction(store, onAmbiguous: messages.add)
      ..cleanupPending = true;
    expect(await txWithReport.prepare(), isFalse);
    expect(messages, ['覆盖日程提交日志与本地数据不一致']);

    tx.cleanupPending = false;
  });

  test('recover 回滚 prepared 日志，清理 committed 日志', () async {
    final preparedStore = MemoryLocalStore({'k': 'new'});
    final prepared = ScheduleOverwriteJournal(
      phase: ScheduleOverwriteJournal.prepared,
      before: const SchedulePreferencesSnapshot({'k': 'old'}),
      after: const SchedulePreferencesSnapshot({'k': 'new'}),
    );
    await preparedStore.setString('journal', prepared.encode());

    await _transaction(preparedStore).recover(preparedStore);

    expect(preparedStore.getString('k'), 'old');
    expect(preparedStore.containsKey('journal'), isFalse);

    final committedStore = MemoryLocalStore({'k': 'new'});
    final committed = prepared.withPhase(ScheduleOverwriteJournal.committed);
    await committedStore.setString('journal', committed.encode());

    await _transaction(committedStore).recover(committedStore);

    expect(committedStore.getString('k'), 'new');
    expect(committedStore.containsKey('journal'), isFalse);
  });

  test('recover 遇到损坏日志抛出明确错误', () async {
    final store = MemoryLocalStore({'journal': 'not-json'});
    expect(
      () => _transaction(store).recover(store),
      throwsA(isA<StateError>()),
    );
  });
}
