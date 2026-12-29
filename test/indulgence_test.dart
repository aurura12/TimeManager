import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:time_manager/models/daily_record_document.dart';
import 'package:time_manager/models/daily_time_record.dart';
import 'package:time_manager/models/diary_kind.dart';
import 'package:time_manager/models/sync_center_state.dart';
import 'package:time_manager/providers/indulgence_provider.dart';
import 'package:time_manager/services/app_identity_service.dart';
import 'package:time_manager/services/daily_record_sync_dependencies.dart';
import 'package:time_manager/services/gitee_contents_api.dart';
import 'package:time_manager/services/wake_up_local_store.dart';
import 'package:time_manager/theme/app_theme.dart';
import 'package:time_manager/widgets/indulgence_card.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final now = DateTime(2026, 1, 5, 15, 20);
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AppIdentityService.resetForTesting();
    AppIdentityService.adoptManualKind(DiaryKind.g);
  });
  tearDown(AppIdentityService.resetForTesting);

  test('跨年按自然日统计，重复点击只记一天，起床数据独立', () async {
    final provider = IndulgenceProvider(clock: () => now);
    addTearDown(provider.dispose);
    await provider.ready;
    for (final offset in [0, 6, 7, 29, 30]) {
      await provider.record(DateTime(2026, 1, 5 - offset),
          expectedKind: DiaryKind.g);
    }
    await provider.markToday(DiaryKind.g);
    expect(provider.recordFor(now)!.timeLabel, '00:00');
    expect(provider.recentRecords(now), hasLength(2));
    expect(provider.last30Days(now), 4);
    expect(
        provider.monthlyRecords(now).map((month, records) =>
            MapEntry(month, records.map((r) => r.time.day).toList())),
        {
          '2026-01': [5],
          '2025-12': [30, 29, 7, 6]
        });
    expect((await WakeUpLocalStore().load(DiaryKind.g)).isEmpty, isTrue);
  });

  test('晶晶只能拉取乖乖文档，切回乖乖后才能上传离线记录和撤销', () async {
    final yesterday = DailyTimeRecord(DateTime(2026, 1, 4), updatedAt: 1);
    var remote = DailyRecordDocument(records: {yesterday.dateKey: yesterday});
    final requests = <http.Request>[];
    final client = MockClient((request) async {
      requests.add(request);
      if (request.method == 'GET') {
        return http.Response(
            jsonEncode({
              'sha': 'existing',
              'content': base64Encode(utf8.encode(remote.encode())),
              'encoding': 'base64',
            }),
            200);
      }
      final body = jsonDecode(request.body);
      remote = DailyRecordDocument.decode(
          utf8.decode(base64Decode(body['content'])),
          allowLegacy: false);
      return http.Response('{"content":{"sha":"next"}}', 200);
    });
    addTearDown(client.close);
    final service = DailyRecordGiteeService(
      directory: IndulgenceProvider.folder,
      api: GiteeContentsApi(owner: 'owner', repo: 'repo', client: client),
    );
    final provider = IndulgenceProvider(
        clock: () => now,
        autoSync: false,
        syncDependencies: DailyRecordSyncDependencies(
            loadToken: () async => 'test',
            pull: service.pull,
            push: service.push));
    addTearDown(provider.dispose);
    await provider.ready;
    await provider.markToday(DiaryKind.g);
    AppIdentityService.adoptManualKind(DiaryKind.j);
    await provider.reload();
    expect(provider.canRecord, isFalse);
    expect(provider.hasPendingSync, isFalse);
    expect((await provider.synchronize()).status, SyncModuleStatus.success);
    expect(provider.recordsInRange(), hasLength(2));
    await expectLater(provider.markToday(DiaryKind.j), throwsStateError);
    await expectLater(provider.markToday(DiaryKind.g), throwsStateError);
    await expectLater(
        provider.remove(now, expectedKind: DiaryKind.j), throwsStateError);
    await expectLater(provider.restore(yesterday, expectedKind: DiaryKind.j),
        throwsStateError);
    await expectLater(
        provider.record(yesterday.time, expectedKind: DiaryKind.j),
        throwsStateError);
    expect(requests.map((r) => r.method), ['GET']);
    AppIdentityService.adoptManualKind(DiaryKind.g);
    await provider.reload();
    expect(provider.hasPendingSync, isTrue);
    expect((await provider.synchronize()).status, SyncModuleStatus.success);
    expect(remote.records, hasLength(2));
    await provider.remove(now, expectedKind: DiaryKind.g);
    await provider.synchronize();
    expect(remote.deletedDates, contains('2026-01-05'));
    expect(remote.records.keys, [yesterday.dateKey]);
    await provider.record(DateTime(2025, 12, 31, 20),
        expectedKind: DiaryKind.g);
    await provider.synchronize();
    expect(remote.records['2025-12-31']!.timeLabel, '20:00');
    await provider.record(DateTime(2025, 12, 31, 21, 15),
        expectedKind: DiaryKind.g);
    await provider.synchronize();
    expect(remote.records['2025-12-31']!.timeLabel, '21:15');
    expect(remote.records, hasLength(2));
    expect(
        requests
            .every((r) => r.url.path.endsWith('/contents/indulgence/g.json')),
        isTrue);
  });

  testWidgets('乖乖可以记录和撤销，晶晶只看当日状态与每月明细', (tester) async {
    final provider = IndulgenceProvider(clock: () => now);
    addTearDown(provider.dispose);
    await provider.ready;
    await tester.pumpWidget(ChangeNotifierProvider.value(
      value: provider,
      child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(
            body: SingleChildScrollView(
                child: SizedBox(width: 320, child: IndulgenceCard())),
          )),
    ));
    await tester.tap(find.text('今天放纵了'));
    await tester.pumpAndSettle();
    expect(find.text('今天已记录 · 15:20'), findsOneWidget);
    await tester.tap(find.text('撤销今天的记录'));
    await tester.pumpAndSettle();
    expect(find.text('0 天'), findsNWidgets(3));
    await tester.tap(find.text('今天放纵了'));
    await tester.pumpAndSettle();
    AppIdentityService.adoptManualKind(DiaryKind.j);
    await tester.pumpAndSettle();
    expect(find.text('只读'), findsOneWidget);
    expect(find.text('补填记录'), findsNothing);
    expect(find.text('修改时间'), findsNothing);
    expect(find.text('今天放纵了'), findsNothing);
    expect(find.text('撤销今天的记录'), findsNothing);
    await tester.tap(find.text('每月明细'));
    await tester.pumpAndSettle();
    expect(find.text('2026-01 · 1 天'), findsOneWidget);
    expect(find.text('5 日'), findsOneWidget);
    expect(find.byIcon(Icons.edit_outlined), findsNothing);
    expect(find.byIcon(Icons.delete_outline), findsNothing);
  });

  testWidgets('补填历史日期，按月修改和删除，滚轮打开后切身份不能保存', (tester) async {
    final provider = IndulgenceProvider(clock: () => now);
    addTearDown(provider.dispose);
    await provider.ready;
    await tester.pumpWidget(ChangeNotifierProvider.value(
      value: provider,
      child: MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(
            body: SingleChildScrollView(
          child: SizedBox(width: 320, child: IndulgenceCard()),
        )),
      ),
    ));
    Future<void> tap(Finder target) async {
      await tester.ensureVisible(target);
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    final input = find.byKey(const ValueKey('time-wheel-input'));
    final edit = find.byKey(const ValueKey('indulgence-edit-2026-01-04'));
    await tap(find.text('补填记录'));
    await tap(find.text('下一步'));
    expect(find.text('补填1月4日放纵时间'), findsOneWidget);
    await tester.enterText(input, '20:15');
    await tap(find.text('确定'));
    expect(find.text('1 天'), findsNWidgets(3));
    expect(provider.recordFor(now), isNull);
    await tap(find.text('每月明细'));
    expect(find.text('20:15'), findsOneWidget);
    await tap(edit);
    await tester.enterText(input, '21:30');
    await tap(find.text('确定'));
    expect(find.text('21:30'), findsOneWidget);
    expect(provider.recordsInRange(), hasLength(1));
    await tap(edit);
    await tester.enterText(input, '10:45');
    AppIdentityService.adoptManualKind(DiaryKind.j);
    await tester.pumpAndSettle();
    await tap(find.text('确定'));
    expect(provider.recordsInRange().single.timeLabel, '21:30');
    expect(edit, findsNothing);
    AppIdentityService.adoptManualKind(DiaryKind.g);
    await tester.pumpAndSettle();
    await tap(find.byTooltip('删除2026-01-04的放纵记录'));
    await tap(find.text('删除'));
    expect(provider.recordsInRange(), isEmpty);
    expect(find.text('0 天'), findsNWidgets(3));
  });
}
