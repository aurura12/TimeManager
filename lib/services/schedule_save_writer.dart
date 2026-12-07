import 'local_store.dart';
import 'local_store_writer.dart';

typedef ScheduleSaveSectionBuilder = Future<List<PreferenceWrite>> Function();

/// 一次保存里按域划分的写入分组，null 表示该域本次没有变化。
class ScheduleSaveBatch {
  const ScheduleSaveBatch({
    this.categories,
    this.targets,
    this.slots,
    this.templates,
    this.calendar,
    this.sync,
    this.expand,
  });

  final ScheduleSaveSectionBuilder? categories;
  final ScheduleSaveSectionBuilder? targets;
  final ScheduleSaveSectionBuilder? slots;
  final ScheduleSaveSectionBuilder? templates;
  final ScheduleSaveSectionBuilder? calendar;
  final ScheduleSaveSectionBuilder? sync;
  final ScheduleSaveSectionBuilder? expand;
}

enum ScheduleSaveSection {
  categories,
  targets,
  slots,
  templates,
  calendar,
  sync,
  expand
}

/// 写入结果：已完整落盘的域，以及是否被中断（写入失败或 canPersist 变 false）。
class ScheduleSaveReport {
  const ScheduleSaveReport({required this.completed, required this.aborted});

  final Set<ScheduleSaveSection> completed;
  final bool aborted;

  bool get success => !aborted;

  bool completedSection(ScheduleSaveSection section) =>
      completed.contains(section);
}

/// 按固定顺序把各域写入偏好，并在每个域前后检查是否还能继续写。
///
/// 顺序与中断点是同步语义的一部分：分类 → 目标 → 时间块 → 模板 → 日历导入 →
/// 待同步队列 → 展开状态。任一域失败就停在原地，已写入的域记进报告，交给
/// 调用方决定哪些脏标记可以清。
class ScheduleSaveWriter {
  const ScheduleSaveWriter({required this.store, required this.canPersist});

  final LocalStore store;
  final bool Function() canPersist;

  Future<ScheduleSaveReport> write(ScheduleSaveBatch batch) async {
    final completed = <ScheduleSaveSection>{};
    final sections = <(ScheduleSaveSection, ScheduleSaveSectionBuilder?)>[
      (ScheduleSaveSection.categories, batch.categories),
      (ScheduleSaveSection.targets, batch.targets),
      (ScheduleSaveSection.slots, batch.slots),
      (ScheduleSaveSection.templates, batch.templates),
      (ScheduleSaveSection.calendar, batch.calendar),
      (ScheduleSaveSection.sync, batch.sync),
      (ScheduleSaveSection.expand, batch.expand),
    ];

    for (final (section, build) in sections) {
      if (build == null) continue;
      final writes = await build();
      final writer = LocalStoreWriter(store: store, canPersist: canPersist);
      if (!await writer.writeAll(writes)) {
        return ScheduleSaveReport(completed: completed, aborted: true);
      }
      completed.add(section);
    }
    return ScheduleSaveReport(completed: completed, aborted: false);
  }
}
