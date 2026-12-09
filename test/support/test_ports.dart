import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:time_manager/contracts/diary_local_storage.dart';
import 'package:time_manager/contracts/diary_search_index.dart';
import 'package:time_manager/contracts/log_sink.dart';
import 'package:time_manager/services/diary_local_store.dart';
import 'package:time_manager/services/diary_search_service.dart';

import 'fakes/fake_log_sink.dart';

/// 只补齐「全局无状态端口」，供直接 pump 页面、没有 MultiProvider 的测试使用。
Widget withTestPorts(Widget child) => MultiProvider(
      providers: [
        Provider<LogSink>.value(value: FakeLogSink()),
        ListenableProvider<AppLogQuery>.value(value: FakeAppLogQuery()),
        Provider<DiaryLocalStorage>.value(value: defaultDiaryLocalStore),
        Provider<DiarySearchIndex>.value(value: defaultDiarySearchService),
      ],
      child: child,
    );
