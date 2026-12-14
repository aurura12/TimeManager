import 'package:material_ui/material_ui.dart';

import '../../theme/app_tokens.dart';
import '../../utils/app_snack_bar.dart';

/// 下载进度弹窗：服务层只推 notifier，弹窗由界面层负责。
void showUpdateDownloadingDialog(
  BuildContext context,
  ValueNotifier<double> progress,
  ValueNotifier<String> status,
) {
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => UpdateDownloadingDialog(
      progressNotifier: progress,
      statusNotifier: status,
    ),
  );
}

/// 下载失败弹窗：附「打开发布页」兜底。
void showUpdateDownloadFailedDialog(
  BuildContext context, {
  required String version,
  int? statusCode,
  String? message,
  required Future<bool> Function() openReleasePage,
}) {
  final displayMessage = message ??
      (statusCode == 401 || statusCode == 403
          ? '下载被拒绝，通常是私有仓库权限不足，或者 release 资产需要登录后访问。'
          : '下载失败，你可以先打开发布页手动下载，或稍后重试。');
  showDialog<void>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('下载失败'),
      content: Text(displayMessage),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () async {
            Navigator.pop(dialogContext);
            final opened = await openReleasePage();
            // 弹窗已关闭，只能由外层页面 context 决定是否还能提示。
            if (!opened && context.mounted) {
              showAppSnackBar(context, '无法打开发布页，请稍后重试');
            }
          },
          child: const Text('打开发布页'),
        ),
      ],
    ),
  );
}

/// 下载进度对话框。
class UpdateDownloadingDialog extends StatelessWidget {
  const UpdateDownloadingDialog({
    super.key,
    required this.progressNotifier,
    required this.statusNotifier,
  });

  final ValueNotifier<double> progressNotifier;
  final ValueNotifier<String> statusNotifier;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ValueListenableBuilder<double>(
            valueListenable: progressNotifier,
            builder: (context, progress, child) {
              return CircularProgressIndicator(
                value: progress > 0 ? progress : null,
                strokeWidth: 3,
              );
            },
          ),
          const SizedBox(height: 16),
          ValueListenableBuilder<String>(
            valueListenable: statusNotifier,
            builder: (context, status, child) {
              return Text(
                status,
                style: AppText.body,
              );
            },
          ),
          const SizedBox(height: 8),
          ValueListenableBuilder<double>(
            valueListenable: progressNotifier,
            builder: (context, progress, child) {
              if (progress <= 0) return const SizedBox.shrink();
              return Text(
                '${(progress * 100).toStringAsFixed(1)}%',
                style: AppText.caption.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}