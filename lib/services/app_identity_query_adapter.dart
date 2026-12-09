import '../contracts/app_identity_query.dart';
import '../models/app_identity.dart';
import '../models/diary_kind.dart';
import '../models/google_calendar_user.dart';
import 'app_identity_service.dart';

/// 把现有全局身份服务适配成只读端口。
///
/// 身份状态仍由 `AppIdentityService` 与 `IdentityCoordinator` 持有，这一层
/// 只做转发；等两者合并成单源后，把这里换成 Coordinator 即可，页面不用改。
class AppIdentityQueryAdapter implements AppIdentityQuery {
  const AppIdentityQueryAdapter();

  @override
  AppIdentityMode get mode => AppIdentityService.mode;

  @override
  bool get isManualMode => AppIdentityService.isManualMode;

  @override
  bool get isGoogleMode => AppIdentityService.isGoogleMode;

  @override
  DiaryKind? get manualKind => AppIdentityService.manualKind;

  @override
  bool get isLoaded => AppIdentityService.isLoaded;

  @override
  GoogleCalendarUser? get googleUser => AppIdentityService.googleUser;

  @override
  DiaryKind? get personKind => AppIdentityService.personKind;

  @override
  AppIdentity? get currentIdentity => AppIdentityService.currentIdentity;

  @override
  bool get hasIdentity => AppIdentityService.hasIdentity;

  @override
  String? get identityStamp => AppIdentityService.identityStamp;

  @override
  Stream<void> get changes => AppIdentityService.changes;

  @override
  Future<void> load() => AppIdentityService.load();
}
