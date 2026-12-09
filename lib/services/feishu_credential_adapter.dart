import '../contracts/feishu_credentials.dart';
import '../models/diary_kind.dart';
import '../models/feishu_calendar_models.dart';
import 'feishu_credentials_store.dart';

/// 转发现有静态凭据存储；持久化细节与安全降级策略保持不变。
class FeishuCredentialAdapter implements FeishuCredentialPort {
  const FeishuCredentialAdapter();

  @override
  Future<FeishuCredentials?> loadCredentials(DiaryKind kind) =>
      FeishuCredentialStore.loadCredentials(kind);

  @override
  Future<void> saveCredentials(DiaryKind kind, FeishuCredentials credentials) =>
      FeishuCredentialStore.saveCredentials(kind, credentials);

  @override
  Future<FeishuTokenSet?> loadTokens(DiaryKind kind) =>
      FeishuCredentialStore.loadTokens(kind);

  @override
  Future<void> clearTokens(DiaryKind kind) =>
      FeishuCredentialStore.clearTokens(kind);

  @override
  Future<bool> loadAutoSync(DiaryKind kind) =>
      FeishuCredentialStore.loadAutoSync(kind);

  @override
  Future<bool> loadNeedsReauth(DiaryKind kind) =>
      FeishuCredentialStore.loadNeedsReauth(kind);

  @override
  Future<void> saveNeedsReauth(DiaryKind kind, bool value) =>
      FeishuCredentialStore.saveNeedsReauth(kind, value);

  @override
  Future<DateTime?> loadLastSyncAt(DiaryKind kind) =>
      FeishuCredentialStore.loadLastSyncAt(kind);

  @override
  Future<String?> loadLastSyncSummary(DiaryKind kind) =>
      FeishuCredentialStore.loadLastSyncSummary(kind);
}
