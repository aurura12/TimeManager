import 'package:flutter_test/flutter_test.dart';
import 'package:time_manager/services/local_store_writer.dart';

import 'support/memory_local_store.dart';

class _FailingStore extends MemoryLocalStore {
  @override
  Future<bool> setString(String key, String value) async => false;
}

void main() {
  test('按顺序写入全部支持的类型', () async {
    final store = MemoryLocalStore();
    var checks = 0;
    final ok = await LocalStoreWriter(
      store: store,
      canPersist: () {
        checks++;
        return true;
      },
    ).writeAll([
      PreferenceWrite.string('s', 'v'),
      PreferenceWrite.stringList('l', ['a']),
      PreferenceWrite.intValue('i', 2),
      PreferenceWrite.boolValue('b', true),
      PreferenceWrite.doubleValue('d', 1.5),
    ]);

    expect(ok, isTrue);
    expect(store.getString('s'), 'v');
    expect(store.getStringList('l'), ['a']);
    expect(store.getInt('i'), 2);
    expect(store.getBool('b'), isTrue);
    expect(store.get('d'), 1.5);
    // 每条前后各一次检查
    expect(checks, 10);
  });

  test('写入前被拦下时不落任何键', () async {
    final store = MemoryLocalStore();
    final ok = await LocalStoreWriter(
      store: store,
      canPersist: () => false,
    ).writeAll([PreferenceWrite.string('s', 'v')]);

    expect(ok, isFalse);
    expect(store.containsKey('s'), isFalse);
  });

  test('中途被拦下时保留已写入部分并返回 false', () async {
    final store = MemoryLocalStore();
    var allowed = 2; // 第一条的前后两次检查通过，第二条前检查被拦下
    final ok = await LocalStoreWriter(
      store: store,
      canPersist: () => allowed-- > 0,
    ).writeAll([
      PreferenceWrite.string('a', '1'),
      PreferenceWrite.string('b', '2'),
    ]);

    expect(ok, isFalse);
    expect(store.getString('a'), '1');
    expect(store.containsKey('b'), isFalse);
  });

  test('底层写入失败时中止并返回 false', () async {
    final store = _FailingStore();
    final ok = await LocalStoreWriter(
      store: store,
      canPersist: () => true,
    ).writeAll([
      PreferenceWrite.string('a', '1'),
      PreferenceWrite.string('b', '2'),
    ]);

    expect(ok, isFalse);
  });

  test('不支持的值类型抛 ArgumentError', () async {
    final store = MemoryLocalStore();
    expect(
      () => LocalStoreWriter(store: store, canPersist: () => true).writeAll([
        const PreferenceWrite('bad', Object()),
      ]),
      throwsArgumentError,
    );
  });
}
