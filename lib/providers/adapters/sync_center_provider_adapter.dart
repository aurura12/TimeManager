import '../../models/sync_center_state.dart';
import '../../services/sync_center_service.dart';
import '../time_provider.dart';
import '../wake_up_provider.dart';
import '../indulgence_provider.dart';

/// 把 [TimeProvider] / [WakeUpProvider] 接到同步中心的纯编排实现上。
///
/// 同步中心（lib/services/sync_center_service.dart）只负责编排，不读 Provider；
/// 所有需要宿主状态的绑定都集中在这一个适配器里。
extension SyncCenterProviderBinding on TimeProvider {
  SyncCenterOperations buildSyncCenterOperations({
    WakeUpProvider? wakeUpProvider,
    IndulgenceProvider? indulgenceProvider,
  }) {
    return SyncCenterOperations.production(
      scheduleHandlers: ScheduleSyncProviderHandlers(
        syncModule: syncModuleForCenter,
        checkSchedule: checkScheduleSyncState,
        overwriteAllSchedules: overwriteAllSchedulesFromGitee,
        lastOverwriteFailure: () => lastScheduleOverwriteFailure,
      ),
      syncIndulgence: indulgenceProvider == null
          ? null
          : () => indulgenceProvider.synchronize(
                source: '同步中心',
                reportStatus: false,
              ),
      syncWakeUp: wakeUpProvider == null
          ? null
          : () => wakeUpProvider.synchronize(
                source: '同步中心',
                reportStatus: false,
              ),
    );
  }

  SyncCenterController buildSyncCenterController({
    WakeUpProvider? wakeUpProvider,
    IndulgenceProvider? indulgenceProvider,
    SyncStatusCoordinator? coordinator,
    SyncStatusStore? store,
    bool loadIdentityBeforeState = true,
  }) {
    return SyncCenterController(
      operations: buildSyncCenterOperations(
        wakeUpProvider: wakeUpProvider,
        indulgenceProvider: indulgenceProvider,
      ),
      coordinator: coordinator,
      store: store,
      loadIdentityBeforeState: loadIdentityBeforeState,
      waitForLiveState: waitForSyncReady,
      liveStateSource: this,
      liveStateReader: () => readSyncCenterLiveStates(),
      authoritativeLiveStateModules: const {
        SyncModule.schedule,
        SyncModule.googleCalendar,
      },
    );
  }

  /// 读取本机可同步提供的实时同步状态（日程 / Google 日历两项）。
  Map<SyncModule, SyncModuleState> readSyncCenterLiveStates() {
    if (!shellStatus.isSyncStateReady) return const {};
    final schedulePending = pendingGiteeSyncDates.length;
    final googlePending = pendingGoogleSyncDates.length;
    return {
      SyncModule.schedule: SyncModuleState(
        module: SyncModule.schedule,
        status: hasScheduleModuleSyncInFlight
            ? SyncModuleStatus.syncing
            : schedulePending > 0
                ? SyncModuleStatus.pending
                : SyncModuleStatus.idle,
        pendingUploadCount: schedulePending,
      ),
      // 这些模块没有可同步读取的 live state。不要用常量 0
      // 覆盖 _runOne 返回的待上传/待下载数量和失败结果；同步操作本身的
      // SyncOperationResult 才是当前一次运行的权威结果。
      SyncModule.googleCalendar: SyncModuleState(
        module: SyncModule.googleCalendar,
        enabled: syncStatus.googleCalendarSyncEnabled,
        status: !syncStatus.googleCalendarSyncEnabled
            ? SyncModuleStatus.disabled
            : hasGoogleCalendarSyncInFlight
                ? SyncModuleStatus.syncing
                : googlePending > 0
                    ? SyncModuleStatus.pending
                    : SyncModuleStatus.idle,
        pendingUploadCount: googlePending,
      ),
    };
  }
}
