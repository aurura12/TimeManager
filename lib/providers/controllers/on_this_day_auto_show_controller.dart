import 'package:shared_preferences/shared_preferences.dart';

import '../../models/on_this_day_entry.dart';
import '../../services/on_this_day_service.dart';

/// 「那年今日」自动弹层的决策结果。
class OnThisDayAutoShowResult {
  const OnThisDayAutoShowResult({
    required this.shouldShow,
    this.entries = const [],
    this.date,
    this.dateKey,
    this.skipReason,
  });

  const OnThisDayAutoShowResult.skip(String reason)
      : shouldShow = false,
        entries = const [],
        date = null,
        dateKey = null,
        skipReason = reason;

  final bool shouldShow;
  final List<OnThisDayEntry> entries;
  final DateTime? date;
  final String? dateKey;
  final String? skipReason;
}

/// 决定是否自动弹出「那年今日」。
///
/// 只做判定，不碰 BuildContext、不弹层；页面拿到结果后再决定怎么展示。
/// 时钟、日记索引等待、数据收集都由宿主注入，便于单测。
class OnThisDayAutoShowController {
  OnThisDayAutoShowController({
    Future<SharedPreferences> Function()? preferencesLoader,
    DateTime Function()? now,
    required bool Function() isMounted,
    required bool Function() isShellReady,
    required bool Function() isMainSurfaceActive,
    required bool Function() autoShowEnabled,
    required bool Function() isFullyIndexed,
    required Future<void> Function() waitForDiaryIndex,
    required Future<List<OnThisDayEntry>> Function(DateTime date) collectEntries,
  })  : _preferencesLoader = preferencesLoader ?? SharedPreferences.getInstance,
        _now = now ?? DateTime.now,
        _isMounted = isMounted,
        _isShellReady = isShellReady,
        _isMainSurfaceActive = isMainSurfaceActive,
        _autoShowEnabled = autoShowEnabled,
        _isFullyIndexed = isFullyIndexed,
        _waitForDiaryIndex = waitForDiaryIndex,
        _collectEntries = collectEntries;

  static const lastShownDateKey = 'on_this_day_last_shown_date';

  final Future<SharedPreferences> Function() _preferencesLoader;
  final DateTime Function() _now;
  final bool Function() _isMounted;
  final bool Function() _isShellReady;
  final bool Function() _isMainSurfaceActive;
  final bool Function() _autoShowEnabled;
  final bool Function() _isFullyIndexed;
  final Future<void> Function() _waitForDiaryIndex;
  final Future<List<OnThisDayEntry>> Function(DateTime date) _collectEntries;

  Future<SharedPreferences>? _preferences;

  /// 本次会话已弹过的日期（跨午夜时自然重置）。
  String? _shownDateKey;

  /// 本次会话已确认没有可回顾数据的日期，避免每次通知都重扫。
  String? _checkedEmptyDateKey;

  bool _checking = false;

  Future<SharedPreferences> get _prefs =>
      _preferences ??= _preferencesLoader();

  Future<OnThisDayAutoShowResult> evaluate() async {
    // 面板显示或只剩菜单栏图标时，主界面不是当前可交互表面。
    if (!_isMainSurfaceActive()) {
      return const OnThisDayAutoShowResult.skip('surface');
    }
    // 用户选了「仅手动查看」→ 不自动弹层。
    if (!_autoShowEnabled()) {
      return const OnThisDayAutoShowResult.skip('disabled');
    }
    // 防并发：notifyListeners 多次触发时防止弹两次。
    if (_checking) {
      return const OnThisDayAutoShowResult.skip('checking');
    }
    if (!_isMounted()) {
      return const OnThisDayAutoShowResult.skip('unmounted');
    }

    _checking = true;
    try {
      if (!_isShellReady()) {
        return const OnThisDayAutoShowResult.skip('notReady');
      }

      final now = _now();
      final todayKey = OnThisDayService.dateKeyOf(now);

      if (_shownDateKey == todayKey) {
        return const OnThisDayAutoShowResult.skip('shown');
      }
      if (_checkedEmptyDateKey == todayKey) {
        return const OnThisDayAutoShowResult.skip('empty');
      }

      final prefs = await _prefs;
      if (prefs.getString(lastShownDateKey) == todayKey) {
        return const OnThisDayAutoShowResult.skip('shown');
      }

      await _waitForDiaryIndex();
      if (!_isMounted()) {
        return const OnThisDayAutoShowResult.skip('unmounted');
      }

      final entries = await _collectEntries(now);
      if (!_isMounted()) {
        return const OnThisDayAutoShowResult.skip('unmounted');
      }

      if (entries.isEmpty) {
        // 索引未完全就绪时结果可能不完整，不缓存空结果，等下一次通知再查。
        if (_isFullyIndexed()) {
          _checkedEmptyDateKey = todayKey;
        }
        return const OnThisDayAutoShowResult.skip('empty');
      }

      _shownDateKey = todayKey;
      return OnThisDayAutoShowResult(
        shouldShow: true,
        entries: entries,
        date: now,
        dateKey: todayKey,
      );
    } finally {
      _checking = false;
    }
  }

  /// 弹层真正显示后落盘；失败由调用方决定是否记录，不影响本次展示。
  Future<void> markShown(String dateKey) async {
    final prefs = await _prefs;
    await prefs.setString(lastShownDateKey, dateKey);
  }
}
