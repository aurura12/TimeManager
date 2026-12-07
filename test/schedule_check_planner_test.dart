import 'package:flutter_test/flutter_test.dart';
import 'package:time_manager/services/schedule_check_planner.dart';
import 'package:time_manager/services/schedule_day_merge.dart';
import 'package:time_manager/services/schedule_sync_manifest_store.dart';

const _date = '2026-12-07';

void main() {
  final entries = <String, List<Map<String, dynamic>>>{
    _date: <Map<String, dynamic>>[
      <String, dynamic>{'i': 0, 'l': '工作', 'ts': 1},
    ],
  };
  final fingerprint = scheduleEntriesFingerprint(entries[_date]!);

  bool needsInspection({
    required ScheduleSyncManifest? manifest,
    Set<String> remoteDates = const {_date},
    Map<String, String> remoteShaByDate = const {_date: 'sha-1'},
  }) =>
      scheduleCheckNeedsInspection(
        dateKey: _date,
        previousManifest: manifest,
        remoteDates: remoteDates,
        remoteShaByDate: remoteShaByDate,
        localEntriesByDate: entries,
      );

  ScheduleSyncManifest aligned() => ScheduleSyncManifest(
        remoteDates: const {_date},
        remoteShaByDate: const {_date: 'sha-1'},
        localFingerprintByDate: {_date: fingerprint},
        pendingKinds: const {},
      );

  test('没有基线时一定要检查', () {
    expect(needsInspection(manifest: null), isTrue);
  });

  test('上次报错的日期一定会重查', () {
    final manifest = ScheduleSyncManifest(
      remoteDates: const {_date},
      remoteShaByDate: const {_date: 'sha-1'},
      localFingerprintByDate: {_date: fingerprint},
      pendingKinds: const {_date: 'error'},
    );
    expect(needsInspection(manifest: manifest), isTrue);
  });

  test('远端 SHA 变了要重查', () {
    final manifest = ScheduleSyncManifest(
      remoteDates: const {_date},
      remoteShaByDate: const {_date: 'sha-old'},
      localFingerprintByDate: {_date: fingerprint},
      pendingKinds: const {},
    );
    expect(needsInspection(manifest: manifest), isTrue);
  });

  test('本地指纹变了要重查', () {
    final manifest = ScheduleSyncManifest(
      remoteDates: const {_date},
      remoteShaByDate: const {_date: 'sha-1'},
      localFingerprintByDate: const {_date: 'stale'},
      pendingKinds: const {},
    );
    expect(needsInspection(manifest: manifest), isTrue);
  });

  test('远端文件被删掉要重查', () {
    expect(
      needsInspection(manifest: aligned(), remoteDates: const {}),
      isTrue,
    );
  });

  test('远端新出现一天也要重查', () {
    final manifest = ScheduleSyncManifest(
      remoteDates: const {},
      remoteShaByDate: const {},
      localFingerprintByDate: {_date: fingerprint},
      pendingKinds: const {},
    );
    expect(needsInspection(manifest: manifest), isTrue);
  });

  test('基线已对齐且远端未变时跳过', () {
    expect(needsInspection(manifest: aligned()), isFalse);
  });
}
