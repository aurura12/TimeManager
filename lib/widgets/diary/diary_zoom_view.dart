import 'dart:math' as math;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../providers/controllers/diary_zoom_controller.dart';
import '../../theme/app_tokens.dart';
import '../../utils/diary_zoom_modifier.dart';

/// 日记阅读区的缩放容器：滚动、手势换算、正文缩放与比例小标。
///
/// 只负责阅读展示，不读写日记业务状态；编辑框不使用这个组件。
class DiaryZoomView extends StatefulWidget {
  const DiaryZoomView({
    super.key,
    required this.controller,
    required this.child,
    this.padding = EdgeInsets.zero,
    this.scrollKey,
  });

  final DiaryZoomController controller;
  final Widget child;
  final EdgeInsetsGeometry padding;
  final Key? scrollKey;

  @override
  State<DiaryZoomView> createState() => _DiaryZoomViewState();
}

class _DiaryZoomViewState extends State<DiaryZoomView> {
  final ScrollController _scrollController = ScrollController();

  /// 上一次完成布局时的缩放比例，用于把滚动位置换算到新字号。
  late double _layoutZoom = widget.controller.zoom;
  bool _scrollAdjustScheduled = false;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_handleZoomChanged);
  }

  @override
  void didUpdateWidget(DiaryZoomView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_handleZoomChanged);
      widget.controller.addListener(_handleZoomChanged);
      _layoutZoom = widget.controller.zoom;
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_handleZoomChanged);
    _scrollController.dispose();
    super.dispose();
  }

  void _handleZoomChanged() {
    if (_scrollAdjustScheduled) return;
    if ((widget.controller.zoom - _layoutZoom).abs() < 0.0001) return;
    _scrollAdjustScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollAdjustScheduled = false;
      if (!mounted) return;
      final newZoom = widget.controller.zoom;
      final oldZoom = _layoutZoom;
      _layoutZoom = newZoom;
      if ((newZoom - oldZoom).abs() < 0.0001) return;
      if (!_scrollController.hasClients) return;
      final position = _scrollController.position;
      if (!position.hasViewportDimension) return;
      // 以视口中部为锚点，按字号比例修正偏移，避免放大后阅读位置跑掉。
      final anchor = position.pixels + position.viewportDimension / 2;
      final target =
          (anchor * (newZoom / oldZoom) - position.viewportDimension / 2)
              .clamp(position.minScrollExtent, position.maxScrollExtent)
              .toDouble();
      if ((position.pixels - target).abs() > 0.5) {
        _scrollController.jumpTo(target);
      }
    });
  }

  void _handlePointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    final dy = event.scrollDelta.dy;
    if (!dy.isFinite || dy == 0) return;
    final keyboard = HardwareKeyboard.instance;
    if (!isDiaryZoomModifierPressed(
      platform: defaultTargetPlatform,
      metaPressed: keyboard.isMetaPressed,
      controlPressed: keyboard.isControlPressed,
    )) {
      return;
    }
    GestureBinding.instance.pointerSignalResolver.register(event, (resolved) {
      final scrollEvent = resolved as PointerScrollEvent;
      widget.controller.applyWheelDelta(scrollEvent.scrollDelta.dy);
      scrollEvent.respond(allowPlatformDefault: false);
    });
  }

  void _handlePanZoomStart(PointerPanZoomStartEvent event) {
    widget.controller.beginPinch();
  }

  void _handlePanZoomUpdate(PointerPanZoomUpdateEvent event) {
    widget.controller.updatePinch(event.scale);
  }

  void _handlePanZoomEnd(PointerPanZoomEndEvent event) {
    widget.controller.endPinch();
  }

  Widget _scaledContent(BuildContext context, double zoom, Widget child) {
    final media = MediaQuery.of(context);
    final baseScale = media.textScaler.scale(1.0);
    return MediaQuery(
      data: media.copyWith(
        textScaler: TextScaler.linear(baseScale * zoom),
      ),
      child: child,
    );
  }

  Widget _zoomBadge(BuildContext context) {
    final percent = (widget.controller.zoom * 100).round();
    final scheme = Theme.of(context).colorScheme;
    return Positioned(
      top: AppSpacing.sm,
      right: AppSpacing.sm,
      child: Tooltip(
        message: '点击恢复 100%',
        child: Semantics(
          button: true,
          label: '当前缩放 $percent%，点击恢复 100%',
          child: Material(
            color: scheme.surfaceContainerHigh.withValues(alpha: 0.92),
            borderRadius: AppRadius.badgeAll,
            elevation: 1,
            child: InkWell(
              borderRadius: AppRadius.badgeAll,
              onTap: widget.controller.reset,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.sm,
                  vertical: AppSpacing.xs,
                ),
                child: Text(
                  '$percent%',
                  style: AppText.caption.copyWith(color: scheme.onSurface),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.controller,
      child: widget.child,
      builder: (context, child) {
        final zoom = widget.controller.zoom;
        return Stack(
          fit: StackFit.expand,
          children: [
            LayoutBuilder(
              builder: (context, constraints) {
                final padding =
                    widget.padding.resolve(Directionality.of(context));
                final minHeight =
                    math.max(0.0, constraints.maxHeight - padding.vertical);
                return SingleChildScrollView(
                  key: widget.scrollKey,
                  controller: _scrollController,
                  primary: false,
                  child: Listener(
                    behavior: HitTestBehavior.opaque,
                    onPointerSignal: _handlePointerSignal,
                    onPointerPanZoomStart: _handlePanZoomStart,
                    onPointerPanZoomUpdate: _handlePanZoomUpdate,
                    onPointerPanZoomEnd: _handlePanZoomEnd,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(minHeight: minHeight),
                      child: Padding(
                        padding: padding,
                        child: _scaledContent(context, zoom, child!),
                      ),
                    ),
                  ),
                );
              },
            ),
            if (!widget.controller.isDefault) _zoomBadge(context),
          ],
        );
      },
    );
  }
}
