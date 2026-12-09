import '../../models/category.dart';
import '../../models/diary_kind.dart';
import '../../models/search_local_source.dart';
import '../../models/target.dart';
import '../../models/time_slot.dart';
import '../time_provider.dart';

/// 把 [TimeProvider] 适配成搜索服务需要的只读视图。
///
/// 适配器留在 providers 层，服务层因此不需要知道 Provider 的存在。
class TimeProviderSearchSource implements SearchLocalSource {
  TimeProviderSearchSource(this._provider);

  final TimeProvider _provider;

  @override
  DiaryKind get scheduleUser => _provider.settingsStatus.scheduleUser;

  @override
  bool get isWindows => _provider.isWindows;

  @override
  bool get isInitialLoadFinished => _provider.shellStatus.isInitialLoadFinished;

  @override
  List<Category> get categories => _provider.scheduleQuery.categories;

  @override
  List<Target> get targets => _provider.targetStats.targets;

  @override
  DateTime get currentDate => _provider.scheduleQuery.currentDate;

  @override
  List<TimeSlot>? slotsForDate(String dateKey) =>
      _provider.scheduleQuery.getSlotsForDate(dateKey);
}
