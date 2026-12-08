import 'package:flutter/foundation.dart' show Listenable;

import '../models/category.dart';
import '../models/schedule_template.dart';

/// 首页左侧分类侧栏需要的最小视图。
///
/// 侧栏只负责展示分类树、模板条，并把「排序 / 展开折叠」两个交互回传。
/// 新增、编辑、删除、归档、跳转等动作都由调用方通过 CategorySidebarActions
/// 注入，不在这里暴露。这样侧栏不会因为宿主还持有日程、同步、备份能力就
/// 隐式依赖整个 TimeProvider。
///
/// 由 TimeProvider 实现，HomeScreen 按需传入具体实例。
abstract interface class CategorySidebarView implements Listenable {
  /// 未归档分类，含子事件，已过滤「已删除」聚合项。
  List<Category> get activeCategories;

  /// 已归档分类，仅用于显示「已归档 (n)」入口。
  List<Category> get archivedCategories;

  /// 全部分类（含归档），编辑弹窗判断「删除后是否还有同名」时要用。
  List<Category> get categories;

  /// 模板条要展示的模板列表。
  List<ScheduleTemplate> get templates;

  /// 某个分类的子事件是否展开。
  bool getCategoryExpandState(String categoryId);

  /// 设置某个分类的子事件展开态。
  void setCategoryExpandState(String categoryId, bool isExpanded);

  /// 分类列表版本号：分类或子事件变化时递增。
  int get categoriesRevision;

  /// 模板条版本号：模板增删改时递增。
  int get templatesRevision;

  /// 分类排序（含桌面网格与移动端列表）。
  void reorderCategories(int oldIndex, int newIndex);
}