import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../theme/app_tokens.dart';

enum DesktopNavigationLayout { bottom, side }

/// 打卡目标卡在电脑上的宽度档位：半栏（一行两张）/ 整行。
enum CheckInGoalCardWidth { half, full }

enum TravelStatsDimension { overviewHeight, tableWidth, monthWidth, countWidth }

/// 桌面布局仅存本机，不随身份切换，也不进入同步或业务备份。
class DesktopLayoutProvider extends ChangeNotifier {
  DesktopLayoutProvider({
    Future<SharedPreferences> Function()? preferencesLoader,
  }) : _preferences = (preferencesLoader ?? SharedPreferences.getInstance)() {
    ready = _load();
  }

  static const storageKey = 'desktop_layout_v1';

  final Future<SharedPreferences> _preferences;
  late final Future<void> ready;
  Future<void> _saveQueue = Future<void>.value();
  DesktopNavigationLayout _navigationLayout = DesktopNavigationLayout.bottom;
  int _recordDayCount = 1;
  double? _categoryPanelWidth;
  List<String> _checkInOrder = const [];
  Map<String, CheckInGoalCardWidth> _checkInWidths = const {};
  Map<String, double> _checkInHeights = const {};
  Map<TravelStatsDimension, double> _travelStats = const {};
  bool _isLoaded = false;
  bool _disposed = false;

  bool get isLoaded => _isLoaded;
  DesktopNavigationLayout get navigationLayout => _navigationLayout;
  int get recordDayCount => _recordDayCount;
  double get categoryPanelWidth =>
      _categoryPanelWidth ?? AppSizes.desktopCategoryPanelDefaultWidth;

  /// 打卡目标的显示顺序（目标 id），未出现在里面的目标排在最后。
  List<String> get checkInOrder => _checkInOrder;

  CheckInGoalCardWidth checkInWidthFor(String goalId) =>
      _checkInWidths[goalId] ?? CheckInGoalCardWidth.half;

  /// 卡片自定义最小高度；null 表示跟随内容自适应。
  double? checkInHeightFor(String goalId) => _checkInHeights[goalId];

  double? travelStatsSize(TravelStatsDimension dimension) =>
      _travelStats[dimension];

  Future<void> _load() async {
    try {
      final prefs = await _preferences;
      if (_disposed) return;
      final raw = prefs.get(storageKey);
      if (raw is String) {
        final document = jsonDecode(raw);
        if (document is Map<String, dynamic>) {
          if (document['recordDays'] == 3) _recordDayCount = 3;
          if (document['navigation'] == DesktopNavigationLayout.side.name) {
            _navigationLayout = DesktopNavigationLayout.side;
          }
          final width = document['categoryWidth'];
          if (width is num && width.isFinite) {
            _categoryPanelWidth = _clampWidth(width.toDouble());
          }
          final travel = document['travelStats'];
          if (travel is Map) {
            final sizes = <TravelStatsDimension, double>{};
            for (final dimension in TravelStatsDimension.values) {
              final size = travel[dimension.name];
              if (size is num && size.isFinite && size > 0) {
                sizes[dimension] = size.toDouble();
              }
            }
            _travelStats = sizes;
          }
          final order = document['checkInOrder'];
          if (order is List) {
            _checkInOrder = List<String>.unmodifiable(
              order.whereType<String>(),
            );
          }
          final widths = document['checkInWidth'];
          if (widths is Map) {
            _checkInWidths = Map<String, CheckInGoalCardWidth>.unmodifiable({
              for (final entry in widths.entries)
                if (entry.key is String)
                  entry.key as String: CheckInGoalCardWidth.values.firstWhere(
                    (value) => value.name == entry.value,
                    orElse: () => CheckInGoalCardWidth.half,
                  ),
            });
          }
          final heights = document['checkInHeight'];
          if (heights is Map) {
            _checkInHeights = Map<String, double>.unmodifiable({
              for (final entry in heights.entries)
                if (entry.key is String && entry.value is num)
                  entry.key as String: _clampGoalHeight(
                    (entry.value as num).toDouble(),
                  ),
            });
          }
        }
      }
    } on Object {
      // 损坏的偏好不阻止启动，保持原有布局。
    } finally {
      if (!_disposed) {
        _isLoaded = true;
        notifyListeners();
      }
    }
  }

  static double _clampWidth(double width) => width
      .clamp(AppSizes.categoryPanelMinWidth, AppSizes.categoryPanelMaxWidth)
      .toDouble();

  static double _clampGoalHeight(double height) => height
      .clamp(
        AppSizes.desktopCheckInGoalMinHeight,
        AppSizes.desktopCheckInGoalMaxHeight,
      )
      .toDouble();

  Future<void> setNavigationLayout(DesktopNavigationLayout layout) =>
      _update(navigationLayout: layout);

  Future<void> setRecordDayCount(int count) {
    if (count != 1 && count != 3) throw ArgumentError.value(count, 'count');
    return _update(recordDayCount: count);
  }

  Future<void> setCategoryPanelWidth(double width) {
    if (!width.isFinite) throw ArgumentError.value(width, 'width');
    return _update(categoryPanelWidth: _clampWidth(width));
  }

  Future<void> resetCategoryPanelWidth() => _update(resetWidth: true);

  /// null 只重置正在调整的一项。窗口和文字缩放带来的限制仅在显示时应用。
  Future<void> setTravelStatsSize(
      TravelStatsDimension dimension, double? size) {
    if (size != null && (!size.isFinite || size <= 0)) {
      throw ArgumentError.value(size, 'size');
    }
    return _update(travelDimension: dimension, travelSize: size);
  }

  Future<void> reorderCheckInGoals(List<String> ids) => _update(
        checkInOrder: List<String>.unmodifiable(ids),
      );

  Future<void> setCheckInGoalWidth(String goalId, CheckInGoalCardWidth width) =>
      _update(
        checkInWidths: Map<String, CheckInGoalCardWidth>.unmodifiable({
          ..._checkInWidths,
          goalId: width,
        }),
      );

  /// 写入卡片自定义高度；[height] 为 null 时清除（回到内容自适应）。
  Future<void> setCheckInGoalHeight(String goalId, double? height) {
    if (height == null) {
      return _update(
        checkInHeights: Map<String, double>.unmodifiable(
          {..._checkInHeights}..remove(goalId),
        ),
      );
    }
    if (!height.isFinite) throw ArgumentError.value(height, 'height');
    return _update(
      checkInHeights: Map<String, double>.unmodifiable({
        ..._checkInHeights,
        goalId: _clampGoalHeight(height),
      }),
    );
  }

  /// 只清打卡目标的大小与顺序，不动导航和事件栏宽度。
  Future<void> resetCheckInGoalLayout() => _update(resetCheckInLayout: true);

  Future<void> _update({
    DesktopNavigationLayout? navigationLayout,
    int? recordDayCount,
    double? categoryPanelWidth,
    bool resetWidth = false,
    List<String>? checkInOrder,
    Map<String, CheckInGoalCardWidth>? checkInWidths,
    Map<String, double>? checkInHeights,
    bool resetCheckInLayout = false,
    TravelStatsDimension? travelDimension,
    double? travelSize,
  }) {
    final operation = _saveQueue.then((_) async {
      await ready;
      if (_disposed) return;
      // 在队列执行时读取其余项，避免同时切布局、调宽和排卡片互相覆盖。
      final nextLayout = navigationLayout ?? _navigationLayout;
      final nextRecordDays = recordDayCount ?? _recordDayCount;
      final nextWidth =
          resetWidth ? null : categoryPanelWidth ?? _categoryPanelWidth;
      final nextOrder =
          resetCheckInLayout ? const <String>[] : checkInOrder ?? _checkInOrder;
      final nextWidths = resetCheckInLayout
          ? const <String, CheckInGoalCardWidth>{}
          : checkInWidths ?? _checkInWidths;
      final nextHeights = resetCheckInLayout
          ? const <String, double>{}
          : checkInHeights ?? _checkInHeights;
      final nextTravel = {..._travelStats};
      if (travelDimension != null) {
        if (travelSize == null) {
          nextTravel.remove(travelDimension);
        } else {
          nextTravel[travelDimension] = travelSize;
        }
      }
      if (mapEquals(nextTravel, _travelStats) &&
          nextRecordDays == _recordDayCount &&
          nextLayout == _navigationLayout &&
          nextWidth == _categoryPanelWidth &&
          listEquals(nextOrder, _checkInOrder) &&
          mapEquals(nextWidths, _checkInWidths) &&
          mapEquals(nextHeights, _checkInHeights)) {
        return;
      }
      final prefs = await _preferences;
      try {
        final saved = await prefs.setString(
          storageKey,
          jsonEncode({
            'navigation': nextLayout.name,
            'recordDays': nextRecordDays,
            'categoryWidth': nextWidth,
            'checkInOrder': nextOrder,
            'checkInWidth': {
              for (final entry in nextWidths.entries)
                entry.key: entry.value.name,
            },
            'checkInHeight': nextHeights,
            if (nextTravel.isNotEmpty)
              'travelStats': {
                for (final entry in nextTravel.entries)
                  entry.key.name: entry.value,
              },
          }),
        );
        if (!saved) throw StateError('保存桌面布局失败');
      } on Object {
        try {
          await prefs.reload();
        } on Object {
          // 保留原始保存错误。
        }
        rethrow;
      }
      if (_disposed) return;
      _navigationLayout = nextLayout;
      _recordDayCount = nextRecordDays;
      _categoryPanelWidth = nextWidth;
      _checkInOrder = nextOrder;
      _checkInWidths = nextWidths;
      _checkInHeights = nextHeights;
      _travelStats = nextTravel;
      notifyListeners();
    });
    _saveQueue = operation.catchError((Object _) {});
    return operation;
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
