import '../models/check_in_document.dart';
import 'check_in_gitee_service.dart';

/// 一次远端读取的结果。
class CheckInRemotePull {
  const CheckInRemotePull({
    this.success = false,
    this.notFound = false,
    this.error,
    this.parseError,
    this.sha,
    this.remote,
    this.merged,
  });

  final bool success;
  final bool notFound;

  /// 网络/读取错误。
  final String? error;

  /// 远端内容解析失败的原始异常文本，由调用方决定上下文文案。
  final String? parseError;

  final String? sha;
  final CheckInDocument? remote;

  /// 写前拉取时，本地与远端的合并结果。
  final CheckInDocument? merged;
}

/// 打卡文档的远端读写网关。
///
/// 只负责 token 读取、拉取、解析、合并与推送；不缓存文档、不落盘、
/// 不上报同步状态，文档所有权仍在 CheckInSyncService。
class CheckInRemoteGateway {
  CheckInRemoteGateway({
    required Future<String?> Function() tokenLoader,
  }) : _tokenLoader = tokenLoader;

  final Future<String?> Function() _tokenLoader;

  Future<String?> requireToken() async {
    final token = await _tokenLoader();
    if (token == null || token.isEmpty) return null;
    return token;
  }

  /// 读取远端文档；不合并本地。
  Future<CheckInRemotePull> pullDocument({required String token}) async {
    final pull = await CheckInGiteeService.pullText(
      token: token,
      path: CheckInDocument.filePath,
    );
    if (pull.notFound) {
      return const CheckInRemotePull(notFound: true);
    }
    if (!pull.success || pull.content == null) {
      return CheckInRemotePull(error: pull.error);
    }
    try {
      final remote = CheckInDocument.fromMarkdown(pull.content!);
      return CheckInRemotePull(
        success: true,
        sha: pull.sha,
        remote: remote,
      );
    } catch (e) {
      return CheckInRemotePull(parseError: e.toString());
    }
  }

  /// 写操作前读取远端并合并本地；notFound 时 merged 等于本地。
  Future<CheckInRemotePull> pullForWrite({
    required String token,
    required CheckInDocument local,
  }) async {
    final pull = await pullDocument(token: token);
    if (pull.notFound) {
      return CheckInRemotePull(
        success: true,
        notFound: true,
        merged: local,
        remote: CheckInDocument.empty,
      );
    }
    if (!pull.success || pull.remote == null) return pull;

    return CheckInRemotePull(
      success: true,
      sha: pull.sha,
      remote: pull.remote,
      merged: CheckInDocument.merge(local, pull.remote!),
    );
  }

  Future<CheckInGiteePushResult> pushDocument({
    required String token,
    required CheckInDocument document,
    required String? expectedSha,
    required bool expectNotFound,
    required String commitMessage,
  }) {
    return CheckInGiteeService.pushText(
      token: token,
      path: CheckInDocument.filePath,
      content: document.toMarkdown(),
      commitMessage: commitMessage,
      expectedSha: expectedSha,
      expectNotFound: expectNotFound,
    );
  }
}
