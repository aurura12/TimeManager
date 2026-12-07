import 'package:material_ui/material_ui.dart';

import '../../providers/background_image_provider.dart';
import '../../theme/app_theme.dart';
import '../../theme/app_tokens.dart';
import '../background_image_layer.dart';

/// 背景图片设置的底部面板：选图、启用开关、两级不透明度、移除照片。
///
/// 面板自己处理进行中状态与失败提示，调用方只负责把它推出来。
class BackgroundImageSettingsSheet extends StatefulWidget {
  const BackgroundImageSettingsSheet({super.key, required this.backgroundImage});

  final BackgroundImageProvider backgroundImage;

  @override
  State<BackgroundImageSettingsSheet> createState() =>
      _BackgroundImageSettingsSheetState();
}

class _BackgroundImageSettingsSheetState
    extends State<BackgroundImageSettingsSheet> {
  bool _picking = false;
  String? _message;

  Future<void> _pickPhoto() async {
    if (_picking) return;
    setState(() {
      _picking = true;
      _message = null;
    });

    final result = await widget.backgroundImage.pickAndApply();
    if (!mounted) return;
    setState(() {
      _picking = false;
      _message = switch (result) {
        BackgroundImagePickResult.applied ||
        BackgroundImagePickResult.cancelled =>
          null,
        BackgroundImagePickResult.tooLarge => '照片不能超过 32 MB',
        BackgroundImagePickResult.unavailable => '无法读取这张照片，请重新选择',
        BackgroundImagePickResult.failed => '照片保存失败，请重试',
      };
    });
  }

  Future<void> _setEnabled(bool value) async {
    try {
      await widget.backgroundImage.setEnabled(value);
      if (mounted) setState(() => _message = null);
    } on Object {
      if (mounted) setState(() => _message = '保存背景设置失败，请重试');
    }
  }

  Future<void> _commitOpacity() async {
    try {
      await widget.backgroundImage.commitOpacity();
      if (mounted) setState(() => _message = null);
    } on Object {
      if (mounted) setState(() => _message = '保存不透明度失败，请重试');
    }
  }

  Future<void> _commitSurfaceOpacity() async {
    try {
      await widget.backgroundImage.commitSurfaceOpacity();
      if (mounted) setState(() => _message = null);
    } on Object {
      if (mounted) setState(() => _message = '保存界面不透明度失败，请重试');
    }
  }

  Future<void> _removePhoto() async {
    try {
      await widget.backgroundImage.clear();
      if (mounted) setState(() => _message = null);
    } on Object {
      if (mounted) setState(() => _message = '移除照片失败，请重试');
    }
  }

  @override
  Widget build(BuildContext context) {
    final background = widget.backgroundImage;
    final colorScheme = Theme.of(context).colorScheme;
    final wallpaperTheme = AppWallpaperTheme.of(context);
    final safePercent = (wallpaperTheme.safePhotoOpacity * 100).round();
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;

    return AnimatedBuilder(
      animation: background,
      builder: (context, _) {
        final opacityPercent = (background.opacity * 100).round();
        final surfaceOpacityPercent = (background.surfaceOpacity * 100).round();
        final opacityExceedsSafeValue =
            background.opacity > wallpaperTheme.safePhotoOpacity;
        return SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
            AppSpacing.lg,
            AppSpacing.md,
            AppSpacing.lg,
            AppSpacing.lg + bottomInset,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: AppSizes.hairline * 4,
                  decoration: BoxDecoration(
                    color: colorScheme.outlineVariant,
                    borderRadius: AppRadius.badgeAll,
                  ),
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              Text('背景图片', style: AppText.sectionTitle),
              const SizedBox(height: AppSpacing.md),
              BackgroundImagePreview(
                path: background.hasPhoto ? background.path : null,
                opacity: background.opacity,
              ),
              const SizedBox(height: AppSpacing.md),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: _picking ? null : _pickPhoto,
                  icon: _picking
                      ? const SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.photo_library_outlined),
                  label: Text(background.hasPhoto ? '更换照片' : '选择照片'),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, AppSizes.minTapTarget),
                  ),
                ),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('启用背景'),
                value: background.enabled,
                onChanged: _setEnabled,
              ),
              Row(
                children: [
                  const Expanded(child: Text('照片不透明度')),
                  Text('$opacityPercent%'),
                ],
              ),
              Slider(
                value: background.opacity,
                min: 0,
                max: 1,
                divisions: 100,
                label: '$opacityPercent%',
                onChanged: background.setOpacity,
                onChangeEnd: (_) => _commitOpacity(),
              ),
              if (opacityExceedsSafeValue)
                Padding(
                  padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.warning_amber_rounded,
                        color: colorScheme.error,
                        size: 20,
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      Expanded(
                        child: Text(
                          '当前不透明度高于 $safePercent% 的安全建议值，'
                          '照片可能降低文字和图标的对比度。',
                          style: AppText.caption.copyWith(
                            color: colorScheme.error,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              Row(
                children: [
                  const Expanded(child: Text('界面不透明度')),
                  Text('$surfaceOpacityPercent%'),
                ],
              ),
              Slider(
                value: background.surfaceOpacity,
                min: BackgroundImageProvider.minSurfaceOpacity,
                max: 1,
                divisions: 80,
                label: '$surfaceOpacityPercent%',
                onChanged: background.setSurfaceOpacity,
                onChangeEnd: (_) => _commitSurfaceOpacity(),
              ),
              if (_message != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                  child: Text(
                    _message!,
                    style: AppText.caption.copyWith(color: colorScheme.error),
                  ),
                ),
              SizedBox(
                width: double.infinity,
                child: TextButton.icon(
                  onPressed: background.hasPhoto ? _removePhoto : null,
                  icon: const Icon(Icons.delete_outline),
                  label: const Text('移除背景照片'),
                  style: TextButton.styleFrom(
                    minimumSize: const Size(0, AppSizes.minTapTarget),
                    foregroundColor: colorScheme.error,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
