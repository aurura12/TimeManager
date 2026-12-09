import '../models/diary_kind.dart';
import '../models/diary_local_models.dart';

/// 日记本地数据的读写端口。
///
/// 页面与控制器只需要「存取草稿 / 取 token / 读写远端基线」，不关心底层是
/// SharedPreferences 还是别的存储。实现见 `DiaryLocalStore`。
abstract interface class DiaryLocalStorage {
  Future<String?> loadToken();

  Future<void> saveToken(String token);

  Future<DiaryKind> loadPreferredKind();

  Future<void> savePreferredKind(DiaryKind kind);

  Future<DiaryKind?> loadManualKind();

  Future<String?> loadDraftBody(DiaryKind kind, DateTime date);

  /// 保存成功返回 true；写入失败返回 false，调用方必须提示用户。
  Future<bool> saveDraftBody(DiaryKind kind, DateTime date, String body);

  Future<DateTime?> loadDraftStartedAt(DiaryKind kind, DateTime date);

  Future<bool> saveDraftStartedAt(
    DiaryKind kind,
    DateTime date,
    DateTime startedAt,
  );

  Future<void> markDraftPending(DiaryKind kind, DateTime date);

  Future<bool> isDraftPending(DiaryKind kind, DateTime date);

  Future<void> clearDraftPending(DiaryKind kind, DateTime date);

  Future<bool> hasPendingDraftFor(DiaryKind? kind);

  Future<List<DiaryLocalDraft>> loadDrafts({required DiaryKind kind});

  Future<DiaryRemoteBaseline?> loadRemoteBaseline(
    DiaryKind kind,
    DateTime date,
  );

  Future<void> saveRemoteBaseline(
    DiaryKind kind,
    DateTime date, {
    required String? path,
    required String? sha,
    required bool notFound,
  });

  Future<void> removeRemoteBaseline(DiaryKind kind, DateTime date);
}
