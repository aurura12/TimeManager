import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:time_manager/services/schedule_day_pull.dart';
import 'package:time_manager/services/schedule_gitee_service.dart';
import 'package:time_manager/services/schedule_sync_dependencies.dart';

ScheduleSyncDependencies _deps(
    Future<ScheduleGiteePullResult> Function() pull) {
  return ScheduleSyncDependencies(
    loadToken: () async => 'token',
    listPaths: ({required token, required userCode}) async =>
        ScheduleGiteeListWithShaResult.success(const {}),
    pullDay: ({required token, required dateKey, required userCode}) => pull(),
  );
}

String _content(List<Map<String, dynamic>> slots) =>
    jsonEncode({'updated_at': 1, 'slots': slots});

void main() {
  const day = '2026-09-10';

  test('远端没有这一天：notFound，不算失败原因里的错误', () async {
    final result = await pullScheduleDayInto(
      dependencies: _deps(() async => ScheduleGiteePullResult.notFound()),
      token: 't',
      dateKey: day,
      userCode: 'g',
      localEntries: const [],
    );
    expect(result.failure, ScheduleDayPullFailure.notFound);
    expect(result.success, isFalse);
  });

  test('请求失败时带出错误信息', () async {
    final result = await pullScheduleDayInto(
      dependencies: _deps(() async => ScheduleGiteePullResult.error('500')),
      token: 't',
      dateKey: day,
      userCode: 'g',
      localEntries: const [],
    );
    expect(result.failure, ScheduleDayPullFailure.requestFailed);
    expect(result.error, '500');
  });

  test('远端含非法记录时拒绝应用', () async {
    final result = await pullScheduleDayInto(
      dependencies: _deps(
        () async => ScheduleGiteePullResult.success(
          _content([
            {'i': 0, 'l': null},
          ]),
          'sha-1',
        ),
      ),
      token: 't',
      dateKey: day,
      userCode: 'g',
      localEntries: const [],
    );
    expect(result.failure, ScheduleDayPullFailure.invalidRemote);
    expect(result.error, isNotNull);
  });

  test('远端有新内容：合并后 changed=true 并带回条目', () async {
    final result = await pullScheduleDayInto(
      dependencies: _deps(
        () async => ScheduleGiteePullResult.success(
          _content([
            {'i': 2, 'l': '阅读', 'ts': 2000},
          ]),
          'sha-2',
        ),
      ),
      token: 't',
      dateKey: day,
      userCode: 'g',
      localEntries: const [],
    );

    expect(result.success, isTrue);
    expect(result.changed, isTrue);
    expect(result.remoteEntryCount, 1);
    expect(result.mergedEntries.single['l'], '阅读');
    expect(result.sha, 'sha-2');
  });

  test('远端内容与本地等价：changed=false', () async {
    final local = [
      {'i': 2, 'l': '阅读', 'ts': 2000},
    ];
    final result = await pullScheduleDayInto(
      dependencies: _deps(
        () async => ScheduleGiteePullResult.success(_content(local), 'sha-3'),
      ),
      token: 't',
      dateKey: day,
      userCode: 'g',
      localEntries: local,
    );

    expect(result.success, isTrue);
    expect(result.changed, isFalse);
  });

  test('身份已切换：取消且不发起请求', () async {
    var pulled = false;
    final result = await pullScheduleDayInto(
      dependencies: _deps(() async {
        pulled = true;
        return ScheduleGiteePullResult.notFound();
      }),
      token: 't',
      dateKey: day,
      userCode: 'g',
      localEntries: const [],
      canContinue: () => false,
    );

    expect(result.failure, ScheduleDayPullFailure.cancelled);
    expect(pulled, isFalse);
  });
}
