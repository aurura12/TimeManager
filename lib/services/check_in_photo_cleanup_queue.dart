import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'check_in_photo_resource.dart';

/// 待清理照片路径的持久化队列。
///
/// 目标/记录删除成功但远端照片清理失败时，把路径留在这里，后续同步重试。
abstract final class CheckInPhotoCleanupQueue {
  static const storageKey = 'check_in_pending_photo_cleanup_v1';

  static Future<Set<String>> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(storageKey);
      if (raw == null || raw.trim().isEmpty) return <String>{};
      final decoded = json.decode(raw);
      if (decoded is! List) return <String>{};
      return decoded.whereType<String>().where(isManagedPath).toSet();
    } catch (_) {
      return <String>{};
    }
  }

  static Future<void> save(Set<String> paths) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (paths.isEmpty) {
        await prefs.remove(storageKey);
      } else {
        await prefs.setString(storageKey, json.encode(paths.toList()));
      }
    } catch (_) {
      // 清理状态本身不能让已经成功的目标/记录删除变成失败。
    }
  }

  static bool isManagedPath(String path) {
    return CheckInPhotoResource.normalizePath(path) != null;
  }
}
