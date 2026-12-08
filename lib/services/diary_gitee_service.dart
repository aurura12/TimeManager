import '../config/remote_repo_config.dart';
import 'gitee_contents_api.dart';

import '../models/diary_remote_results.dart';

export '../models/diary_remote_results.dart';

/// Gitee 日记同步服务。
class DiaryGiteeService {
  static const _api = GiteeContentsApi(
    owner: RemoteRepoConfig.giteeOwner,
    repo: RemoteRepoConfig.giteeRepo,
  );

  static bool _looksLikeDiaryMd(String path) {
    final lower = path.toLowerCase();
    if (!lower.endsWith('.md')) return false;
    final fileName = path.split('/').last;
    return fileName.startsWith('G') || fileName.startsWith('J');
  }

  static Future<DiaryGiteePullResult> pullDiary({
    required String token,
    required String path,
    GiteeContentsApi? api,
  }) async {
    final result = await (api ?? _api).pullText(token: token, path: path);
    if (result.success) {
      return DiaryGiteePullResult.success(result.content!, result.sha!);
    }
    if (result.notFound) return DiaryGiteePullResult.notFound();
    return DiaryGiteePullResult.error(result.error ?? '拉取失败');
  }

  static Future<DiaryGiteePushResult> pushDiary({
    required String token,
    required String path,
    required String content,
    required String commitMessage,
    String? expectedSha,
    bool expectNotFound = false,
    GiteeContentsApi? api,
  }) async {
    final result = await (api ?? _api).pushText(
      token: token,
      path: path,
      content: content,
      commitMessage: commitMessage,
      expectedSha: expectedSha,
      expectNotFound: expectNotFound,
    );
    if (result.success) {
      return DiaryGiteePushResult.success(
        created: result.created,
        sha: result.sha,
      );
    }
    if (result.conflict) {
      return DiaryGiteePushResult.conflict(
        result.error ?? '远端日记已更新，请先重新拉取',
      );
    }
    return DiaryGiteePushResult.error(result.error ?? '推送失败');
  }

  static Future<DiaryGiteeListResult> listDiaryPaths({
    required String token,
    GiteeContentsApi? api,
  }) async {
    final result = await listDiaryPathsWithSha(token: token, api: api);
    if (!result.success) {
      return DiaryGiteeListResult.error(
        result.error ?? '读取远端日记列表失败',
        truncated: result.truncated,
      );
    }
    final paths = result.pathShaMap.keys.toList();
    paths.sort((a, b) => b.compareTo(a));
    return DiaryGiteeListResult.success(paths);
  }

  static Future<DiaryGiteeListWithShaResult> listDiaryPathsWithSha({
    required String token,
    GiteeContentsApi? api,
  }) async {
    final treeResult = await (api ?? _api).listTree(
      token: token,
      ref: 'HEAD',
    );
    if (!treeResult.success) {
      return DiaryGiteeListWithShaResult.error(
        treeResult.error ?? '读取远端日记列表失败',
        truncated: treeResult.truncated,
      );
    }

    final pathShaMap = <String, String>{};
    for (final entry in treeResult.entries) {
      if (entry.type == 'blob' && _looksLikeDiaryMd(entry.path)) {
        pathShaMap[entry.path] = entry.sha;
      }
    }
    return DiaryGiteeListWithShaResult.success(pathShaMap);
  }
}