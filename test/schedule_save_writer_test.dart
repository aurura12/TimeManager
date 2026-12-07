import 'package:flutter_test/flutter_test.dart';
import 'package:time_manager/services/local_store_writer.dart';
import 'package:time_manager/services/schedule_save_writer.dart';

import 'support/memory_local_store.dart';

class _SecondKeyFailsStore extends MemoryLocalStore {
  @override
  Future<bool> setString(String key, String value) async {
    if (key == 'targets') return false;
    return super.setString(key, value);
  }
}

void main() {
  test('按域顺序写入并报告已完成的域', () async {
    final store = MemoryLocalStore();
    final report = await ScheduleSaveWriter(
      store: store,
      canPersist: () => true,
    ).write(ScheduleSaveBatch(
      categories: () async => [PreferenceWrite.string('categories', 'c')],
      targets: () async => [PreferenceWrite.string('targets', 't')],
      slots: () async => [PreferenceWrite.string('daily_slots', 's')],
      templates: () async =>
          [PreferenceWrite.string('schedule_templates', 'p')],
      calendar: () async =>
          [PreferenceWrite.string('ignored_calendar_imports', 'i')],
      sync: () async => [PreferenceWrite.string('pending_sync_dates', 'q')],
      expand: () async =>
          [PreferenceWrite.string('category_expand_states', 'e')],
    ));

    expect(report.success, isTrue);
    expect(report.completed, ScheduleSaveSection.values.toSet());
    expect(store.getString('daily_slots'), 's');
  });

  test('某一域写入失败后停止，后续域不再尝试', () async {
    final store = _SecondKeyFailsStore();
    final report = await ScheduleSaveWriter(
      store: store,
      canPersist: () => true,
    ).write(ScheduleSaveBatch(
      categories: () async => [PreferenceWrite.string('categories', 'c')],
      targets: () async => [PreferenceWrite.string('targets', 't')],
      slots: () async => [PreferenceWrite.string('daily_slots', 's')],
    ));

    expect(report.success, isFalse);
    expect(report.completed, {ScheduleSaveSection.categories});
    expect(store.containsKey('daily_slots'), isFalse);
  });

  test('写入后中断检查失败时该域不算完成，后续域不写', () async {
    final store = MemoryLocalStore();
    var allowed = 1;
    final report = await ScheduleSaveWriter(
      store: store,
      canPersist: () => allowed-- > 0,
    ).write(ScheduleSaveBatch(
      categories: () async => [PreferenceWrite.string('categories', 'c')],
      targets: () async => [PreferenceWrite.string('targets', 't')],
    ));

    // 第一域已经落盘，但写后检查失败，不能报告为已完成（脏标记会保留）。
    expect(report.completed, isEmpty);
    expect(report.success, isFalse);
    expect(store.containsKey('categories'), isTrue);
    expect(store.containsKey('targets'), isFalse);
  });

  test('跳过 null 分组，不产生空的完成项', () async {
    final store = MemoryLocalStore();
    final report = await ScheduleSaveWriter(
      store: store,
      canPersist: () => true,
    ).write(ScheduleSaveBatch(
      categories: () async => [PreferenceWrite.string('categories', 'c')],
    ));

    expect(report.completed, {ScheduleSaveSection.categories});
    expect(report.success, isTrue);
  });
}
