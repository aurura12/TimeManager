part of 'time_provider.dart';

/// TimeProvider 的组合根。
///
/// 门面只负责对外 API 与持有状态；所有协调器、控制器、服务的构造顺序
/// 和端口接线集中在这里。新增或调整接线只动本文件，不再回到门面主文件。
void _assembleTimeProvider(TimeProvider self) {
  self._reporter = ScheduleSyncReporter(
    isAlive: () => !self._isDisposed,
    onChanged: self.notifyListeners,
  );
  self._pushQueue = SchedulePushQueue(
    effects: PushQueueEffects(
      isScheduleReady: () => self._isScheduleReady,
      overwriteJournalCleanupPending: () =>
          self._scheduleOverwriteJournalCleanupPending,
      overwriteInProgress: () => self._scheduleOverwriteInProgress,
      overwriteCleanupInProgress: () =>
          self._scheduleOverwriteCleanupInProgress,
      remoteViewTransitionInProgress: () =>
          self._remoteViewTransitionInProgress,
      remoteViewEnabled: () => self._remoteViewEnabled,
      hasSelectedScheduleUser: () => self._hasSelectedScheduleUser,
      currentDateKey: () => self._getDateKey(self._currentDate),
      scheduleUserCode: () => self._scheduleUser.code,
      pendingGiteeDates: () => self.pendingGiteeSyncDates,
      markGiteePending: self._pendingSyncState.markGitee,
      clearGiteePending: self._pendingSyncState.clearGitee,
      setSyncDirty: () => self._saveTracker.syncDirty = true,
      reportPending: self._reportSyncPending,
      notify: self.notifyListeners,
      saveData: () => unawaited(self._saveData()),
    ),
  );
  self._giteePush = GiteeSchedulePushCoordinator(
    queue: self._pushQueue,
    effects: GiteeSchedulePushEffects(
      isScheduleReady: () => self._isScheduleReady,
      initialLoadFinished: () => self._isInitialLoadFinished,
      scheduleUserLoadFinished: () => self._scheduleUserLoadFinished,
      initializationFailed: () => self._initializationFailed,
      isDisposed: () => self._isDisposed,
      identityMutationInProgress: () => self._scheduleIdentityMutationInProgress,
      overwriteJournalCleanupPending: () =>
          self._scheduleOverwriteJournalCleanupPending,
      overwriteInProgress: () => self._scheduleOverwriteInProgress,
      overwriteCleanupInProgress: () => self._scheduleOverwriteCleanupInProgress,
      remoteViewTransitionInProgress: () =>
          self._remoteViewTransitionInProgress,
      remoteViewEnabled: () => self._remoteViewEnabled,
      hasSelectedScheduleUser: () => self._hasSelectedScheduleUser,
      isAppForeground: () => self._isAppForeground,
      syncBlocked: () => self._isAnyScheduleSyncBlocked,
      canContinue: self._canContinueScheduleSync,
      currentDateKey: () => self._getDateKey(self._currentDate),
      scheduleUserCode: () => self._scheduleUser.code,
      pendingGiteeDates: () => self.pendingGiteeSyncDates,
      markGiteePending: self._pendingSyncState.markGitee,
      clearGiteePending: self._pendingSyncState.clearGitee,
      setSyncDirty: () => self._saveTracker.syncDirty = true,
      setBackgroundFlushOwed: (value) => self._autoRefresh.backgroundFlushOwed = value,
      reportPending: self._reportSyncPending,
      markSlotsDirty: self._markSlotsDirty,
      invalidateTargetDate: (dateKey) =>
          self._stats.invalidateTargetDate(dateKey),
      saveData: self._saveData,
      notify: self.notifyListeners,
      reportSyncBegin: self._reportSyncBegin,
      reportSyncResult: self._reportSyncResult,
      reportError: self._recordAppError,
      debounce: self._scheduleGiteeDebounce,
    ),
    days: self._days,
    reporter: self._reporter,
    dependencies: self._scheduleSyncDependencies,
    log: self._appLogService,
  );
  self._syncStateChecker = ScheduleSyncStateChecker(
    effects: SyncStateCheckEffects(
      initialLoadFinished: () => self._isInitialLoadFinished,
      scheduleUserLoadFinished: () => self._scheduleUserLoadFinished,
      initializationFailed: () => self._initializationFailed,
      initializationFailureMessage: () => self._initializationFailureMessage,
      isDisposed: () => self._isDisposed,
      remoteViewEnabled: () => self._remoteViewEnabled,
      hasSelectedScheduleUser: () => self._hasSelectedScheduleUser,
      hasScheduleModuleSyncInFlight: () => self.hasScheduleModuleSyncInFlight,
      scheduleUserCode: () => self._scheduleUser.code,
      notify: self.notifyListeners,
      canContinue: self._canContinueScheduleSync,
      pendingUploadCount: () => self._pendingScheduleUploadCount,
      pendingGiteeDates: () => self.pendingGiteeSyncDates,
      markSlotsDirty: self._markSlotsDirty,
      invalidateTargetDate: (dateKey) => self._stats.invalidateTargetDate(dateKey),
      markFeishuPending: self._markFeishuPendingAfterRemoteApply,
      setSyncDirty: () => self._saveTracker.syncDirty = true,
      isSyncDirty: () => self._saveTracker.syncDirty,
      saveData: self._saveData,
      reportError: self._recordAppError,
    ),
    days: self._days,
    push: self._giteePush,
    log: self._appLogService,
    dependencies: self._scheduleSyncDependencies,
  );
  self._bulkSync = ScheduleBulkCoordinator(
    effects: BulkSyncEffects(
      initialLoadFinished: () => self._isInitialLoadFinished,
      scheduleUserLoadFinished: () => self._scheduleUserLoadFinished,
      initializationFailed: () => self._initializationFailed,
      isDisposed: () => self._isDisposed,
      identityMutationInProgress: () => self._scheduleIdentityMutationInProgress,
      overwriteJournalCleanupPending: () => self._scheduleOverwriteJournalCleanupPending,
      remoteViewTransitionInProgress: () => self._remoteViewTransitionInProgress,
      remoteViewEnabled: () => self._remoteViewEnabled,
      hasSelectedScheduleUser: () => self._hasSelectedScheduleUser,
      overwriteInProgress: () => self._scheduleOverwriteInProgress,
      hasScheduleModuleSyncInFlight: () => self.hasScheduleModuleSyncInFlight,
      scheduleUserCode: () => self._scheduleUser.code,
      reportSyncBegin: self._reportSyncBegin,
      reportSyncResult: self._reportSyncResult,
      canContinue: self._canContinueScheduleSync,
      pendingGiteeDates: () => self.pendingGiteeSyncDates,
      saveData: self._saveData,
      pendingUploadCount: () => self._pendingScheduleUploadCount,
      notify: self.notifyListeners,
      reportError: self._recordAppError,
      normalizeDateKey: TimeProvider._normalizeDateKey,
      pullDay: (token, dateKey, {required userCode}) =>
          self._pullScheduleDayFromGitee(token, dateKey, userCode: userCode),
    ),
    days: self._days,
    push: self._giteePush,
    reporter: self._reporter,
    log: self._appLogService,
    dependencies: self._scheduleSyncDependencies,
  );
  self._googleImport = GoogleImportCoordinator(
    effects: GoogleCalendarImportEffects(
      addStatus: self._reporter.addStatus,
      currentDate: () => self._currentDate,
      dateKeyOf: self._getDateKey,
      googleCalendarSyncEnabled: () => self._googleSyncEnabled,
      googleSignedIn: () => self._isGoogleCalendarSignedIn,
      googleSyncGeneration: () => self._identity.googleSyncGeneration,
      identityMutationInProgress: () => self._scheduleIdentityMutationInProgress,
      initialLoadFinished: () => self._isInitialLoadFinished,
      initializationFailed: () => self._initializationFailed,
      invalidateTargetDate: (dateKey) =>
          self._stats.invalidateTargetDate(dateKey),
      isDisposed: () => self._isDisposed,
      markSlotsDirty: self._markSlotsDirty,
      notify: self.notifyListeners,
      overwriteCleanupInProgress: () => self._scheduleOverwriteCleanupInProgress,
      overwriteInProgress: () => self._scheduleOverwriteInProgress,
      overwriteJournalCleanupPending: () =>
          self._scheduleOverwriteJournalCleanupPending,
      pullGoogleDay: (date) =>
          (self._scheduleSyncDependencies.pullGoogleDay ??
                  GoogleCalendarService.fetchExternalEvents)(date),
      remoteViewEnabled: () => self._remoteViewEnabled,
      remoteViewTransitionInProgress: () =>
          self._remoteViewTransitionInProgress,
      saveData: self._saveData,
      scheduleReady: () => self._isScheduleReady,
      scheduleUserLoadFinished: () => self._scheduleUserLoadFinished,
      setCalendarDirty: () => self._saveTracker.calendarDirty = true,
    ),
    days: self._days,
    editor: self._editor,
    ignoredCalendarImports: self._ignoredCalendarImports,
  );
  self._googleSync = GoogleCalendarSyncCoordinator(
    effects: GoogleCalendarSyncEffects(
      isDisposed: () => self._isDisposed,
      initialLoadFinished: () => self._isInitialLoadFinished,
      scheduleUserLoadFinished: () => self._scheduleUserLoadFinished,
      initializationFailed: () => self._initializationFailed,
      scheduleReady: () => self._isScheduleReady,
      identityMutationInProgress: () => self._scheduleIdentityMutationInProgress,
      overwriteInProgress: () => self._scheduleOverwriteInProgress,
      overwriteCleanupInProgress: () => self._scheduleOverwriteCleanupInProgress,
      overwriteJournalCleanupPending: () =>
          self._scheduleOverwriteJournalCleanupPending,
      remoteViewTransitionInProgress: () =>
          self._remoteViewTransitionInProgress,
      remoteViewEnabled: () => self._remoteViewEnabled,
      googleCalendarSyncEnabled: () => self._googleSyncEnabled,
      googleSignedIn: () => self._isGoogleCalendarSignedIn,
      googleSyncGeneration: () => self._identity.googleSyncGeneration,
      currentDate: () => self._currentDate,
      dateKeyOf: self._getDateKey,
      pendingGoogleDates: () => self.pendingGoogleSyncDates,
      markGooglePending: self._pendingSyncState.markGoogle,
      clearGooglePending: self._pendingSyncState.clearGoogle,
      setSyncDirty: () => self._saveTracker.syncDirty = true,
      notify: self.notifyListeners,
      addStatus: self._reporter.addStatus,
      addScheduleStatus: self._reporter.addScheduleStatus,
      reportSyncBegin: self._reportSyncBegin,
      reportSyncResult: self._reportSyncResult,
      reportDisabled: () => self._statusCoordinator?.reportDisabled(
        SyncModule.googleCalendar,
        'Google 日历同步已关闭',
      ),
      reportError: self._recordAppError,
      saveData: self._saveData,
      pushGoogleDay: (slots, date) =>
          (self._scheduleSyncDependencies.pushGoogleDay ??
                  GoogleCalendarService.syncSlotsToGoogle)(slots, date),
    ),
    imports: self._googleImport,
    days: self._days,
    debounce: self._googleCalendarDebounce,
  );
  self._identity = ScheduleIdentityCoordinator(
    effects: ScheduleIdentityEffects(
      isDisposed: () => self._isDisposed,
      isInitialLoadFinished: () => self._isInitialLoadFinished,
      isScheduleReady: () => self._isScheduleReady,
      isScheduleIdentityReady: () => self._isScheduleIdentityReady,
      initializationFailed: () => self._initializationFailed,
      markInitializationFailed: self._markInitializationFailed,
      allowScheduleMutation: self._allowScheduleMutation,
      allowScheduleIdentityMutation: self._allowScheduleIdentityMutation,
      isDesktopPlatform: () => isDesktopPlatform,
      hasPendingDesktopScheduleSync: () =>
          self._scheduleGiteeTimer != null ||
          self._pendingScheduleGiteeDateKeys.isNotEmpty,
      clearPendingDesktopScheduleSync: () {
        self._scheduleGiteeTimer?.cancel();
        self._scheduleGiteeTimer = null;
        self._pendingScheduleGiteeDateKeys.clear();
        self._scheduleGiteeDateRevisions.clear();
        self._schedulePullRevision++;
      },
      hasPendingSaveWork: () => self._saveCoordinator.hasPendingWork,
      overwriteInProgress: () => self._scheduleOverwriteInProgress,
      overwriteCleanupInProgress: () => self._scheduleOverwriteCleanupInProgress,
      overwriteJournalCleanupPending: () =>
          self._scheduleOverwriteJournalCleanupPending,
      currentDate: () => self._currentDate,
      store: self._store,
      saveData: self._saveData,
      loadData: self._loadData,
      syncAllSchedulesBeforeSwitch: () async {
        await self.syncAllSchedulesToGitee();
      },
      invalidateIdentityScopedOperations:
          self._invalidateIdentityScopedOperations,
      clearLoadedIdentityData: self._clearLoadedIdentityData,
      pullIdentityScopedRemoteData: self._pullIdentityScopedRemoteData,
      clearRemoteViewCache: self._clearRemoteViewCache,
      pullOwnScheduleOnDateChange: self._pullOwnScheduleOnDateChange,
      ensureAutoRefreshTimer: self._ensureScheduleAutoRefreshTimer,
      stopAutoRefreshTimer: self._stopScheduleAutoRefreshTimer,
      refreshHomeWidget: self._refreshHomeWidget,
      cancelGoogleDebounce: () {
        self._googleSync.cancelDebounce();
      },
      notify: self.notifyListeners,
      reportError: self._recordAppError,
      addStatus: self._reporter.addStatus,
      addScheduleStatus: self._reporter.addScheduleStatus,
      pullGoogleCalendarForDate: (date, {syncGeneration}) =>
          self.pullGoogleCalendarForDate(date, syncGeneration: syncGeneration),
      pullGoogleCalendarForCurrentDate: self.pullGoogleCalendarForCurrentDate,
    ),
    identityModePlatformOverride: self._identityModePlatformOverride,
    googleCalendarSyncPlatformOverride: self._googleCalendarSyncPlatformOverride,
    googleCalendarSignedInOverride: self._googleCalendarSignedInOverride,
  );
  self._syncCoordinator = ScheduleSyncCoordinator(
    ScheduleSyncEffects(
      initialLoadFinished: () => self._isInitialLoadFinished,
      scheduleUserLoadFinished: () => self._scheduleUserLoadFinished,
      initializationFailed: () => self._initializationFailed,
      initializationFailureMessage: () => self._initializationFailureMessage,
      isDisposed: () => self._isDisposed,
      identityMutationInProgress: () => self._scheduleIdentityMutationInProgress,
      remoteViewTransitionInProgress: () =>
          self._remoteViewTransitionInProgress,
      remoteViewEnabled: () => self._remoteViewEnabled,
      hasScheduleSyncInFlight: () => self.hasScheduleSyncInFlight,
      overwriteJournalCleanupPending: () =>
          self._scheduleOverwriteJournalCleanupPending,
      hasSelectedScheduleUser: () => self._hasSelectedScheduleUser,
      googleCalendarSyncEnabled: () => self._googleSyncEnabled,
      googleSignedIn: () => self._isGoogleCalendarSignedIn,
      isDesktop: () => isDesktopPlatform,
      currentDateKey: () => self._getDateKey(self._currentDate),
      scheduleUserCode: () => self._scheduleUser.code,
      pendingGoogleDates: () => self.pendingGoogleSyncDates,
      giteeDatesForSync: (currentKey) => PendingSyncState.orderDates(
        {...self.pendingGiteeSyncDates, currentKey},
        priorityDate: currentKey,
      ),
      hasPendingCategories: () => self.hasPendingCategoriesGiteeUpload,
      hasPendingTargets: () => self.hasPendingTargetsGiteeUpload,
      appForeground: () => self._isAppForeground,
      setAppForeground: (value) => self._isAppForeground = value,
      backgroundFlushOwed: () => self._autoRefresh.backgroundFlushOwed,
      setBackgroundFlushOwed: (value) => self._autoRefresh.backgroundFlushOwed = value,
      autoRefreshInFlight: () => self._scheduleAutoRefreshInFlight,
      stopAutoRefreshTimer: self._stopScheduleAutoRefreshTimer,
      ensureAutoRefreshTimer: self._ensureScheduleAutoRefreshTimer,
      advanceToTodayIfNeeded: () => self._advanceToTodayIfNeeded(),
      refreshHomeWidget: self._refreshHomeWidget,
      refreshSchedulesFromRemote: () async {
        await self.refreshSchedulesFromRemoteInBackground();
      },
      pullCategories: ({force = false}) async {
        await self.pullCategoriesFromGitee(force: force);
      },
      requeueFeishuRetries: () => self._feishu.requeueRetriesAndFlush(),
      saveData: self._saveData,
      flushPendingGitee: self._flushPendingScheduleGiteeSync,
      cancelScheduleGiteeTimer: () {
        self._scheduleGiteeTimer?.cancel();
        self._scheduleGiteeTimer = null;
      },
      cancelCategoriesGiteeTimer: () {
        self._categoriesGiteeTimer?.cancel();
        self._categoriesGiteeTimer = null;
      },
      cancelTargetsGiteeTimer: () {
        self._targetsGiteeTimer?.cancel();
        self._targetsGiteeTimer = null;
      },
      cancelGoogleDebounce: () {
        self._googleSync.cancelDebounce();
      },
      syncAllSchedules: self.syncAllSchedulesToGitee,
      syncCategories: self._syncCategoriesToGitee,
      pullCategoriesResult: self._pullCategoriesFromGiteeResult,
      syncTargets: self._syncTargetsToGitee,
      pullTargets: self._pullTargetsFromGitee,
      syncScheduleDay: ({dateKey}) => self.syncScheduleToGitee(dateKey: dateKey),
      syncAllPendingGoogle: self.synchronizeAllPendingCalendars,
      syncGoogle: self._googleSync.synchronizeCalendar,
      addCenterOwned: self._centerOwnedReportingModules.add,
      removeCenterOwned: self._centerOwnedReportingModules.remove,
      addStatus: self._reporter.addStatus,
      setTargetsPending: () => self._targetsGiteePending = true,
      setTargetsUserCode: (code) => self._targetsUserCode = code,
      reportError: self._recordAppError,
    ),
  );
  self._categoryHistoryLookup = ScheduleCategoryHistoryLookup(
    days: self._days,
    targets: self._targetState,
    templates: self._templateState,
  );
  self._categoryReferences = CategoryReferenceService(
    days: self._days,
    editor: self._editor,
    categories: self._categoryState,
    targets: self._targetState,
    templates: self._templateState,
    deletedRelations: self._deletedRelations,
    effects: CategoryReferenceEffects(
      markSlotsDirty: self._markSlotsDirty,
      markAllSlotsDirty: self._markAllSlotsDirty,
      invalidateTargetDate: (dateKey) =>
          self._stats.invalidateTargetDate(dateKey),
      invalidateTargetStats: self._invalidateTargetStats,
      markCategoriesChanged: self._markCategoriesChanged,
      markTargetsPending: self._markTargetsGiteePending,
      markPendingSync: self._markPendingSync,
      invalidateCategoryCaches: self._invalidateLabelCategoryIdCache,
      labelToCategoryIdMap: self._labelToCategoryIdMap,
      save: () => unawaited(self._saveData()),
    ),
  );
  self._effects = ScheduleDomainEffects(
    isAlive: () => !self._isDisposed,
    isInitialLoadFinished: () => self._isInitialLoadFinished,
    allowMutation: self._allowScheduleMutation,
    mutationBlockedMessage: self._scheduleMutationBlockedMessage,
    markCategoriesChanged: self._markCategoriesChanged,
    markCategoriesPending: self._markCategoriesGiteePending,
    propagateCategoryRename: self._categoryReferences.propagateLabelRenames,
    removeTargetsForCategory: self._categoryReferences.removeTargetsForCategory,
    restoreTargetsForCategory: self._categoryReferences.restoreTargetsForCategory,
    applySubCategoryMoveReferences:
        self._categoryReferences.applySubCategoryMoveReferences,
    markAllSlotsDirty: self._markAllSlotsDirty,
    invalidateTargetStats: self._invalidateTargetStats,
    markTemplatesChanged: self._markTemplatesChanged,
    currentDate: () => self._currentDate,
    currentSlots: () => self._edit.slots,
    applySlotEntries: self._applySlotEntries,
    markTargetsPending: self._markTargetsGiteePending,
    saveNow: self._saveData,
    reportError: self._recordAppError,
    findCategoryById: (id) => self._category.findCategoryById(id),
    effectiveDeletedRelations: () => self._category.effectiveDeletedRelations(),
    isDeletedEventName: (eventName) =>
        self._category.isDeletedEventName(eventName),
    slotMatchesTarget: self.slotMatchesTarget,
    recordedSlotCategoryIds: self._categoryHistoryLookup.recordedSlotCategoryIds,
    hasAmbiguousSlotHistory:
        self._categoryHistoryLookup.hasAmbiguousSlotHistory,
    hasCategoryLabelHistory:
        self._categoryHistoryLookup.hasCategoryLabelHistory,
    slotsOnDateKey: (dateKey) => self._days[dateKey],
    scheduleSave: () => self._saveData(),
  );
  self._category = CategoryController(state: self._domain, effects: self._effects);
  self._targetSync = TargetSyncCoordinator(
    effects: TargetSyncEffects(
      isScheduleReady: () => self._isScheduleReady,
      isScheduleIdentityReady: () => self._isScheduleIdentityReady,
      isDisposed: () => self._isDisposed,
      scheduleUserLoadFinished: () => self._scheduleUserLoadFinished,
      identityMutationInProgress: () =>
          self._scheduleIdentityMutationInProgress,
      overwriteJournalCleanupPending: () =>
          self._scheduleOverwriteJournalCleanupPending,
      overwriteInProgress: () => self._scheduleOverwriteInProgress,
      overwriteCleanupInProgress: () =>
          self._scheduleOverwriteCleanupInProgress,
      remoteViewEnabled: () => self._remoteViewEnabled,
      remoteViewTransitionInProgress: () =>
          self._remoteViewTransitionInProgress,
      hasSelectedScheduleUser: () => self._hasSelectedScheduleUser,
      currentUserCode: () => self._scheduleUser.code,
      scheduleSyncScope: () => self._scheduleSyncScope,
      statusPendingCount: (module) =>
          self._statusCoordinator?.stateFor(module).pendingUploadCount ?? 0,
      reportSyncPending: self._reportSyncPending,
      reportSyncBegin: self._reportSyncBegin,
      reportSyncResult: self._reportSyncResult,
      reportError: self._recordAppError,
      saveData: () => unawaited(self._saveData()),
      notify: self.notifyListeners,
      invalidateTargetStats: self._invalidateTargetStats,
      markTargetsDirty: () => self._targetState.dirty = true,
    ),
    targets: self._targetState,
    targetDependencies: self._targetSyncDependencies,
    debounce: self._scheduleGiteeDebounce,
    log: self._appLogService,
  );
  self._categorySync = CategorySyncCoordinator(
    effects: CategorySyncEffects(
      isScheduleReady: () => self._isScheduleReady,
      isScheduleIdentityReady: () => self._isScheduleIdentityReady,
      identityMutationInProgress: () =>
          self._scheduleIdentityMutationInProgress,
      overwriteJournalCleanupPending: () =>
          self._scheduleOverwriteJournalCleanupPending,
      overwriteCleanupInProgress: () =>
          self._scheduleOverwriteCleanupInProgress,
      remoteViewEnabled: () => self._remoteViewEnabled,
      remoteViewTransitionInProgress: () =>
          self._remoteViewTransitionInProgress,
      hasSelectedScheduleUser: () => self._hasSelectedScheduleUser,
      currentUserCode: () => self._scheduleUser.code,
      scheduleSyncScope: () => self._scheduleSyncScope,
      statusPendingCount: (module) =>
          self._statusCoordinator?.stateFor(module).pendingUploadCount ?? 0,
      reportSyncPending: self._reportSyncPending,
      reportSyncBegin: self._reportSyncBegin,
      reportSyncResult: self._reportSyncResult,
      addScheduleStatus: self._reporter.addScheduleStatus,
      reportError: self._recordAppError,
      saveData: () => unawaited(self._saveData()),
      notify: self.notifyListeners,
      invalidateCategoryCaches: self._invalidateLabelCategoryIdCache,
      ensureTempCategory: ({required nowMs}) =>
          self._categoryState.ensureTempCategory(nowMs: nowMs),
      partitionArchivedLast: self._partitionArchivedLast,
      markCategoriesChanged: self._markCategoriesChanged,
    ),
    categories: self._categoryState,
    categoryController: self._category,
    categoryReferences: self._categoryReferences,
    categoryDependencies: self._categorySyncDependencies,
    categoryPullCooldown: self._categoryPullCooldown,
    log: self._appLogService,
  );
  self._template = TemplateController(state: self._domain, effects: self._effects);
  self._target = TargetController(state: self._domain, effects: self._effects);
  self._stats = StatisticsController(
    schedule: ScheduleDayStoreReadView(self._days),
    categories: () => self._categories,
    effects: self._effects,
  );
  // 过渡期：任何域变化仍要让旧的 TimeProvider 监听者重建。
  self._editEffects = ScheduleEditEffects(
    isInitialLoadFinished: () => self._isInitialLoadFinished,
    isScheduleReady: () => self._isScheduleReady,
    currentDate: () => self._currentDate,
    allowMutation: self._allowScheduleMutation,
    mutationBlockedMessage: self._scheduleMutationBlockedMessage,
    isRemoteViewEnabled: () => self._remoteViewEnabled,
    reportScheduleStatus: self._reporter.addScheduleStatus,
    notify: self.notifyListeners,
    markSlotsDirty: self._markSlotsDirty,
    invalidateTargetDate: (dateKey) => self._stats.invalidateTargetDate(dateKey),
    markPendingSync: self._markPendingSync,
    scheduleDataSave: self._scheduleDataSave,
    scheduleCalendarSync: self._scheduleCalendarSync,
    categories: () => self._categories,
    voiceFallbackColor: () => AppSemanticColors.neutral,
    dismissCalendarImport: (index, {date}) =>
        self._dismissCalendarImportAt(index, date: date),
    isGoogleCalendarSyncEnabled: () => self._googleSyncEnabled,
    pullGoogleCalendarForCurrentDate: self.pullGoogleCalendarForCurrentDate,
    resolveCategoryIdForLabel: self._category.resolveCategoryIdForLabel,
  );
  self._edit = ScheduleEditController(state: self._domain, effects: self._editEffects);
  self._category.addListener(self.notifyListeners);
  self._template.addListener(self.notifyListeners);
  self._target.addListener(self.notifyListeners);
  self._overwriteJournal = ScheduleOverwriteTransaction(
    openStore: self._store,
    journalKey: TimeProvider._scheduleOverwriteJournalKey,
    isAlive: () => !self._isDisposed,
    hasInitializationFailed: () => self._initializationFailed,
    onSnapshotWrite: self._scheduleSnapshotWriteObserver,
    onJournalPhase: self._scheduleSnapshotJournalPhaseObserver,
    onAmbiguousState: self._markInitializationFailed,
    onError: self._recordAppError,
    onStatus: self._reporter.addScheduleStatus,
    removeJournalOverride: self._scheduleSnapshotJournalRemoveOverride,
  );
  self._saveCoordinator = ScheduleSaveCoordinator(
    debounce: self._localSaveDebounce,
    isReady: () => self._isScheduleReady,
    isPersistenceBlocked: () => self._isSchedulePersistenceBlocked,
    isAppForeground: () => self._isAppForeground,
    isOverwriteInProgress: () => self._scheduleOverwriteInProgress,
    isDisposed: () => self._isDisposed,
    canContinueRemoteView: self._canContinueRemoteViewPersistence,
    prepareOverwrite: self._overwriteJournal.prepare,
    shouldReportFailure: self._shouldReportLocalSaveFailure,
    onFailureStateChanged: self.notifyListeners,
    onError: (error, stackTrace) =>
        self._recordAppError('本地数据保存失败', error, stackTrace),
    saveDataOverride: self._saveDataOverride,
  );
  self._persistence = SchedulePersistenceService(
    effects: SchedulePersistenceEffects(
      isDisposed: () => self._isDisposed,
      isScheduleReady: () => self._isScheduleReady,
      isPersistenceBlocked: () => self._isSchedulePersistenceBlocked,
      initializationFailed: () => self._initializationFailed,
      overwriteInProgress: () => self._scheduleOverwriteInProgress,
      canContinueRemoteViewPersistence: self._canContinueRemoteViewPersistence,
      isDesktop: () => isDesktopPlatform,
      nowMs: () => DateTime.now().millisecondsSinceEpoch,
      dataKey: self._identityDataKey,
      usesMobileIdentityFlow: () => self._usesMobileIdentityFlow,
      isGoogleIdentityMode: () => self._identityMode == AppIdentityMode.google,
      supportsGoogleCalendarSync: () => self._supportsGoogleCalendarSync,
      scheduleUserKey: () => self._scheduleUserKey,
      store: self._store,
      reportError: self._recordAppError,
      logInfo: (message, {source = 'App'}) =>
          self._appLogService.info(message, source: source),
      invalidateStatisticsCache: self._invalidateStatisticsCache,
      invalidateCategoryCaches: self._invalidateLabelCategoryIdCache,
      markSlotsDirty: self._markSlotsDirty,
      markCategoriesChanged: self._markCategoriesChanged,
      markTargetsDirty: () => self._targetState.dirty = true,
      setGoogleCalendarSyncEnabled: (enabled) =>
          self._googleCalendarSyncEnabled = enabled,
      setScheduleUser: (kind) => self._scheduleUser = kind,
      refreshHomeWidget: self._refreshHomeWidget,
      onScheduleCommitted: () => self._onScheduleCommitted?.call(),
      clearLoadedIdentityData: self._clearLoadedIdentityData,
      removeDeletedRelationsForLiveLabels: () =>
          self._category.removeDeletedRelationsForLiveLabels(),
    ),
    categories: self._categoryState,
    targets: self._targetState,
    days: self._days,
    templates: self._templateState,
    deletedRelations: self._deletedRelations,
    ignoredCalendarImports: self._ignoredCalendarImports,
    pendingSync: self._pendingSyncState,
    pendingGiteeOwners: self._pendingGiteeOwnerByDate,
    tracker: self._saveTracker,
    saveCoordinator: self._saveCoordinator,
    journal: self._overwriteJournal,
    references: self._categoryReferences,
  );
  self._backup = ScheduleBackupService(
    days: self._days,
    categories: self._categoryState,
    targets: self._targetState,
    templates: self._templateState,
    deletedRelations: self._deletedRelations,
    ignoredCalendarImports: self._ignoredCalendarImports,
    pending: self._pendingSyncState,
    pendingGiteeOwners: self._pendingGiteeOwnerByDate,
    callbacks: ScheduleBackupCallbacks(
      parse: (json) => BackupParser.parse(
        json,
        desktop: isDesktopPlatform,
        nowMs: DateTime.now().millisecondsSinceEpoch,
        fallbackColor: AppSemanticColors.neutral,
      ),
      partitionArchivedLast: self._partitionArchivedLast,
      invalidateCategoryCaches: self._invalidateLabelCategoryIdCache,
      migrateCategoryIds: () =>
          self._categoryReferences.migrateCategoryIds(persist: false),
      markCategoriesChanged: self._markCategoriesChanged,
      markCategoriesPending: self._markCategoriesGiteePending,
      markTargetsDirty: () => self._targetState.dirty = true,
      markAllSlotsDirty: self._markAllSlotsDirty,
      markTemplatesChanged: self._markTemplatesChanged,
      markCalendarDirty: () => self._saveTracker.calendarDirty = true,
      markSyncDirty: () => self._saveTracker.syncDirty = true,
      invalidateTargetStats: self._invalidateTargetStats,
      clearSlotHistory: self._editor.clearHistory,
      save: self._saveData,
      notify: self.notifyListeners,
      isDisposed: () => self._isDisposed,
      waitForInitialLoad: () => self._initialLoadCompleter.future,
      isMutationAllowed: self._allowScheduleMutation,
      hasInitializationFailed: () => self._initializationFailed,
      mutationBlockedMessage: self._scheduleMutationBlockedMessage,
      hasPendingSaveWork: () => self._saveCoordinator.hasPendingWork,
      captureSnapshot: () async => _BackupImportSnapshot.capture(self),
      restoreSnapshot: (snapshot) =>
          (snapshot as _BackupImportSnapshot).restore(self),
    ),
  );
  self._giteeOverwrite = GiteeScheduleOverwriteCoordinator(
    effects: GiteeScheduleOverwriteEffects(
      isDisposed: () => self._isDisposed,
      initialLoadFinished: () => self._isInitialLoadFinished,
      scheduleUserLoadFinished: () => self._scheduleUserLoadFinished,
      initializationFailed: () => self._initializationFailed,
      initializationFailureMessage: () => self._initializationFailureMessage,
      overwriteJournalCleanupPending: () =>
          self._scheduleOverwriteJournalCleanupPending,
      remoteViewEnabled: () => self._remoteViewEnabled,
      remoteViewTransitionInProgress: () =>
          self._remoteViewTransitionInProgress,
      hasSelectedScheduleUser: () => self._hasSelectedScheduleUser,
      identityMutationInProgress: () => self._scheduleIdentityMutationInProgress,
      isScheduleIdentityReady: () => self._isScheduleIdentityReady,
      scheduleGiteeSyncing: () => self._scheduleGiteeSyncing,
      scheduleSyncChecking: () => self._scheduleSyncChecking,
      allScheduleSyncing: () => self._allScheduleSyncing,
      allSchedulePulling: () => self._allSchedulePulling,
      googleSyncing: () => self._isSyncing,
      googlePullsInProgress: () => self._googleCalendarPullsInProgress,
      scheduleUserCode: () => self._scheduleUser.code,
      currentDateKey: (date) => self._getDateKey(date ?? self._currentDate),
      canContinueRemoteView: (userCode, {allowRemoteViewTransition = false}) =>
          self._canContinueScheduleSync(
        userCode,
        allowRemoteViewTransition: allowRemoteViewTransition,
      ),
      markSlotsDirty: self._markSlotsDirty,
      markAllSlotsDirty: self._markAllSlotsDirty,
      invalidateTargetDate: (dateKey) =>
          self._stats.invalidateTargetDate(dateKey),
      markFeishuPending: self._markFeishuPendingAfterRemoteApply,
      storeRemoteViewCache: self._storeRemoteViewCacheEntry,
      slotsRevision: () => self._saveTracker.slotsRevision,
      setSlotsRevision: (value) => self._saveTracker.slotsRevision = value,
      setOverwriteCleanupInProgress: (value) =>
          self._scheduleOverwriteCleanupInProgress = value,
      incrementGoogleSyncGeneration: () => self._identity.bumpGoogleSyncGeneration(),
      cancelGiteeTimer: () {
        self._scheduleGiteeTimer?.cancel();
        self._scheduleGiteeTimer = null;
      },
      cancelGoogleDebounce: () {
        self._googleSync.cancelDebounce();
      },
      saveWithSnapshot: (
        dailySlots,
        giteePendingDates,
        googlePendingDates,
        isStillValid,
      ) =>
          self._saveData(
        snapshot: ScheduleSaveSnapshot(
          dailySlots: dailySlots,
          giteePendingDates: giteePendingDates,
          googlePendingDates: googlePendingDates,
          isStillValid: isStillValid,
        ),
      ),
      saveData: self._saveData,
      cancelSaveDebounce: self._saveCoordinator.cancelDebounce,
      markSaveDeferred: self._saveCoordinator.markDeferred,
      consumeSaveDeferred: self._saveCoordinator.consumeDeferred,
      clearPendingState: () {
        self._editor.clearHistory();
        self._pendingSyncState.replace();
        self._pendingGiteeOwnerByDate.clear();
        self._pendingScheduleGiteeDateKeys.clear();
        self._scheduleGiteeDateRevisions.clear();
        self._saveTracker.allSlotsDirty = false;
        self._saveTracker.slotDates.clear();
        self._saveTracker.syncDirty = false;
      },
      clearStatsCache: () {
        self._stats.invalidateTargetStats();
        self._invalidateStatisticsCache();
      },
      journalPhaseObserver: self._scheduleSnapshotJournalPhaseObserver,
      reportError: self._recordAppError,
      notify: self.notifyListeners,
    ),
    days: self._days,
    reporter: self._reporter,
    log: self._appLogService,
    dependencies: self._scheduleSyncDependencies,
    journal: self._overwriteJournal,
  );
  self._remoteViewCache = RemoteViewCache(
    effects: RemoteViewCacheEffects(
      hasSelectedScheduleUser: () => self._hasSelectedScheduleUser,
      scheduleUserCode: () => self._scheduleUser.code,
    ),
    days: self._days,
    editor: self._editor,
    cacheMaxDays: self._remoteViewCacheMaxDays,
  );
  self._remoteViewToggle = RemoteViewToggleCoordinator(
    effects: RemoteViewToggleEffects(
      isDisposed: () => self._isDisposed,
      isScheduleIdentityReady: () => self._isScheduleIdentityReady,
      initializationFailed: () => self._initializationFailed,
      hasSelectedScheduleUser: () => self._hasSelectedScheduleUser,
      scheduleUserCode: () => self._scheduleUser.code,
      currentDate: () => self._currentDate,
      desktopView: () => self._usesDesktopScheduleView,
      dateKeyOf: self._getDateKey,
      hasScheduleSyncInFlight: () => self.hasScheduleSyncInFlight,
      overwriteInProgress: () => self._scheduleOverwriteInProgress,
      overwriteCleanupInProgress: () => self._scheduleOverwriteCleanupInProgress,
      overwriteJournalCleanupPending: () =>
          self._scheduleOverwriteJournalCleanupPending,
      identityMutationInProgress: () => self._scheduleIdentityMutationInProgress,
      addScheduleStatus: self._reporter.addScheduleStatus,
      notify: self.notifyListeners,
      markAllSlotsDirty: self._markAllSlotsDirty,
      setAllSlotsDirty: (value) => self._saveTracker.allSlotsDirty = value,
      invalidateStatisticsCache: self._invalidateStatisticsCache,
      saveForTransition: self._saveDataForRemoteViewTransition,
      bumpPullRevision: () => ++self._schedulePullRevision,
      cancelScheduleGiteeTimer: () {
        self._scheduleGiteeTimer?.cancel();
        self._scheduleGiteeTimer = null;
      },
      cancelGoogleDebounce: () {
        self._googleSync.cancelDebounce();
      },
      pullScheduleFromGitee: ({
        userCode,
        date,
        requestRevision,
        allowRemoteViewTransition = false,
        showProgress = true,
      }) =>
          self.pullScheduleFromGitee(
        userCode: userCode,
        date: date,
        requestRevision: requestRevision,
        allowRemoteViewTransition: allowRemoteViewTransition,
        showProgress: showProgress,
      ),
    ),
    days: self._days,
    editor: self._editor,
    cache: self._remoteViewCache,
  );
  self._dayBoundary = DayBoundaryCoordinator(
    effects: DayBoundaryEffects(
      isDisposed: () => self._isDisposed,
      initializationFailed: () => self._initializationFailed,
      initialLoadFinished: () => self._isInitialLoadFinished,
      scheduleUserLoadFinished: () => self._scheduleUserLoadFinished,
      allowScheduleNavigation: self._allowScheduleNavigation,
      hasSelectedScheduleUser: () => self._hasSelectedScheduleUser,
      currentDate: () => self._currentDate,
      dateKeyOf: self._getDateKey,
      goToDate: self._goToDate,
      onScheduleCommitted: () => self._onScheduleCommitted?.call(),
      bumpPullRevision: () => ++self._schedulePullRevision,
      remoteViewEnabled: () => self._remoteViewEnabled,
      pullRemoteViewSchedules:
          ({required requestRevision, required showProgress}) =>
              self._pullRemoteViewSchedules(
        requestRevision: requestRevision,
        showProgress: showProgress,
      ),
      scheduleDatesForView: scheduleDatesForView,
      usesDesktopScheduleView: () => self._usesDesktopScheduleView,
      pullScheduleDate: (date,
              {required requestRevision, required showProgress}) =>
          self.pullScheduleFromGitee(
        date: date,
        requestRevision: requestRevision,
        showProgress: showProgress,
      ),
    ),
  );
  self._autoRefresh = AutoRefreshCoordinator(
    effects: AutoRefreshEffects(
      isDisposed: () => self._isDisposed,
      initializationFailed: () => self._initializationFailed,
      initialLoadFinished: () => self._isInitialLoadFinished,
      scheduleUserLoadFinished: () => self._scheduleUserLoadFinished,
      isAppForeground: () => self._isAppForeground,
      remoteViewEnabled: () => self._remoteViewEnabled,
      remoteViewTransitionInProgress: () =>
          self._remoteViewTransitionInProgress,
      hasSelectedScheduleUser: () => self._hasSelectedScheduleUser,
      currentUserCode: () => self._scheduleUser.code,
      overwriteInProgress: () => self._scheduleOverwriteInProgress,
      overwriteCleanupInProgress: () =>
          self._scheduleOverwriteCleanupInProgress,
      overwriteJournalCleanupPending: () =>
          self._scheduleOverwriteJournalCleanupPending,
      identityMutationInProgress: () =>
          self._scheduleIdentityMutationInProgress,
      hasScheduleSyncInFlight: () => self.hasScheduleSyncInFlight,
      isAnyScheduleSyncBlocked: () => self._isAnyScheduleSyncBlocked,
      canContinueScheduleSync: self._canContinueScheduleSync,
      currentDate: () => self._currentDate,
      dateKeyOf: self._getDateKey,
      normalizeDateKey: TimeProvider._normalizeDateKey,
      scheduleDatesForView: scheduleDatesForView,
      usesDesktopScheduleView: () => self._usesDesktopScheduleView,
      syncChecking: () => self._scheduleSyncChecking,
      setSyncChecking: (value) => self._scheduleSyncChecking = value,
      bumpPullRevision: () => ++self._schedulePullRevision,
      pendingGiteeDates: () => self.pendingGiteeSyncDates,
      pendingGiteeOwners: () => self._pendingGiteeOwnerByDate,
      pendingGiteeKeys: () => self._pendingScheduleGiteeDateKeys,
      markScheduleGiteePendingWithoutScheduling:
          self._markScheduleGiteePendingWithoutScheduling,
      flushPendingGiteeSync: self._flushPendingScheduleGiteeSync,
      pullDay: (token, dateKey, {required userCode}) =>
          self._pullScheduleDayFromGitee(token, dateKey, userCode: userCode),
      pullScheduleDate: (date,
              {required requestRevision, required showProgress}) =>
          self.pullScheduleFromGitee(
        date: date,
        requestRevision: requestRevision,
        showProgress: showProgress,
      ),
      setSyncDirty: () => self._saveTracker.syncDirty = true,
      saveData: self._saveData,
      notify: self.notifyListeners,
      logInfo: (message, {source = 'App'}) =>
          self._appLogService.info(message, source: source),
      autoRefreshInterval: () => self._scheduleAutoRefreshInterval,
    ),
    days: self._days,
    dependencies: self._scheduleSyncDependencies,
    log: self._appLogService,
  );
  self._feishu = FeishuSyncCoordinator(
    effects: FeishuSyncEffects(
      currentKind: () => self._hasSelectedScheduleUser ? self._scheduleUser : null,
      currentDate: () => self._currentDate,
      dateKeyOf: self._getDateKey,
      generateInitialSlots: self._generateInitialSlots,
      isAlive: () => !self._isDisposed,
      remoteViewEnabled: () => self._remoteViewEnabled,
      onStateChanged: self.notifyListeners,
    ),
    pusher: self._feishuSyncService,
    log: self._appLogService,
    days: self._days,
    debounce: self._feishuCalendarDebounce,
    retryDelay: self._feishuRetryDelay,
  );
  self._syncStatusView = SyncStatusViewImpl(
    self,
    reporter: self._reporter,
    pendingDates: () => self._pendingSyncDates,
    remoteViewEnabled: () => self._remoteViewEnabled,
    googleCalendarEnabled: () => self._identity.canSyncToGoogle,
  );
  self._settingsStatusView = SettingsStatusViewImpl(
    self,
    identity: self._identity,
    pendingDates: () => self._pendingSyncDates,
  );
  self._shellStatusView = ShellStatusViewImpl(
    self,
    isInitialLoadFinished: () => self._isInitialLoadFinished,
    isSyncStateReady: () =>
        self._isInitialLoadFinished &&
        self._scheduleUserLoadFinished &&
        !self._initializationFailed &&
        !self._isDisposed &&
        !self._scheduleIdentityMutationInProgress,
    hasInitializationFailure: () => self._initializationFailed,
    initializationFailureMessage: () => self._initializationFailureMessage,
    hasLocalSaveFailure: () => self._saveCoordinator.hasFailure,
    localSaveFailureMessage: () => self._saveCoordinator.failureMessage,
    isTimeBlockReminderSourceReady: () =>
        self._isScheduleIdentityReady && !self._remoteViewEnabled,
  );
  self._scheduleQueryView = ScheduleQueryView(
    self,
    edit: self._edit,
    currentDate: () => self._currentDate,
    slotsRevision: () => self._saveTracker.slotsRevision,
    categories: () => self._category.categories,
    blockedReason: self._scheduleMutationBlockedMessage,
    loadOtherSchedule: self._loadOtherSchedule,
  );
  self._categorySidebarView = CategorySidebarViewImpl(
    self,
    category: self._category,
    template: self._template,
  );
  self._statisticsView = StatisticsQueryView(self, stats: self._stats);
  self._targetStatsView = TargetStatsQueryView(
    self,
    stats: self._stats,
    targetController: self._target,
  );
  self._eventHistoryView = EventHistoryQueryView(
    self,
    stats: self._stats,
    category: self._category,
  );
  self._scheduleActions = ScheduleActionsFacade(
    edit: self._edit,
    previousDay: self._goToPreviousDay,
    nextDay: self._goToNextDay,
    goToDate: self._goToDate,
    advanceToTodayIfNeeded: self._advanceToTodayIfNeeded,
  );
  self._syncActions = SyncActionsFacade(
    googleCalendarSync: self._googleSync,
    googleSettings: self._identity.googleSettings,
    remoteViewToggle: self._remoteViewToggle,
    feishu: self._feishu,
    lifecycle: self._syncCoordinator.lifecycle,
    localSave: self._persistence,
  );
  if (self._googleCalendarSyncPlatformOverride != null) {
    self._googleCalendarSyncEnabled = self._googleCalendarSyncPlatformOverride!;
  }
  self._googleAuthSubscription =
      GoogleCalendarService.authStateChanges.listen((_) {
    unawaited(self._identity.handleGoogleAuthStateChanged());
  });
  self._init();
}