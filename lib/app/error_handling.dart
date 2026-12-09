import 'dart:io';
import 'dart:ui';

import 'package:material_ui/material_ui.dart';

import '../services/app_log_service.dart';
import 'error_reference.dart';

/// 自定义 HttpOverrides，解决部分 Android 设备（特别是 MIUI）上
/// HttpClient 的 SSL 握手不稳定问题。
class StableHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = super.createHttpClient(context);
    // 延长连接超时，避免弱网环境下的频繁超时
    client.connectionTimeout = const Duration(seconds: 20);
    // 延长空闲超时，减少连接断开后重新 SSL 握手
    client.idleTimeout = const Duration(seconds: 60);
    return client;
  }
}

/// 把 Flutter / Dart 的未捕获异常记进运行日志，界面侧不额外弹窗。
void installGlobalLogErrorHandlers(AppLogService service) {
  FlutterError.onError = (details) {
    final code = buildErrorReferenceCode(
      scope: 'UI',
      error: details.exception,
      stackTrace: details.stack,
    );
    service.error(
      'Flutter 未捕获异常 [$code]',
      source: 'flutter',
      error: details.exception,
      stackTrace: details.stack,
    );
  };
  PlatformDispatcher.instance.onError = (error, stackTrace) {
    final code = buildErrorReferenceCode(
      scope: 'DART',
      error: error,
      stackTrace: stackTrace,
    );
    service.error(
      'Dart 未捕获异步异常 [$code]',
      source: 'dart',
      error: error,
      stackTrace: stackTrace,
    );
    return false;
  };
}
