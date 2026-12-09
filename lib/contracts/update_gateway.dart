import '../models/update_models.dart';

/// 更新检查、下载安装与打开发布页的端口。
abstract interface class UpdateGateway {
  Future<UpdateCheckResult> checkForUpdate();

  Future<void> downloadAndInstall(
    String downloadUrl,
    String version, {
    String? expectedSha256,
    int? expectedSizeBytes,
    void Function()? onDownloadStarted,
    void Function()? onDownloadEnded,
    void Function(String? message, int? statusCode)? onDownloadFailed,
  });

  Future<bool> openReleasePage(String version);
}
