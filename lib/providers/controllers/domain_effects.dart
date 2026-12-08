/// 域 controller 需要的跨域副作用与门禁。
///
/// 全部是闭包：controller 因此不认识 Provider，也没法顺手读到别的域状态。
class ScheduleDomainEffects {
  const ScheduleDomainEffects({
    required this.isAlive,
    required this.isInitialLoadFinished,
    required this.allowMutation,
    required this.mutationBlockedMessage,
    required this.markCategoriesChanged,
    required this.markCategoriesPending,
    required this.propagateCategoryRename,
    required this.scheduleSave,
  });

  /// Provider 是否还没被 dispose。
  final bool Function() isAlive;

  /// 初始加载是否已结束；未结束时不广播，避免启动期刷新风暴。
  final bool Function() isInitialLoadFinished;

  /// 当前是否允许改日程数据（初始化中、身份切换、覆盖事务会拒绝）。
  final bool Function() allowMutation;

  /// 拒绝变更时给用户看的文案。
  final String? Function() mutationBlockedMessage;

  /// 分类域变脏：脏标记、结构版本号、统计缓存失效。
  final void Function() markCategoriesChanged;

  /// 分类需要推到 Gitee。
  final void Function() markCategoriesPending;

  /// 改名向槽位/目标/模板/撤销快照传播（跨域写，必须在状态层完成）。
  final void Function(String categoryId, Map<String, String> renames)
      propagateCategoryRename;

  /// 立即落盘（内部会串行化并合并等待中的编辑）。
  final void Function() scheduleSave;
}
