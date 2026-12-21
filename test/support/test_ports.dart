import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:time_manager/contracts/app_identity_query.dart';
import 'package:time_manager/contracts/check_in_reminder_port.dart';
import 'package:time_manager/contracts/diary_reminder_port.dart';
import 'package:time_manager/contracts/time_block_reminder_port.dart';
import 'package:time_manager/contracts/feishu_credentials.dart';
import 'package:time_manager/contracts/google_account.dart';
import 'package:time_manager/contracts/update_gateway.dart';
import 'package:time_manager/contracts/diary_local_storage.dart';
import 'package:time_manager/contracts/diary_reading_preferences.dart';
import 'package:time_manager/contracts/diary_search_index.dart';
import 'package:time_manager/contracts/log_sink.dart';
import 'package:time_manager/services/diary_local_store.dart';
import 'package:time_manager/services/diary_reading_preferences_store.dart';
import 'package:time_manager/services/app_identity_query_adapter.dart';
import 'package:time_manager/services/check_in_reminder_adapter.dart';
import 'package:time_manager/services/diary_reminder_adapter.dart';
import 'package:time_manager/services/time_block_reminder_adapter.dart';
import 'package:time_manager/services/feishu_credential_adapter.dart';
import 'package:time_manager/services/google_account_adapter.dart';
import 'package:time_manager/services/update_gateway_adapter.dart';
import 'package:time_manager/services/diary_search_service.dart';

import 'fakes/fake_log_sink.dart';

/// 只补齐「全局无状态端口」，供直接 pump 页面、没有 MultiProvider 的测试使用。
Widget withTestPorts(Widget child) => MultiProvider(
      providers: [
        Provider<LogSink>.value(value: FakeLogSink()),
        Provider<AppIdentityQuery>.value(value: const AppIdentityQueryAdapter()),
        Provider<FeishuCredentialPort>.value(value: const FeishuCredentialAdapter()),
        Provider<GoogleAccount>.value(value: const GoogleAccountAdapter()),
        Provider<UpdateGateway>.value(value: const UpdateGatewayAdapter()),
        Provider<DiaryReminderPort>.value(value: const DiaryReminderAdapter()),
        Provider<TimeBlockReminderPort>.value(
          value: const TimeBlockReminderAdapter(),
        ),
        Provider<CheckInReminderPort>.value(
          value: const CheckInReminderAdapter(),
        ),
        ListenableProvider<AppLogQuery>.value(value: FakeAppLogQuery()),
        Provider<DiaryLocalStorage>.value(value: defaultDiaryLocalStore),
        Provider<DiaryReadingPreferences>.value(
          value: defaultDiaryReadingPreferences,
        ),
        Provider<DiarySearchIndex>.value(value: defaultDiarySearchService),
      ],
      child: child,
    );
