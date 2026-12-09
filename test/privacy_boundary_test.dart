import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:time_manager/models/app_log_entry.dart';
import 'package:time_manager/services/app_identity_service.dart';
import 'package:time_manager/services/app_log_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const secureStorageChannel =
      MethodChannel('plugins.it_nomads.com/flutter_secure_storage');

  setUp(() {
    AppIdentityService.resetForTesting();
    SharedPreferences.setMockInitialValues({
      AppIdentityService.modeKey: 'manual',
      AppIdentityService.legacyScheduleUserKey: 'j',
    });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureStorageChannel, (call) async => null);
  });

  tearDown(() {
    AppIdentityService.resetForTesting();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureStorageChannel, null);
  });

  test('FileAppLogStore applies the 30-day TTL and approximately 2MB cap',
      () async {
    final directory = await Directory.systemTemp.createTemp('time_manager_logs');
    addTearDown(() => directory.delete(recursive: true));
    final now = DateTime.utc(2026, 9, 15);
    final store = FileAppLogStore(
      applicationSupportDirectory: () async => directory,
      clock: () => now,
    );

    final oldLine = _logLine(
      now.subtract(const Duration(days: 31)),
      '过期日志',
    );
    final recentLine = _logLine(now, '保留日志');
    await store.rewriteLines([oldLine, recentLine]);

    expect(await store.readLines(), [recentLine]);

    final largeLines = List<String>.generate(
      300,
      (index) => _logLine(now.add(Duration(seconds: index)), 'x' * 10000),
    );
    await store.rewriteLines(largeLines);
    final retained = await store.readLines();
    final bytes = retained.fold<int>(
      0,
      (sum, line) => sum + utf8.encode('$line\n').length,
    );

    expect(bytes, lessThanOrEqualTo(FileAppLogStore.maxBytes));
    expect(retained.last, largeLines.last);
    expect(retained.length, lessThan(largeLines.length));
  });

}

String _logLine(DateTime timestamp, String message) {
  return jsonEncode(
    AppLogEntry(
      timestamp: timestamp,
      level: AppLogLevel.info,
      source: 'test',
      message: message,
    ).toJson(),
  );
}
