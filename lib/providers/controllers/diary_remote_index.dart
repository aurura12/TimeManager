import 'dart:async';

import 'package:intl/intl.dart';

import '../../contracts/diary_remote_source.dart';
import '../../models/diary_kind.dart';
import '../../services/gitee_diary_remote_source.dart';
import '../../services/diary_local_store.dart';
import '../../services/diary_search_service.dart';
import '../../utils/diary_markdown.dart';
import '../../utils/diary_remote_path_utils.dart';

/// 远端日记的索引与基线。
///
/// 这些字段原来散在日记页的 State 里：token、远端路径清单、路径→sha、
/// 清单抓取时间、每个「身份+日期」的远端基线、以及从清单推出来的
/// G/J 日期键集合。页面同时还要管草稿、冲突和文件树，看不出哪些是
/// 远端状态、哪些是编辑状态。集中到这里之后，远端索引只有一个写入点。
class DiaryRemoteIndex {
  DiaryRemoteIndex({this.source = const GiteeDiaryRemoteSource()});

  /// 远端仓库的只读入口（列清单 / 拉单篇），生产走 Gitee，测试可替换。
  final DiaryRemoteSource source;

  /// 远端清单缓存有效期。
  static const Duration ttl = Duration(minutes: 3);

  String? token;

  /// 文件树抽屉的加载/错误状态。
  bool treeLoading = false;
  String? treeError;

  List<String> paths = const [];

  Map<String, String> pathShas = {};

  DateTime? fetchedAt;

  /// 是否成功抓过至少一次远端清单。
  bool listingAvailable = false;

  /// 「身份+日期」→ 已知的远端文件。key 由页面用 contextKey 生成。
  final Map<String, ({String? path, String? sha, bool notFound})> baselines = {};

  /// 同一天有多个远端文件时，用户明确选过的那一个。
  final Map<String, String> contextPathOverrides = {};

  /// 上一次查找上下文路径时是否因为同一天多个文件而放弃。
  bool lastContextPathAmbiguous = false;

  Set<String> gDateKeys = {};
  Set<String> jDateKeys = {};

  bool get hasToken => (token ?? '').trim().isNotEmpty;

  Future<void> loadToken() async {
    token = await defaultDiaryLocalStore.loadToken();
  }

  bool isCacheFresh() {
    final fetched = fetchedAt;
    if (fetched == null) return false;
    return DateTime.now().difference(fetched) < ttl;
  }

  void applyListing(Map<String, String> pathShaMap) {
    pathShas = Map<String, String>.from(pathShaMap);
    paths = pathShas.keys.toList()..sort((a, b) => b.compareTo(a));
    fetchedAt = DateTime.now();
    listingAvailable = true;
  }

  void rememberPathSha(String path, String sha) {
    pathShas[path] = sha;
    if (!paths.contains(path)) {
      paths = [...paths, path]..sort((a, b) => b.compareTo(a));
    }
    fetchedAt = DateTime.now();
    listingAvailable = true;
  }

  /// 记录某一天在远端的状态，并落盘供下次启动比对。
  /// 用磁盘上读到的基线覆盖内存（null 表示本地没有记录，需要清掉）。
  ///
  /// 页面不再直接改 [baselines]：基线的内存态与落盘态只允许从这里进出，
  /// 冲突判定读到的因此总是同一份。
  void restoreBaseline({
    required String key,
    required ({String? path, String? sha, bool notFound})? baseline,
  }) {
    if (baseline == null) {
      baselines.remove(key);
    } else {
      baselines[key] = baseline;
    }
  }

  Future<void> saveBaseline({
    required String key,
    required DiaryKind kind,
    required DateTime date,
    required String? path,
    required String? sha,
    required bool notFound,
  }) async {
    baselines[key] = (
      path: notFound ? null : path,
      sha: notFound ? null : sha,
      notFound: notFound,
    );
    await defaultDiaryLocalStore.saveRemoteBaseline(
      kind,
      date,
      path: notFound ? null : path,
      sha: notFound ? null : sha,
      notFound: notFound,
    );
  }

  /// 从远端清单推出「哪些日期有 G / J 日记」。
  Future<void> updateDateKeys() async {
    final gKeys = <String>{};
    final jKeys = <String>{};
    for (final path in paths) {
      final date = parseDiaryDateFromRemotePath(path);
      if (date == null) continue;
      final dateKey = DateFormat('yyyy-MM-dd').format(date);
      final fileName = path.split('/').last;
      // 尝试从缓存获取内容，只有 yaml 头、没有实际正文的不算有日记。
      final content = defaultDiarySearchService.getCachedContentByPath(path);
      if (content != null && stripDiaryFrontMatter(content).trim().isEmpty) {
        continue;
      }
      if (fileName.startsWith('G')) {
        gKeys.add(dateKey);
      } else if (fileName.startsWith('J')) {
        jKeys.add(dateKey);
      }
    }
    gDateKeys = gKeys;
    jDateKeys = jKeys;
  }

  /// 抓远端路径清单；token 缺失或请求失败返回 null。
  Future<List<String>?> fetchSilently({bool forceRefresh = false}) async {
    final trimmed = (token ?? '').trim();
    if (trimmed.isEmpty) return null;
    if (!forceRefresh && isCacheFresh()) {
      return paths;
    }
    final listResult = await source.listPaths(token: trimmed);
    if (!listResult.success) {
      listingAvailable = false;
      return null;
    }
    applyListing(listResult.pathShaMap);
    await updateDateKeys();
    return paths;
  }
}