import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:time_manager/models/parsed_backup.dart';
import 'package:time_manager/services/backup_parser.dart';

const _nowMs = 1000;

ParsedBackup _parse(
  Map<String, Object> backup, {
  bool desktop = true,
}) =>
    BackupParser.parse(
      json.encode(backup),
      desktop: desktop,
      nowMs: _nowMs,
      fallbackColor: const Color(0xFF999999),
    );

Map<String, Object> _backup() => {
      'version': 1,
      'exportedAt': '2026-12-08T09:00:00.000',
      'categories': [
        {
          'id': 'c1',
          'name': '专注',
          'color': 0xFF2196F3,
          'subCategories': <String>[],
          'hiddenSubCategories': <String>[],
        },
      ],
      'targets': <Object>[],
      'dailySlots': {
        '2026-12-08': [
          {'i': 0, 'l': '记录', 'cid': 'c1'},
        ],
      },
    };

void main() {
  test('解析分类、槽位与导出时间，并补上保留的临时分类', () {
    final parsed = _parse(_backup());

    expect(parsed.exportedAt, '2026-12-08T09:00:00.000');
    expect(parsed.categories.map((c) => c.name), containsAll(['专注', '临时']));
    expect(parsed.rawCategoryCount, 1);
    expect(
      parsed.dailySlots['2026-12-08']!
          .firstWhere((slot) => slot.recorded)
          .label,
      '记录',
    );
    expect(
      parsed.categories.singleWhere((c) => c.name == '临时').updatedAt,
      _nowMs,
    );
  });

  test('已有临时分类时不会重复添加', () {
    final backup = _backup();
    backup['categories'] = [
      {
        'id': 'c1',
        'name': '专注',
        'color': 0xFF2196F3,
        'subCategories': <String>[],
        'hiddenSubCategories': <String>[],
      },
      {
        'id': 'c2',
        'name': '临时',
        'color': 0xFF999999,
        'subCategories': <String>[],
        'hiddenSubCategories': <String>[],
      },
    ];

    final parsed = _parse(backup);

    expect(parsed.categories.where((c) => c.name == '临时'), hasLength(1));
  });

  test('旧版单队列按平台拆分 gitee / google 待同步日期', () {
    final backup = _backup();
    backup['pendingSyncDates'] = ['2026-12-08'];

    final desktop = _parse(backup, desktop: true);
    expect(desktop.pendingGiteeDates, {'2026-12-08'});
    expect(desktop.pendingGoogleDates, isEmpty);

    final mobile = _parse(backup, desktop: false);
    expect(mobile.pendingGiteeDates, {'2026-12-08'});
    expect(mobile.pendingGoogleDates, {'2026-12-08'});
  });

  test('新版本分开的待同步字段优先于旧队列', () {
    final backup = _backup()
      ..['pendingSyncDates'] = ['2026-12-01']
      ..['pendingGiteeSyncDates'] = ['2026-12-08']
      ..['pendingGoogleSyncDates'] = ['2026-12-09'];

    final parsed = _parse(backup);

    expect(parsed.pendingGiteeDates, {'2026-12-08'});
    expect(parsed.pendingGoogleDates, {'2026-12-09'});
  });

  test('无效 JSON 与过新版本都抛出可读的 FormatException', () {
    expect(
      () => BackupParser.parse(
        '{oops',
        desktop: true,
        nowMs: _nowMs,
        fallbackColor: const Color(0xFF999999),
      ),
      throwsA(isA<FormatException>().having(
        (e) => e.message,
        'message',
        '备份文件不是有效的 JSON',
      )),
    );

    final backup = _backup()..['version'] = 999;
    expect(
      () => _parse(backup),
      throwsA(isA<FormatException>().having(
        (e) => e.message,
        'message',
        contains('备份版本过新'),
      )),
    );
  });
}
