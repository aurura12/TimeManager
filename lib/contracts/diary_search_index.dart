import 'package:flutter/foundation.dart';

import '../models/diary_search_result.dart';

/// 日记全文索引的只读与维护端口。
///
/// 索引是全进程共享的（日记页、搜索页、那年今日、统一搜索看同一份覆盖范围），
/// 因此实现必须是单例，由 main.dart 构造一次注入。页面只依赖这个接口，
/// 测试可以注入独立实例隔离磁盘状态。
abstract interface class DiarySearchIndex {
  bool get isLoaded;

  bool get isLoading;

  /// 磁盘索引已读完，且后台远程增量同步也结束。
  bool get isFullyIndexed;

  bool get hasData;

  /// 索引进度（0.0 ~ 1.0）。
  ValueListenable<double> get progress;

  Future<void> loadInBackground(String token);

  Future<void> refreshCache(String token);

  String? getCachedContent(String kind, DateTime date);

  String? getCachedContentByPath(String path);

  List<DiarySearchResult> search(String query);

  Future<void> updateCache(String kind, DateTime date, String content);

  void removeFromCache(String kind, DateTime date);

  void clearCache();
}
