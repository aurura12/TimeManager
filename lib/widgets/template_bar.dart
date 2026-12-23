import 'package:material_ui/material_ui.dart';
import '../models/schedule_template.dart';
import '../theme/app_theme.dart';
import '../theme/app_tokens.dart';
import '../utils/platform_features.dart';

class TemplateBar extends StatelessWidget {
  final List<ScheduleTemplate> templates;
  final void Function(ScheduleTemplate template) onTemplateTap;
  final VoidCallback onManageTap;
  final VoidCallback onCopyYesterdayTap;
  final VoidCallback? onVoiceTap;

  /// 替换「模板 + 设置」这一行的内容（刷子模式用）。
  /// 为 null 时保持原来的标题行；语音 / 昨天 / 模板 / 添加模板都不受影响。
  final Widget? headerOverride;

  const TemplateBar({
    super.key,
    required this.templates,
    required this.onTemplateTap,
    required this.onManageTap,
    required this.onCopyYesterdayTap,
    this.onVoiceTap,
    this.headerOverride,
  });

  /// 模板 chip / 复制昨天 / 语音与添加模板统一用紧凑高度，手机端也不再按大按钮排。
  static const double _chipHeight = AppSizes.chip;
  static const double _chipGap = AppSpacing.xs;
  static const double _maxListHeight = 126;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final surfaces = AppSurfaces.of(context);
    final wallpaperEnabled = AppWallpaperTheme.of(context).enabled;
    final chipCount = templates.length + 1;
    final listHeight = (chipCount * _chipHeight + (chipCount - 1) * _chipGap)
        .clamp(_chipHeight, _maxListHeight)
        .toDouble();

    return Container(
      width: double.infinity,
      padding: EdgeInsets.symmetric(
        horizontal: AppSpacing.xs,
        vertical: isDesktopPlatform ? AppSpacing.sm : AppSpacing.xs,
      ),
      decoration: BoxDecoration(
        // HomeScreen 的整条侧栏已铺 surfaces.sidebar；避免在模板栏区域
        // 重复叠加半透明底色，造成照片透出程度与分类栏不一致。
        color: wallpaperEnabled ? Colors.transparent : surfaces.subtle,
        border: Border(bottom: BorderSide(color: surfaces.border)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          headerOverride ?? _buildDefaultHeader(context),
          if (onVoiceTap != null) ...[
            const SizedBox(height: _chipGap),
            Semantics(
              button: true,
              label: '语音添加日程',
              child: Material(
                color: surfaces.card,
                borderRadius: AppRadius.badgeAll,
                child: InkWell(
                  onTap: onVoiceTap,
                  borderRadius: AppRadius.badgeAll,
                  child: SizedBox(
                    height: _chipHeight,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          Icons.mic_none,
                          size: 16,
                          color: colorScheme.primary,
                        ),
                        const SizedBox(width: AppSpacing.xs),
                        Flexible(
                            child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  '语音添加',
                                  style: AppText.caption.copyWith(
                                    color: colorScheme.primary,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ))),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
          const SizedBox(height: _chipGap),
          SizedBox(
            height: templates.isEmpty ? _chipHeight : listHeight,
            child: templates.isEmpty
                ? _TemplateChip(
                    name: '复制昨天',
                    onTap: onCopyYesterdayTap,
                  )
                : ListView.separated(
                    padding: EdgeInsets.zero,
                    itemCount: chipCount,
                    separatorBuilder: (_, __) =>
                        const SizedBox(height: _chipGap),
                    itemBuilder: (context, index) {
                      if (index == 0) {
                        return _TemplateChip(
                          name: '复制昨天',
                          onTap: onCopyYesterdayTap,
                        );
                      }
                      final template = templates[index - 1];
                      return _TemplateChip(
                        name: template.name,
                        onTap: () => onTemplateTap(template),
                      );
                    },
                  ),
          ),
          if (templates.isEmpty) ...[
            const SizedBox(height: _chipGap),
            GestureDetector(
              onTap: onManageTap,
              child: Container(
                height: _chipHeight,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: surfaces.card,
                  borderRadius: AppRadius.badgeAll,
                  border: Border.all(color: surfaces.border),
                ),
                child: Text(
                  '添加模板',
                  style: AppText.caption.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildDefaultHeader(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Flexible(
            child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  '模板',
                  style: AppText.body.copyWith(
                    color: colorScheme.onSurface,
                    fontWeight: FontWeight.w700,
                  ),
                ))),
        IconButton(
          onPressed: onManageTap,
          icon: Icon(Icons.settings, size: isDesktopPlatform ? 22 : 20),
          color: colorScheme.onSurfaceVariant,
          padding: EdgeInsets.zero,
          constraints: BoxConstraints(
            minWidth: isDesktopPlatform ? 36 : 30,
            minHeight: isDesktopPlatform ? 36 : 30,
          ),
          tooltip: '管理模板',
        ),
      ],
    );
  }
}

class _TemplateChip extends StatelessWidget {
  final String name;
  final VoidCallback onTap;

  const _TemplateChip({required this.name, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Tooltip(
      message: name,
      child: Material(
        // 模板 chip 统一用 primaryContainer，浅色/深色一致，不再各写一套
        color: colorScheme.primaryContainer,
        borderRadius: AppRadius.badgeAll,
        child: InkWell(
          onTap: onTap,
          borderRadius: AppRadius.badgeAll,
          child: Container(
            height: TemplateBar._chipHeight,
            padding: AppSpacing.chip,
            alignment: Alignment.center,
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppText.caption.copyWith(
                color: colorScheme.onPrimaryContainer,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
