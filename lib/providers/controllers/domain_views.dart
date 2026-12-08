import '../../models/category.dart';
import '../../models/category_state.dart';
import '../../models/deleted_event_relation.dart';
import '../../models/schedule_template_state.dart';
import '../../models/target_state.dart';
import '../../services/schedule_day_store.dart';
import '../../services/schedule_editor.dart';

/// 各 controller 能看到的状态边界。
///
/// [ScheduleDomainState] 显式 implements 这些视图，所以门面可以直接把同一份
/// 实例传进去；但 controller 的静态类型只暴露本域字段，读不到也不该改别的域。
/// 跨域只读数据一律走 effects 注入的端口。

/// 分类域：分类列表、删除关系、结构版本号与归属缓存。
abstract interface class CategoryStateView {
  CategoryState get category;
  List<DeletedEventRelation> get deletedRelations;
  int get categoriesRevision;
  set categoriesRevision(int value);
  Map<String, String>? get labelCategoryIdCache;
  set labelCategoryIdCache(Map<String, String>? value);
  Map<String, Category>? get categoryIdMapCache;
  set categoryIdMapCache(Map<String, Category>? value);
}

/// 日程编辑域：槽位存储与撤销/编辑栈。
abstract interface class ScheduleStateView {
  ScheduleDayStore get days;
  ScheduleEditor get editor;
}

/// 目标域。
abstract interface class TargetStateView {
  TargetState get target;
}

/// 模板域。
abstract interface class TemplateStateView {
  ScheduleTemplateState get template;
}
