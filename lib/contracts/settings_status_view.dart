import 'package:flutter/foundation.dart' show Listenable;

import '../models/diary_kind.dart';

/// 设置抽屉需要的身份与同步摘要。
///
/// 抽屉只用来显示副标题与开关状态；改身份走 [IdentityActions]，
/// 改同步走 [SyncActions]。这里不出现任何 `set` 方法。
abstract interface class SettingsStatusView implements Listenable {
  bool get hasPendingSync;

  Set<String> get pendingSyncDates;

  bool get isManualIdentityMode;

  bool get isGoogleIdentityMode;

  bool get hasSelectedScheduleUser;

  DiaryKind get scheduleUser;

  String get scheduleUserCode;

  bool get googleCalendarSyncEnabled;
}
