import 'package:flutter/gestures.dart' show kPrimaryButton;
import 'package:material_ui/material_ui.dart';

import '../../theme/app_tokens.dart';
import '../../utils/platform_features.dart';

/// 展开/折叠按钮，通过记录按下位置过滤拖动手势。
class ExpandButton extends StatefulWidget {
  final bool isExpanded;
  final VoidCallback onTap;

  const ExpandButton({
    super.key,
    required this.isExpanded,
    required this.onTap,
  });

  @override
  State<ExpandButton> createState() => _ExpandButtonState();
}

class _ExpandButtonState extends State<ExpandButton> {
  Offset? _downPosition;

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (event) => _downPosition =
          event.buttons == kPrimaryButton ? event.position : null,
      onPointerCancel: (_) => _downPosition = null,
      onPointerUp: (event) {
        if (_downPosition != null) {
          final distance = (event.position - _downPosition!).distance;
          if (distance < 10.0) {
            widget.onTap();
          }
        }
        _downPosition = null;
      },
      child: SizedBox(
        width: isDesktopPlatform ? AppSpacing.xl : AppSizes.chip,
        height: isDesktopPlatform ? AppSizes.segmented : AppSizes.phoneEventRow,
        child: Icon(
          widget.isExpanded ? Icons.expand_less : Icons.expand_more,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
          size: AppSpacing.lg,
        ),
      ),
    );
  }
}
