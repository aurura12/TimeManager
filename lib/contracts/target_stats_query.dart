import 'package:flutter/foundation.dart' show Listenable;

import '../models/target.dart';
import '../models/target_progress.dart';

/// 目标统计卡片需要的最小读取视图。
///
/// 统计卡片只关心「某个目标在某个日期的完成情况」，不该因为宿主还持有日程、
/// 分类、同步等能力就隐式依赖整个 TimeProvider。写操作、同步、持久化都不在
/// 这个接口里。
///
/// 由 TimeProvider 实现，卡片通过构造参数拿到它；调用方按需传入具体实例。
abstract interface class TargetStatsQuery implements Listenable {
  /// 统计缓存版本号：目标相关数据变化时递增，用于判断本地计算结果是否失效。
  int get targetStatsRevision;

  /// 按 id 取当前目标；已删除时返回 null。
  Target? targetById(String id);

  /// 目标在指定日期已经记录的完成值（分钟数 / 次数等，按目标类型）。
  double getTargetValueOnDate(Target target, DateTime date);

  /// 目标当前周期的进度。
  TargetProgress getTargetProgress(Target target,
      {DateTime? date, DateTime? now});

  /// 目标在指定日期所属周期的进度。
  TargetProgress getTargetDayProgress(Target target, DateTime date,
      {DateTime? now});

  /// 目标在 [start, end] 区间内的达标率（0–1）。
  double getTargetAchievementRate(Target target, DateTime start, DateTime end,
      {DateTime? now});

  /// 目标的历史记录：日期 key → 当天记录值文本，用于详情页趋势。
  Map<String, List<String>> getTargetHistory(Target target);

  /// 当前目标的全部条目（含归档前的展示顺序）。
  List<Target> get targets;

  /// 目标累计达标天数。
  int getTargetPersistenceDays(Target target);
}