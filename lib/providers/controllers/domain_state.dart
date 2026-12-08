import '../../models/category.dart';
import '../../models/category_state.dart';
import '../../models/deleted_event_relation.dart';
import '../../models/pending_sync_state.dart';
import '../../models/schedule_template_state.dart';
import '../../models/target_state.dart';
import '../../services/schedule_day_store.dart';
import '../../services/schedule_editor.dart';
import '../../services/schedule_save_tracker.dart';
import 'domain_views.dart';

/// 日程各域共享的唯一状态容器。
///
/// 它通过 [CategoryStateView] 等窄接口暴露给 controller：每个控制器只能看到
/// 自己域的字段，跨域数据必须走 effects 注入的只读端口。Provider 保留同名
/// 桥接 getter，因此备份快照、身份清空、保存/加载仍然操作同一份实例。
class ScheduleDomainState
    implements
        CategoryStateView,
        ScheduleStateView,
        TargetStateView,
        TemplateStateView {
  @override
  final ScheduleDayStore days = ScheduleDayStore();
  @override
  final ScheduleEditor editor = ScheduleEditor();
  @override
  final CategoryState category = CategoryState();
  @override
  final TargetState target = TargetState();
  @override
  final ScheduleTemplateState template = ScheduleTemplateState();
  final PendingSyncState pending = PendingSyncState();

  /// 已删除事件的本地父子关系快照；不参与远端分类文档同步。
  @override
  final List<DeletedEventRelation> deletedRelations = [];

  /// 用户在 App 内删除的 Google 日历导入（按日期），不再自动拉回。
  final Map<String, Set<String>> ignoredCalendarImports = {};

  /// 分类列表的结构版本号，UI 用它判断是否需要重建侧栏。
  @override
  int categoriesRevision = 0;

  /// 标签 → 分类 id、分类 id → 分类对象的缓存，改动分类结构时失效。
  @override
  Map<String, String>? labelCategoryIdCache;
  @override
  Map<String, Category>? categoryIdMapCache;

  /// 保存脏标记的记账对象，依赖上面三个纯状态类，必须懒初始化。
  late final ScheduleSaveTracker saveTracker = ScheduleSaveTracker(
    categories: category,
    targets: target,
    templates: template,
  );
}
