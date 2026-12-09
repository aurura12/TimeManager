import '../contracts/google_account.dart';
import 'google_calendar_service.dart';

/// 转发现有 Google 会话状态；登录与恢复流程仍留在原服务。
class GoogleAccountAdapter implements GoogleAccount {
  const GoogleAccountAdapter();

  @override
  bool get isSignedIn => GoogleCalendarService.isSignedIn;

  @override
  bool get isConfigured => GoogleCalendarService.isConfigured;

  @override
  bool get needsCalendarReconnect => GoogleCalendarService.needsCalendarReconnect;

  @override
  String? get lastLoginError => GoogleCalendarService.lastLoginError;

  @override
  Future<void> logout({bool clearManualIdentity = true}) =>
      GoogleCalendarService.logout(clearManualIdentity: clearManualIdentity);
}
