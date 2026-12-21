import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../../contracts/diary_reading_preferences.dart';

/// 日记阅读区的缩放状态：范围限制、手势换算与防抖持久化。
///
/// 不依赖 Flutter UI；界面层只负责把指针事件换算成缩放请求。
class DiaryZoomController extends ChangeNotifier {
  DiaryZoomController({
    required DiaryReadingPreferences preferences,
    Duration saveDebounce = const Duration(milliseconds: 300),
  })  : _preferences = preferences,
        _saveDebounce = saveDebounce;

  static const double minZoom = 0.6;
  static const double maxZoom = 2.0;
  static const double defaultZoom = 1.0;
  static const double _wheelScaleDivisor = 200;

  final DiaryReadingPreferences _preferences;
  final Duration _saveDebounce;

  double _zoom = defaultZoom;
  double? _pinchStartZoom;
  Timer? _saveTimer;
  bool _dirty = false;

  double get zoom => _zoom;

  bool get isDefault => (_zoom - defaultZoom).abs() < 0.0005;

  Future<void> load() async {
    double? stored;
    try {
      stored = await _preferences.loadZoom();
    } catch (_) {
      stored = null;
    }
    if (stored == null) return;
    final normalized = normalizeZoom(stored);
    if ((normalized - _zoom).abs() < 0.0005) return;
    _zoom = normalized;
    notifyListeners();
  }

  /// 越小越接近 [minZoom]；非法值（NaN/Infinity/非正数）回退到 100%。
  static double normalizeZoom(double value) {
    if (!value.isFinite || value <= 0) return defaultZoom;
    return value.clamp(minZoom, maxZoom).toDouble();
  }

  static double clampZoom(double value) => normalizeZoom(value);

  /// 滚轮向上（dy 为负）放大，向下缩小，按指数平滑避免一格跳太多。
  void applyWheelDelta(double deltaY) {
    if (!deltaY.isFinite || deltaY == 0) return;
    _setZoom(_zoom * math.exp(-deltaY / _wheelScaleDivisor));
  }

  void beginPinch() {
    _pinchStartZoom = _zoom;
  }

  /// 触控板 pinch 的 [scale] 是相对手势起点的累计比例。
  void updatePinch(double scale) {
    final start = _pinchStartZoom;
    if (start == null || !scale.isFinite || scale <= 0) return;
    _setZoom(start * scale);
  }

  void endPinch() {
    _pinchStartZoom = null;
    if (_dirty) _flushSave();
  }

  void reset() {
    _pinchStartZoom = null;
    _setZoom(defaultZoom);
  }

  void _setZoom(double value) {
    final next = normalizeZoom(value);
    if ((next - _zoom).abs() < 0.0001) return;
    _zoom = next;
    _dirty = true;
    _scheduleSave();
    notifyListeners();
  }

  void _scheduleSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(_saveDebounce, _flushSave);
  }

  void _flushSave() {
    _saveTimer?.cancel();
    _saveTimer = null;
    if (!_dirty) return;
    _dirty = false;
    final value = _zoom;
    unawaited(_save(value));
  }

  Future<void> _save(double value) async {
    try {
      await _preferences.saveZoom(value);
    } catch (_) {
      // 缩放偏好不是关键数据，写盘失败只影响下次启动的默认比例。
    }
  }

  void flush() => _flushSave();

  @override
  void dispose() {
    _flushSave();
    super.dispose();
  }
}
