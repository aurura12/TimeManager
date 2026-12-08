import 'package:flutter/foundation.dart' show Listenable;

import '../models/daily_statistics.dart';

/// 统计页与词云需要的只读聚合查询。
///
/// 只返回算好的结果，不暴露槽位、分类等原始数据——统计口径只在这里改一次。
abstract interface class StatisticsQuery implements Listenable {
  Map<String, double> getStatistics(DateTime start, DateTime end);

  Map<String, double> getParentStatistics(
    DateTime start,
    DateTime end, {
    bool includeDeleted = true,
  });

  Map<String, double> getStatisticsWithTemporaryGrouped(
    DateTime start,
    DateTime end, {
    bool groupDeleted = true,
    bool includeDeleted = true,
  });

  List<DailyStatistics> getDailyStatistics(DateTime start, DateTime end);

  Map<String, int> getEventOccurrenceCounts(DateTime start, DateTime end);

  DateTime? get earliestRecordedDay;
}
