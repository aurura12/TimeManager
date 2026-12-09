import 'package:material_ui/material_ui.dart';

import '../theme/app_tokens.dart';

/// 小组件动作无法识别时展示的兜底页。
///
/// 原先是 HomeWidgetActionRouter 的私有 Widget，搬到 screens 下，
/// 让服务层不再持有界面。
class InvalidHomeWidgetActionScreen extends StatelessWidget {
  const InvalidHomeWidgetActionScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('小组件操作')),
      body: Center(
        child: Padding(
          padding: AppSpacing.page,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.error_outline,
                size: 48,
                color: Theme.of(context).colorScheme.error,
              ),
              const SizedBox(height: AppSpacing.lg),
              Text(
                '无法识别这个小组件操作',
                style: textTheme.titleMedium,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: AppSpacing.sm),
              Text(
                '请返回后重新点击小组件中的快捷入口。',
                style: textTheme.bodyMedium,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: AppSpacing.lg),
              FilledButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('返回应用'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
