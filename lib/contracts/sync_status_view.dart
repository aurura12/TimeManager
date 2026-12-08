import 'package:flutter/foundation.dart' show Listenable;

import '../models/schedule_sync_progress.dart';

/// 同步状态徽标与横幅需要的最小视图。
///
/// 只读：没有开关方法，触发同步走 [SyncActions]。成员刻意压到 6 个——
/// 一旦某个组件要更多字段，说明它该拆成子组件，而不是扩这个接口。
abstract interface class SyncStatusView implements Listenable {
  /// 同步状态文案流（失败横幅、进度条副标题）。
  Stream<String> get syncStatusStream;

  /// 正在进行的同步进度；null 表示空闲。
  ScheduleSyncProgress? get scheduleSyncProgress;

  /// 待上传的日期集合（按当前身份与开关过滤后）。
  Set<String> get pendingSyncDates;

  /// 是否有任意待上传项。
  bool get hasPendingSync;

  /// 是否处于「只看远端」模式。
  bool get isRemoteViewEnabled;

  /// Google 日历同步开关的当前值。
  bool get googleCalendarSyncEnabled;

  /// 日程（Gitee）同步专线的状态流，顶栏横幅用。
  Stream<String> get scheduleGiteeSyncStream;
}