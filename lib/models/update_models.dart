/// 一次更新检查的结果：新版本元数据或错误信息。
class UpdateInfo {
  final String version;
  final String downloadUrl;
  final String releaseNotes;
  final String? sha256;
  final int? sizeBytes;

  const UpdateInfo({
    required this.version,
    required this.downloadUrl,
    required this.releaseNotes,
    this.sha256,
    this.sizeBytes,
  });

  static final RegExp _sha256Pattern = RegExp(r'^[a-f0-9]{64}$');

  /// Whether the release metadata is sufficient for verified automatic install.
  bool get canAutoInstall =>
      sha256 != null && _sha256Pattern.hasMatch(sha256!.trim().toLowerCase());

  String? get formattedSize =>
      sizeBytes == null ? null : formatFileSize(sizeBytes!);

  static String formatFileSize(int bytes) {
    const kilobyte = 1024;
    const megabyte = kilobyte * 1024;
    if (bytes < megabyte) {
      return '${(bytes / kilobyte).toStringAsFixed(1)} KB';
    }
    return '${(bytes / megabyte).toStringAsFixed(1)} MB';
  }
}

class UpdateCheckResult {
  final UpdateInfo? info;
  final String? error;

  const UpdateCheckResult({this.info, this.error});

  bool get hasUpdate => info != null;
  bool get hasError => error != null;
}
