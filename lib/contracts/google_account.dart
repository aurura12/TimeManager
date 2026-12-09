/// Google 账号在界面上的只读状态与退出动作。
///
/// 登录、恢复会话、日历 API 仍由 `GoogleCalendarService` 负责；页面只需要
/// 「是否登录 / 能否用 / 出过错 / 退出」。
abstract interface class GoogleAccount {
  bool get isSignedIn;

  bool get isConfigured;

  bool get needsCalendarReconnect;

  String? get lastLoginError;

  Future<void> logout({bool clearManualIdentity = true});
}
