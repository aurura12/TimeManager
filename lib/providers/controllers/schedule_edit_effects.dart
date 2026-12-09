import 'dart:ui' show Color;

import '../../models/category.dart';

/// 日程编辑域需要的门禁与跨域副作用。
///
/// 与 [ScheduleDomainEffects] 分开维护：编辑链路的钩子偏「写入 + 通知」，
/// 混进共享 effects 会牵连分类/模板/目标/统计四个控制器的测试。
class ScheduleEditEffects {
  const ScheduleEditEffects({
    required this.isInitialLoadFinished,
    required this.isScheduleReady,
    required this.currentDate,
    required this.allowMutation,
    required this.mutationBlockedMessage,
    required this.isRemoteViewEnabled,
    required this.reportScheduleStatus,
    required this.notify,
    required this.markSlotsDirty,
    required this.invalidateTargetDate,
    required this.markPendingSync,
    required this.scheduleDataSave,
    required this.scheduleCalendarSync,
    required this.categories,
    required this.voiceFallbackColor,
    required this.dismissCalendarImport,
    required this.isGoogleCalendarSyncEnabled,
    required this.pullGoogleCalendarForCurrentDate,
    required this.resolveCategoryIdForLabel,
  });

  /// 初始加载是否已结束；未结束时查询返回 144 个空槽而非空表。
  final bool Function() isInitialLoadFinished;

  /// 日程是否可读写（加载完成、未初始化失败、未 dispose）。
  final bool Function() isScheduleReady;

  /// 当前查看的日期，用于默认日期键与三态查询。
  final DateTime Function() currentDate;

  /// 是否允许改日程；被拒绝时门面会顺带播报原因。
  final bool Function() allowMutation;

  /// 只读的阻塞原因；canUndo/canRedo 每次实时读取，不能缓存。
  final String? Function() mutationBlockedMessage;

  /// 远程视图只读；编辑必须静默退出。
  final bool Function() isRemoteViewEnabled;

  /// 面向用户的状态提示（例如空格位不能直接记录）。
  final void Function(String message) reportScheduleStatus;

  /// 广播；指向门面的 notifyListeners，自带初始化闸门。
  final void Function() notify;

  /// 标记某天槽位变脏并推进 revision（无条件，含非当前日）。
  final void Function(String dateKey) markSlotsDirty;

  /// 目标统计按日失效。
  final void Function(String dateKey) invalidateTargetDate;

  /// 标记待同步；不传日期表示当前日走完整同步链路。
  final void Function([String? dateKey]) markPendingSync;

  /// 防抖保存（不是立即落盘）。
  final void Function() scheduleDataSave;

  /// 防抖推日历。
  final void Function() scheduleCalendarSync;

  /// 只读分类列表，供语音草稿匹配。
  final List<Category> Function() categories;

  /// 语音草稿未匹配到分类时的兜底颜色（由 UI 主题提供）。
  final Color Function() voiceFallbackColor;

  /// 删除日历导入事件时登记忽略项，避免下次拉取又把它放回来。
  final void Function(int index, {DateTime? date}) dismissCalendarImport;

  /// Google 日历同步开关；替换模板全量覆盖后据此决定要不要重新拉取。
  final bool Function() isGoogleCalendarSyncEnabled;

  /// 拉取当前日期的 Google 日历事件（异步，调用方自行 unawaited）。
  final Future<void> Function() pullGoogleCalendarForCurrentDate;

  /// 按显示名解析分类 ID，供模板条目落格时复用已有分类。
  final String? Function(String label) resolveCategoryIdForLabel;
}
