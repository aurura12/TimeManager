import 'package:flutter/foundation.dart';

import '../models/app_log_entry.dart';

/// 单向日志出口。
///
/// 页面与服务只需要「把一条日志写出去」，不关心日志落在文件、内存还是远端。
/// 之前界面直接调 `AppLogService.instance`，测试就被迫先启动全局单例；
/// 改走这个端口后，测试可以注入一个只记录条目的假实现。
abstract interface class LogSink {
  void info(
    String message, {
    String source = 'app',
    Object? error,
    StackTrace? stackTrace,
  });

  void warning(
    String message, {
    String source = 'app',
    Object? error,
    StackTrace? stackTrace,
  });

  void error(
    String message, {
    String source = 'app',
    Object? error,
    StackTrace? stackTrace,
  });
}

/// 日志页需要的只读视图：条目、初始化状态与刷新通知。
///
/// 继承 [Listenable]，页面可以直接用 `AnimatedBuilder` 监听，不必再拿
/// `AppLogService` 这个具体类型。
abstract interface class AppLogQuery implements Listenable {
  List<AppLogEntry> get entries;

  bool get isInitialized;

  Future<void> initialize();

  Future<void> clear();
}
