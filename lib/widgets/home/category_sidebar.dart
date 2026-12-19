import 'dart:io';

import 'package:flutter_slidable/flutter_slidable.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:reorderables/reorderables.dart';

import '../../contracts/category_sidebar_view.dart';
import '../../models/category.dart';
import '../../models/category_labels.dart';
import '../../models/event_label_style.dart';
import '../../models/schedule_template.dart';
import '../../providers/event_label_style_provider.dart';
import '../../theme/app_semantic_colors.dart';
import '../../theme/app_theme.dart';
import '../../theme/app_tokens.dart';
import '../../utils/platform_features.dart';
import '../brush_mode_card.dart';
import '../legacy_material_bridge.dart';
import '../motion_transitions.dart';
import '../template_bar.dart';
import 'category_sidebar_item.dart';

/// 侧栏里需要回到页面状态的动作：对话框、模板、刷子、归档页都由调用方提供，
/// 侧栏本身不认识 HomeScreenState。
class CategorySidebarActions {
  const CategorySidebarActions({
    required this.onAddCategory,
    required this.onEditCategory,
    required this.onDeleteCategory,
    required this.onCategoryTap,
    required this.onSubCategoryTap,
    required this.onCategoryContextMenu,
    required this.onTemporaryEventTap,
    required this.onOpenArchived,
    required this.onEnteringAnimationDone,
    required this.onExitBrush,
    required this.onTemplateTap,
    required this.onManageTemplates,
    required this.onCopyYesterday,
    this.onVoiceInput,
  });

  final VoidCallback onAddCategory;
  final void Function(Category category, int index) onEditCategory;
  final void Function(int index, Category category) onDeleteCategory;
  final void Function(Category category) onCategoryTap;
  final void Function(Category category, String subLabel) onSubCategoryTap;
  final void Function(Offset position, int index, Category category)
      onCategoryContextMenu;
  final VoidCallback onTemporaryEventTap;
  final VoidCallback onOpenArchived;
  final void Function(String categoryId) onEnteringAnimationDone;
  final VoidCallback onExitBrush;
  final void Function(ScheduleTemplate template) onTemplateTap;
  final VoidCallback onManageTemplates;
  final VoidCallback onCopyYesterday;

  /// 安卓才有语音录入；为 null 时模板栏不显示语音入口。
  final VoidCallback? onVoiceInput;
}

/// 首页左侧事件栏：模板栏 + 事件列表（桌面端是分组网格）+ 添加 / 已归档入口。
class CategorySidebar extends StatefulWidget {
  final CategorySidebarView provider;
  final CategorySidebarActions actions;

  /// 刷子模式：模板栏标题行换成刷子卡片。
  final bool brushMode;
  final String brushLabel;

  /// 刷子当前锁定的事件 / 子事件；用于在列表里画出选中态。
  final String? brushCategoryId;
  final String? brushSubLabel;

  /// 刚创建的事件 id，用于播放一次入场动画。
  final String? enteringCategoryId;

  const CategorySidebar({
    super.key,
    required this.provider,
    required this.actions,
    required this.brushMode,
    required this.brushLabel,
    this.brushCategoryId,
    this.brushSubLabel,
    this.enteringCategoryId,
  });

  @override
  State<CategorySidebar> createState() => _CategorySidebarState();
}

class _CategorySidebarState extends State<CategorySidebar> {
  final ScrollController _categoryScrollController = ScrollController();

  @override
  void dispose() {
    _categoryScrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final surfaces = AppSurfaces.of(context);
    final provider = widget.provider;
    final actions = widget.actions;
    final activeCategories = provider.activeCategories;

    return ColoredBox(
      color: surfaces.sidebar,
      child: LayoutBuilder(
          builder: (context, bounds) => Column(
                children: [
                  _templateArea(
                      bounds,
                      TemplateBar(
                        templates: provider.templates,
                        headerOverride: widget.brushMode
                            ? BrushModeCard(
                                label: widget.brushLabel,
                                onExit: actions.onExitBrush,
                              )
                            : null,
                        onTemplateTap: actions.onTemplateTap,
                        onManageTap: actions.onManageTemplates,
                        onCopyYesterdayTap: actions.onCopyYesterday,
                        onVoiceTap:
                            Platform.isAndroid ? actions.onVoiceInput : null,
                      )),
                  Expanded(
                    child: isDesktopPlatform
                        ? _buildDesktopCategoryGrid(activeCategories)
                        : ReorderableListView.builder(
                            scrollController: _categoryScrollController,
                            // 1. 核心排序逻辑
                            itemCount: activeCategories.length,
                            onReorderItem: (oldIndex, newIndex) {
                              provider.reorderCategories(oldIndex, newIndex);
                            },

                            // 2. 补齐底部添加按钮与已归档入口
                            footer: Column(
                              children: [
                                _buildAddCategoryButton(),
                                _buildArchivedEntry(),
                              ],
                            ),

                            // 3. 列表项构建
                            itemBuilder: (context, index) {
                              final category = activeCategories[index];
                              return ListItemEntrance(
                                // ReorderableListView 要求直接子节点带 key。
                                key: ValueKey('category-entry-${category.id}'),
                                playing:
                                    widget.enteringCategoryId == category.id,
                                onEnd: () => actions
                                    .onEnteringAnimationDone(category.id),
                                child: _buildSlidableCategory(index, category),
                              );
                            },
                          ),
                  ),
                ],
              )),
    );
  }

  // 小窗或键盘挤压侧栏时，模板区可滚动，事件列表仍能使用。
  Widget _templateArea(BoxConstraints bounds, Widget child) {
    if (bounds.maxHeight >= AppSizes.minTapTarget * 9) return child;
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: bounds.maxHeight * 0.6),
      child: SingleChildScrollView(primary: false, child: child),
    );
  }

  Widget _buildAddCategoryButton() {
    final surfaces = AppSurfaces.of(context);
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: isDesktopPlatform ? 0 : AppSpacing.xs,
        vertical: AppSpacing.sm,
      ),
      child: LayoutBuilder(builder: (context, constraints) {
        final textWidth =
            MediaQuery.textScalerOf(context).scale(AppText.caption.fontSize!) *
                4;
        const iconAndPadding =
            AppSpacing.block + AppSpacing.xs + 2 * AppSpacing.sm;
        final full = constraints.maxWidth >= textWidth + iconAndPadding;
        return Tooltip(
          message: '添加事件',
          child: SizedBox(
            width: double.infinity,
            child: OutlinedButton(
              onPressed: widget.actions.onAddCategory,
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(0, AppSizes.button),
                tapTargetSize: MaterialTapTargetSize.padded,
                padding: AppSpacing.chip,
                backgroundColor: surfaces.card,
                side: BorderSide(color: surfaces.border),
                shape: const RoundedRectangleBorder(
                  borderRadius: AppRadius.badgeAll,
                ),
              ),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.add, size: AppSpacing.block),
                    const SizedBox(width: AppSpacing.xs),
                    Text(full ? '添加事件' : '添加',
                        style: AppText.caption
                            .copyWith(fontWeight: FontWeight.w600)),
                  ],
                ),
              ),
            ),
          ),
        );
      }),
    );
  }

  Widget _buildArchivedEntry({bool showLabel = false}) {
    final count = widget.provider.archivedCategories.length;
    if (count == 0) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(
          AppSpacing.sm, 0, AppSpacing.sm, AppSpacing.sm),
      child: TextButton.icon(
        onPressed: widget.actions.onOpenArchived,
        icon: const Icon(Icons.inventory_2_outlined, size: 18),
        label: Text(showLabel ? '已归档 · $count' : '已归档 ($count)'),
        style: TextButton.styleFrom(
          minimumSize: const Size.fromHeight(40),
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
        ),
      ),
    );
  }

  Widget _buildDesktopCategoryGrid(List<Category> activeCategories) {
    return LayoutBuilder(builder: (context, constraints) {
      final available = constraints.maxWidth - AppSpacing.sm;
      final minTileWidth = AppSizes.desktopCategoryTileMinWidth *
          MediaQuery.textScalerOf(context).scale(AppText.caption.fontSize!) /
          AppText.caption.fontSize!;
      final columns = ((available + AppSpacing.sm) /
              (minTileWidth + AppSpacing.sm))
          .floor()
          .clamp(
              1, activeCategories.isEmpty ? 1 : activeCategories.length);
      final tileWidth = (available - (columns - 1) * AppSpacing.sm) / columns;
      final wrap = ReorderableWrap(
        // 不能传 controller：与 ignorePrimaryScrollController 同时出现会让
        // reorderables 走「裸 Wrap」分支、丢掉 SingleChildScrollView，导致
        // 展开分组撑高后无法滚动（桌面端）。留空由包内部自建滚动视图。
        ignorePrimaryScrollController: true,
        padding: const EdgeInsets.all(AppSpacing.xs),
        spacing: AppSpacing.sm,
        runSpacing: AppSpacing.xs,
        needsLongPressDraggable: false,
        // 默认反馈会套旧 material 的 Material，拖动时子项里的 InkWell 会断言。
        buildDraggableFeedback: materialUiDraggableFeedback,
        onReorder: widget.provider.reorderCategories,
        footer: SizedBox(
          width: available,
          child: Column(
            children: [
              _buildAddCategoryButton(),
              _buildArchivedEntry(
                  showLabel:
                      available >= AppSizes.desktopCategoryPanelDefaultWidth),
            ],
          ),
        ),
        children: [
          for (var index = 0; index < activeCategories.length; index++)
            ListItemEntrance(
              key: ValueKey(
                  'category-tile-entry-${activeCategories[index].id}'),
              playing: widget.enteringCategoryId == activeCategories[index].id,
              onEnd: () => widget.actions
                  .onEnteringAnimationDone(activeCategories[index].id),
              child: SizedBox(
                key: ValueKey('category-tile-${activeCategories[index].id}'),
                width: tileWidth,
                child: _buildSlidableCategory(index, activeCategories[index]),
              ),
            ),
        ],
      );

      // reorderables 仍在读旧的 MaterialLocalizations，必须包一层兼容桥。
      return LegacyMaterialBridge(child: wrap);
    });
  }

  Widget _buildSlidableCategory(int index, Category category) {
    return Slidable(
      // Slidable 必须有唯一的 Key 才能在排序时保持状态
      key: ValueKey('slidable_${category.id}'),
      // 桌面横向拖动用于跨列排序，删除由右键菜单提供。
      enabled: !isDesktopPlatform,

      // 配置左滑删除按钮
      endActionPane: category.name == temporaryCategoryName
          ? null
          : ActionPane(
              motion: const DrawerMotion(),
              extentRatio: 0.6, // 侧滑展开的宽度比例
              children: [
                SlidableAction(
                  onPressed: (context) =>
                      widget.actions.onDeleteCategory(index, category),
                  backgroundColor: AppSemanticColors.danger,
                  foregroundColor:
                      AppSemanticColors.onColor(AppSemanticColors.danger),
                  icon: Icons.delete,
                  label: '删除',
                  borderRadius: AppRadius.badgeAll,
                ),
              ],
            ),

      // 包装原有的分类 UI
      child: _buildCategoryItem(index, category),
    );
  }

  Widget _buildCategoryItem(int catIndex, Category cat) {
    final provider = widget.provider;
    final actions = widget.actions;
    final isTemporary = cat.name == temporaryCategoryName;
    // 事件名显示方式：本机偏好，未注册 Provider 时按默认两行
    final labelStyle = context.watch<EventLabelStyleProvider?>()?.style ??
        EventLabelStyle.twoLines;

    final brushOnThisCategory =
        widget.brushMode && widget.brushCategoryId == cat.id;

    return CategorySidebarItem(
      category: cat,
      expanded: provider.getCategoryExpandState(cat.id),
      isTemporary: isTemporary,
      // 刷子选中态：整格高亮（只锁了分类）或单个子事件高亮
      brushActive: brushOnThisCategory && widget.brushSubLabel == null,
      activeBrushSubLabel: brushOnThisCategory ? widget.brushSubLabel : null,
      labelStyle: labelStyle,
      onToggleExpanded: () => provider.setCategoryExpandState(
          cat.id, !provider.getCategoryExpandState(cat.id)),
      onTap: () => isTemporary
          ? actions.onTemporaryEventTap()
          : actions.onCategoryTap(cat),
      onSubCategoryTap: (subLabel) =>
          actions.onSubCategoryTap(cat, subLabel),
      onEdit: () => actions.onEditCategory(cat, catIndex),
      onSecondaryTapDown: isDesktopPlatform
          ? (position) =>
              actions.onCategoryContextMenu(position, catIndex, cat)
          : null,
    );
  }
}
