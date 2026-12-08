import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:time_manager/contracts/diary_remote_source.dart';
import 'package:time_manager/models/diary_kind.dart';
import 'package:time_manager/models/sync_center_state.dart';
import 'package:time_manager/providers/controllers/diary_auto_push_scheduler.dart';
import 'package:time_manager/providers/controllers/diary_draft_controller.dart';
import 'package:time_manager/providers/controllers/diary_remote_context_controller.dart';
import 'package:time_manager/providers/controllers/diary_remote_index.dart';
import 'package:time_manager/services/diary_auto_sync_service.dart';
import 'package:time_manager/services/diary_gitee_service.dart';
import 'package:time_manager/services/sync_status_coordinator.dart';

class _FakeSource implements DiaryRemoteSource {
  _FakeSource({
    this.pathShaMap = const {},
    this.raw = '',
  });

  Map<String, String> pathShaMap;
  String raw;
  String sha = 'sha1';
  bool fail = false;
  bool notFound = false;

  int listCalls = 0;
  int pullCalls = 0;
  Completer<void>? gate;

  @override
  Future<DiaryGiteeListWithShaResult> listPaths({required String token}) async {
    listCalls++;
    return DiaryGiteeListWithShaResult.success(pathShaMap);
  }

  @override
  Future<DiaryGiteePullResult> pull({
    required String token,
    required String path,
  }) async {
    pullCalls++;
    if (gate != null) await gate!.future;
    if (fail) return DiaryGiteePullResult.error('boom');
    if (notFound) return DiaryGiteePullResult.notFound();
    return DiaryGiteePullResult.success(raw, sha);
  }
}

class _NoopAutoSync extends DiaryAutoSyncService {
  @override
  Future<SyncOperationResult?> flush({SyncStatusCoordinator? coordinator}) async =>
      null;
}

class _Harness {
  _Harness(this.source) {
    index.token = 'token';
    draft = DiaryDraftController(saveDelay: const Duration(hours: 1));
    push = DiaryAutoPushScheduler(
      autoSync: _NoopAutoSync(),
      statusCoordinator: null,
      syncScope: () => 'g:gitee',
      contextKey: () => ctx.contextKey(),
      onConflictDetected: () {},
      onSynced: () {},
      delay: const Duration(hours: 1),
    );
    ctx = DiaryRemoteContextController(
      index: index,
      draft: draft,
      autoPush: push,
      kind: () => kind,
      date: () => date,
      onChanged: () {},
    );
  }

  final _FakeSource source;
  late final DiaryRemoteIndex index = DiaryRemoteIndex(source: source);
  final DiaryKind kind = DiaryKind.g;
  final DateTime date = DateTime(2026, 12, 8);
  late final DiaryDraftController draft;
  late final DiaryAutoPushScheduler push;
  late final DiaryRemoteContextController ctx;

}

String _markdown(String body) =>
    '---\ndate: 2026-12-08 09:00:00\n---\n$body';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });


  test('没有 token 时不发任何远端请求', () async {
    final source = _FakeSource();
    final index = DiaryRemoteIndex(source: source);
    final draft = DiaryDraftController(saveDelay: const Duration(hours: 1));
    final push = DiaryAutoPushScheduler(
      autoSync: _NoopAutoSync(),
      statusCoordinator: null,
      syncScope: () => 'g:gitee',
      contextKey: () => 'g_20261208',
      onConflictDetected: () {},
      onSynced: () {},
    );
    final ctx = DiaryRemoteContextController(
      index: index,
      draft: draft,
      autoPush: push,
      kind: () => DiaryKind.g,
      date: () => DateTime(2026, 12, 8),
      onChanged: () {},
    );

    await ctx.refresh(forcePathRefresh: true);

    expect(source.listCalls, 0);
    expect(source.pullCalls, 0);
  });

  test('本地不脏时用远端内容覆盖编辑器并记基线', () async {
    final source = _FakeSource(
      pathShaMap: {'diary/G2026年12月8日.md': 'sha1'},
      raw: _markdown('远端正文'),
    );
    final h = _Harness(source);
    h.index.applyListing(source.pathShaMap);

    await h.ctx.refresh(forcePathRefresh: false);

    expect(h.draft.body.text, '远端正文');
    expect(h.index.baselines['g_20261208']?.sha, 'sha1');
    expect(h.ctx.conflicts, isEmpty);
  });

  test('本地有改动且远端已变时记冲突，不动编辑器', () async {
    final source = _FakeSource(
      pathShaMap: {'diary/G2026年12月8日.md': 'sha1'},
      raw: _markdown('远端正文'),
    );
    final h = _Harness(source);
    h.index.applyListing(source.pathShaMap);
    h.draft.replaceBody('本地正文');
    h.push.markDirty();

    await h.ctx.refresh(forcePathRefresh: false);

    expect(h.ctx.conflicts.containsKey('g_20261208'), isTrue);
    expect(h.draft.body.text, '本地正文');
    expect(h.push.isDirty, isTrue);
  });

  test('本地有改动但内容与远端一致时不记冲突', () async {
    final source = _FakeSource(
      pathShaMap: {'diary/G2026年12月8日.md': 'sha1'},
      raw: _markdown('同一份正文'),
    );
    final h = _Harness(source);
    h.index.applyListing(source.pathShaMap);
    h.draft.replaceBody('同一份正文');
    h.push.markDirty();

    await h.ctx.refresh(forcePathRefresh: false);

    expect(h.ctx.conflicts, isEmpty);
    expect(h.index.baselines['g_20261208']?.sha, 'sha1',
        reason: '正文一致时补一条基线，避免每次打开都重新比对');
  });

  test('请求作废后迟到的远端结果不会覆盖编辑器', () async {
    final source = _FakeSource(
      pathShaMap: {'diary/G2026年12月8日.md': 'sha1'},
      raw: _markdown('远端正文'),
    );
    final h = _Harness(source);
    h.index.applyListing(source.pathShaMap);
    source.gate = Completer<void>();

    final pending = h.ctx.refresh(forcePathRefresh: false);
    while (source.pullCalls == 0) {
      await Future<void>.delayed(Duration.zero);
    }
    h.ctx.beginRequest();
    source.gate!.complete();
    await pending;

    expect(h.draft.body.text, isEmpty);
    expect(h.index.baselines, isEmpty);
  });
}
