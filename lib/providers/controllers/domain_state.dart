import '../../models/category.dart';
import '../../models/category_state.dart';
import '../../models/deleted_event_relation.dart';
import '../../models/pending_sync_state.dart';
import '../../models/schedule_template_state.dart';
import '../../models/target_state.dart';
import '../../services/schedule_day_store.dart';
import '../../services/schedule_editor.dart';
import '../../services/schedule_save_tracker.dart';

/// 日程各域共享的唯一状态容器。
///
/// 域 controller 只持有这里的引用，不复制数据；Provider 在过渡期保留同名
/// 桥接 getter，因此备份快照、身份清空、保存/加载仍然操作同一份实例。
class ScheduleDomainState {
  final ScheduleDayStore days = ScheduleDayStore();
  final ScheduleEditor editor = ScheduleEditor();
  final CategoryState category = CategoryState();
  final TargetState target = TargetState();
  final ScheduleTemplateState template = ScheduleTemplateState();
  final PendingSyncState pending = PendingSyncState();

  /// 已删除事件的本地父子关系快照；不参与远端分类文档同步。
  final List<DeletedEventRelation> deletedRelations = [];

  /// 用户在 App 内删除的 Google 日历导入（按日期），不再自动拉回。
  final Map<String, Set<String>> ignoredCalendarImports = {};

  /// 分类列表的结构版本号，UI 用它判断是否需要重建侧栏。
  int categoriesRevision = 0;

  /// 标签 → 分类 id、分类 id → 分类对象的缓存，改动分类结构时失效。
  Map<String, String>? labelCategoryIdCache;
  Map<String, Category>? categoryIdMapCache;

  /// 保存脏标记的记账对象，依赖上面三个纯状态类，必须懒初始化。
  late final ScheduleSaveTracker saveTracker = ScheduleSaveTracker(
    categories: category,
    targets: target,
    templates: template,
  );
}
