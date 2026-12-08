import '../models/backup_models.dart';

/// 备份导出、预检与导入。读写都不经过 UI 状态。
abstract interface class BackupActions {
  String exportBackupJson();

  BackupPreview? previewBackupJson(String jsonStr);

  Future<void> importBackupJson(String jsonStr);
}
