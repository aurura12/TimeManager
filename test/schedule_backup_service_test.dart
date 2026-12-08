import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:time_manager/models/category.dart';
import 'package:time_manager/models/category_state.dart';
import 'package:time_manager/models/deleted_event_relation.dart';
import 'package:time_manager/models/parsed_backup.dart';
import 'package:time_manager/models/pending_sync_state.dart';
import 'package:time_manager/models/schedule_template_state.dart';
import 'package:time_manager/models/target_state.dart';
import 'package:time_manager/services/backup_parser.dart';
import 'package:time_manager/services/schedule_backup_service.dart';
import 'package:time_manager/services/schedule_day_store.dart';

const _color = Color(0xFF2196F3);

({ScheduleBackupService service, ScheduleDayStore days, CategoryState categories, TargetState targets, ScheduleTemplateState templates, Map<String, Set<String>> owners, PendingSyncState pending}) _fixture() {
  final days = ScheduleDayStore();
  final slots = days.ensure('2026-01-01');
  slots[0]
    ..recorded = true
    ..label = '工作'
    ..categoryId = 'c1';
  final categories = CategoryState();
  categories.categories.add(
    Category(id: 'c1', name: '工作', color: _color),
  );
  final targets = TargetState();
  final templates = ScheduleTemplateState();
  final pending = PendingSyncState(giteeDates: const {'2026-01-01'});
  final owners = <String, Set<String>>{'2026-01-01': {'j', 'g'}};
  final service = ScheduleBackupService(
    days: days,
    categories: categories,
    targets: targets,
    templates: templates,
    deletedRelations: <DeletedEventRelation>[],
    ignoredCalendarImports: <String, Set<String>>{
      '2026-01-01': {'cal-1'},
    },
    pending: pending,
    pendingGiteeOwners: owners,
    callbacks: ScheduleBackupCallbacks(
      parse: (json) => BackupParser.parse(
        json,
        desktop: false,
        nowMs: 0,
        fallbackColor: _color,
      ),
      partitionArchivedLast: () => false,
      invalidateCategoryCaches: () {},
      migrateCategoryIds: () {},
      markCategoriesChanged: () {},
      markCategoriesPending: () {},
      markTargetsDirty: () {},
      markAllSlotsDirty: () {},
      markTemplatesChanged: () {},
      markCalendarDirty: () {},
      markSyncDirty: () {},
      invalidateTargetStats: () {},
      clearSlotHistory: () {},
      save: () async => true,
      notify: () {},
      isDisposed: () => false,
      waitForInitialLoad: () async {},
      isMutationAllowed: () => true,
      hasInitializationFailed: () => false,
      mutationBlockedMessage: () => null,
      hasPendingSaveWork: () => false,
      captureSnapshot: () async => Object(),
      restoreSnapshot: (_) async {},
    ),
  );
  return (
    service: service,
    days: days,
    categories: categories,
    targets: targets,
    templates: templates,
    owners: owners,
    pending: pending,
  );
}

void main() {
  test('导出包含分类、槽位与排序后的待同步身份归属', () {
    final f = _fixture();

    final map = f.service.buildBackupMap();

    expect(map['categories'], hasLength(1));
    expect(map['dailySlots'], isA<Map<String, dynamic>>());
    expect(
      (map['pendingGiteeSyncOwners'] as Map)['2026-01-01'],
      ['g', 'j'],
    );
    expect(
      (map['ignoredCalendarImports'] as Map)['2026-01-01'],
      ['cal-1'],
    );
  });

  test('预览无效 JSON 返回 null，有效备份给出条目数', () {
    final f = _fixture();

    expect(f.service.previewBackupJson('不是 JSON'), isNull);
    final preview = f.service.previewBackupJson(
      '{"version":2,"categories":[],"dailySlots":{},"pendingGiteeDates":["2026-01-01"],"pendingGoogleDates":[]}',
    );
    expect(preview, isNotNull);
    expect(preview!.dayCount, 0);
  });

  test('写回备份时只保留仍在待同步队列里的身份归属', () {
    final f = _fixture();

    f.service.applyParsedBackup(
      ParsedBackup(
        exportedAt: null,
        rawCategoryCount: 0,
        categories: const [],
        deletedRelations: const [],
        targets: const [],
        dailySlots: const {},
        templates: const [],
        ignoredCalendarImports: const {},
        pendingGiteeDates: const {'2026-01-02'},
        pendingGoogleDates: const {},
        pendingGiteeOwners: const {
          '2026-01-01': {'g'},
          '2026-01-02': {'j'},
        },
      ),
    );

    expect(f.pending.giteeDates, {'2026-01-02'});
    expect(f.owners, {'2026-01-02': {'j'}});
    expect(f.categories.categories, isEmpty);
  });
}
