import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../providers/desktop_layout_provider.dart';
import '../theme/app_tokens.dart';
import '../utils/app_snack_bar.dart';

/// 总览和月表各自预览尺寸。拖动只重排对应区域，松手才保存到本机。
mixin TravelStatsResize<T extends StatefulWidget> on State<T> {
  final _previews = <TravelStatsDimension, double>{};
  final _revisions = <TravelStatsDimension, int>{};
  TravelStatsDimension? _dragging;
  double _dragSize = 0;

  double? preferredSize(TravelStatsDimension dimension) =>
      _previews[dimension] ??
      context.watch<DesktopLayoutProvider?>()?.travelStatsSize(dimension);

  Future<void> _save(TravelStatsDimension dimension, double? value) async {
    final layout = context.read<DesktopLayoutProvider?>();
    final revision = _revisions[dimension];
    if (layout == null) {
      if (value == null) setState(() => _previews.remove(dimension));
      return;
    }
    try {
      await layout.setTravelStatsSize(dimension, value);
    } on Object {
      if (mounted) showAppSnackBar(context, '保存出行统计布局失败，请重试');
    } finally {
      if (mounted && _revisions[dimension] == revision) {
        setState(() => _previews.remove(dimension));
      }
    }
  }

  Widget resizeHandle(
    TravelStatsDimension dimension, {
    required double size,
    required double min,
    required double max,
  }) {
    final vertical = dimension == TravelStatsDimension.overviewHeight;
    final column = dimension == TravelStatsDimension.monthWidth ||
        dimension == TravelStatsDimension.countWidth;
    final label = switch (dimension) {
      TravelStatsDimension.overviewHeight => '总览高度',
      TravelStatsDimension.tableWidth => '月度表格宽度',
      TravelStatsDimension.monthWidth => '月份列宽',
      TravelStatsDimension.countWidth => '次数列宽',
    };
    final scheme = Theme.of(context).colorScheme;

    void start(DragStartDetails details) {
      _revisions[dimension] = (_revisions[dimension] ?? 0) + 1;
      _dragSize = size;
      setState(() => _dragging = dimension);
    }

    void update(DragUpdateDetails details) {
      if (_dragging != dimension) return;
      _dragSize += details.primaryDelta!;
      final next = _dragSize.clamp(min, max);
      if (next != (_previews[dimension] ?? size)) {
        setState(() => _previews[dimension] = next);
      }
    }

    void end(DragEndDetails details) {
      if (_dragging != dimension) return;
      setState(() => _dragging = null);
      final next = _previews[dimension];
      if (next != null) _save(dimension, next);
    }

    void cancel() {
      if (_dragging != dimension) return;
      setState(() {
        _dragging = null;
        _previews.remove(dimension);
      });
    }

    final thickness = column ? AppSizes.border : AppSizes.travelGripThickness;
    return Tooltip(
      message: '拖动调整$label，双击恢复默认',
      child: MouseRegion(
        cursor: vertical
            ? SystemMouseCursors.resizeUpDown
            : SystemMouseCursors.resizeLeftRight,
        child: GestureDetector(
          key: ValueKey('travel-resize-${dimension.name}'),
          // 触控板双指手势留给页面滚动。
          supportedDevices: const {
            PointerDeviceKind.mouse,
            PointerDeviceKind.stylus,
            PointerDeviceKind.invertedStylus,
          },
          behavior: HitTestBehavior.opaque,
          dragStartBehavior: DragStartBehavior.down,
          onVerticalDragStart: vertical ? start : null,
          onVerticalDragUpdate: vertical ? update : null,
          onVerticalDragEnd: vertical ? end : null,
          onVerticalDragCancel: vertical ? cancel : null,
          onHorizontalDragStart: vertical ? null : start,
          onHorizontalDragUpdate: vertical ? null : update,
          onHorizontalDragEnd: vertical ? null : end,
          onHorizontalDragCancel: vertical ? null : cancel,
          onDoubleTap: () => _save(dimension, null),
          // 拖动已被识别后，系统取消指针也会触发 dragEnd。先撤销预览，避免误存。
          child: Listener(
            behavior: HitTestBehavior.opaque,
            onPointerCancel: (_) => cancel(),
            child: Center(
              child: Container(
                width: vertical ? AppSizes.travelGripLength : thickness,
                height: vertical
                    ? thickness
                    : column
                        ? AppSizes.gridResizeBarHeight
                        : AppSizes.travelGripLength,
                decoration: BoxDecoration(
                  color: _dragging == dimension
                      ? scheme.primary
                      : column
                          ? scheme.outlineVariant
                          : scheme.outline,
                  borderRadius: AppRadius.gridAll,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
