/// 日程编辑域需要的门禁与跨域副作用。
///
/// 与 [ScheduleDomainEffects] 分开维护：编辑链路的钩子语义偏「写入 + 通知」，
/// 混进共享 effects 会牵连分类/模板/目标/统计四个控制器的测试。
class ScheduleEditEffects {
  const ScheduleEditEffects({
    required this.isInitialLoadFinished,
    required this.isScheduleReady,
    required this.currentDate,
  });

  /// 初始加载是否已结束；未结束时查询返回 144 个空槽而非空表。
  final bool Function() isInitialLoadFinished;

  /// 日程是否可读写（加载完成、未初始化失败、未 dispose）。
  final bool Function() isScheduleReady;

  /// 当前查看的日期，用于默认日期键与三态查询。
  final DateTime Function() currentDate;
}
