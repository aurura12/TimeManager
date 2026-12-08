import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:time_manager/models/category.dart';
import 'package:time_manager/models/category_state.dart';
import 'package:time_manager/models/deleted_event_relation.dart';
import 'package:time_manager/models/pending_sync_state.dart';
import 'package:time_manager/models/schedule_template_state.dart';
import 'package:time_manager/models/target.dart';
import 'package:time_manager/models/target_state.dart';
import 'package:time_manager/services/category_reference_service.dart';
import 'package:time_manager/services/schedule_day_store.dart';
import 'package:time_manager/services/schedule_editor.dart';
import 'package:time_manager/services/schedule_overwrite_transaction.dart';
import 'package:time_manager/services/schedule_persistence_service.dart';
import 'package:time_manager/services/schedule_save_coordinator.dart';
import 'package:time_manager/services/schedule_save_tracker.dart';

import 'support/memory_local_store.dart';

const _color = Color(0xFF2196F3);

({SchedulePersistenceService service, CategoryState categories, TargetState targets, ScheduleDayStore days, MemoryLocalStore store}) _fixture({
  required MemoryLocalStore store,
  bool ready = true,
  bool initializationFailed = false,
}) {
  final categories = CategoryState();
  final targets = TargetState();
  final days = ScheduleDayStore();
  final templates = ScheduleTemplateState();
  final tracker = ScheduleSaveTracker(
    categories: categories,
    targets: targets,
    templates: templates,
  );
  final coordinator = ScheduleSaveCoordinator(
    debounce: Duration.zero,
    isReady: () => ready,
    isPersistenceBlocked: () => !ready,
    isAppForeground: () => true,
    isOverwriteInProgress: () => false,
    isDisposed: () => false,
    canContinueRemoteView: (_) => true,
    prepareOverwrite: () async => true,
    shouldReportFailure: () => false,
    onFailureStateChanged: () {},
    onError: (_, __) {},
  );
  final journal = ScheduleOverwriteTransaction(
    openStore: () async => store,
    journalKey: 'journal',
    isAlive: () => true,
    hasInitializationFailed: () => false,
    onSnapshotWrite: (_) {},
    onJournalPhase: (_) {},
    onAmbiguousState: (_) {},
    onError: (_, __, ___) {},
    onStatus: (_) {},
  );
  final references = CategoryReferenceService(
    days: days,
    editor: ScheduleEditor(),
    categories: categories,
    targets: targets,
    templates: templates,
    deletedRelations: <DeletedEventRelation>[],
    effects: CategoryReferenceEffects(
      markSlotsDirty: (_) {},
      markAllSlotsDirty: () {},
      invalidateTargetDate: (_) {},
      invalidateTargetStats: () {},
      markCategoriesChanged: () {},
      markTargetsPending: () {},
      markPendingSync: (_) {},
      invalidateCategoryCaches: () {},
      labelToCategoryIdMap: () => const <String, String>{},
      save: () {},
    ),
  );
  final service = SchedulePersistenceService(
    effects: SchedulePersistenceEffects(
      isDisposed: () => false,
      isScheduleReady: () => ready,
      isPersistenceBlocked: () => !ready,
      initializationFailed: () => initializationFailed,
      overwriteInProgress: () => false,
      canContinueRemoteViewPersistence: (_) => true,
      isDesktop: () => true,
      nowMs: () => 1000,
      dataKey: (base) => 'g:$base',
      usesMobileIdentityFlow: () => false,
      isGoogleIdentityMode: () => false,
      supportsGoogleCalendarSync: () => true,
      scheduleUserKey: () => 'schedule_user_kind',
      store: () async => store,
      reportError: (_, __, [___]) {},
      logInfo: (_, {source = 'test'}) {},
      invalidateStatisticsCache: ({dateKey}) {},
      invalidateCategoryCaches: () {},
      markSlotsDirty: (_) {},
      markCategoriesChanged: () {},
      markTargetsDirty: () {},
      setGoogleCalendarSyncEnabled: (_) {},
      setScheduleUser: (_) {},
      refreshHomeWidget: () async {},
      onScheduleCommitted: () {},
      clearLoadedIdentityData: () {},
      removeDeletedRelationsForLiveLabels: () => false,
    ),
    categories: categories,
    targets: targets,
    days: days,
    templates: templates,
    deletedRelations: <DeletedEventRelation>[],
    ignoredCalendarImports: <String, Set<String>>{},
    pendingSync: PendingSyncState(),
    pendingGiteeOwners: <String, Set<String>>{},
    tracker: tracker,
    saveCoordinator: coordinator,
    journal: journal,
    references: references,
  );
  return (
    service: service,
    categories: categories,
    targets: targets,
    days: days,
    store: store,
  );
}

void main() {
  test('load 把各域数据还原到共享状态', () async {
    final store = MemoryLocalStore({
      'g:categories': [
        json.encode(
          Category(id: 'c1', name: '专注', color: _color).toJson(),
        ),
      ],
      'g:targets': [
        json.encode(
          Target(
            id: 't1',
            name: '阅读',
            type: TargetType.duration,
            color: _color,
            period: '每天',
          ).toJson(),
        ),
      ],
      'g:daily_slots': json.encode({
        '2026-01-01': [
          {'i': 0, 'l': '专注'},
        ],
      }),
      'g:schedule_templates': json.encode([]),
    });
    final f = _fixture(store: store);

    await f.service.load();

    expect(
      f.categories.categories.firstWhere((c) => c.name == '专注').name,
      '专注',
    );
    expect(f.targets.targets.single.name, '阅读');
    expect(
      f.days['2026-01-01']?.firstWhere((slot) => slot.recorded).label,
      '专注',
    );
  });

  test('load 给旧分类补 ID 后标记待保存', () async {
    final store = MemoryLocalStore({
      'g:categories': [
        json.encode({'name': '旧分类', 'color': _color.toARGB32()}),
      ],
    });
    final f = _fixture(store: store);

    await f.service.load();

    expect(
      f.categories.categories.firstWhere((c) => c.name == '旧分类').id,
      isNotEmpty,
    );
    expect(f.categories.dirty, isTrue);
  });

  test('保存失败横幅只在真的可写时置位', () {
    final ready = _fixture(store: MemoryLocalStore(), ready: true);
    expect(ready.service.shouldReportLocalSaveFailure(), isTrue);

    final failed = _fixture(
      store: MemoryLocalStore(),
      initializationFailed: true,
    );
    expect(failed.service.shouldReportLocalSaveFailure(), isFalse);
  });
}
