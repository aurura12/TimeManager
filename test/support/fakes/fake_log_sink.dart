import 'package:flutter/foundation.dart';
import 'package:time_manager/contracts/log_sink.dart';
import 'package:time_manager/models/app_log_entry.dart';


/// 测试用日志出口：只记录消息，不落盘、不打印。
class FakeLogSink implements LogSink {
  final List<String> infos = <String>[];
  final List<String> warnings = <String>[];
  final List<String> errors = <String>[];

  @override
  void info(
    String message, {
    String source = 'app',
    Object? error,
    StackTrace? stackTrace,
  }) {
    infos.add(message);
  }

  @override
  void warning(
    String message, {
    String source = 'app',
    Object? error,
    StackTrace? stackTrace,
  }) {
    warnings.add(message);
  }

  @override
  void error(
    String message, {
    String source = 'app',
    Object? error,
    StackTrace? stackTrace,
  }) {
    errors.add(message);
  }
}
/// 测试用日志页数据源：内存条目，不落盘。
class FakeAppLogQuery extends ChangeNotifier implements AppLogQuery {
  FakeAppLogQuery({List<AppLogEntry>? entries})
      : _entries = List<AppLogEntry>.of(entries ?? const <AppLogEntry>[]);

  final List<AppLogEntry> _entries;

  @override
  List<AppLogEntry> get entries => List<AppLogEntry>.unmodifiable(_entries);

  @override
  bool get isInitialized => true;

  @override
  Future<void> initialize() async {}

  @override
  Future<void> clear() async {
    _entries.clear();
    notifyListeners();
  }
}
