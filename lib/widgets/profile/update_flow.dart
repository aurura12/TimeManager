import 'package:material_ui/material_ui.dart';

import 'package:provider/provider.dart';

import '../../contracts/update_gateway.dart';

import 'update_dialogs.dart';
import '../../utils/app_snack_bar.dart';

/// 「检查更新」的完整流程：查版本、确认、下载安装或打开发布页。
///
/// 只依赖传进来的 context（用于弹窗与提示），不持有页面状态。
Future<void> checkForAppUpdate(BuildContext context) async {
  final result = await context.read<UpdateGateway>().checkForUpdate();

  if (!context.mounted) return;

  if (result.hasError) {
    showAppSnackBar(context, result.error!);
    return;
  }

  if (!result.hasUpdate) {
    showAppSnackBar(context, '当前已是最新版本');
    return;
  }

  final updateInfo = result.info!;
  // Release 正文的首行是版本标题，弹窗本身已经显示版本号，去掉避免残留 ##。
  final notes = updateInfo.releaseNotes
      .replaceFirst(RegExp(r'^##[^\n]*\n+'), '')
      .trim();

  // 显示更新内容弹窗
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text('发现新版本 v${updateInfo.version}'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (notes.isNotEmpty) ...[
            const Text('更新内容：',
                style: TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            Container(
              constraints: const BoxConstraints(maxHeight: 200),
              child: SingleChildScrollView(
                child: Text(notes),
              ),
            ),
          ] else
            const Text('暂无更新说明'),
          if (updateInfo.formattedSize != null) ...[
            const SizedBox(height: 12),
            Text('安装包大小：${updateInfo.formattedSize}'),
          ],
          if (!updateInfo.canAutoInstall) ...[
            const SizedBox(height: 12),
            Text(
              '该发布缺少可信的 SHA-256 校验摘要，仅可打开发布页手动下载；应用不会自动安装。',
              style: TextStyle(
                color: Theme.of(context).colorScheme.error,
              ),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('稍后'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: Text(updateInfo.canAutoInstall ? '下载更新' : '打开发布页'),
        ),
      ],
    ),
  );

  if (confirmed == true && context.mounted) {
    if (updateInfo.canAutoInstall) {
      final progress = ValueNotifier<double>(0);
      final status = ValueNotifier<String>('准备下载...');
      var dialogOpen = false;
      void closeDialog() {
        if (!dialogOpen) return;
        dialogOpen = false;
        if (context.mounted) {
          Navigator.of(context, rootNavigator: true).pop();
        }
      }

      await context.read<UpdateGateway>().downloadAndInstall(
        updateInfo.downloadUrl,
        updateInfo.version,
        expectedSizeBytes: updateInfo.sizeBytes,
        onDownloadStarted: () {
          if (!context.mounted) return;
          dialogOpen = true;
          showUpdateDownloadingDialog(context, progress, status);
        },
        onDownloadEnded: closeDialog,
        onDownloadFailed: (message, statusCode) {
          closeDialog();
          if (!context.mounted) return;
          showUpdateDownloadFailedDialog(
            context,
            version: updateInfo.version,
            statusCode: statusCode,
            message: message,
            openReleasePage: () =>
                context.read<UpdateGateway>().openReleasePage(updateInfo.version),
          );
        },
      );
    } else if (!await context.read<UpdateGateway>().openReleasePage(updateInfo.version) &&
        context.mounted) {
      showAppSnackBar(context, '无法打开发布页，请稍后重试');
    }
  }
}