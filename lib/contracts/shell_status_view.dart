import 'package:flutter/foundation.dart' show Listenable;

/// 应用外壳需要的加载与故障状态。
///
/// 主壳只显示「初始化失败 / 保存失败」横幅与就绪判定，不关心业务数据。
abstract interface class ShellStatusView implements Listenable {
  bool get isInitialLoadFinished;

  bool get isSyncStateReady;

  bool get hasInitializationFailure;

  String? get initializationFailureMessage;

  bool get hasLocalSaveFailure;

  String? get localSaveFailureMessage;

  bool get isTimeBlockReminderSourceReady;
}
