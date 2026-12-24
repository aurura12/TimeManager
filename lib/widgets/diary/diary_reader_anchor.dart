import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/app_tokens.dart';
import 'diary_reader_panel.dart';

/// 给日记摘要提供完整阅读入口。
///
/// 鼠标停留打开锚定浮窗，指针进入浮窗可继续滚动阅读；点按或键盘激活打开
/// 模态阅读框。两种入口共用 [DiaryReaderPanel]。
class DiaryReaderAnchor extends StatefulWidget {
  const DiaryReaderAnchor({
    super.key,
    required this.nickname,
    required this.yearLabel,
    required this.content,
    required this.child,
  });

  /// 鼠标停留后打开浮窗的等待时间，避免划过时闪出一串浮窗。
  static const Duration hoverOpenDelay = Duration(milliseconds: 250);

  /// 指针离开摘要或浮窗后保留的宽限时间，足够移到另一块区域。
  static const Duration hoverCloseDelay = Duration(milliseconds: 180);

  final String nickname;
  final String yearLabel;
  final String content;
  final Widget child;

  @override
  State<DiaryReaderAnchor> createState() => _DiaryReaderAnchorState();
}

class _DiaryReaderAnchorState extends State<DiaryReaderAnchor>
    with WidgetsBindingObserver {
  static const double _overlayGap = 8;
  static const double _viewportMargin = 12;
  static const double _panelMaxWidth = 420;
  static const double _panelMaxHeight = 480;
  static const double _panelMinDesiredHeight = 240;
  static const double _panelMinHeight = 160;

  final GlobalKey _anchorKey = GlobalKey();
  OverlayEntry? _entry;
  Timer? _openTimer;
  Timer? _closeTimer;
  ScrollPosition? _outerScrollPosition;
  bool _dialogOpen = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final position = Scrollable.maybeOf(context)?.position;
    if (identical(position, _outerScrollPosition)) return;
    _outerScrollPosition?.removeListener(_handleOuterScroll);
    _outerScrollPosition = position;
    _outerScrollPosition?.addListener(_handleOuterScroll);
  }

  @override
  void didUpdateWidget(DiaryReaderAnchor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.nickname != widget.nickname ||
        oldWidget.yearLabel != widget.yearLabel ||
        oldWidget.content != widget.content) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _dismiss();
      });
    }
  }

  @override
  void didChangeMetrics() {
    _dismiss();
  }

  void _handleOuterScroll() {
    _dismiss();
  }

  void _handleTriggerEnter(PointerEnterEvent event) {
    _cancelCloseTimer();
    if (_entry != null || _openTimer != null) return;
    _openTimer = Timer(DiaryReaderAnchor.hoverOpenDelay, () {
      _openTimer = null;
      _openPreview();
    });
  }

  void _handleTriggerExit(PointerExitEvent event) {
    _cancelOpenTimer();
    _scheduleClose();
  }

  void _handlePanelEnter(PointerEnterEvent event) {
    _cancelCloseTimer();
  }

  void _handlePanelExit(PointerExitEvent event) {
    _scheduleClose();
  }

  void _scheduleClose() {
    if (_entry == null) return;
    _cancelCloseTimer();
    _closeTimer = Timer(DiaryReaderAnchor.hoverCloseDelay, () {
      _closeTimer = null;
      _removeOverlay();
    });
  }

  void _cancelOpenTimer() {
    _openTimer?.cancel();
    _openTimer = null;
  }

  void _cancelCloseTimer() {
    _closeTimer?.cancel();
    _closeTimer = null;
  }

  void _dismiss() {
    _cancelOpenTimer();
    _cancelCloseTimer();
    _removeOverlay();
  }

  void _removeOverlay() {
    final entry = _entry;
    _entry = null;
    if (entry == null) return;
    entry.remove();
    entry.dispose();
  }

  void _openPreview() {
    if (!mounted || _entry != null) return;
    final anchorContext = _anchorKey.currentContext;
    final overlayState = Overlay.of(context, rootOverlay: true);
    final anchorBox = anchorContext?.findRenderObject();
    final overlayBox = overlayState.context.findRenderObject();
    if (anchorBox is! RenderBox ||
        overlayBox is! RenderBox ||
        !anchorBox.attached ||
        !anchorBox.hasSize ||
        !overlayBox.hasSize) {
      return;
    }

    final anchorRect =
        anchorBox.localToGlobal(Offset.zero, ancestor: overlayBox) &
            anchorBox.size;
    final entry = OverlayEntry(
      builder: (overlayContext) => CustomSingleChildLayout(
        delegate: _DiaryPreviewLayout(
          anchorRect: anchorRect,
          gap: _overlayGap,
          viewportMargin: _viewportMargin,
          maxWidth: _panelMaxWidth,
          maxHeight: _panelMaxHeight,
          minDesiredHeight: _panelMinDesiredHeight,
          minHeight: _panelMinHeight,
        ),
        child: MouseRegion(
          onEnter: _handlePanelEnter,
          onExit: _handlePanelExit,
          child: DiaryReaderPanel(
            nickname: widget.nickname,
            yearLabel: widget.yearLabel,
            content: widget.content,
          ),
        ),
      ),
    );
    _entry = entry;
    overlayState.insert(entry);
  }

  Future<void> _openReader() async {
    if (_dialogOpen) return;
    _dialogOpen = true;
    _dismiss();
    try {
      await showDiaryReaderDialog(
        context,
        nickname: widget.nickname,
        yearLabel: widget.yearLabel,
        content: widget.content,
      );
    } finally {
      _dialogOpen = false;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _outerScrollPosition?.removeListener(_handleOuterScroll);
    _cancelOpenTimer();
    _cancelCloseTimer();
    _removeOverlay();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return MouseRegion(
      onEnter: _handleTriggerEnter,
      onExit: _handleTriggerExit,
      child: InkWell(
        key: _anchorKey,
        onTap: _openReader,
        borderRadius: AppRadius.gridAll,
        hoverColor: scheme.primary.withValues(alpha: 0.06),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: widget.child,
        ),
      ),
    );
  }
}

/// 打开完整日记的模态阅读框；窄屏下占满可用宽度，正文在框内滚动。
Future<void> showDiaryReaderDialog(
  BuildContext context, {
  required String nickname,
  required String yearLabel,
  required String content,
}) {
  return showDialog<void>(
    context: context,
    builder: (dialogContext) {
      final media = MediaQuery.of(dialogContext);
      final inset = media.size.width < 360 ? 16.0 : 24.0;
      final maxWidth =
          math.max(0.0, math.min(520.0, media.size.width - inset * 2));
      final maxHeight = math.max(0.0, media.size.height * 0.8);
      return Dialog(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        shadowColor: Colors.transparent,
        elevation: 0,
        insetPadding: EdgeInsets.all(inset),
        constraints: BoxConstraints(maxWidth: maxWidth, maxHeight: maxHeight),
        child: DiaryReaderPanel(
          nickname: nickname,
          yearLabel: yearLabel,
          content: content,
          onClose: () => Navigator.of(dialogContext).pop(),
        ),
      );
    },
  );
}

/// 让浮窗贴着摘要下方或上方，并对视口边缘做夹取。
class _DiaryPreviewLayout extends SingleChildLayoutDelegate {
  const _DiaryPreviewLayout({
    required this.anchorRect,
    required this.gap,
    required this.viewportMargin,
    required this.maxWidth,
    required this.maxHeight,
    required this.minDesiredHeight,
    required this.minHeight,
  });

  final Rect anchorRect;
  final double gap;
  final double viewportMargin;
  final double maxWidth;
  final double maxHeight;
  final double minDesiredHeight;
  final double minHeight;

  double _spaceBelow(Size viewport) => math.max(
        0,
        viewport.height - anchorRect.bottom - gap - viewportMargin,
      );

  double _spaceAbove(Size viewport) =>
      math.max(0, anchorRect.top - gap - viewportMargin);

  bool _preferBelow(Size viewport) {
    final below = _spaceBelow(viewport);
    final above = _spaceAbove(viewport);
    return below >= minDesiredHeight || below >= above;
  }

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final viewport = constraints.biggest;
    final width = math.max(
      0.0,
      math.min(maxWidth, viewport.width - viewportMargin * 2),
    );
    final sideSpace =
        _preferBelow(viewport) ? _spaceBelow(viewport) : _spaceAbove(viewport);
    final wantedHeight = math.max(
      minHeight,
      math.min(maxHeight, sideSpace),
    );
    final cappedHeight = math.max(
      0.0,
      math.min(wantedHeight, viewport.height - viewportMargin * 2),
    );
    return BoxConstraints(
      minWidth: width,
      maxWidth: width,
      maxHeight: cappedHeight,
    );
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final maxX =
        math.max(viewportMargin, size.width - viewportMargin - childSize.width);
    final x = anchorRect.left.clamp(viewportMargin, maxX).toDouble();
    final preferredY = _preferBelow(size)
        ? anchorRect.bottom + gap
        : anchorRect.top - gap - childSize.height;
    final maxY = math.max(
      viewportMargin,
      size.height - viewportMargin - childSize.height,
    );
    final y = preferredY.clamp(viewportMargin, maxY).toDouble();
    return Offset(x, y);
  }

  @override
  bool shouldRelayout(covariant _DiaryPreviewLayout oldDelegate) {
    return oldDelegate.anchorRect != anchorRect ||
        oldDelegate.gap != gap ||
        oldDelegate.viewportMargin != viewportMargin ||
        oldDelegate.maxWidth != maxWidth ||
        oldDelegate.maxHeight != maxHeight;
  }
}
