import '../models/diary_kind.dart';

/// 身份切换的写入面；身份状态读取走 [SettingsStatusView]。
abstract interface class IdentityActions {
  Future<void> setScheduleUser(DiaryKind kind);
}
