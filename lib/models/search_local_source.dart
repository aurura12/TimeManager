import 'category.dart';
import 'diary_kind.dart';
import 'target.dart';
import 'time_slot.dart';

/// 统一搜索需要的只读本地数据视图。
///
/// 搜索服务只依赖这个接口，不依赖任何 Provider；由 providers/adapters
/// 下的适配器把状态层接到它上面。
abstract interface class SearchLocalSource {
  DiaryKind get scheduleUser;
  bool get isWindows;
  bool get isInitialLoadFinished;
  List<Category> get categories;
  List<Target> get targets;
  DateTime get currentDate;
  List<TimeSlot>? slotsForDate(String dateKey);
}
