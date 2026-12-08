import 'package:material_ui/material_ui.dart';

import '../contracts/category_actions.dart';
import '../contracts/category_sidebar_view.dart';
import '../theme/app_tokens.dart';
import '../utils/app_snack_bar.dart';

/// 「已归档」事件列表：归档只收起首页入口，历史仍按原事件统计。
///
/// 这里只提供恢复，不提供编辑/删除；需要改名或删子事件时先恢复再回首页操作，
/// 避免在归档状态下改动分类导致归属关系难以核对。
class ArchivedEventsScreen extends StatelessWidget {
  const ArchivedEventsScreen({
    super.key,
    required this.view,
    required this.actions,
  });

  final CategorySidebarView view;
  final CategoryActions actions;

  void _restore(BuildContext context, String categoryId, String name) {
    if (!actions.setCategoryArchived(categoryId, false)) {
      showAppSnackBar(context, '恢复失败，请稍后重试');
      return;
    }
    showAppSnackBar(context, '已恢复「$name」');
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('已归档')),
      body: ListenableBuilder(
        listenable: view,
        builder: (context, _) {
          final categories = view.archivedCategories;
          if (categories.isEmpty) {
            return Center(
              child: Text(
                '还没有归档的事件',
                style: AppText.body.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            );
          }
          return Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: AppSizes.desktopFormMaxWidth,
              ),
              child: ListView.separated(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.pageHorizontal,
                  vertical: AppSpacing.sm,
                ),
                itemCount: categories.length,
                separatorBuilder: (context, index) =>
                    Divider(height: 1, color: colorScheme.outlineVariant),
                itemBuilder: (context, index) {
                  final category = categories[index];
                  final subCount = category.subCategories.length +
                      category.hiddenSubCategories.length;
                  return ListTile(
                    contentPadding:
                        const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
                    leading: Container(
                      width: 12,
                      height: 12,
                      decoration: BoxDecoration(
                        color: category.color,
                        shape: BoxShape.circle,
                      ),
                    ),
                    title: Text(
                      category.name,
                      style: AppText.body.copyWith(
                        fontWeight: FontWeight.w600,
                        color: colorScheme.onSurface,
                      ),
                    ),
                    subtitle: subCount == 0
                        ? null
                        : Text(
                            '$subCount 个子事件',
                            style: AppText.caption.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                    trailing: TextButton(
                      onPressed: () =>
                          _restore(context, category.id, category.name),
                      child: const Text('恢复'),
                    ),
                  );
                },
              ),
            ),
          );
        },
      ),
    );
  }
}