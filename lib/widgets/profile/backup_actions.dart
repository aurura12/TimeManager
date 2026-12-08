import 'package:material_ui/material_ui.dart';

import '../../contracts/backup_actions.dart';
import '../../services/data_backup_service.dart';
import '../../utils/app_snack_bar.dart';

/// 导出备份：选路径写 JSON，成功/失败都用提示条反馈。
Future<void> exportBackup(BuildContext context, BackupActions provider) async {
  final result = await DataBackupService.exportToFile(
    exportJson: provider.exportBackupJson,
  );
  if (!context.mounted || result.cancelled) return;

  final messenger = ScaffoldMessenger.of(context);
  if (result.success) {
    showAppSnackBarOn(messenger, '备份已导出');
  } else {
    showAppSnackBarOn(messenger, result.error ?? '导出失败');
  }
}

/// 导入备份：先解析预览并二次确认，确认后才覆盖。
///
/// 覆盖范围只限日程相关数据（时间块/分类/目标/模板/同步状态），
/// 日记、出行、打卡、照片、AI 复盘、日志与应用设置不受影响。
Future<void> importBackup(BuildContext context, BackupActions provider) async {
  final picked = await DataBackupService.pickBackupFile(
    previewJson: provider.previewBackupJson,
  );
  if (!context.mounted || picked.result.cancelled) return;

  if (!picked.result.success ||
      picked.preview == null ||
      picked.json == null) {
    showAppSnackBar(context, picked.result.error ?? '无法读取备份文件');
    return;
  }

  final preview = picked.preview!;
  final exportedLabel = _backupExportedAtLabel(preview.exportedAt);

  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('确认导入'),
      content: Text(
        '导入将覆盖当前日程数据，此操作不可撤销。\n'
        '备份包含时间块、分类、目标、日程模板及相关同步状态；'
        '不会覆盖日记、出行、打卡、照片、AI 复盘、日志或应用设置。\n\n'
        '$exportedLabel\n'
        '${preview.dayCount} 天记录 · '
        '${preview.targetCount} 个目标 · '
        '${preview.categoryCount} 个分类 · '
        '${preview.templateCount} 个模板',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('覆盖导入'),
        ),
      ],
    ),
  );

  if (confirmed != true || !context.mounted) return;

  final result = await DataBackupService.importFromJson(
    importJson: provider.importBackupJson,
    jsonStr: picked.json!,
  );
  if (!context.mounted) return;

  showAppSnackBar(
    context,
    result.success ? '数据已恢复' : (result.error ?? '导入失败'),
  );
}

String _backupExportedAtLabel(String? exportedAt) {
  if (exportedAt == null || exportedAt.trim().isEmpty) {
    return '未知导出时间';
  }
  final display =
      exportedAt.length > 16 ? exportedAt.substring(0, 16) : exportedAt;
  return '导出时间：${display.replaceFirst('T', ' ')}';
}