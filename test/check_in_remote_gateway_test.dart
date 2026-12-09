import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:time_manager/models/check_in_document.dart';
import 'package:time_manager/models/check_in_goal.dart';
import 'package:time_manager/services/check_in_gitee_service.dart';
import 'package:time_manager/services/check_in_remote_gateway.dart';

CheckInGoal _goal(String id) {
  return CheckInGoal(
    id: id,
    ownerId: 'u',
    ownerEmail: 'u@example.com',
    ownerDisplayName: 'U',
    name: id,
    description: '',
    color: const Color(0xFF000000),
    icon: Icons.flag,
    period: CheckInPeriod.daily,
    targetCount: 1,
  );
}

http.Response _documentResponse(CheckInDocument document, {String sha = 'sha1'}) {
  return http.Response(
    jsonEncode({
      'content': base64Encode(utf8.encode(document.toMarkdown())),
      'sha': sha,
    }),
    200,
  );
}

CheckInRemoteGateway _gateway() {
  return CheckInRemoteGateway(tokenLoader: () async => 'token');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    CheckInGiteeService.useClientForTesting(null);
  });

  test('远端不存在时返回 notFound', () async {
    CheckInGiteeService.useClientForTesting(
      MockClient((_) async => http.Response('', 404)),
    );

    final pull = await _gateway().pullDocument(token: 'token');

    expect(pull.notFound, isTrue);
    expect(pull.success, isFalse);
  });

  test('远端存在时解析文档并透传 sha', () async {
    final remote = CheckInDocument(goals: [_goal('g1')], records: const []);
    CheckInGiteeService.useClientForTesting(
      MockClient((_) async => _documentResponse(remote, sha: 'sha-9')),
    );

    final pull = await _gateway().pullDocument(token: 'token');

    expect(pull.success, isTrue);
    expect(pull.sha, 'sha-9');
    expect(pull.remote!.goals.single.id, 'g1');
  });

  test('内容不是 JSON 对象时返回 parseError', () async {
    CheckInGiteeService.useClientForTesting(
      MockClient(
        (_) async => http.Response(
          jsonEncode({
            'content': base64Encode(utf8.encode('[1,2]')),
            'sha': 'sha1',
          }),
          200,
        ),
      ),
    );

    final pull = await _gateway().pullDocument(token: 'token');

    expect(pull.success, isFalse);
    expect(pull.parseError, isNotNull);
  });

  test('写前拉取：远端不存在时 merged 等于本地', () async {
    CheckInGiteeService.useClientForTesting(
      MockClient((_) async => http.Response('', 404)),
    );
    final local = CheckInDocument(goals: [_goal('local')], records: const []);

    final pull = await _gateway().pullForWrite(token: 'token', local: local);

    expect(pull.notFound, isTrue);
    expect(pull.merged!.goals.single.id, 'local');
  });

  test('写前拉取：成功时合并本地与远端', () async {
    final remote = CheckInDocument(goals: [_goal('remote')], records: const []);
    CheckInGiteeService.useClientForTesting(
      MockClient((_) async => _documentResponse(remote)),
    );
    final local = CheckInDocument(goals: [_goal('local')], records: const []);

    final pull = await _gateway().pullForWrite(token: 'token', local: local);

    expect(pull.success, isTrue);
    expect(pull.merged!.goals.map((g) => g.id).toSet(), {'local', 'remote'});
  });

  test('推送使用 PUT 并携带预期 sha', () async {
    http.Request? captured;
    CheckInGiteeService.useClientForTesting(
      MockClient((request) async {
        captured = request;
        return http.Response(
          jsonEncode({
            'content': {'sha': 'new-sha'},
          }),
          200,
        );
      }),
    );

    final result = await _gateway().pushDocument(
      token: 'token',
      document: CheckInDocument(goals: [_goal('g1')], records: const []),
      expectedSha: 'sha-1',
      expectNotFound: false,
      commitMessage: 'check-in: test',
    );

    expect(result.success, isTrue);
    expect(captured!.method, 'PUT');
    expect(jsonDecode(captured!.body)['sha'], 'sha-1');
  });
}
