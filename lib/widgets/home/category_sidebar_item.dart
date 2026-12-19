import 'package:material_ui/material_ui.dart';

import '../../models/category.dart';
import '../../models/event_label_style.dart';
import '../../theme/app_semantic_colors.dart';
import '../../theme/app_theme.dart';
import '../../theme/app_tokens.dart';
import '../../utils/platform_features.dart';
import '../event_label_text.dart';
import 'expand_button.dart';

/// 事件栏里的单个事件：标题格 + 展开后的子事件列表 + 「编辑」入口。
///
/// 只接收渲染需要的值和回调，不读 Provider，也不认识刷子模式的具体规则。
class CategorySidebarItem extends StatelessWidget {
  final Category category;
  final bool expanded;

  /// 「临时」事件：不能展开、不能编辑，点击是另一种语义。
  final bool isTemporary;

  /// 刷子正锁在本事件上（未指定子事件）。
  final bool brushActive;

  /// 刷子锁定在本事件的哪个子事件上；null 表示没锁子事件。
  final String? activeBrushSubLabel;

  final EventLabelStyle labelStyle;

  final VoidCallback? onToggleExpanded;
  final VoidCallback onTap;
  final ValueChanged<String> onSubCategoryTap;
  final VoidCallback onEdit;
  final ValueChanged<Offset>? onSecondaryTapDown;

  const CategorySidebarItem({
    super.key,
    required this.category,
    required this.expanded,
    required this.isTemporary,
    required this.brushActive,
    required this.activeBrushSubLabel,
    required this.labelStyle,
    required this.onToggleExpanded,
    required this.onTap,
    required this.onSubCategoryTap,
    required this.onEdit,
    this.onSecondaryTapDown,
  });

  @override
  Widget build(BuildContext context) {
    final cat = category;
    // 侧栏底下是 surfaces.subtle：半透明分类色要先合成，对比度才算得对
    final sidebarSurface = AppSurfaces.of(context).subtle;
    final subBg = AppSemanticColors.tint(cat.color, sidebarSurface, 0.6);
    final onSubBg = AppSemanticColors.onColor(subBg);
    final editBg = AppSemanticColors.tint(cat.color, sidebarSurface, 0.4);
    final onEditBg = AppSemanticColors.onColor(editBg);
    // 刷子选中态：外框 + 勾选图标用 primary 压到当前底色上可读的版本
    final brushOutline = AppSemanticColors.readableOn(
        Theme.of(context).colorScheme.primary, cat.color);
    final subBrushOutline = AppSemanticColors.readableOn(
        Theme.of(context).colorScheme.primary, subBg);

    final desktop = isDesktopPlatform;
    final tile = Column(
      children: [
        // 事件项 - 使用 Row 将展开按钮和事件分开
        Container(
          margin: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
          child: Row(
            children: [
              // 展开按钮 - 使用 Listener 处理原始点击，避免与 Slidable/Reorderable 手势冲突
              // 通过记录 down 位置过滤拖动操作，只有 down/up 位置接近才视为点击
              if (!isTemporary && cat.subCategories.isNotEmpty)
                ExpandButton(
                  isExpanded: expanded,
                  onTap: () => onToggleExpanded?.call(),
                )
              else if (!isTemporary && !desktop)
                // 没有子事件时直接编辑，不再为每项单独占一行。
                SizedBox(
                  width: AppSizes.segmented,
                  height: AppSizes.button,
                  child: IconButton(
                    tooltip: '编辑事件',
                    onPressed: onEdit,
                    padding: EdgeInsets.zero,
                    icon: const Icon(Icons.edit_outlined, size: AppSpacing.lg),
                  ),
                ),
              // 事件主体 - 可点击分配分类（无时间选择时改为进入刷子模式）
              Expanded(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: onTap,
                  onSecondaryTapDown: onSecondaryTapDown == null
                      ? null
                      : (details) =>
                          onSecondaryTapDown!(details.globalPosition),
                  child: Container(
                    constraints: desktop
                        ? null
                        : const BoxConstraints(minHeight: AppSizes.button),
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.xs,
                      vertical: AppSpacing.sm,
                    ),
                    decoration: BoxDecoration(
                      // 分类色保持不变，激活只加外框和勾选图标
                      color: cat.color,
                      borderRadius: AppRadius.badgeAll,
                      border: brushActive
                          ? Border.all(color: brushOutline, width: 2)
                          : null,
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        if (brushActive) ...[
                          Icon(Icons.check_circle,
                              size: 14, color: brushOutline),
                          const SizedBox(width: AppSpacing.xs),
                        ],
                        Flexible(
                          child: EventLabelText(
                            text: cat.name,
                            textAlign: TextAlign.center,
                            maxLines: labelStyle.maxLines,
                            detail: cat.subCategories.isEmpty
                                ? null
                                : '${cat.subCategories.length} 个子事件',
                            style: AppText.caption.copyWith(
                              fontWeight: FontWeight.w500,
                              color: AppSemanticColors.onColor(cat.color),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        // 展开后显示子事件
        if (expanded && !isTemporary && cat.subCategories.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(left: 8.0, right: 4.0),
            child: Column(
              children: [
                ...cat.subCategories.asMap().entries.map((entry) {
                  String subCat = entry.value;
                  final subActive = activeBrushSubLabel == subCat;
                  return InkWell(
                    onTap: () => onSubCategoryTap(subCat),
                    child: Container(
                      constraints: desktop
                          ? null
                          : const BoxConstraints(minHeight: AppSizes.button),
                      margin: const EdgeInsets.symmetric(vertical: 2),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 4, vertical: 6),
                      decoration: BoxDecoration(
                        color: subBg,
                        borderRadius: AppRadius.gridAll,
                        border: Border.all(
                          color: subActive
                              ? subBrushOutline
                              : AppSemanticColors.onColorMuted(subBg),
                          width: subActive ? 2 : 1,
                        ),
                      ),
                      child: Row(
                        children: [
                          if (subActive) ...[
                            Icon(Icons.check_circle,
                                size: 12, color: subBrushOutline),
                            const SizedBox(width: AppSpacing.xs),
                          ] else
                            const SizedBox(width: 4),
                          Expanded(
                            child: EventLabelText(
                              text: subCat,
                              textAlign: TextAlign.left,
                              maxLines: labelStyle.maxLines,
                              style: AppText.badge.copyWith(
                                fontWeight: FontWeight.normal,
                                color: onSubBg,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                }),
                if (!desktop)
                  GestureDetector(
                    onTap: onEdit,
                    child: Container(
                      constraints:
                          const BoxConstraints(minHeight: AppSizes.button),
                      margin: const EdgeInsets.symmetric(vertical: 2),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 4, vertical: 6),
                      decoration: BoxDecoration(
                        color: editBg,
                        borderRadius: AppRadius.gridAll,
                        border: Border.all(
                          color: AppSemanticColors.onColorMuted(editBg),
                          width: 1,
                        ),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(Icons.edit, color: onEditBg, size: 14),
                          const SizedBox(width: 4),
                          Text('编辑',
                              style: AppText.badge.copyWith(
                                  fontWeight: FontWeight.normal,
                                  color: onEditBg)),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
    if (!desktop || isTemporary) return tile;
    return _DesktopEventTile(onEdit: onEdit, child: tile);
  }
}

/// 保留固定的编辑热区，悬停或键盘聚焦时显示，不挤动同一排的其它事件。
class _DesktopEventTile extends StatefulWidget {
  const _DesktopEventTile({required this.onEdit, required this.child});

  final VoidCallback onEdit;
  final Widget child;

  @override
  State<_DesktopEventTile> createState() => _DesktopEventTileState();
}

class _DesktopEventTileState extends State<_DesktopEventTile> {
  bool _hover = false;
  bool _focus = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Focus(
        canRequestFocus: false,
        onFocusChange: (value) => setState(() => _focus = value),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: widget.child),
            SizedBox(
              width: AppSpacing.xl,
              height: AppSizes.segmented,
              child: IconButton(
                tooltip: '编辑事件',
                onPressed: widget.onEdit,
                padding: EdgeInsets.zero,
                icon: Opacity(
                  opacity: _hover || _focus ? 1 : 0,
                  child: const Icon(Icons.edit_outlined, size: AppSpacing.lg),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
