import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../contracts/identity_actions.dart';
import '../models/app_identity.dart';
import '../models/diary_kind.dart';
import '../models/google_calendar_user.dart';
import '../services/app_identity_service.dart';
import '../services/app_user_identity_store.dart';
import '../services/google_calendar_service.dart';
import '../services/local_store.dart';
/// 身份切换需要的宿主门禁与副作用。
///
/// 全部是闭包：协调器不认识 TimeProvider，也无法直接读写同步定时器、落盘队列
/// 或页面状态。身份数据本身由协调器持有，门面通过桥接 getter/setter 访问。
class ScheduleIdentityEffects {
  const ScheduleIdentityEffects({
    required this.isDisposed,
    required this.isInitialLoadFinished,
    required this.isScheduleReady,
    required this.isScheduleIdentityReady,
    required this.initializationFailed,
    required this.markInitializationFailed,
    required this.allowScheduleMutation,
    required this.allowScheduleIdentityMutation,
    required this.isDesktopPlatform,
    required this.hasPendingDesktopScheduleSync,
    required this.clearPendingDesktopScheduleSync,
    required this.hasPendingSaveWork,
    required this.overwriteInProgress,
    required this.overwriteCleanupInProgress,
    required this.overwriteJournalCleanupPending,
    required this.currentDate,
    required this.store,
    required this.saveData,
    required this.loadData,
    required this.syncAllSchedulesBeforeSwitch,
    required this.invalidateIdentityScopedOperations,
    required this.clearLoadedIdentityData,
    required this.pullIdentityScopedRemoteData,
    required this.clearRemoteViewCache,
    required this.pullOwnScheduleOnDateChange,
    required this.ensureAutoRefreshTimer,
    required this.stopAutoRefreshTimer,
    required this.refreshHomeWidget,
    required this.cancelGoogleDebounce,
    required this.notify,
    required this.reportError,
    required this.addStatus,
    required this.addScheduleStatus,
    required this.pullGoogleCalendarForDate,
    required this.pullGoogleCalendarForCurrentDate,
  });

  final bool Function() isDisposed;
  final bool Function() isInitialLoadFinished;
  final bool Function() isScheduleReady;
  final bool Function() isScheduleIdentityReady;
  final bool Function() initializationFailed;
  final void Function(String) markInitializationFailed;
  final bool Function() allowScheduleMutation;
  final bool Function() allowScheduleIdentityMutation;
  final bool Function() isDesktopPlatform;
  final bool Function() hasPendingDesktopScheduleSync;
  final void Function() clearPendingDesktopScheduleSync;
  final bool Function() hasPendingSaveWork;
  final bool Function() overwriteInProgress;
  final bool Function() overwriteCleanupInProgress;
  final bool Function() overwriteJournalCleanupPending;
  final DateTime Function() currentDate;
  final Future<LocalStore> Function() store;
  final Future<bool> Function() saveData;
  final Future<void> Function() loadData;
  final Future<void> Function() syncAllSchedulesBeforeSwitch;
  final void Function() invalidateIdentityScopedOperations;
  final void Function() clearLoadedIdentityData;
  final void Function() pullIdentityScopedRemoteData;
  final void Function() clearRemoteViewCache;
  final void Function() pullOwnScheduleOnDateChange;
  final void Function() ensureAutoRefreshTimer;
  final void Function() stopAutoRefreshTimer;
  final Future<void> Function() refreshHomeWidget;
  final void Function() cancelGoogleDebounce;
  final void Function() notify;
  final void Function(String message, Object error, [StackTrace? stackTrace])
      reportError;
  final void Function(String message) addStatus;
  final void Function(String message) addScheduleStatus;
  final Future<bool> Function(DateTime date, {int? syncGeneration})
      pullGoogleCalendarForDate;
  final Future<void> Function() pullGoogleCalendarForCurrentDate;
}

/// 日程身份的选择、持久化与 Google 授权切换。
///
/// 只维护身份数据与切换时序；同步队列、落盘、定时器、远程视图等跨关注点动作
/// 全部经 [ScheduleIdentityEffects] 请求宿主完成。
class ScheduleIdentityCoordinator implements IdentityActions {
  ScheduleIdentityCoordinator({
    required this.effects,
    this.identityModePlatformOverride,
    this.googleCalendarSyncPlatformOverride,
    this.googleCalendarSignedInOverride,
  });

  final ScheduleIdentityEffects effects;
  final bool? identityModePlatformOverride;
  final bool? googleCalendarSyncPlatformOverride;
  final bool? googleCalendarSignedInOverride;

  static const String scheduleUserKey = 'schedule_user_kind';
  static const String legacyIdentityDataMigratedKey =
      'identity_legacy_data_migrated_v1';
  static const List<String> identityScopedPreferenceBases = [
    'categories',
    'deleted_categories',
    'deleted_relations',
    'categories_doc_updated_at',
    'targets',
    'deleted_targets',
    'targets_doc_updated_at',
    'daily_slots',
    'schedule_templates',
    'ignored_calendar_imports',
    'pending_gitee_sync_dates',
    'pending_gitee_sync_owners',
    'pending_google_sync_dates',
    'pending_sync_dates',
    'category_expand_states',
  ];

  AppIdentityMode mode = AppIdentityMode.manual;
  String? localCode;
  String? googleId;
  DiaryKind user = DiaryKind.g;
  bool hasSelectedUser = false;
  bool googleSyncEnabled = false;
  bool mutationInProgress = false;
  bool scheduleUserLoadFinished = false;
  int googleSyncGeneration = 0;

  /// 递增 Google 同步代数，让在途的日历同步结果作废。
  void bumpGoogleSyncGeneration() => googleSyncGeneration++;

  bool get usesMobileFlow =>
      identityModePlatformOverride ?? !effects.isDesktopPlatform();
  bool get usesDesktopScheduleView => !usesMobileFlow;
  bool get supportsGoogleSync =>
      googleCalendarSyncPlatformOverride ?? !effects.isDesktopPlatform();
  bool get isGoogleSignedIn =>
      googleCalendarSignedInOverride ?? GoogleCalendarService.isSignedIn;
  bool get isManualMode => mode == AppIdentityMode.manual;
  bool get isGoogleMode => mode == AppIdentityMode.google;

  bool get canSyncToGoogle =>
      supportsGoogleSync &&
      (!usesMobileFlow ||
          (mode == AppIdentityMode.google &&
              hasSelectedUser &&
              localCode != null)) &&
      googleSyncEnabled;

  /// Android 用身份分片，桌面沿用历史全局键。
  String identityDataKey(String baseKey) {
    if (!usesMobileFlow) return baseKey;
    final code = localCode;
    return code == null
        ? 'identity_unbound_$baseKey'
        : AppIdentityResolver.dataKey(DiaryKindX.fromCode(code), baseKey);
  }

  bool _canContinueScheduleIdentityMutation() {
    return effects.isScheduleIdentityReady() &&
        mutationInProgress &&
        !effects.overwriteInProgress() &&
        !effects.overwriteCleanupInProgress() &&
        !effects.overwriteJournalCleanupPending();
  }

  @override
  Future<void> setScheduleUser(DiaryKind kind) async {
    if (usesMobileFlow) {
      await setMobileManualIdentity(kind);
      return;
    }
    if (!effects.allowScheduleIdentityMutation()) return;
    if (user == kind && hasSelectedUser) return;
    final previousKind = user;
    final previousHasSelectedUser = hasSelectedUser;
    LocalStore? prefs;
    String? previousStoredKind;
    var persistenceNeedsRestore = false;
    // 桌面版本地时间块与待同步队列不分身份：若切换前仍有本会话产生的
    // 自动同步定时器/待同步日期（旧身份下的编辑），先用旧身份把它们推送完。
    if (effects.isDesktopPlatform() &&
        !effects.initializationFailed() &&
        effects.hasPendingDesktopScheduleSync()) {
      try {
        await effects.syncAllSchedulesBeforeSwitch();
      } catch (e, stackTrace) {
        debugPrint('切换日程身份前同步旧身份日程失败: $e');
        effects.reportError('切换日程身份前同步旧身份日程失败', e, stackTrace);
      }
    }
    mutationInProgress = true;
    try {
      if (effects.hasPendingSaveWork() && !await effects.saveData()) return;
      prefs = await effects.store();
      if (!_canContinueScheduleIdentityMutation()) return;
      previousStoredKind = prefs.getString(scheduleUserKey);

      // Keep the in-memory identity and its SharedPreferences namespace
      // unchanged until the identity store has accepted the new kind.
      persistenceNeedsRestore = true;
      await AppUserIdentityStore.saveManualKind(kind);
      if (!_canContinueScheduleIdentityMutation()) return;
      if (!await prefs.setString(scheduleUserKey, kind.code) ||
          !_canContinueScheduleIdentityMutation()) {
        return;
      }

      user = kind;
      hasSelectedUser = true;
      AppIdentityService.adoptManualKind(kind);
      persistenceNeedsRestore = false;
      // 取消旧身份挂起的自动同步，并清掉它的待同步日期/修订缓存。
      // 桌面身份切换不走 _invalidateIdentityScopedOperations；必须清掉远程视图
      // 缓存，否则切到对方身份改完再切回会命中过期条目。
      effects.clearPendingDesktopScheduleSync();
      effects.clearRemoteViewCache();
      effects.notify();
      effects.pullOwnScheduleOnDateChange();
    } catch (e, stackTrace) {
      debugPrint('切换日程身份失败: $e');
      effects.reportError('切换日程身份失败', e, stackTrace);
    } finally {
      if (persistenceNeedsRestore) {
        user = previousKind;
        hasSelectedUser = previousHasSelectedUser;
        if (prefs != null) {
          try {
            if (previousStoredKind == null) {
              await prefs.remove(scheduleUserKey);
            } else {
              await prefs.setString(scheduleUserKey, previousStoredKind);
            }
          } catch (e, stackTrace) {
            debugPrint('恢复日程身份偏好失败: $e');
            effects.reportError('恢复日程身份偏好失败', e, stackTrace);
          }
        }
        if (previousHasSelectedUser) {
          try {
            await AppUserIdentityStore.saveManualKind(previousKind);
          } catch (e, stackTrace) {
            debugPrint('恢复本地持久化的日程身份失败: $e');
            effects.reportError('恢复本地持久化的日程身份失败', e, stackTrace);
          }
        } else {
          try {
            await AppUserIdentityStore.clearManualKind();
          } catch (e, stackTrace) {
            debugPrint('清除未提交的日程身份失败: $e');
            effects.reportError('清除未提交的日程身份失败', e, stackTrace);
          }
        }
      }
      mutationInProgress = false;
      if (!persistenceNeedsRestore && !effects.isDisposed()) {
        effects.pullIdentityScopedRemoteData();
      }
    }
  }

  Future<void> setMobileManualIdentity(DiaryKind kind) async {
    if (!effects.allowScheduleIdentityMutation()) return;
    if (mode == AppIdentityMode.manual &&
        localCode == kind.code &&
        hasSelectedUser) {
      return;
    }

    mutationInProgress = true;
    final prefs = await effects.store();
    final previousModeCode = prefs.getString(AppIdentityService.modeKey);
    final previousSyncEnabled = prefs.getBool(AppIdentityService.legacySyncKey);
    final previousScheduleUserCode = prefs.getString(scheduleUserKey);
    final previousManualKind = AppIdentityService.manualKind;
    final previousMode = mode;
    final previousIdentityCode = localCode;
    final previousGoogleIdentityId = googleId;
    final previousScheduleUser = user;
    final previousHasSelected = hasSelectedUser;
    final previousGoogleSyncEnabled = googleSyncEnabled;
    var persistenceChanged = false;
    var committed = false;
    try {
      if (localCode != null && !await effects.saveData()) return;

      if (!await AppIdentityService.setManualKind(kind) ||
          !await AppIdentityService.setMode(AppIdentityMode.manual) ||
          !await prefs.setBool(AppIdentityService.legacySyncKey, false)) {
        persistenceChanged = true;
        throw StateError('无法保存手动身份设置');
      }
      persistenceChanged = true;

      effects.invalidateIdentityScopedOperations();
      effects.clearLoadedIdentityData();
      mode = AppIdentityMode.manual;
      localCode = kind.code;
      googleId = null;
      user = kind;
      hasSelectedUser = true;
      await persistence.migrateLegacyDataToNamespace(prefs);
      await effects.loadData();
      committed = true;
      AppIdentityService.notifyChanged();
      if (!effects.isDisposed()) effects.notify();
    } catch (e, stackTrace) {
      debugPrint('切换 Android 手动身份失败: $e');
      effects.reportError('切换 Android 手动身份失败', e, stackTrace);
    } finally {
      if (!committed && persistenceChanged && !effects.isDisposed()) {
        await persistence.restoreIdentityPersistence(
          prefs,
          previousModeCode: previousModeCode,
          previousSyncEnabled: previousSyncEnabled,
          previousManualKind: previousManualKind,
          previousScheduleUserCode: previousScheduleUserCode,
        );
        mode = previousMode;
        localCode = previousIdentityCode;
        googleId = previousGoogleIdentityId;
        user = previousScheduleUser;
        hasSelectedUser = previousHasSelected;
        googleSyncEnabled = previousGoogleSyncEnabled;
        effects.invalidateIdentityScopedOperations();
        effects.clearLoadedIdentityData();
        await effects.loadData();
        AppIdentityService.notifyChanged();
        if (!effects.isDisposed()) effects.notify();
      }
      mutationInProgress = false;
      if (committed && !effects.isDisposed()) {
        effects.pullIdentityScopedRemoteData();
      }
    }
  }

  Future<void> handleGoogleAuthStateChanged() async {
    if (effects.isDisposed()) return;
    await AppIdentityService.load();
    if (effects.isDisposed()) return;
    AppIdentityService.notifyChanged();
    if (!effects.isInitialLoadFinished() || effects.initializationFailed()) {
      return;
    }

    if (usesMobileFlow && mode == AppIdentityMode.google) {
      await syncMobileGoogleIdentityFromService();
      return;
    }

    final generation = googleSyncGeneration;
    effects.notify();
    unawaited(effects.pullGoogleCalendarForDate(
      effects.currentDate(),
      syncGeneration: generation,
    ));
  }

  Future<void> syncMobileGoogleIdentityFromService() async {
    if (effects.isDisposed() || mutationInProgress) return;
    final googleUser = AppIdentityService.googleUser;
    final kind = AppIdentityService.personKind;
    final previousIdentityCode = localCode;
    mutationInProgress = true;
    try {
      if (googleUser == null || kind == null) {
        if (!hasSelectedUser && previousIdentityCode == null) {
          effects.notify();
          return;
        }
        if (previousIdentityCode != null && !await effects.saveData()) return;
        effects.invalidateIdentityScopedOperations();
        effects.clearLoadedIdentityData();
        localCode = null;
        googleId = null;
        user = DiaryKind.g;
        hasSelectedUser = false;
        // 退出登录只清空内存数据、不走 _loadData，这里补一次刷新让小组件
        // 立刻回到空态，而不是留着上一个人的一天。
        await effects.refreshHomeWidget();
        effects.notify();
        return;
      }

      if (localCode == kind.code && hasSelectedUser) {
        googleId = googleUser.id;
        effects.notify();
        if (canSyncToGoogle) {
          final generation = googleSyncGeneration;
          unawaited(effects.pullGoogleCalendarForDate(
            effects.currentDate(),
            syncGeneration: generation,
          ));
        }
        return;
      }

      if (previousIdentityCode != null && !await effects.saveData()) return;
      effects.invalidateIdentityScopedOperations();
      effects.clearLoadedIdentityData();
      localCode = kind.code;
      googleId = googleUser.id;
      user = kind;
      hasSelectedUser = true;
      final prefs = await effects.store();
      await persistence.migrateLegacyDataToNamespace(prefs);
      await effects.loadData();
      AppIdentityService.notifyChanged();
      if (!effects.isDisposed()) effects.notify();
    } catch (e, stackTrace) {
      debugPrint('切换 Google 账号身份失败: $e');
      effects.reportError('切换 Google 账号身份失败', e, stackTrace);
    } finally {
      mutationInProgress = false;
      if (hasSelectedUser && !effects.isDisposed()) {
        effects.pullIdentityScopedRemoteData();
      }
    }
  }

  Future<void> loadScheduleUserFromStore() async {
    if (!usesMobileFlow) {
      // Windows 的日程身份历史上由 TimeProvider 单独读取。先加载共享身份
      // 服务，再把同一份手动身份注入进程内，保证同步中心使用相同 scope。
      await AppIdentityService.load();
      var manualKind = await AppUserIdentityStore.loadManualKind();
      if (manualKind == null) {
        // 旧版本的桌面端只把身份存在 SharedPreferences（schedule_user_kind）。
        // 升级后安全存储里还没有记录时回退读取，避免用户丢失已选身份。
        final prefs = await effects.store();
        final legacy = prefs.getString(scheduleUserKey);
        if (legacy != null && legacy.isNotEmpty) {
          manualKind = DiaryKindX.fromCode(legacy);
          unawaited(AppUserIdentityStore.saveManualKind(manualKind));
        }
      }
      if (effects.initializationFailed() || effects.isDisposed()) return;
      if (manualKind != null) {
        user = manualKind;
        hasSelectedUser = true;
      }
      AppIdentityService.adoptManualKind(manualKind);
      mode = AppIdentityMode.manual;
      scheduleUserLoadFinished = true;
      effects.notify();
      return;
    }
    await AppIdentityService.load();
    mode = AppIdentityService.mode;
    if (effects.initializationFailed() || effects.isDisposed()) return;
    final kind = AppIdentityService.personKind;
    final googleUser = AppIdentityService.googleUser;
    googleId = googleUser?.id;
    if (kind != null) {
      user = kind;
      localCode = kind.code;
      hasSelectedUser = true;
    } else {
      // 未选手动身份或 Google 账号无法映射时，保持未绑定，不能落到默认 g。
      user = DiaryKind.g;
      localCode = null;
      hasSelectedUser = false;
    }
    scheduleUserLoadFinished = true;
    AppIdentityService.notifyChanged();
  }

  Future<void> restoreGoogleInBackground() async {
    if (effects.isDisposed() ||
        !scheduleUserLoadFinished ||
        effects.initializationFailed() ||
        (usesMobileFlow && mode != AppIdentityMode.google) ||
        effects.overwriteJournalCleanupPending() ||
        !canSyncToGoogle) {
      return;
    }
    final generation = googleSyncGeneration;
    await GoogleCalendarService.restoreSignIn(background: true);
    if (effects.isDisposed() ||
        effects.initializationFailed() ||
        effects.overwriteJournalCleanupPending() ||
        generation != googleSyncGeneration ||
        !canSyncToGoogle) {
      return;
    }
    if (isGoogleSignedIn) {
      effects.notify();
      if (effects.isDisposed() ||
          effects.initializationFailed() ||
          generation != googleSyncGeneration) {
        return;
      }
      await effects.pullGoogleCalendarForCurrentDate();
    } else if (GoogleCalendarService.needsCalendarReconnect) {
      effects.notify();
    }
  }

  late final GoogleSettingsCoordinator googleSettings =
      GoogleSettingsCoordinator(owner: this);

  late final IdentityPersistenceCoordinator persistence =
      IdentityPersistenceCoordinator(owner: this);
}

/// 身份设置的持久化回滚与旧键迁移。
///
/// 只做「写到 LocalStore / 清回旧值 / 复制旧键到身份分片」这些 I/O，
/// 身份状态仍由 [ScheduleIdentityCoordinator] 持有。
class IdentityPersistenceCoordinator {
  IdentityPersistenceCoordinator({required this.owner});

  final ScheduleIdentityCoordinator owner;

  Future<void> restoreIdentityPersistence(
    LocalStore prefs, {
    required String? previousModeCode,
    required bool? previousSyncEnabled,
    required DiaryKind? previousManualKind,
    required String? previousScheduleUserCode,
  }) async {
    try {
      if (previousModeCode == null) {
        await prefs.remove(AppIdentityService.modeKey);
      } else {
        await prefs.setString(AppIdentityService.modeKey, previousModeCode);
      }
      if (previousSyncEnabled == null) {
        await prefs.remove(AppIdentityService.legacySyncKey);
      } else {
        await prefs.setBool(
          AppIdentityService.legacySyncKey,
          previousSyncEnabled,
        );
      }
      if (previousScheduleUserCode == null) {
        await prefs.remove(AppIdentityService.legacyScheduleUserKey);
      } else {
        await prefs.setString(
          AppIdentityService.legacyScheduleUserKey,
          previousScheduleUserCode,
        );
      }
      if (previousManualKind == null) {
        await AppUserIdentityStore.clearManualKind();
      } else {
        await AppUserIdentityStore.saveManualKind(previousManualKind);
        await prefs.setString(ScheduleIdentityCoordinator.scheduleUserKey, previousManualKind.code);
      }
      await AppIdentityService.load();
    } catch (e, stackTrace) {
      debugPrint('恢复身份设置失败: $e');
      owner.effects.reportError('恢复身份设置失败', e, stackTrace);
    }
  }

  Future<void> migrateLegacyDataToNamespace(LocalStore prefs) async {
    if (!owner.usesMobileFlow || owner.localCode == null) return;
    if (prefs.getBool(ScheduleIdentityCoordinator.legacyIdentityDataMigratedKey) == true) return;

    var hasLegacyData = false;
    for (final baseKey in ScheduleIdentityCoordinator.identityScopedPreferenceBases) {
      if (prefs.containsKey(baseKey)) {
        hasLegacyData = true;
        break;
      }
    }
    if (!hasLegacyData) return;

    var copiedAll = true;
    final kind = DiaryKindX.fromCode(owner.localCode!);
    for (final baseKey in ScheduleIdentityCoordinator.identityScopedPreferenceBases) {
      final sourceKey = baseKey;
      final targetKey = AppIdentityResolver.dataKey(kind, baseKey);
      if (!prefs.containsKey(sourceKey) || prefs.containsKey(targetKey)) {
        continue;
      }
      final value = prefs.get(sourceKey);
      final copied = switch (value) {
        String value => await prefs.setString(targetKey, value),
        List<String> value => await prefs.setStringList(targetKey, value),
        int value => await prefs.setInt(targetKey, value),
        bool value => await prefs.setBool(targetKey, value),
        _ => false,
      };
      if (!copied) copiedAll = false;
    }
    if (copiedAll) {
      await prefs.setBool(ScheduleIdentityCoordinator.legacyIdentityDataMigratedKey, true);
    }
  }
}


/// Google 日历同步开关的开启 / 关闭流程。
///
/// 只处理「开关 + 移动端 Google 身份启停」，登录态变化与后台恢复仍在
/// [ScheduleIdentityCoordinator]；状态通过 owner 读写，不复制。
class GoogleSettingsCoordinator {
  GoogleSettingsCoordinator({required this.owner});

  final ScheduleIdentityCoordinator owner;

  Future<bool> setGoogleCalendarSyncEnabled(bool enabled) async {
    if (owner.usesMobileFlow) {
      return enabled
          ? _enableMobileGoogleIdentity()
          : _disableMobileGoogleIdentity();
    }
    if (!owner.effects.allowScheduleMutation() || !owner.supportsGoogleSync) return false;
    if (owner.googleSyncEnabled == enabled) return true;
    owner.googleSyncEnabled = enabled;
    if (!enabled) {
      owner.googleSyncGeneration++;
      owner.effects.cancelGoogleDebounce();
      owner.effects.addStatus('Google 日历同步已关闭');
    }
    final prefs = await owner.effects.store();
    if (!owner.effects.isScheduleReady() ||
        owner.effects.overwriteJournalCleanupPending()) {
      return false;
    }
    if (!await prefs.setBool(AppIdentityService.legacySyncKey, enabled) ||
        !owner.effects.isScheduleReady() ||
        owner.effects.overwriteJournalCleanupPending()) {
      owner.googleSyncEnabled = !enabled;
      return false;
    }
    owner.effects.notify();
    if (enabled && !owner.effects.initializationFailed()) {
      unawaited(owner.restoreGoogleInBackground());
    }
    return true;
  }

  Future<bool> _enableMobileGoogleIdentity() async {
    if (!owner.effects.allowScheduleIdentityMutation() || !owner.supportsGoogleSync) {
      return false;
    }
    if (owner.mode == AppIdentityMode.google &&
        owner.canSyncToGoogle &&
        owner.hasSelectedUser &&
        GoogleCalendarService.isSignedIn) {
      return true;
    }

    owner.mutationInProgress = true;
    final prefs = await owner.effects.store();
    final previousModeCode = prefs.getString(AppIdentityService.modeKey);
    final previousSyncEnabled = prefs.getBool(AppIdentityService.legacySyncKey);
    final previousScheduleUserCode = prefs.getString(ScheduleIdentityCoordinator.scheduleUserKey);
    final previousManualKind = AppIdentityService.manualKind;
    final previousMode = owner.mode;
    final previousIdentityCode = owner.localCode;
    final previousGoogleIdentityId = owner.googleId;
    final previousScheduleUser = owner.user;
    final previousHasSelected = owner.hasSelectedUser;
    final previousGoogleSyncEnabled = owner.googleSyncEnabled;
    var persistenceChanged = false;
    var acceptedGoogleLogin = false;
    var committed = false;
    try {
      if (owner.localCode != null && !await owner.effects.saveData()) return false;

      final account = await GoogleCalendarService.login(requireKnownUser: true);
      if (account == null) return false;
      final googleUser = GoogleCalendarUser.fromAccount(account);
      final resolved = AppIdentityResolver.google(googleUser);
      if (resolved == null) {
        await GoogleCalendarService.logout(clearManualIdentity: false);
        owner.effects.addScheduleStatus('该 Google 账号未绑定到乖乖或晶晶');
        return false;
      }
      acceptedGoogleLogin = true;

      if (!await AppIdentityService.setMode(AppIdentityMode.google) ||
          !await prefs.setBool(AppIdentityService.legacySyncKey, true)) {
        persistenceChanged = true;
        throw StateError('无法保存 Google 身份设置');
      }
      persistenceChanged = true;

      owner.effects.invalidateIdentityScopedOperations();
      owner.effects.clearLoadedIdentityData();
      owner.mode = AppIdentityMode.google;
      owner.localCode = resolved.person.code;
      owner.googleId = googleUser.id;
      owner.user = resolved.person;
      owner.hasSelectedUser = true;
      await owner.persistence.migrateLegacyDataToNamespace(prefs);
      await owner.effects.loadData();
      committed = true;
      AppIdentityService.notifyChanged();
      if (!owner.effects.isDisposed()) owner.effects.notify();
      return true;
    } catch (e, stackTrace) {
      debugPrint('开启 Google 身份失败: $e');
      owner.effects.reportError('开启 Google 身份失败', e, stackTrace);
      return false;
    } finally {
      if (!committed && acceptedGoogleLogin && !owner.effects.isDisposed()) {
        await GoogleCalendarService.logout(clearManualIdentity: false);
      }
      if (!committed && persistenceChanged && !owner.effects.isDisposed()) {
        await owner.persistence.restoreIdentityPersistence(
          prefs,
          previousModeCode: previousModeCode,
          previousSyncEnabled: previousSyncEnabled,
          previousManualKind: previousManualKind,
          previousScheduleUserCode: previousScheduleUserCode,
        );
        owner.mode = previousMode;
        owner.localCode = previousIdentityCode;
        owner.googleId = previousGoogleIdentityId;
        owner.user = previousScheduleUser;
        owner.hasSelectedUser = previousHasSelected;
        owner.googleSyncEnabled = previousGoogleSyncEnabled;
        owner.effects.invalidateIdentityScopedOperations();
        owner.effects.clearLoadedIdentityData();
        await owner.effects.loadData();
        AppIdentityService.notifyChanged();
        if (!owner.effects.isDisposed()) owner.effects.notify();
      }
      owner.mutationInProgress = false;
      if (committed && !owner.effects.isDisposed()) {
        owner.effects.pullIdentityScopedRemoteData();
      }
    }
  }

  Future<bool> _disableMobileGoogleIdentity() async {
    if (!owner.effects.allowScheduleIdentityMutation() || !owner.supportsGoogleSync) {
      return false;
    }
    if (owner.mode == AppIdentityMode.manual && !owner.canSyncToGoogle) return true;

    owner.mutationInProgress = true;
    final prefs = await owner.effects.store();
    final previousModeCode = prefs.getString(AppIdentityService.modeKey);
    final previousSyncEnabled = prefs.getBool(AppIdentityService.legacySyncKey);
    final previousScheduleUserCode = prefs.getString(ScheduleIdentityCoordinator.scheduleUserKey);
    final previousManualKind = AppIdentityService.manualKind;
    final previousMode = owner.mode;
    final previousIdentityCode = owner.localCode;
    final previousGoogleIdentityId = owner.googleId;
    final previousScheduleUser = owner.user;
    final previousHasSelected = owner.hasSelectedUser;
    final previousGoogleSyncEnabled = owner.googleSyncEnabled;
    var persistenceChanged = false;
    var committed = false;
    try {
      if (owner.localCode != null && !await owner.effects.saveData()) return false;

      if (!await AppIdentityService.setMode(AppIdentityMode.manual) ||
          !await prefs.setBool(AppIdentityService.legacySyncKey, false)) {
        persistenceChanged = true;
        throw StateError('无法保存手动身份设置');
      }
      persistenceChanged = true;

      final manualKind = AppIdentityService.manualKind;
      owner.effects.invalidateIdentityScopedOperations();
      owner.effects.clearLoadedIdentityData();
      owner.mode = AppIdentityMode.manual;
      owner.localCode = manualKind?.code;
      owner.googleId = null;
      owner.user = manualKind ?? DiaryKind.g;
      owner.hasSelectedUser = manualKind != null;
      await owner.persistence.migrateLegacyDataToNamespace(prefs);
      await owner.effects.loadData();
      committed = true;
      AppIdentityService.notifyChanged();
      if (!owner.effects.isDisposed()) owner.effects.notify();
      return true;
    } catch (e, stackTrace) {
      debugPrint('关闭 Google 身份失败: $e');
      owner.effects.reportError('关闭 Google 身份失败', e, stackTrace);
      return false;
    } finally {
      if (!committed && persistenceChanged && !owner.effects.isDisposed()) {
        await owner.persistence.restoreIdentityPersistence(
          prefs,
          previousModeCode: previousModeCode,
          previousSyncEnabled: previousSyncEnabled,
          previousManualKind: previousManualKind,
          previousScheduleUserCode: previousScheduleUserCode,
        );
        owner.mode = previousMode;
        owner.localCode = previousIdentityCode;
        owner.googleId = previousGoogleIdentityId;
        owner.user = previousScheduleUser;
        owner.hasSelectedUser = previousHasSelected;
        owner.googleSyncEnabled = previousGoogleSyncEnabled;
        owner.effects.invalidateIdentityScopedOperations();
        owner.effects.clearLoadedIdentityData();
        await owner.effects.loadData();
        AppIdentityService.notifyChanged();
        if (!owner.effects.isDisposed()) owner.effects.notify();
      }
      owner.mutationInProgress = false;
      if (committed && !owner.effects.isDisposed()) {
        owner.effects.pullIdentityScopedRemoteData();
      }
    }
  }
}