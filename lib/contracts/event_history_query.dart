import 'package:flutter/foundation.dart' show Listenable;

import '../models/deleted_event_relation.dart';
import '../models/event_history_item.dart';

/// 事件详情页的历史与删除关系查询。
///
/// 与 [StatisticsQuery] 分开：详情页只关心单个事件的历史，拿不到全量统计。
abstract interface class EventHistoryQuery implements Listenable {
  Map<String, List<EventHistoryItem>> getEventHistory(
    String eventName,
    int tabIndex, {
    bool groupDeleted = true,
    bool includeDeleted = true,
  });

  bool isDeletedEventName(String eventName);

  List<DeletedEventRelation> get deletedEventRelations;
}
