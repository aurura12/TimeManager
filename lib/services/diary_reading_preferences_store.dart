import 'package:shared_preferences/shared_preferences.dart';

import '../contracts/diary_reading_preferences.dart';

/// 日记阅读缩放的本地持久化实现。
class DiaryReadingPreferencesStore implements DiaryReadingPreferences {
  static const String zoomKey = 'diary_reading_zoom';

  @override
  Future<double?> loadZoom() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getDouble(zoomKey);
  }

  @override
  Future<void> saveZoom(double zoom) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setDouble(zoomKey, zoom);
    } catch (_) {
      // 缩放偏好不是关键数据，写盘失败只影响下次启动的默认比例。
    }
  }
}

final DiaryReadingPreferences defaultDiaryReadingPreferences =
    DiaryReadingPreferencesStore();
