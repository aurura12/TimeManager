import 'dart:async';

import '../models/diary_kind.dart';
import '../models/google_calendar_user.dart';
import '../models/known_google_users.dart';
import '../utils/platform_features.dart';
import 'app_identity_service.dart';
import 'app_user_identity_store.dart';
import 'google_calendar_service.dart';

/// 打卡身份解析：Google 账号或桌面手动选择的角色。
///
/// 缓存只在这里维护；服务层每次公开操作前调用 [loadAppIdentity] 即可，
/// 不要在每个方法开头重置手动身份。
class CheckInIdentityResolver {
  GoogleCalendarUser? _manualUser;

  /// 桌面手动身份（未加载时为 null）。
  GoogleCalendarUser? get manualUser => _manualUser;

  GoogleCalendarUser? get currentUser => isDesktopPlatform
      ? (_manualUser ?? AppIdentityService.currentUser)
      : AppIdentityService.currentUser;

  bool get hasIdentity => currentUser != null;

  Future<void> loadAppIdentity() => AppIdentityService.load();

  /// 初始化时的身份加载：应用身份 + 桌面手动身份/Google 后台恢复。
  Future<void> loadForInitialize() async {
    await AppIdentityService.load();
    // Windows 无 Google 登录，打卡身份来自手动选择的角色。
    if (isDesktopPlatform) {
      _manualUser = await _loadManualUser();
    } else if (AppIdentityService.isGoogleMode &&
        AppIdentityService.personKind != null) {
      // 手动模式不应因为进入打卡页而触发 Google 恢复。
      unawaited(GoogleCalendarService.restoreSignIn(background: true));
    }
  }

  /// 写操作前按需加载桌面手动身份。
  Future<GoogleCalendarUser?> requireUser() async {
    if (isDesktopPlatform) {
      _manualUser ??= await _loadManualUser();
      return _manualUser ?? AppIdentityService.currentUser;
    }
    return AppIdentityService.currentUser;
  }

  /// 从手动身份派生打卡用户，保证跨设备稳定且照片目录与安卓一致。
  Future<GoogleCalendarUser?> _loadManualUser() async {
    final kind = await AppUserIdentityStore.loadManualKind();
    if (kind == null) return null;
    switch (kind) {
      case DiaryKind.g:
        return GoogleCalendarUser(
          email: KnownGoogleUsers.guaiGuaiEmail,
          id: 'manual-g',
          displayName: '乖乖',
        );
      case DiaryKind.j:
        return GoogleCalendarUser(
          email: KnownGoogleUsers.jingJingEmail,
          id: 'manual-j',
          displayName: '晶晶',
        );
    }
  }
}
