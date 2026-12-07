import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:time_manager/services/schedule_day_push.dart';

String _remote(List<Map<String, dynamic>> slots) =>
    jsonEncode({'updated_at': 1, 'slots': slots});

void main() {
  test('远端非法时中止，不产生推送正文', () {
    final plan = planScheduleDayPush(
      localEntries: [
        {'i': 0, 'l': '工作', 'ts': 100},
      ],
      remoteContent: _remote([
        {'i': 0, 'l': null},
      ]),
    );

    expect(plan.failure, SchedulePushFailure.invalidRemote);
    expect(plan.error, isNotNull);
    expect(plan.content, isNull);
  });

  test('本地条目非法导致合并结果非法时中止', () {
    final plan = planScheduleDayPush(
      localEntries: [
        {'i': 0, 'l': ''},
      ],
      remoteContent: null,
    );

    expect(plan.failure, SchedulePushFailure.invalidMerged);
    expect(plan.content, isNull);
  });

  test('远端缺失且本地有内容：生成带 updated_at 的正文', () {
    final plan = planScheduleDayPush(
      localEntries: [
        {'i': 3, 'l': '阅读', 'ts': 500},
      ],
      remoteContent: null,
      nowMs: 1234,
    );

    expect(plan.action, SchedulePushAction.push);
    expect(plan.failure, SchedulePushFailure.none);
    final decoded = jsonDecode(plan.content!) as Map<String, dynamic>;
    expect(decoded['updated_at'], 1234);
    expect((decoded['slots'] as List).single['l'], '阅读');
  });

  test('与远端等价：不上传，但带回合并结果供写回判断', () {
    final same = [
      {'i': 1, 'l': '工作', 'ts': 100},
    ];
    final plan = planScheduleDayPush(
      localEntries: same,
      remoteContent: _remote(same),
    );

    expect(plan.action, SchedulePushAction.writeBackOnly);
    expect(plan.failure, SchedulePushFailure.none);
    expect(plan.entries.single['l'], '工作');
    expect(plan.content, isNull);
  });

  test('本地清空、远端仍有内容：推送空 slots 表达删除意图', () {
    final plan = planScheduleDayPush(
      localEntries: const [],
      remoteContent: _remote([
        {'i': 1, 'l': '工作', 'ts': 100},
      ]),
      nowMs: 999,
    );

    expect(plan.action, SchedulePushAction.push);
    final decoded = jsonDecode(plan.content!) as Map<String, dynamic>;
    expect(decoded['slots'], isEmpty);
    expect(decoded['updated_at'], 999);
  });

  test('双方都有对方缺失的槽位：合并后再推送', () {
    final plan = planScheduleDayPush(
      localEntries: [
        {'i': 1, 'l': '本地', 'ts': 200},
      ],
      remoteContent: _remote([
        {'i': 2, 'l': '远端', 'ts': 100},
      ]),
      nowMs: 7,
    );

    expect(plan.action, SchedulePushAction.push);
    expect(plan.entries.map((e) => e['l']), containsAll(['本地', '远端']));
  });
}
