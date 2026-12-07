/// 临时事件保留名：首页「临时」按钮分类，也是父事件视图中无归属事件的聚合项名称。
const String temporaryCategoryName = '临时';

/// 已删除事件的聚合展示名，禁止作为真实分类或子事件名。
const String deletedCategoryName = '已删除';

/// 「临时」「已删除」是系统聚合项，不能当真实事件保存。
bool isReservedCategoryLabel(String label) {
  final normalized = label.trim();
  return normalized == temporaryCategoryName ||
      normalized == deletedCategoryName;
}
