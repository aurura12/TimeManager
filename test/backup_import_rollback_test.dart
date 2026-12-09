import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:time_manager/providers/time_provider.dart';

Future<TimeProvider> _provider({required Future<bool> Function() save}) async {
  SharedPreferences.setMockInitialValues({});
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(
      const MethodChannel('home_widget'), (call) async => null);
  messenger.setMockMethodCallHandler(
    const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
    (call) async => null,
  );
  return TimeProvider(saveDataOverride: save);
}

Map<String, Object> _backup({
  required String categoryName,
  required String slotLabel,
}) =>
    {
      'version': 1,
      'categories': [
        {
          'id': 'c1',
          'name': categoryName,
          'color': 0xFF2196F3,
          'subCategories': <String>[],
          'hiddenSubCategories': <String>[],
        }
      ],
      'targets': <Object>[],
      'dailySlots': {
        '2026-12-08': [
          {'i': 0, 'l': slotLabel, 'cid': 'c1'},
        ],
      },
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('备份导入保存失败时整体回滚，下一次导入仍能成功', () async {
    var failSave = false;
    final provider = await _provider(save: () async => !failSave);
    addTearDown(provider.dispose);

    await provider.backupActions.importBackupJson(jsonEncode(_backup(
      categoryName: '原分类',
      slotLabel: '原记录',
    )));
    expect(provider.scheduleQuery.categories.any((c) => c.name == '原分类'), isTrue);
    expect(provider.scheduleQuery.categories.any((c) => c.name == '新分类'), isFalse);
    expect(provider.scheduleQuery.slotsForDate(DateTime(2026, 12, 8)).first.label, '原记录');

    final prefs = await SharedPreferences.getInstance();
    final slotsBefore = prefs.getString('daily_slots');

    failSave = true;
    await expectLater(
      provider.backupActions.importBackupJson(jsonEncode(_backup(
        categoryName: '新分类',
        slotLabel: '新记录',
      ))),
      throwsA(isA<StateError>()),
    );

    // 内存与磁盘都回到导入前，不能留下半份新数据。
    expect(provider.scheduleQuery.categories.any((c) => c.name == '原分类'), isTrue);
    expect(provider.scheduleQuery.categories.any((c) => c.name == '新分类'), isFalse);
    expect(provider.scheduleQuery.slotsForDate(DateTime(2026, 12, 8)).first.label, '原记录');
    expect(prefs.getString('daily_slots'), slotsBefore);

    failSave = false;
    await provider.backupActions.importBackupJson(jsonEncode(_backup(
      categoryName: '新分类',
      slotLabel: '新记录',
    )));
    expect(provider.scheduleQuery.categories.any((c) => c.name == '新分类'), isTrue);
    expect(provider.scheduleQuery.categories.any((c) => c.name == '原分类'), isFalse);
    expect(provider.scheduleQuery.slotsForDate(DateTime(2026, 12, 8)).first.label, '新记录');
  });
}
