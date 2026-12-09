import 'package:material_ui/material_ui.dart';

import '../../theme/app_theme.dart';
import '../../theme/app_tokens.dart';

/// 设置抽屉的分区身份，标题即分组标题。
enum ProfileDrawerSection {
  account('身份与连接'),
  review('记录回顾'),
  appearance('外观设置'),
  interaction('操作与布局'),
  reminders('提醒设置'),
  backup('数据备份'),
  app('关于应用');

  const ProfileDrawerSection(this.title);

  final String title;
}

/// 分区头的展开箭头：只反映 [expanded]，动画遵守系统「减弱动态效果」。
class ProfileExpansionArrow extends StatelessWidget {
  const ProfileExpansionArrow({super.key, required this.expanded});

  final bool expanded;

  @override
  Widget build(BuildContext context) {
    return AnimatedRotation(
      turns: expanded ? 0.25 : 0,
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : kThemeAnimationDuration,
      curve: Curves.easeInOut,
      child: const Icon(Icons.chevron_right),
    );
  }
}

/// 可折叠分区容器：展开时才构建 items，折叠态不触碰业务状态。
class ProfileExpandableSection extends StatelessWidget {
  const ProfileExpandableSection({
    super.key,
    required this.sectionKey,
    required this.expanded,
    required this.header,
    required this.itemsBuilder,
    required this.onReveal,
  });

  final GlobalKey sectionKey;
  final bool expanded;
  final Widget header;
  final List<Widget> Function(BuildContext context) itemsBuilder;
  final VoidCallback onReveal;

  @override
  Widget build(BuildContext context) {
    return Column(
      key: sectionKey,
      mainAxisSize: MainAxisSize.min,
      children: [
        header,
        AnimatedSize(
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : kThemeAnimationDuration,
          curve: Curves.easeInOut,
          alignment: Alignment.topCenter,
          onEnd: onReveal,
          child: expanded
              ? Padding(
                  padding: const EdgeInsets.fromLTRB(
                    AppSpacing.sm,
                    0,
                    AppSpacing.sm,
                    AppSpacing.sm,
                  ),
                  child: Material(
                    color:
                        context.wallpaperFill(AppSurfaces.of(context).subtle),
                    borderRadius: AppRadius.controlAll,
                    clipBehavior: Clip.antiAlias,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: itemsBuilder(context),
                    ),
                  ),
                )
              : const SizedBox.shrink(),
        ),
      ],
    );
  }
}

/// 一个设置分组：分区头（图标/标题/副标题/告警/箭头）+ 折叠容器。
class ProfileSettingsGroup extends StatelessWidget {
  const ProfileSettingsGroup({
    super.key,
    required this.section,
    required this.icon,
    required this.subtitle,
    required this.expanded,
    required this.sectionKey,
    required this.onToggle,
    required this.onReveal,
    required this.itemsBuilder,
    this.needsAttention = false,
  });

  final ProfileDrawerSection section;
  final IconData icon;
  final String subtitle;
  final bool expanded;
  final GlobalKey sectionKey;
  final VoidCallback onToggle;
  final VoidCallback onReveal;
  final List<Widget> Function(BuildContext context) itemsBuilder;
  final bool needsAttention;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return ProfileExpandableSection(
      sectionKey: sectionKey,
      expanded: expanded,
      onReveal: onReveal,
      itemsBuilder: itemsBuilder,
      header: Semantics(
        expanded: expanded,
        child: ListTile(
          leading: Icon(icon,
              color: expanded
                  ? colorScheme.primary
                  : colorScheme.onSurfaceVariant),
          title: Text(section.title,
              style: AppText.sectionTitle.copyWith(
                color: expanded ? colorScheme.primary : colorScheme.onSurface,
              )),
          subtitle: expanded
              ? null
              : Text(
                  subtitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.caption.copyWith(
                    color: needsAttention
                        ? colorScheme.error
                        : colorScheme.onSurfaceVariant,
                  ),
                ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (needsAttention) ...[
                Icon(Icons.error_outline_rounded,
                    color: colorScheme.error, size: AppSpacing.lg),
                const SizedBox(width: AppSpacing.xs),
              ],
              ProfileExpansionArrow(expanded: expanded),
            ],
          ),
          onTap: onToggle,
        ),
      ),
    );
  }
}

/// 分组面板：固定分隔线样式的 Card 容器。
class ProfileSettingsPanel extends StatelessWidget {
  const ProfileSettingsPanel({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: EdgeInsets.zero,
      color: context.wallpaperFill(AppSurfaces.of(context).card),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0)
              const Divider(
                height: AppSizes.hairline,
                indent: AppSpacing.lg + AppSpacing.xl + AppSpacing.lg,
              ),
            children[i],
          ],
        ],
      ),
    );
  }
}
