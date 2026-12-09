import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:time_manager/models/diary_kind.dart';
import 'package:time_manager/providers/controllers/diary_remote_index.dart';
import 'package:time_manager/services/diary_local_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('applyListing 按路径倒序并刷新缓存时间', () {
    final index = DiaryRemoteIndex();
    index.applyListing({
      'a/2026.md': 'sha1',
      'a/2027.md': 'sha2',
    });

    expect(index.paths, ['a/2027.md', 'a/2026.md']);
    expect(index.listingAvailable, isTrue);
    expect(index.isCacheFresh(), isTrue);
    expect(index.hasToken, isFalse);
  });

  test('rememberPathSha 会补进路径清单并去重', () {
    final index = DiaryRemoteIndex();
    index.applyListing({'b.md': 's1'});
    index.rememberPathSha('a.md', 's2');
    index.rememberPathSha('a.md', 's3');

    expect(index.paths, ['b.md', 'a.md']);
    expect(index.pathShas['a.md'], 's3');
  });

  test('saveBaseline 同时更新内存与落盘', () async {
    final index = DiaryRemoteIndex();
    final date = DateTime(2026, 12, 8);

    await index.saveBaseline(
      key: 'g_20261208',
      kind: DiaryKind.g,
      date: date,
      path: 'diary/G2026年12月8日.md',
      sha: 'abc',
      notFound: false,
    );

    expect(index.baselines['g_20261208']?.sha, 'abc');
    final stored = await defaultDiaryLocalStore.loadRemoteBaseline(DiaryKind.g, date);
    expect(stored?.sha, 'abc');
    expect(stored?.notFound, isFalse);
  });

  test('updateDateKeys 从路径推导 G/J 日期键', () async {
    final index = DiaryRemoteIndex();
    final gName = 'diary/G${DateFormat('yyyy年M月d日').format(DateTime(2026, 12, 8))}.md';
    final jName = 'diary/J${DateFormat('yyyy年M月d日').format(DateTime(2026, 12, 9))}.md';
    index.applyListing({gName: 's1', jName: 's2'});

    await index.updateDateKeys();

    expect(index.gDateKeys, contains('2026-12-08'));
    expect(index.jDateKeys, contains('2026-12-09'));
  });
}
