/// 时间网格的几何换算。
///
/// 记录页的时间轴、手机单列网格与桌面三列网格共用同一套行高与内边距，
/// 以前这些数字（45 / 8）散落在命中测试与初始滚动里，改行高就会一起错位。
library;

import 'dart:ui' show Rect;

/// 一天中的分钟数（0..1440）。
int minutesOfDayOf(DateTime time) => time.hour * 60 + time.minute;

/// 一小时的格子数：每格 10 分钟。
const int slotsPerHour = 6;

/// 手机首行合并 00:00–06:00，桌面合并到 07:00，菜单栏始终逐小时显示。
/// 只有视图坐标使用「格」，选区、撤销和存储始终使用 10 分钟槽位。
enum TimelineLayout {
  hourly(0),
  compact(7),
  mobileCompact(6);

  const TimelineLayout(this.foldedHours);
  final int foldedHours;
  int get _morningSlots => foldedHours * slotsPerHour;

  int get rowCount => this != hourly ? 24 - foldedHours + 1 : 24;

  bool isMorningRow(int row) => this != hourly && row == 0;

  int hourAtRow(int row) =>
      this != hourly && row > 0 ? row + foldedHours - 1 : row;

  int cellForSlot(int slot) {
    if (this == hourly) return slot;
    if (slot < _morningSlots) return slot ~/ slotsPerHour;
    return slot - _morningSlots + foldedHours;
  }

  int firstSlot(int cell) {
    if (this == hourly) return cell;
    if (cell < foldedHours) return cell * slotsPerHour;
    return cell + _morningSlots - foldedHours;
  }

  int lastSlot(int cell) => firstSlot(cell + 1) - 1;

  int slotAt(int row, double x, double width) {
    if (isMorningRow(row)) {
      final hour = (x * foldedHours / width).floor().clamp(0, foldedHours - 1);
      return firstSlot(hour);
    }
    final column =
        (x * slotsPerHour / width).floor().clamp(0, slotsPerHour - 1);
    return firstSlot(rowStartCell(row) + column);
  }

  int rowStartCell(int row) => this != hourly && row > 0
      ? foldedHours + (row - 1) * slotsPerHour
      : row * slotsPerHour;

  int get cellCount => this != hourly
      ? foldedHours + (24 - foldedHours) * slotsPerHour
      : 24 * slotsPerHour;

  int rowForCell(int cell) => this != hourly
      ? (cell < foldedHours ? 0 : 1 + (cell - foldedHours) ~/ slotsPerHour)
      : cell ~/ slotsPerHour;

  int columnForCell(int cell) => this != hourly && cell < foldedHours
      ? cell
      : (this != hourly ? cell - foldedHours : cell) % slotsPerHour;

  /// 保留拖选方向，反向拖过折叠边界时也包含完整的小时格。
  ({int start, int end}) selection(int anchor, int current) {
    final a = cellForSlot(anchor);
    final b = cellForSlot(current);
    return a <= b
        ? (start: firstSlot(a), end: lastSlot(b))
        : (start: lastSlot(a), end: firstSlot(b));
  }

  Iterable<int> slotsInCell(int slot) sync* {
    final cell = cellForSlot(slot);
    for (var i = firstSlot(cell); i <= lastSlot(cell); i++) {
      yield i;
    }
  }

  /// 整数部分为行号，小数部分为在该行的横向进度。
  double rowPosition(int minutes) {
    final hours = minutes.clamp(0, 24 * 60) / 60;
    if (this == hourly) return hours;
    return hours < foldedHours ? hours / foldedHours : hours - foldedHours + 1;
  }
}

/// 分钟（0..59）在所属小时行内的 x（内容坐标）。
///
/// 网格每小时占一整行宽、横向 6 格共 60 分钟，所以分钟按比例铺到行宽上，
/// 10 分钟刻度天然对齐格子边界。
double timelineXForMinute(int minuteOfHour, {required double rowWidth}) {
  return rowWidth * minuteOfHour.clamp(0, 59) / 60.0;
}

/// 分钟 → 时间轴内容坐标里的 y（含列表顶部的内边距）。
double timelineYForMinutes(
  int minutesOfDay, {
  required double rowExtent,
  required double topPadding,
  TimelineLayout layout = TimelineLayout.hourly,
}) {
  return topPadding + layout.rowPosition(minutesOfDay) * rowExtent;
}

/// 内容坐标 y → 小时行号（0..rowCount-1）。
int timelineRowAt(
  double contentY, {
  required double rowExtent,
  required double topPadding,
  int rowCount = 24,
}) {
  final row = ((contentY - topPadding) / rowExtent).floor();
  return row.clamp(0, rowCount - 1);
}

/// 选区（槽位索引 0..143）在网格视口坐标里的外接矩形。
///
/// [contentWidth] 是含时间轴的整行宽度，[gridLeft] 是时间轴宽度（网格真正的
/// 左边界），[scrollOffset] 是当前纵向偏移。跨行选区横向铺满整行——中间那些行
/// 的格子全被选中了，只按首尾格子的列宽算会画出一条窄条。
Rect timelineSelectionRect({
  required int startIndex,
  required int endIndex,
  required double contentWidth,
  required double gridLeft,
  required double scrollOffset,
  required double rowExtent,
  required double topPadding,
  double cellInset = 0,
}) {
  final from = startIndex <= endIndex ? startIndex : endIndex;
  final to = startIndex <= endIndex ? endIndex : startIndex;
  final firstRow = from ~/ slotsPerHour;
  final lastRow = to ~/ slotsPerHour;
  final cellWidth = (contentWidth - gridLeft) / slotsPerHour;

  final double left;
  final double right;
  if (firstRow != lastRow) {
    left = gridLeft;
    right = contentWidth;
  } else {
    left = gridLeft + (from % slotsPerHour) * cellWidth;
    right = gridLeft + ((to % slotsPerHour) + 1) * cellWidth;
  }

  final top = topPadding + firstRow * rowExtent - scrollOffset;
  final bottom = topPadding + (lastRow + 1) * rowExtent - scrollOffset;
  return Rect.fromLTRB(
    left + cellInset,
    top + cellInset,
    right - cellInset,
    bottom - cellInset,
  );
}

/// 「滚到现在」的目标偏移：让当前时刻落在大约 [leadFraction] 视口处。
double timelineScrollOffsetForNow({
  required int minutesOfDay,
  required double rowExtent,
  required double topPadding,
  required double viewportExtent,
  required double maxScrollExtent,
  double leadFraction = 1 / 3,
  TimelineLayout layout = TimelineLayout.hourly,
}) {
  final y = timelineYForMinutes(
    minutesOfDay,
    rowExtent: rowExtent,
    topPadding: topPadding,
    layout: layout,
  );
  final raw = y - viewportExtent * leadFraction;
  final max = maxScrollExtent.isNegative ? 0.0 : maxScrollExtent;
  return raw.clamp(0.0, max);
}
