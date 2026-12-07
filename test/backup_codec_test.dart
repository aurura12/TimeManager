import 'package:flutter_test/flutter_test.dart';
import 'package:time_manager/services/backup_codec.dart';

void main() {
  group('backupMap / backupList', () {
    test('类型不符时抛出带路径的 FormatException', () {
      expect(
        () => backupMap(<dynamic>[], '.dailySlots'),
        throwsA(isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('.dailySlots'),
        )),
      );
      expect(
        () => backupList(<String, dynamic>{'categories': 1}, 'categories', '.categories'),
        throwsA(isA<FormatException>()),
      );
    });

    test('缺失的列表字段按空列表处理', () {
      expect(backupList(<String, dynamic>{}, 'categories', '.categories'), isEmpty);
    });
  });

  group('validateBackupTree', () {
    test('嵌套超过上限直接拒绝', () {
      dynamic value = <String, dynamic>{};
      var cursor = value as Map<String, dynamic>;
      for (var i = 0; i <= maxBackupNestingDepth; i++) {
        final next = <String, dynamic>{};
        cursor['n'] = next;
        cursor = next;
      }
      expect(
        () => validateBackupTree(value, '根节点', 0),
        throwsA(isA<FormatException>()),
      );
    });

    test('超长字符串被拒绝', () {
      expect(
        () => validateBackupTree('x' * (maxBackupStringLength + 1), '根节点', 0),
        throwsA(isA<FormatException>()),
      );
    });

    test('正常结构可以通过', () {
      expect(
        () => validateBackupTree(
          <String, dynamic>{
            'version': 2,
            'categories': <dynamic>[
              <String, dynamic>{'name': '工作'},
            ],
          },
          '根节点',
          0,
        ),
        returnsNormally,
      );
    });
  });

  group('日期键校验', () {
    test('不补零的旧格式会被规范化', () {
      expect(validateBackupDateKey('2026-1-5', '.d'), '2026-01-05');
      expect(validateBackupDateKey('2026-12-07', '.d'), '2026-12-07');
    });

    test('不存在的日期被拒绝', () {
      expect(
        () => validateBackupDateKey('2026-02-30', '.d'),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => validateBackupDateKey('2026-13-01', '.d'),
        throwsA(isA<FormatException>()),
      );
    });

    test('待同步日期列表去重后返回', () {
      final parsed = parseBackupDateList(
        <String, dynamic>{
          'pendingSyncDates': <dynamic>['2026-1-5', '2026-01-05', '2026-01-06'],
        },
        'pendingSyncDates',
        '.pendingSyncDates',
      );
      expect(parsed, {'2026-01-05', '2026-01-06'});
    });
  });

  group('validateDailySlots', () {
    test('单日槽位超过上限被拒绝', () {
      expect(
        () => validateDailySlots(
          <String, dynamic>{
            '2026-01-05': List.generate(maxBackupSlotsPerDay + 1, (i) => <String, dynamic>{'i': i}),
          },
          '.dailySlots',
        ),
        throwsA(isA<FormatException>()),
      );
    });

    test('正常槽位列表通过', () {
      expect(
        () => validateDailySlots(
          <String, dynamic>{
            '2026-01-05': <dynamic>[
              <String, dynamic>{'i': 0, 'l': '工作'},
            ],
          },
          '.dailySlots',
        ),
        returnsNormally,
      );
    });
  });
}
