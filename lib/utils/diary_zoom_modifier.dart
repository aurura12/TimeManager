import 'package:flutter/foundation.dart';

/// 阅读缩放快捷键：macOS 用 Cmd，Windows（及其他非 macOS 桌面）用 Ctrl。
bool isDiaryZoomModifierPressed({
  required TargetPlatform platform,
  required bool metaPressed,
  required bool controlPressed,
}) =>
    platform == TargetPlatform.macOS ? metaPressed : controlPressed;
