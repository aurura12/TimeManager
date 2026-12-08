import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../models/check_in_goal.dart';
import '../../models/check_in_record.dart';
import '../../models/check_in_view_filter.dart';
import '../../models/known_google_users.dart';
import '../../models/sync_center_state.dart';
import '../../services/check_in_reminder_service.dart';
import '../../services/check_in_sync_service.dart';

/// 打卡页的视图模型。
///
/// 原先这些逻辑全写在 `_CheckInScreenState` 里：加载/重载、筛选、派生列表、
/// 归属校验各自散在字段、getter 和按钮回调中，测试只能整个页面一起跑。
/// 收到这里之后，页面只保留弹窗、导航和提示条，判断「能不能打卡」「该显示
/// 哪些目标」都可以单独测。
class CheckInPageController extends ChangeNotifier {
  CheckInPageController({
    required this.sync,
    required Stream<void> identityChanges,
    Stream<SyncModule>? pullCompleted,
  }) {
    _identitySubscription = identityChanges.listen((_) => _notify());
    // 同步中心的拉取跑在它自己的服务实例上，只写本地存储：不订阅这个信号，
    // 页面会一直用旧副本渲染。
    _pullCompletedSubscription = pullCompleted
        ?.where((module) => module == SyncModule.checkIn)
        .listen((_) => unawaited(reloadFromLocal()));
  }

  /// 页面与子页面（详情、打卡面板）共用的同步服务实例。
  final CheckInSyncService sync;

  late final StreamSubscription<void> _identitySubscription;
  StreamSubscription<SyncModule>? _pullCompletedSubscription;

  bool _disposed = false;
  CheckInViewFilter _filter = CheckInViewFilter.all;

  CheckInViewFilter get filter => _filter;

  void setFilter(CheckInViewFilter value) {
    if (_filter == value) return;
    _filter = value;
    _notify();
  }

  bool get loading => sync.loading;
  bool get syncing => sync.syncing;
  bool get hasIdentity => sync.hasIdentity;

  /// 全部目标（含已归档）。
  List<CheckInGoal> get goals => sync.goalsWithRecords;

  /// 主列表展示的目标。
  List<CheckInGoal> get visibleGoals =>
      goals.where((goal) => goal.isVisibleInMainList).toList();

  List<CheckInGoal> get filteredGoals {
    final visible = visibleGoals;
    switch (_filter) {
      case CheckInViewFilter.all:
        return visible;
      case CheckInViewFilter.guaiGuai:
        return visible
            .where(
              (g) => g.isOwnedBy(
                '',
                email: KnownGoogleUsers.guaiGuaiEmail,
              ),
            )
            .toList();
      case CheckInViewFilter.jingJing:
        return visible
            .where(
              (g) => g.isOwnedBy(
                '',
                email: KnownGoogleUsers.jingJingEmail,
              ),
            )
            .toList();
    }
  }

  List<CheckInGoal> get archivedGoals =>
      goals.where((g) => g.isArchived).toList();

  int get archivedCount => archivedGoals.length;

  List<CheckInRecord> get filteredRecords {
    final records = goals.expand((g) => g.records);
    switch (_filter) {
      case CheckInViewFilter.all:
        return records.toList();
      case CheckInViewFilter.guaiGuai:
      case CheckInViewFilter.jingJing:
        return records
            .where(
              (r) => r.belongsTo(
                '',
                _filter == CheckInViewFilter.guaiGuai
                    ? KnownGoogleUsers.guaiGuaiEmail
                    : KnownGoogleUsers.jingJingEmail,
              ),
            )
            .toList();
    }
  }

  int get todaySelectedCheckedCount => filteredGoals
      .where((g) => g.isCompletedTodayBy(g.ownerId, email: g.ownerEmail))
      .length;

  int get selectedGoalCount => filteredGoals.length;

  /// 目标是否属于当前身份（用于卡片上的打卡按钮可用性）。
  bool isOwnedByCurrentUser(CheckInGoal goal) {
    final user = sync.currentUser;
    final userId = user?.id;
    if (userId == null) return false;
    return goal.isOwnedBy(userId, email: user?.email);
  }

  /// 当前身份今天是否已在该目标下打过卡。
  bool isCheckedTodayByCurrentUser(CheckInGoal goal) {
    final user = sync.currentUser;
    final userId = user?.id;
    if (userId == null) return false;
    return goal.isCompletedTodayBy(userId, email: user?.email);
  }

  /// 新建目标前的身份检查；null 表示可以继续。
  String? addGoalBlockedReason() =>
      sync.hasIdentity ? null : '请先在「我的」中选择身份或完成 Google 登录';

  /// 打卡/补打卡前的身份与归属检查；null 表示可以继续。
  String? checkInBlockedReason(CheckInGoal goal) {
    if (!sync.hasIdentity) return '请先选择身份或完成 Google 登录';
    final user = sync.currentUser;
    final userId = user?.id;
    if (userId == null) return '无法获取用户信息，请重新登录';
    if (!goal.isOwnedBy(userId, email: user?.email)) return '只能在自己的目标下打卡';
    return null;
  }

  /// 首次加载：先亮出 loading，再读本地并刷新提醒。
  Future<void> load() async {
    _notify();
    await sync.initialize(silent: false);
    _notify();
    unawaited(CheckInReminderService.reconcile(allGoals: goals, force: true));
  }

  /// 重读被同步中心写入的本地打卡数据。
  Future<void> reloadFromLocal() async {
    await sync.reloadLocal();
    _notify();
    // 目标列表是提醒的权威来源：拉取可能带来别的设备删掉的目标，
    // 这里和 [load] 一样顺手清一次失效提醒。
    unawaited(CheckInReminderService.reconcile(allGoals: goals, force: true));
  }

  /// 页面在弹窗/子页面返回后调用：数据可能已被改写，通知重建。
  void refresh() => _notify();

  void _notify() {
    if (_disposed) return;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _pullCompletedSubscription?.cancel();
    _identitySubscription.cancel();
    super.dispose();
  }
}
