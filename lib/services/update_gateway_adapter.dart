import '../contracts/update_gateway.dart';
import '../models/update_models.dart';
import 'update_service.dart';

/// 转发现有更新服务；下载校验与重试策略不变。
class UpdateGatewayAdapter implements UpdateGateway {
  const UpdateGatewayAdapter();

  @override
  Future<UpdateCheckResult> checkForUpdate() =>
      UpdateService.checkForUpdate();

  @override
  Future<void> downloadAndInstall(
    String downloadUrl,
    String version, {
    String? expectedSha256,
    int? expectedSizeBytes,
    void Function()? onDownloadStarted,
    void Function()? onDownloadEnded,
    void Function(String? message, int? statusCode)? onDownloadFailed,
  }) =>
      UpdateService.downloadAndInstall(
        downloadUrl,
        version,
        expectedSha256: expectedSha256,
        expectedSizeBytes: expectedSizeBytes,
        onDownloadStarted: onDownloadStarted,
        onDownloadEnded: onDownloadEnded,
        onDownloadFailed: onDownloadFailed,
      );

  @override
  Future<bool> openReleasePage(String version) =>
      UpdateService.openReleasePage(version);
}
