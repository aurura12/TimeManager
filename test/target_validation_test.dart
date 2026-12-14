import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:time_manager/models/target.dart';
import 'package:time_manager/models/target_validation.dart';

Target _target({
  String id = 't1',
  String name = '阅读',
  TargetType type = TargetType.duration,
  double durationHours = 2,
  int frequencyCount = 0,
  String period = '每天',
  String targetTime = '',
  String startTime = '',
  String endTime = '',
  int updatedAt = 0,
}) {
  return Target(
    id: id,
    name: name,
    type: type,
    color: const Color(0xFF112233),
    period: period,
    durationHours: durationHours,
    frequencyCount: frequencyCount,
    targetTime: targetTime,
    startTime: startTime,
    endTime: endTime,
    updatedAt: updatedAt,
  );
}

void main() {
  group('字段级校验文案', () {
    test('时长', () {
      expect(TargetValidation.validateDurationInput('0'), '请输入大于 0 的时长');
      expect(TargetValidation.validateDurationInput('abc'), '请输入大于 0 的时长');
      expect(TargetValidation.validateDurationInput('2.5'), isNull);
    });

    test('次数', () {
      expect(TargetValidation.validateFrequencyInput('0'), '请输入正整数次数');
      expect(TargetValidation.validateFrequencyInput('2.5'), '请输入正整数次数');
      expect(TargetValidation.validateFrequencyInput('3'), isNull);
    });

    test('周期天数', () {
      expect(TargetValidation.validatePeriodDaysInput('-1'), '请输入正整数天数');
      expect(TargetValidation.validatePeriodDaysInput('9'), isNull);
    });

    test('时间字段与目标时间文案不同', () {
      expect(
        TargetValidation.validateTimeInput('25:00'),
        '请输入有效时间（HH:mm）',
      );
      expect(
        TargetValidation.validateTimePointTarget('25:00'),
        '请输入有效的目标时间（HH:mm）',
      );
    });

    test('24:00 只在允许当天结束时合法', () {
      expect(TargetValidation.validateTimeInput('24:00'), isNotNull);
      expect(
        TargetValidation.validateTimeInput('24:00', allowDayEnd: true),
        isNull,
      );
    });

    test('时间区间', () {
      expect(
        TargetValidation.validateTimeRange('10:00', '09:00'),
        '有效时间区间的结束时间必须晚于开始时间',
      );
      expect(TargetValidation.validateTimeRange('09:00', '10:00'), isNull);
      expect(TargetValidation.validateTimeRange('09:00', '24:00'), isNull);
    });

    test('周期字符串', () {
      expect(TargetValidation.validatePeriod(''), '请选择起止日期');
      expect(TargetValidation.validatePeriod('0天内'), '请输入正整数天数');
      expect(TargetValidation.validatePeriod('每9天'), isNull);
      expect(TargetValidation.validatePeriod('2026-01-01~2026-02-01'), isNull);
    });

    test('未填天数或未选日期不能当作有效周期', () {
      for (final period in const [
        '起止日期',
        '每n天',
        'n天内',
        '天内',
        '每-1天',
        '每0天',
        '每1.5天',
      ]) {
        expect(
          TargetValidation.validatePeriod(period),
          period == '起止日期' ? '请选择起止日期' : '请输入正整数天数',
          reason: period,
        );
      }
    });

    test('残缺的日期区间按未选择处理', () {
      for (final period in const ['2026-01-01~', '~2026-01-01', 'a~b~c']) {
        expect(
          TargetValidation.validatePeriod(period),
          '请选择起止日期',
          reason: period,
        );
      }
    });

    test('表单里所有合法周期都通过', () {
      for (final period in const [
        '每天',
        '每周',
        '每月',
        '每年',
        '今天',
        '本周',
        '一周内',
        '本月',
        '一月内',
        '今年',
        '一年内',
        '每9天',
        '9天内',
        '2026-01-01~2026-02-01',
      ]) {
        expect(TargetValidation.validatePeriod(period), isNull, reason: period);
      }
    });
  });

  group('聚合校验', () {
    test('事件名为空优先报错', () {
      expect(TargetValidation.validate(_target(name: '  ')), '请选择关联事件');
    });

    test('三类目标分别命中对应规则', () {
      expect(
        TargetValidation.validate(_target(durationHours: 0)),
        '请输入大于 0 的时长',
      );
      expect(
        TargetValidation.validate(
          _target(type: TargetType.frequency, frequencyCount: 0),
        ),
        '请输入正整数次数',
      );
      expect(
        TargetValidation.validate(
          _target(type: TargetType.timePoint, targetTime: '25:00'),
        ),
        '请输入有效的目标时间（HH:mm）',
      );
    });

    test('时间点目标校验区间', () {
      expect(
        TargetValidation.validate(_target(
          type: TargetType.timePoint,
          targetTime: '09:00',
          startTime: '10:00',
          endTime: '09:00',
        )),
        '有效时间区间的结束时间必须晚于开始时间',
      );
      expect(
        TargetValidation.validate(_target(
          type: TargetType.timePoint,
          targetTime: '09:00',
          startTime: '08:00',
          endTime: '10:00',
        )),
        isNull,
      );
    });

    test('周期错误排在事件名与类型字段之后', () {
      expect(
        TargetValidation.validate(_target(name: '  ', period: '每n天')),
        '请选择关联事件',
      );
      expect(
        TargetValidation.validate(_target(durationHours: 0, period: '每n天')),
        '请输入大于 0 的时长',
      );
      expect(
        TargetValidation.validate(_target(durationHours: 1, period: '每n天')),
        '请输入正整数天数',
      );
    });

    test('时间点目标忽略周期', () {
      expect(
        TargetValidation.validate(_target(
          type: TargetType.timePoint,
          targetTime: '09:00',
          startTime: '08:00',
          endTime: '10:00',
          period: '起止日期',
        )),
        isNull,
      );
    });
  });

  test('newId 保持 epoch 毫秒字符串', () {
    final now = DateTime.fromMillisecondsSinceEpoch(1767225600000);
    expect(TargetValidation.newId(now), '1767225600000');
  });

  group('导入归一化', () {
    test('负值与非有限值归零，时间去空白，空周期补每天', () {
      final normalized = TargetValidation.normalize(_target(
        durationHours: -1,
        frequencyCount: -2,
        period: '  ',
        targetTime: ' 09:00 ',
        startTime: ' 08:00 ',
        endTime: ' 10:00 ',
      ));

      expect(normalized.durationHours, 0);
      expect(normalized.frequencyCount, 0);
      expect(normalized.period, '每天');
      expect(normalized.targetTime, '09:00');
      expect(normalized.startTime, '08:00');
      expect(normalized.endTime, '10:00');
    });

    test('NaN 时长归零', () {
      expect(
        TargetValidation.normalize(_target(durationHours: double.nan))
            .durationHours,
        0,
      );
    });

    test('不改 id、更新时间、颜色、类型与分类', () {
      final source = Target(
        id: 'legacy-id',
        name: '阅读',
        categoryId: 'c1',
        type: TargetType.timePoint,
        color: const Color(0xFF445566),
        period: '每天',
        updatedAt: 123,
      );
      final normalized = TargetValidation.normalize(source);

      expect(normalized.id, 'legacy-id');
      expect(normalized.updatedAt, 123);
      expect(normalized.color, const Color(0xFF445566));
      expect(normalized.type, TargetType.timePoint);
      expect(normalized.categoryId, 'c1');
    });

    test('幂等且保持顺序', () {
      final first = _target(id: 'a', durationHours: 1);
      final second = _target(id: 'b', durationHours: 2);
      final once = TargetValidation.normalizeAll([first, second]);
      final twice = TargetValidation.normalizeAll(once);

      expect(once.map((t) => t.id), ['a', 'b']);
      expect(twice.map((t) => t.id), ['a', 'b']);
      expect(twice.first.durationHours, once.first.durationHours);
    });

    test('合法目标归一化前后业务内容不变', () {
      final targets = [
        _target(
          id: 'duration',
          type: TargetType.duration,
          durationHours: 2.5,
          period: '每3天',
        ),
        _target(
          id: 'frequency',
          type: TargetType.frequency,
          frequencyCount: 3,
          period: '9天内',
        ),
        _target(
          id: 'time-point',
          type: TargetType.timePoint,
          targetTime: '09:00',
          startTime: '08:00',
          endTime: '10:00',
          period: '2026-01-01~2026-02-01',
        ),
      ];

      for (final target in targets) {
        expect(TargetValidation.normalize(target).toJson(), target.toJson());
      }
    });
  });
}
