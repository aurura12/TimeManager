import 'package:shared_preferences/shared_preferences.dart';

import '../models/diary_kind.dart';
import '../models/daily_record_document.dart';
import 'app_identity_service.dart';

/// 所有平台都按身份隔离，数据和待上传标记在同一份 JSON 中原子保存。
class DailyRecordLocalStore {
  DailyRecordLocalStore({this.baseKey = preferenceBaseKey});
  final String baseKey;

  String _key(DiaryKind kind) => AppIdentityResolver.dataKey(kind, baseKey);

  static const preferenceBaseKey = 'wake_up_records_v1';

  static String keyFor(DiaryKind kind) =>
      AppIdentityResolver.dataKey(kind, preferenceBaseKey);

  Future<DailyRecordDocument> load(DiaryKind kind) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key(kind));
    return raw == null
        ? DailyRecordDocument()
        : DailyRecordDocument.decode(raw);
  }

  Future<void> save(DiaryKind kind, DailyRecordDocument document) async {
    final prefs = await SharedPreferences.getInstance();
    final saved = await prefs.setString(
      _key(kind),
      document.encode(includeLocalState: true),
    );
    if (!saved) throw StateError('无法保存记录，请重试');
  }
}
