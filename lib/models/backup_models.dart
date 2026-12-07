// 备份文件相关的纯数据模型与上限常量。
//
// 放在 models 层，避免服务层为了拿这些类型反向依赖 TimeProvider。
// 导出/预览/导入的实际数据来源由调用方通过回调提供。

/// 用户选择的备份文件与解码集合的上限。
///
/// 相对正常导出的体积刻意留得很宽，只用来避免畸形输入吃掉无界的内存/CPU。
const int backupMaxFileBytes = 16 * 1024 * 1024;

class BackupPreview {
  final String? exportedAt;
  final int dayCount;
  final int targetCount;
  final int categoryCount;
  final int templateCount;

  const BackupPreview({
    this.exportedAt,
    required this.dayCount,
    required this.targetCount,
    required this.categoryCount,
    required this.templateCount,
  });
}
