import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:time_manager/services/schedule_diff_message.dart';

String _remote(List<Map<String, dynamic>> slots) =>
    jsonEncode({'updated_at': 1, 'slots': slots});

void main() {
  test('新增单条：带时间与标签', () {
    final message = buildScheduleDiffMessage(
      userLabel: '乖乖',
      dateKey: '2026-10-01',
      oldContent: null,
      newEntries: [
        {'i': 54, 'l': '工作', 'ts': 1},
      ],
    );

    expect(message, '日程(乖乖): 2026-10-01\n新增: 09:00 工作');
  });

  test('连续槽位合并为一个时间段', () {
    final message = buildScheduleDiffMessage(
      userLabel: '晶晶',
      dateKey: '2026-10-01',
      oldContent: null,
      newEntries: [
        {'i': 54, 'l': '会议', 'ts': 1},
        {'i': 55, 'l': '会议', 'ts': 1},
        {'i': 56, 'l': '会议', 'ts': 1},
      ],
    );

    expect(message, contains('新增: 09:00-09:30 会议'));
  });

  test('删除旧条目与标签修改分别归类', () {
    final message = buildScheduleDiffMessage(
      userLabel: '乖乖',
      dateKey: '2026-10-02',
      oldContent: _remote([
        {'i': 54, 'l': '旧名', 'ts': 1},
        {'i': 60, 'l': '要删的', 'ts': 1},
      ]),
      newEntries: [
        {'i': 54, 'l': '新名', 'ts': 2},
      ],
    );

    expect(message, contains('删除: 10:00 要删的'));
    expect(message, contains('修改: 09:00 旧名 → 新名'));
  });

  test('墓碑把旧槽位算作删除', () {
    final message = buildScheduleDiffMessage(
      userLabel: '乖乖',
      dateKey: '2026-10-03',
      oldContent: _remote([
        {'i': 54, 'l': '工作', 'ts': 1},
      ]),
      newEntries: [
        {'i': 54, 'del': true, 'ts': 2},
      ],
    );

    expect(message, contains('删除: 09:00 工作'));
  });

  test('超过三条折叠成等 N 条', () {
    final entries = [
      for (var index = 0; index < 4; index++)
        {'i': 6 + index * 2, 'l': '事件$index', 'ts': 1},
    ];
    final message = buildScheduleDiffMessage(
      userLabel: '乖乖',
      dateKey: '2026-10-04',
      oldContent: null,
      newEntries: entries,
    );

    expect(message, contains('等4条'));
    expect(message, isNot(contains('事件3')));
  });

  test('没有变化时列出当天全部日程', () {
    final slots = [
      {'i': 54, 'l': '工作', 'ts': 1},
      {'i': 60, 'l': '运动', 'ts': 1},
    ];
    final message = buildScheduleDiffMessage(
      userLabel: '乖乖',
      dateKey: '2026-10-05',
      oldContent: _remote(slots),
      newEntries: slots,
    );

    expect(message, contains('日程(乖乖): 2026-10-05'));
    expect(message, contains('09:00 工作'));
    expect(message, contains('10:00 运动'));
  });

  test('旧裸数组格式也能对比', () {
    final message = buildScheduleDiffMessage(
      userLabel: '乖乖',
      dateKey: '2026-10-06',
      oldContent: jsonEncode([
        {'i': 54, 'l': '工作'},
      ]),
      newEntries: [
        {'i': 54, 'l': '工作2', 'ts': 2},
      ],
    );

    expect(message, contains('修改: 09:00 工作 → 工作2'));
  });
}
