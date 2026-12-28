import 'package:flutter/foundation.dart' show Listenable;

import '../models/category.dart';
import '../models/time_slot.dart';

/// 时间块网格需要的最小日程视图。
///
/// 只包含渲染所需的数据读取：槽位、当前日期、版本号、分类名。编辑、同步、
/// 持久化都不在这里——组件不该因为宿主有几百个成员就隐式依赖全部能力。
///
/// 由 TimeProvider 实现，并在 main.dart 里以 [ListenableProvider] 注册成
/// 独立的读取视图，网格只依赖这个接口。
abstract interface class ScheduleQuery implements Listenable {
  /// 槽位内容版本号：每次编辑/落盘成功后递增，用于判断是否需要重绘。
  int get slotsRevision;

  /// 当前查看的日期。
  DateTime get currentDate;

  /// 当前日期的槽位（未就绪时为空列表）。
  List<TimeSlot> get slots;

  /// 指定日期的槽位；未就绪时为空列表。
  List<TimeSlot> slotsForDate(DateTime date);

  /// 分类列表，用于把槽位上的分类 id 映射成显示名。
  List<Category> get categories;

  /// 当前日期是否可撤销；顶栏按钮只用这两位，不再读编辑快照。
  bool get canUndo;

  /// 当前日期是否可重做。
  bool get canRedo;

  /// 指定日期 key 的槽位；尚未加载时返回 null。
  List<TimeSlot>? getSlotsForDate(String dateKey);

  /// 只读拉取当前对方身份的日程，不改动本机槽位。
  Future<Map<String, List<TimeSlot>>> loadOtherSchedule(
      DateTime start, int days);

  /// 当前为什么不能编辑（同步中/身份切换/覆盖事务）。null 表示可编辑。
  String? get scheduleEditBlockedReason;
}
