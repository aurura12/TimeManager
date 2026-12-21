import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:time_manager/models/diary_kind.dart';
import 'package:time_manager/models/diary_remote_results.dart';
import 'package:time_manager/providers/controllers/diary_peer_preview_controller.dart';

typedef _PathsCall = Future<List<String>?> Function(
    {required bool forceRefresh});

DiaryPeerPreviewController _controller({
  String? token = 'token',
  String? local,
  bool pending = false,
  required _PathsCall loadPaths,
  Future<DiaryGiteePullResult> Function(String path)? pull,
  String? pinnedPath,
  Future<String?> Function()? loadToken,
  Future<String?> Function(DiaryKind kind, DateTime date)? loadDraft,
}) {
  return DiaryPeerPreviewController(
    loadToken: loadToken ?? () async => token,
    loadDraft: loadDraft ?? (_, __) async => local,
    isPending: (_, __) async => pending,
    loadPaths: loadPaths,
    pull:
        pull ?? (path) async => DiaryGiteePullResult.success('正文', 'sha-$path'),
    pinnedPath: (_, __) => pinnedPath,
  );
}

Future<void> _settle() async {
  for (var i = 0; i < 8; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  final day = DateTime(2026, 12, 20);

  test('本机有未上传修改时直接展示本机内容，不去拉云端', () async {
    var listCalls = 0;
    var pullCalls = 0;
    final c = _controller(
      local: '刚写下的本机版本',
      pending: true,
      loadPaths: ({required forceRefresh}) async {
        listCalls++;
        return ['G🛹2026年12月20日.md'];
      },
      pull: (_) async {
        pullCalls++;
        return DiaryGiteePullResult.success('云端旧版本', 'sha');
      },
    );

    c.show(DiaryKind.g, day);
    await _settle();

    expect(c.snapshot.status, DiaryPeerPreviewStatus.localPending);
    expect(c.snapshot.body, '刚写下的本机版本');
    expect(c.snapshot.message, '本机有未上传的修改');
    expect(listCalls, 0);
    expect(pullCalls, 0);
  });

  test('本机没有待上传修改时展示云端最新，并去掉 front matter', () async {
    final c = _controller(
      local: '本机旧版本',
      loadPaths: ({required forceRefresh}) async => ['G🛹2026年12月20日.md'],
      pull: (path) async => DiaryGiteePullResult.success(
        '---\ndate: 2026-12-20 21:00:00\n---\n云端最新正文',
        'sha-1',
      ),
    );

    c.show(DiaryKind.g, day);
    await _settle();

    expect(c.snapshot.status, DiaryPeerPreviewStatus.remote);
    expect(c.snapshot.body, '云端最新正文');
    expect(c.snapshot.message, '来自云端');
  });

  test('没有云端凭据时退回本机内容；本机也没有就说明未连接云端', () async {
    var listCalls = 0;
    final withLocal = _controller(
      token: null,
      local: '只存在本机',
      loadPaths: ({required forceRefresh}) async {
        listCalls++;
        return const [];
      },
    );
    withLocal.show(DiaryKind.g, day);
    await _settle();
    expect(withLocal.snapshot.status, DiaryPeerPreviewStatus.localOnly);
    expect(withLocal.snapshot.body, '只存在本机');
    expect(withLocal.snapshot.message, '未连接云端，显示本机内容');
    expect(listCalls, 0);

    final withoutLocal = _controller(
      token: '  ',
      loadPaths: ({required forceRefresh}) async => fail('没有凭据不该拉清单'),
    );
    withoutLocal.show(DiaryKind.j, day);
    await _settle();
    expect(withoutLocal.snapshot.status, DiaryPeerPreviewStatus.empty);
    expect(withoutLocal.snapshot.message, '未连接云端，本机也没有这一天的日记');
  });

  test('云端失败时优先显示本机内容，本机没有则给可重试的失败态', () async {
    final fallback = _controller(
      local: '本机缓存',
      loadPaths: ({required forceRefresh}) async => null,
    );
    fallback.show(DiaryKind.g, day);
    await _settle();
    expect(fallback.snapshot.status, DiaryPeerPreviewStatus.localOnly);
    expect(fallback.snapshot.message, '网络不可用，显示本机内容');

    final noContent = _controller(
      loadPaths: ({required forceRefresh}) async => ['G🛹2026年12月20日.md'],
      pull: (_) async => DiaryGiteePullResult.error('offline'),
    );
    noContent.show(DiaryKind.g, day);
    await _settle();
    expect(noContent.snapshot.status, DiaryPeerPreviewStatus.unavailable);
    expect(noContent.snapshot.canRetry, isTrue);
  });

  test('清单缓存里暂时没有时，强制再看一次最新清单', () async {
    var calls = 0;
    final c = _controller(
      loadPaths: ({required forceRefresh}) async {
        calls++;
        if (!forceRefresh) return const [];
        return ['J🕊️2026年12月20日.md'];
      },
      pull: (_) async => DiaryGiteePullResult.success('后来才出现的日记', 'sha'),
    );

    c.show(DiaryKind.j, day);
    await _settle();

    expect(calls, 2);
    expect(c.snapshot.status, DiaryPeerPreviewStatus.remote);
    expect(c.snapshot.body, '后来才出现的日记');
  });

  test('同一天多篇文件时先认明确选过的，否则显示歧义而不乱挑', () async {
    const paths = [
      'diary/G🛹2026年12月20日.md',
      'archive/G🛹2026年12月20日 晚.md',
    ];
    var pulled = '';
    Future<DiaryGiteePullResult> pull(String path) async {
      pulled = path;
      return DiaryGiteePullResult.success('选中的正文', 'sha');
    }

    final ambiguous = _controller(
      local: '本机内容',
      loadPaths: ({required forceRefresh}) async => paths,
      pull: pull,
    );
    ambiguous.show(DiaryKind.g, day);
    await _settle();
    expect(ambiguous.snapshot.status, DiaryPeerPreviewStatus.ambiguous);
    expect(pulled, isEmpty);

    final pinned = _controller(
      loadPaths: ({required forceRefresh}) async => paths,
      pull: pull,
      pinnedPath: 'archive/G🛹2026年12月20日 晚.md',
    );
    pinned.show(DiaryKind.g, day);
    await _settle();
    expect(pinned.snapshot.status, DiaryPeerPreviewStatus.remote);
    expect(pulled, 'archive/G🛹2026年12月20日 晚.md');
  });

  test('切日期或关掉并排后，迟到的旧结果直接丢弃', () async {
    final firstPull = Completer<DiaryGiteePullResult>();
    final c = _controller(
      loadPaths: ({required forceRefresh}) async =>
          ['G🛹2026年12月20日.md', 'G🛹2026年12月21日.md'],
      pull: (path) => path.contains('20日')
          ? firstPull.future
          : Future.value(DiaryGiteePullResult.success('新一天的正文', 'sha')),
    );

    c.show(DiaryKind.g, day);
    await _settle();
    expect(c.snapshot.status, DiaryPeerPreviewStatus.loading);

    c.show(DiaryKind.g, day.add(const Duration(days: 1)));
    await _settle();
    expect(c.snapshot.body, '新一天的正文');

    firstPull.complete(DiaryGiteePullResult.success('迟到的旧正文', 'sha'));
    await _settle();
    expect(c.snapshot.body, '新一天的正文');

    c.hide();
    expect(c.snapshot.status, DiaryPeerPreviewStatus.idle);
  });

  test('已经被取代的旧请求即使报错，也不会盖掉新日期的内容', () async {
    final firstPull = Completer<DiaryGiteePullResult>();
    final c = _controller(
      loadPaths: ({required forceRefresh}) async =>
          ['G🛹2026年12月20日.md', 'G🛹2026年12月21日.md'],
      pull: (path) => path.contains('20日')
          ? firstPull.future
          : Future.value(DiaryGiteePullResult.success('新一天的正文', 'sha')),
    );

    c.show(DiaryKind.g, day);
    await _settle();
    c.show(DiaryKind.g, day.add(const Duration(days: 1)));
    await _settle();
    expect(c.snapshot.body, '新一天的正文');

    firstPull.completeError(StateError('旧请求失败'));
    await _settle();
    expect(c.snapshot.status, DiaryPeerPreviewStatus.remote);
    expect(c.snapshot.body, '新一天的正文');
  });

  test('显示目标没变时不重复拉取，手动刷新会强制重拉', () async {
    var listCalls = 0;
    final c = _controller(
      loadPaths: ({required forceRefresh}) async {
        listCalls++;
        return ['G🛹2026年12月20日.md'];
      },
    );

    c.show(DiaryKind.g, day);
    await _settle();
    c.show(DiaryKind.g, DateTime(2026, 12, 20));
    await _settle();
    expect(listCalls, 1);

    c.refresh();
    await _settle();
    expect(listCalls, 2);
  });
}
