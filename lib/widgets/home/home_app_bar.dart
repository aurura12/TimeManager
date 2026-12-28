import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../../models/sync_center_state.dart';
import '../../theme/app_semantic_colors.dart';
import '../../theme/app_theme.dart';
import '../../theme/app_tokens.dart';
import '../../utils/platform_features.dart';
import '../desktop_shortcut_host.dart';
import '../sync_status_button.dart';
import 'date_nav_label.dart';

enum _ToolbarAction { keyboardHelp, undo, redo, remoteView }

Widget _iconButton({
  required IconData icon,
  required VoidCallback? onPressed,
  String? tooltip,
  double? iconSize,
  Widget? iconWidget,
  bool compact = false,
}) {
  final size = iconSize ?? (compact ? 16.0 : 23.0);
  final minSide = compact ? 32.0 : 40.0;
  final minHeight = compact ? 40.0 : 48.0;
  return IconButton(
    onPressed: onPressed,
    tooltip: tooltip,
    padding: EdgeInsets.zero,
    visualDensity: VisualDensity.compact,
    constraints: BoxConstraints(minWidth: minSide, minHeight: minHeight),
    icon: iconWidget ?? Icon(icon, size: size),
  );
}

/// 顶栏中间的日期导航：前一天 / 可点日期 / 后一天。
class HomeAppBarDateNav extends StatelessWidget {
  final DateTime date;
  final VoidCallback onPreviousDay;
  final VoidCallback onNextDay;
  final VoidCallback onTapDate;

  const HomeAppBarDateNav({
    super.key,
    required this.date,
    required this.onPreviousDay,
    required this.onNextDay,
    required this.onTapDate,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final dateLabel = '${date.month}月${date.day}日';
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _iconButton(
          icon: Icons.arrow_back_ios,
          tooltip: '前一天',
          compact: true,
          onPressed: onPreviousDay,
        ),
        Flexible(
          child: GestureDetector(
            onTap: onTapDate,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Platform.isWindows
                  ? WindowsDateNavLabel(
                      text: dateLabel,
                      underlineColor: colorScheme.onSurfaceVariant,
                    )
                  : Text(
                      dateLabel,
                      maxLines: 1,
                      style: TextStyle(
                        decoration: TextDecoration.underline,
                        decorationColor: colorScheme.onSurfaceVariant,
                      ),
                    ),
            ),
          ),
        ),
        _iconButton(
          icon: Icons.arrow_forward_ios,
          tooltip: '后一天',
          compact: true,
          onPressed: onNextDay,
        ),
      ],
    );
  }
}

/// 顶栏右侧工具组：快捷键、搜索、撤销/重做、对方日程、同步状态。
///
/// 只接收「值 + 回调」，不依赖 TimeProvider，便于单独预览与测试。
class HomeAppBarActions extends StatelessWidget {
  final bool remoteViewEnabled;
  final bool canUndo;
  final bool canRedo;

  /// 对方日程的同步进度流；只用来在图标上提示状态。
  final Stream<String> remoteSyncStream;

  final VoidCallback onSearch;
  final VoidCallback onFutureSchedule;
  final int? recordDayCount;
  final ValueChanged<int>? onRecordDayCountChanged;
  final VoidCallback onUndo;
  final VoidCallback onRedo;
  final VoidCallback onToggleRemoteView;
  final VoidCallback onKeyboardHelp;
  final VoidCallback onOpenSyncCenter;

  const HomeAppBarActions({
    super.key,
    required this.remoteViewEnabled,
    required this.canUndo,
    required this.canRedo,
    required this.remoteSyncStream,
    required this.onSearch,
    required this.onFutureSchedule,
    this.recordDayCount,
    this.onRecordDayCountChanged,
    required this.onUndo,
    required this.onRedo,
    required this.onToggleRemoteView,
    required this.onKeyboardHelp,
    required this.onOpenSyncCenter,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: _buildButtons(context),
    );
  }

  List<Widget> _buildButtons(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final hasBackButton =
        ModalRoute.of(context)?.impliesAppBarDismissal == true;
    // 手机常用宽度下直接保留查看对方日程的入口。窄屏或放大字体后再折叠。
    final largeText =
        MediaQuery.textScalerOf(context).scale(AppText.pageTitle.fontSize!) >
            AppText.pageTitle.fontSize!;
    final compact = width < AppSizes.minTapTarget * 8 ||
        (width < AppSizes.dialogMaxWidth && (isDesktopPlatform || largeText)) ||
        (hasBackButton && width < AppSizes.desktopCalendarMinWidth);
    final sync = SyncStatusButton(
      modules: const [
        SyncModule.schedule,
        SyncModule.categories,
        SyncModule.googleCalendar,
      ],
      onPressed: onOpenSyncCenter,
    );
    if (compact) {
      final directUndo = !hasBackButton && width >= AppSizes.minTapTarget * 8;
      return [
        _iconButton(
          icon: Icons.event_note_outlined,
          tooltip: '未来日程',
          onPressed: onFutureSchedule,
          compact: true,
        ),
        _iconButton(
          icon: Icons.search,
          tooltip: '搜索记录',
          onPressed: onSearch,
        ),
        if (directUndo)
          _iconButton(
            icon: Icons.undo,
            tooltip: '撤销',
            onPressed: canUndo ? onUndo : null,
          ),
        PopupMenuButton<_ToolbarAction>(
          tooltip: '记录工具',
          icon: Icon(remoteViewEnabled ? Icons.people : Icons.more_vert),
          onSelected: (action) {
            switch (action) {
              case _ToolbarAction.keyboardHelp:
                onKeyboardHelp();
              case _ToolbarAction.undo:
                onUndo();
              case _ToolbarAction.redo:
                onRedo();
              case _ToolbarAction.remoteView:
                onToggleRemoteView();
            }
          },
          itemBuilder: (context) => [
            if (isDesktopPlatform)
              const PopupMenuItem(
                value: _ToolbarAction.keyboardHelp,
                child: Text('键盘快捷键'),
              ),
            if (!directUndo)
              PopupMenuItem(
                value: _ToolbarAction.undo,
                enabled: canUndo,
                child: const Text('撤销'),
              ),
            if (isDesktopPlatform || canRedo)
              PopupMenuItem(
                value: _ToolbarAction.redo,
                enabled: canRedo,
                child: const Text('重做'),
              ),
            PopupMenuItem(
              value: _ToolbarAction.remoteView,
              child: Text(remoteViewEnabled ? '关闭对方日程' : '查看对方日程'),
            ),
          ],
        ),
        sync,
      ];
    }
    return [
      if (isDesktopPlatform && onRecordDayCountChanged != null)
        PopupMenuButton<int>(
          tooltip: '记录页显示天数',
          icon: const Icon(Icons.view_column_outlined),
          onSelected: onRecordDayCountChanged,
          itemBuilder: (context) => [
            for (final count in [1, 3])
              CheckedPopupMenuItem(
                value: count,
                checked: recordDayCount == count,
                child: Text('显示 $count 天'),
              ),
          ],
        ),
      _iconButton(
        icon: Icons.event_note_outlined,
        tooltip: '未来日程',
        onPressed: onFutureSchedule,
      ),
      if (isDesktopPlatform)
        _iconButton(
          icon: Icons.keyboard_outlined,
          tooltip: '键盘快捷键',
          onPressed: onKeyboardHelp,
        ),
      _iconButton(
        icon: Icons.search,
        tooltip: desktopShortcutTooltip(
            context, '全局搜索', DesktopShortcutActionType.openSearch),
        onPressed: onSearch,
      ),
      _iconButton(
        icon: Icons.undo,
        tooltip: desktopShortcutTooltip(
            context, '撤销', DesktopShortcutActionType.undo),
        onPressed: canUndo ? onUndo : null,
      ),
      if (isDesktopPlatform)
        _iconButton(
          icon: Icons.redo,
          tooltip: desktopShortcutTooltip(
              context, '重做', DesktopShortcutActionType.redo),
          onPressed: canRedo ? onRedo : null,
        ),
      _iconButton(
        tooltip: remoteViewEnabled ? '关闭对方日程' : '查看对方日程',
        icon: Icons.people_outline,
        iconWidget: StreamBuilder<String>(
          stream: remoteSyncStream,
          initialData: '',
          builder: (context, snapshot) {
            final surfaces = AppSurfaces.of(context);
            final status = snapshot.data ?? '';
            return Tooltip(
              message: remoteViewEnabled
                  ? (status.isNotEmpty ? status : '点击关闭对方日程')
                  : '查看对方日程',
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Icon(
                    Icons.people_outline,
                    size: AppSizes.appBarActionIcon,
                    // 面板底色上的语义色要压到可读，否则 3.4:1 的蓝看不清
                    color: remoteViewEnabled
                        ? AppSemanticColors.readableOn(
                            AppSemanticColors.info, surfaces.panel)
                        : null,
                  ),
                  if (remoteViewEnabled)
                    Positioned(
                      right: -4,
                      top: -4,
                      child: Icon(Icons.check_circle,
                          size: 12,
                          color: AppSemanticColors.readableOn(
                              AppSemanticColors.info, surfaces.panel)),
                    ),
                ],
              ),
            );
          },
        ),
        onPressed: onToggleRemoteView,
      ),
      sync,
    ];
  }
}
