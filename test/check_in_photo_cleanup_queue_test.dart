import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:time_manager/services/check_in_photo_cleanup_queue.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const managed = 'images/other/r1.jpg';

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('空 key 返回空集合', () async {
    expect(await CheckInPhotoCleanupQueue.load(), isEmpty);
  });

  test('坏 JSON 返回空集合', () async {
    SharedPreferences.setMockInitialValues({
      CheckInPhotoCleanupQueue.storageKey: 'not-json',
    });
    expect(await CheckInPhotoCleanupQueue.load(), isEmpty);
  });

  test('只保留托管路径', () async {
    SharedPreferences.setMockInitialValues({
      CheckInPhotoCleanupQueue.storageKey: jsonEncode([
        managed,
        '../evil.jpg',
        '/abs.jpg',
        'https://example.com/a.jpg',
        '',
      ]),
    });

    expect(await CheckInPhotoCleanupQueue.load(), {managed});
  });

  test('保存空集合会删除 key', () async {
    SharedPreferences.setMockInitialValues({
      CheckInPhotoCleanupQueue.storageKey: jsonEncode([managed]),
    });

    await CheckInPhotoCleanupQueue.save(<String>{});

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(CheckInPhotoCleanupQueue.storageKey), isNull);
  });

  test('保存非空集合后可以读回', () async {
    await CheckInPhotoCleanupQueue.save({managed});

    expect(await CheckInPhotoCleanupQueue.load(), {managed});
  });
}
