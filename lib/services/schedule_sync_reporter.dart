import 'dart:async';

import '../models/schedule_sync_progress.dart';

/// 同步过程对外的"播报"：状态行与进度条。
///
/// 只负责发消息和清理进度，不判断同步能否开始、也不碰数据。Provider 通过
/// [isAlive] 保证销毁后不再发，通过 [onChanged] 通知 UI 重绘。
class ScheduleSyncReporter {
  ScheduleSyncReporter({
    required this.isAlive,
    required this.onChanged,
  });

  /// 宿主是否还活着；销毁后所有播报静默丢弃。
  final bool Function() isAlive;

  /// 进度变化后的重绘回调（通常是 notifyListeners）。
  final void Function() onChanged;

  StreamController<String>? _scheduleStatusController;
  StreamController<String>? _statusController;
  Timer? _progressClearTimer;
  ScheduleSyncProgress? _progress;

  /// 日程同步专线的状态消息（含 SYNCING/IDLE 这类机器可读标记）。
  Stream<String> get scheduleStatusStream =>
      (_scheduleStatusController ??= StreamController<String>.broadcast())
          .stream;

  /// 通用同步状态流（日程、目标、分类共用）。
  Stream<String> get statusStream =>
      (_statusController ??= StreamController<String>.broadcast()).stream;

  ScheduleSyncProgress? get progress => _progress;

  /// 是否有正在进行中的进度（已结束或报错的不算）。
  bool get isProgressRunning =>
      _progress != null && !_progress!.isFinished && !_progress!.isError;

  void addScheduleStatus(String message) {
    final controller = _scheduleStatusController;
    if (!isAlive() || controller == null || controller.isClosed) return;
    controller.add(message);
  }

  void addStatus(String message) {
    final controller = _statusController;
    if (!isAlive() || controller == null || controller.isClosed) return;
    controller.add(message);
  }

  void setProgress({
    required String message,
    required int completed,
    required int total,
    bool isFinished = false,
    bool isError = false,
  }) {
    if (!isAlive()) return;
    _progressClearTimer?.cancel();
    _progressClearTimer = null;
    _progress = ScheduleSyncProgress(
      message: message,
      completed: completed,
      total: total,
      isFinished: isFinished,
      isError: isError,
    );
    onChanged();
    if (isFinished || isError) {
      _progressClearTimer = Timer(
        Duration(seconds: isError ? 5 : 3),
        () {
          _progressClearTimer = null;
          if (!isAlive()) return;
          _progress = null;
          onChanged();
        },
      );
    }
  }

  void startProgress(String message, {int total = 0}) {
    setProgress(message: message, completed: 0, total: total);
  }

  void finishProgress(
    String message, {
    required int completed,
    required int total,
  }) {
    setProgress(
      message: message,
      completed: completed,
      total: total,
      isFinished: true,
    );
  }

  void failProgress(String message, {int completed = 0, int total = 0}) {
    setProgress(
      message: message,
      completed: completed,
      total: total,
      isError: true,
    );
  }

  void dispose() {
    _progressClearTimer?.cancel();
    _progressClearTimer = null;
    _progress = null;
    _scheduleStatusController?.close();
    _statusController?.close();
  }
}
