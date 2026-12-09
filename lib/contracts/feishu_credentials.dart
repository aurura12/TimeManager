import '../models/diary_kind.dart';
import '../models/feishu_calendar_models.dart';

/// 飞书设置的读取与写入端口（只覆盖设置页真正用到的方法）。
///
/// 其余队列/同步内部状态仍由 `FeishuCredentialStore` 直接读写，不在这一个
/// 端口里扩散；页面只需要这些能力。
abstract interface class FeishuCredentialPort {
  Future<FeishuCredentials?> loadCredentials(DiaryKind kind);

  Future<void> saveCredentials(DiaryKind kind, FeishuCredentials credentials);

  Future<FeishuTokenSet?> loadTokens(DiaryKind kind);

  Future<void> clearTokens(DiaryKind kind);

  Future<bool> loadAutoSync(DiaryKind kind);

  Future<bool> loadNeedsReauth(DiaryKind kind);

  Future<void> saveNeedsReauth(DiaryKind kind, bool value);

  Future<DateTime?> loadLastSyncAt(DiaryKind kind);

  Future<String?> loadLastSyncSummary(DiaryKind kind);
}
