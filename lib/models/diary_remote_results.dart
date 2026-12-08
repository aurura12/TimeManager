// 日记远端接口的返回值。
//
// 这些类型原来住在 DiaryGiteeService 里，契约层为了声明端口不得不 import 服务层；
// 移到 models 后，端口只依赖纯数据。

class DiaryGiteePullResult {
  final bool success;
  final bool notFound;
  final String? content;
  final String? sha;
  final String? error;

  const DiaryGiteePullResult._(
      {required this.success,
      required this.notFound,
      this.content,
      this.sha,
      this.error});

  factory DiaryGiteePullResult.success(String content, String sha) {
    return DiaryGiteePullResult._(
        success: true, notFound: false, content: content, sha: sha);
  }

  factory DiaryGiteePullResult.notFound() {
    return const DiaryGiteePullResult._(success: false, notFound: true);
  }

  factory DiaryGiteePullResult.error(String message) {
    return DiaryGiteePullResult._(
        success: false, notFound: false, error: message);
  }
}

class DiaryGiteePushResult {
  final bool success;
  final bool created;
  final String? sha;
  final bool conflict;
  final String? error;

  const DiaryGiteePushResult._({
    required this.success,
    required this.created,
    this.sha,
    required this.conflict,
    this.error,
  });

  factory DiaryGiteePushResult.success({required bool created, String? sha}) {
    return DiaryGiteePushResult._(
      success: true,
      created: created,
      sha: sha,
      conflict: false,
    );
  }

  factory DiaryGiteePushResult.error(String message) {
    return DiaryGiteePushResult._(
      success: false,
      created: false,
      conflict: false,
      error: message,
    );
  }

  factory DiaryGiteePushResult.conflict(String message) {
    return DiaryGiteePushResult._(
      success: false,
      created: false,
      conflict: true,
      error: message,
    );
  }
}

class DiaryGiteeListResult {
  final bool success;
  final List<String> paths;
  final bool truncated;
  final String? error;

  const DiaryGiteeListResult._(
      {required this.success,
      required this.paths,
      required this.truncated,
      this.error});

  factory DiaryGiteeListResult.success(List<String> paths) {
    return DiaryGiteeListResult._(
        success: true, paths: paths, truncated: false);
  }

  factory DiaryGiteeListResult.error(String message, {bool truncated = false}) {
    return DiaryGiteeListResult._(
        success: false, paths: const [], truncated: truncated, error: message);
  }
}

class DiaryGiteeListWithShaResult {
  final bool success;
  final Map<String, String> pathShaMap;
  final bool truncated;
  final String? error;

  const DiaryGiteeListWithShaResult._(
      {required this.success,
      required this.pathShaMap,
      required this.truncated,
      this.error});

  factory DiaryGiteeListWithShaResult.success(Map<String, String> pathShaMap) {
    return DiaryGiteeListWithShaResult._(
        success: true, pathShaMap: pathShaMap, truncated: false);
  }

  factory DiaryGiteeListWithShaResult.error(
    String message, {
    bool truncated = false,
  }) {
    return DiaryGiteeListWithShaResult._(
        success: false,
        pathShaMap: const {},
        truncated: truncated,
        error: message);
  }
}