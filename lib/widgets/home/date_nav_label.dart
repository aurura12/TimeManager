import 'package:material_ui/material_ui.dart';

/// Windows 的中文与数字会命中不同字体回退，TextDecoration.underline
/// 可能按字体段落画出高低不齐的线。按整行基线统一绘制可保持下划线水平。
class WindowsDateNavLabel extends StatelessWidget {
  final String text;
  final Color underlineColor;

  const WindowsDateNavLabel({
    super.key,
    required this.text,
    required this.underlineColor,
  });

  @override
  Widget build(BuildContext context) {
    final defaultStyle = DefaultTextStyle.of(context);
    final textStyle = defaultStyle.style.copyWith(
      decoration: TextDecoration.none,
    );
    final textDirection = Directionality.of(context);
    final textScaler = MediaQuery.textScalerOf(context);

    return CustomPaint(
      foregroundPainter: DateNavUnderlinePainter(
        text: text,
        textStyle: textStyle,
        textDirection: textDirection,
        textScaler: textScaler,
        color: underlineColor,
      ),
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: textStyle,
      ),
    );
  }
}

class DateNavUnderlinePainter extends CustomPainter {
  final String text;
  final TextStyle textStyle;
  final TextDirection textDirection;
  final TextScaler textScaler;
  final Color color;

  const DateNavUnderlinePainter({
    required this.text,
    required this.textStyle,
    required this.textDirection,
    required this.textScaler,
    required this.color,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final textPainter = TextPainter(
      text: TextSpan(text: text, style: textStyle),
      textDirection: textDirection,
      textScaler: textScaler,
      maxLines: 1,
      ellipsis: '\u2026',
    )..layout(maxWidth: size.width);

    final lineMetrics = textPainter.computeLineMetrics();
    if (lineMetrics.isNotEmpty) {
      final line = lineMetrics.first;
      final underlineY = (line.baseline + 1.5).clamp(0.0, size.height);
      final underlineWidth = line.width.clamp(0.0, size.width);
      canvas.drawLine(
        Offset(0, underlineY),
        Offset(underlineWidth, underlineY),
        Paint()
          ..color = color
          ..strokeWidth = 1
          ..strokeCap = StrokeCap.butt,
      );
    }
    textPainter.dispose();
  }

  @override
  bool shouldRepaint(DateNavUnderlinePainter oldDelegate) =>
      text != oldDelegate.text ||
      textStyle != oldDelegate.textStyle ||
      textDirection != oldDelegate.textDirection ||
      textScaler != oldDelegate.textScaler ||
      color != oldDelegate.color;
}
