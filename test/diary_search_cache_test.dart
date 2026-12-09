import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:time_manager/services/diary_search_service.dart';

/// 验证 DiarySearchService 磁盘缓存的"重启后数据完整"：
/// 修复前 updateCache 只更新内存不落盘，且磁盘缓存 365 天不刷新，
/// 导致某位用户 push 的日记在重启后被旧磁盘缓存覆盖（搜索/那年今日只显示一人）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    defaultDiarySearchService.writeTextForTesting = null;
  });

  test('updateCache 落盘后重启（重新从磁盘加载）数据完整', () async {
    // 将 path_provider 指向临时目录，避免污染真实文档目录
    final tempDir = await Directory.systemTemp.createTemp('diary_cache_test');
    addTearDown(() => tempDir.delete(recursive: true));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async {
        if (call.method == 'getApplicationDocumentsDirectory') {
          return tempDir.path;
        }
        return null;
      },
    );

    // 清空静态状态（内存缓存与加载标记；磁盘目录由 mock 指向的临时目录接管）
    defaultDiarySearchService.clearCache();

    final date = DateTime(2025, 8, 7);

    // 模拟两台设备先后 push 成功：乖乖(g) 和 晶晶(j) 各写入一条。
    // 修复前 updateCache 只改内存，这里写入磁盘即为修复点。
    await defaultDiarySearchService.updateCache('g', date, '乖乖的日记内容');
    await defaultDiarySearchService.updateCache('j', date, '晶晶的日记内容');

    // 内存中两者都在
    expect(defaultDiarySearchService.getCachedContent('g', date), '乖乖的日记内容');
    expect(defaultDiarySearchService.getCachedContent('j', date), '晶晶的日记内容');

    // 模拟重启：清空内存，重新从磁盘缓存加载。
    // updateCache 已刷新 _lastLoadTime，磁盘缓存视为最新，不会触发远程刷新。
    defaultDiarySearchService.clearCache();
    await defaultDiarySearchService.loadInBackground('fake-token');

    // 重启后数据完整：乖乖和晶晶的日记都还在，不再只显示一人
    expect(defaultDiarySearchService.getCachedContent('g', date), '乖乖的日记内容');
    expect(defaultDiarySearchService.getCachedContent('j', date), '晶晶的日记内容');
  });

  test('新缓存写入失败时，旧缓存仍可完整读取', () async {
    final tempDir =
        await Directory.systemTemp.createTemp('diary_cache_failure_test');
    addTearDown(() => tempDir.delete(recursive: true));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async {
        if (call.method == 'getApplicationDocumentsDirectory') {
          return tempDir.path;
        }
        return null;
      },
    );

    defaultDiarySearchService.clearCache();
    final date = DateTime(2025, 8, 8);
    await defaultDiarySearchService.updateCache('g', date, '旧的乖乖日记');
    await defaultDiarySearchService.updateCache('j', date, '旧的晶晶日记');

    defaultDiarySearchService.writeTextForTesting = (file, content) async {
      throw FileSystemException('模拟缓存写入失败', file.path);
    };
    await defaultDiarySearchService.updateCache('g', date, '新的乖乖日记');

    defaultDiarySearchService.writeTextForTesting = null;
    defaultDiarySearchService.clearCache();
    await defaultDiarySearchService.loadInBackground('fake-token');

    expect(defaultDiarySearchService.getCachedContent('g', date), '旧的乖乖日记');
    expect(defaultDiarySearchService.getCachedContent('j', date), '旧的晶晶日记');
  });

  group('isFullyIndexed', () {
    tearDown(() {
      defaultDiarySearchService.setLoadStateForTesting(loaded: false, loading: false);
    });

    test('磁盘索引读完但远程同步还在跑时不算就绪', () {
      defaultDiarySearchService.setLoadStateForTesting(loaded: true, loading: true);

      expect(defaultDiarySearchService.isLoaded, isTrue);
      expect(defaultDiarySearchService.isFullyIndexed, isFalse,
          reason: '远程增量未结束时索引可能只覆盖旧数据，不能据此判定「查不到」');
    });

    test('未加载与完全就绪两种状态', () {
      defaultDiarySearchService.setLoadStateForTesting(loaded: false, loading: false);
      expect(defaultDiarySearchService.isFullyIndexed, isFalse);

      defaultDiarySearchService.setLoadStateForTesting(loaded: true, loading: false);
      expect(defaultDiarySearchService.isFullyIndexed, isTrue);
    });
  });
}
