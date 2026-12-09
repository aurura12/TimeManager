import '../models/app_identity.dart';
import '../models/diary_kind.dart';
import '../models/google_calendar_user.dart';

/// 当前身份的只读视图：模式、逻辑人、Google 用户与切换通知。
///
/// 页面只需要「现在是谁、变没变」，不需要读写持久化。实现见
/// `AppIdentityQueryAdapter`，底层仍是现有的全局身份服务；本轮只收窄
/// 读取面，不动身份状态归属。
abstract interface class AppIdentityQuery {
  AppIdentityMode get mode;

  bool get isManualMode;

  bool get isGoogleMode;

  DiaryKind? get manualKind;

  bool get isLoaded;

  GoogleCalendarUser? get googleUser;

  DiaryKind? get personKind;

  AppIdentity? get currentIdentity;

  bool get hasIdentity;

  /// 当前身份的快照字符串；未选择身份时为 null。
  String? get identityStamp;

  /// 身份变化广播，页面据此刷新。
  Stream<void> get changes;

  /// 读取持久化的身份；重复调用会合并。
  Future<void> load();
}
