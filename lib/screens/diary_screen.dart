import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../models/diary_conflict.dart';
import '../models/diary_kind.dart';
import '../models/diary_search_result.dart';
import '../models/remote_sync_platform.dart';
import '../models/sync_center_state.dart';
import '../providers/controllers/diary_draft_controller.dart';
import '../providers/controllers/diary_remote_context_controller.dart';
import '../providers/controllers/diary_remote_index.dart';
import '../providers/controllers/diary_file_tree_controller.dart';
import '../providers/controllers/diary_peer_preview_controller.dart';
import '../providers/controllers/diary_session_controller.dart';
import '../providers/controllers/diary_zoom_controller.dart';
import '../contracts/diary_local_storage.dart';
import '../contracts/diary_reading_preferences.dart';
import '../contracts/diary_search_index.dart';
import '../services/diary_sync_service.dart';
import '../contracts/app_identity_query.dart';
import '../providers/controllers/diary_auto_push_scheduler.dart';
import '../services/diary_auto_sync_service.dart';
import '../services/sync_operation_lock.dart';
import '../services/sync_status_coordinator.dart';
import '../widgets/sync_status_button.dart';
import '../utils/app_lifecycle.dart';
import '../utils/app_snack_bar.dart';
import '../utils/diary_markdown.dart';
import '../utils/diary_status_presenter.dart';
import '../utils/diary_remote_path_utils.dart';
import '../utils/haptics.dart';
import '../utils/keyboard_dismiss.dart';
import '../utils/local_day_range.dart';
import '../utils/swipe_navigation.dart';
import 'diary_conflict_screen.dart';
import 'diary_search_screen.dart';
import 'sync_center_screen.dart';

import '../theme/app_semantic_colors.dart';
import '../theme/app_theme.dart';
import '../theme/app_tokens.dart';
import '../widgets/day_change_boundary.dart';
import '../widgets/diary/diary_dual_panes.dart';
import '../widgets/diary/diary_peer_pane.dart';
import '../widgets/diary/diary_zoom_view.dart';
import '../widgets/diary_markdown.dart';
import '../utils/platform_features.dart';
import '../widgets/desktop_shortcut_host.dart';
import '../widgets/motion_transitions.dart';

class DiaryScreen extends StatefulWidget {
  const DiaryScreen({
    super.key,
    this.autoSyncService,
    this.syncService,
    this.initialKind,
    this.initialDate,
    this.openConflictOnLoad = false,
  });

  /// 从同步中心跳转时指定要打开的日期与分区。
  final DiaryKind? initialKind;
  final DateTime? initialDate;

  /// 打开页面后如果有冲突，直接进入冲突处理页。
  final bool openConflictOnLoad;

  /// 仅供测试注入；生产环境使用默认的 [DiaryAutoSyncService]。
  final DiaryAutoSyncService? autoSyncService;

  /// 仅供测试注入；生产环境用于冲突时的强制上传。
  final DiarySyncService? syncService;

  @override
  State<DiaryScreen> createState() => _DiaryScreenState();
}

enum _DiaryMode { edit, preview, split }

class _DiaryScreenState extends State<DiaryScreen> with WidgetsBindingObserver {
  late final DiaryLocalStorage _store = context.read<DiaryLocalStorage>();
  late final DiarySearchIndex _search = context.read<DiarySearchIndex>();
  late final AppIdentityQuery _identity = context.read<AppIdentityQuery>();
  final DiaryDraftController _draft = DiaryDraftController();
  late final DiaryReadingPreferences _readingPreferences =
      context.read<DiaryReadingPreferences>();
  late final DiaryZoomController _readingZoom =
      DiaryZoomController(preferences: _readingPreferences);
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();

  late final DiarySessionController _session;
  DiaryKind get _kind => _session.kind;

  /// 设置中选定的当前身份，用于同步保护和只读提示
  DiaryKind? _selectedIdentityKind;
  DateTime get _selectedDate => _session.date;
  bool _loading = true;
  bool _processing = false;
  bool _shortcutDateChanging = false;

  late final DiarySyncService _syncService;

  /// 自动上传排期、脏标记与同步状态上报。
  late final DiaryAutoPushScheduler _autoPush;

  /// 编辑框区域：滑动切日要避开它，否则会抢走文字选择。
  final GlobalKey _editorAreaKey = GlobalKey();
  final _editorFocus = FocusNode(debugLabel: '日记正文');
  _DiaryMode _mode = _DiaryMode.edit;

  /// 桌面宽窗下是否打开「并排看」。只存在页面内存里，默认关。
  bool _dualView = false;
  bool _dualViewChanging = false;

  void _setMode(_DiaryMode mode) {
    if (mode == _DiaryMode.preview) _editorFocus.unfocus();
    setState(() => _mode = mode);
  }

  int? _swipePointer;
  Offset? _swipeStart;
  Duration? _swipeStartStamp;
  double _swipeDx = 0;
  double _swipeDy = 0;

  bool _isInsideEditor(Offset globalPosition) {
    final box = _editorAreaKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.attached || !box.hasSize) return false;
    return (box.localToGlobal(Offset.zero) & box.size).contains(globalPosition);
  }

  void _resetSwipe() {
    _swipePointer = null;
    _swipeStart = null;
    _swipeStartStamp = null;
    _swipeDx = 0;
    _swipeDy = 0;
  }

  void _onSwipePointerDown(PointerDownEvent event) {
    if (!_dateNavigationEnabled || _loading) return;
    // 只认触屏与触控笔：鼠标拖拽和触控板双指都不该翻日记。
    if (event.kind != PointerDeviceKind.touch &&
        event.kind != PointerDeviceKind.stylus &&
        event.kind != PointerDeviceKind.invertedStylus) {
      return;
    }
    if (_isInsideEditor(event.position)) return;
    _swipePointer = event.pointer;
    _swipeStart = event.position;
    _swipeStartStamp = event.timeStamp;
    _swipeDx = 0;
    _swipeDy = 0;
  }

  void _onSwipePointerMove(PointerMoveEvent event) {
    if (event.pointer != _swipePointer) return;
    final start = _swipeStart;
    if (start == null) return;
    _swipeDx = event.position.dx - start.dx;
    _swipeDy = event.position.dy - start.dy;
  }

  void _onSwipePointerUp(PointerUpEvent event) {
    if (event.pointer != _swipePointer) return;
    final startedAt = _swipeStartStamp;
    final elapsedMs =
        startedAt == null ? 0 : (event.timeStamp - startedAt).inMilliseconds;
    final direction = resolveSwipeNavigation(
      dx: _swipeDx,
      dy: _swipeDy,
      velocityX: elapsedMs > 0 ? _swipeDx / elapsedMs * 1000 : 0.0,
    );
    _resetSwipe();
    if (direction == null || !_dateNavigationEnabled) return;
    playHaptic(context, HapticStrength.selection);
    _changeDateByShortcut(direction == SwipeNavigationDirection.next
        ? _selectedDate.add(const Duration(days: 1))
        : _selectedDate.subtract(const Duration(days: 1)));
  }

  void _onSwipePointerCancel(PointerCancelEvent event) {
    if (event.pointer != _swipePointer) return;
    _resetSwipe();
  }

  Future<void> _changeDateByShortcut(DateTime date) async {
    if (_shortcutDateChanging || _loading || _processing) return;
    setState(() => _shortcutDateChanging = true);
    try {
      _draft.cancelPendingSave();
      await _switchContext(date: date);
    } on Object {
      _showMessage('切换日记日期失败，请重试');
    } finally {
      if (mounted) setState(() => _shortcutDateChanging = false);
    }
  }

  bool get _dateNavigationEnabled => !_processing && !_shortcutDateChanging;

  void _goToPreviousDay() => unawaited(
      _changeDateByShortcut(_selectedDate.subtract(const Duration(days: 1))));

  void _goToNextDay() => unawaited(
      _changeDateByShortcut(_selectedDate.add(const Duration(days: 1))));

  final DiaryRemoteIndex _remote = DiaryRemoteIndex();
  final DiaryFileTreeController _tree = DiaryFileTreeController();

  final Set<String> _expandedRemoteFolders = {};

  late final DiaryRemoteContextController _ctx;
  late final DiaryPeerPreviewController _peerPreview;

  /// 冲突处理页打开期间不再触发自动上传与重复入口。
  bool _conflictResolving = false;

  /// 页面已销毁：异步收尾（离开页面时的补推）不能再排新的定时器。

  DiaryConflictEntry? get _currentConflict => _ctx.currentConflict;
  late final StreamSubscription<void> _identitySubscription;

  /// 日记按「身份 + 远端平台」隔离同步状态。
  String get _diarySyncScope =>
      '${_kind.code}:${RemoteSyncPlatform.gitee.name}';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _syncService = widget.syncService ?? DiarySyncService();
    _autoPush = DiaryAutoPushScheduler(
      autoSync: widget.autoSyncService ?? DiaryAutoSyncService(),
      statusCoordinator: context.read<SyncStatusCoordinator?>(),
      syncScope: () => _diarySyncScope,
      contextKey: () => _contextKey(_kind, _selectedDate),
      onConflictDetected: () => unawaited(
        _ctx.refresh(forcePathRefresh: true),
      ),
      onSynced: () {
        if (mounted) setState(() {});
      },
    );
    _ctx = DiaryRemoteContextController(
      index: _remote,
      draft: _draft,
      autoPush: _autoPush,
      kind: () => _kind,
      date: () => _selectedDate,
      onChanged: () {
        if (mounted) setState(() {});
      },
    );
    _peerPreview = DiaryPeerPreviewController(
      loadToken: () async => _remote.token,
      loadDraft: _store.loadDraftBody,
      isPending: _store.isDraftPending,
      loadPaths: ({required forceRefresh}) =>
          _remote.fetchSilently(forceRefresh: forceRefresh),
      pull: (path) => _remote.source.pull(
        token: (_remote.token ?? '').trim(),
        path: path,
      ),
      pinnedPath: (kind, date) =>
          _remote.contextPathOverrides[_contextKey(kind, date)],
    )..addListener(_handlePeerPreviewChanged);
    _session = DiarySessionController(
      saveDraft: _draft.saveNow,
      flushAutoPush: () => unawaited(_autoPush.flush()),
      beginRequest: _ctx.beginRequest,
      isCurrentRequest: _ctx.isCurrent,
      loadDraft: _loadDraftForCurrentContext,
      setDirty: _autoPush.setDirty,
      savePreferredKind: _store.savePreferredKind,
      refreshRemote: () => _ctx.refresh(forcePathRefresh: false),
      onChanged: () {
        if (mounted) setState(() {});
      },
    );
    _draft.onEdited = _handleDraftEdited;
    _draft.addListener(_handleDraftChanged);
    _identitySubscription = _identity.changes.listen((_) {
      if (!mounted) return;
      setState(() => _selectedIdentityKind = _identity.personKind);
      if (_dualView) unawaited(_followCurrentIdentity());
    });
    _loadInitial();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _draft.cancelPendingSave();
    _autoPush.cancelScheduled();
    // 离开页面时把最后一次编辑落盘并补推一次；本地草稿即使推送失败也不会丢。
    unawaited(_draft.saveNow().then((_) => _autoPush.flush()));
    _identitySubscription.cancel();
    _autoPush.dispose();
    _peerPreview
      ..removeListener(_handlePeerPreviewChanged)
      ..dispose();
    _ctx.dispose();
    _editorFocus.dispose();
    _readingZoom.dispose();
    _draft.dispose();
    super.dispose();
  }

  /// 进入后台时立即落盘并补推，不再等 350ms 保存防抖和 3 秒上传排期。
  ///
  /// 桌面最小化走 hidden、移动端切后台走 paused；这里只做「有未保存修改」时
  /// 的补写，避免每次失焦都多写一遍。
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!isAppBackgroundedLifecycleState(state)) return;
    if (!_autoPush.isDirty) return;
    _draft.cancelPendingSave();
    _autoPush.cancelScheduled();
    unawaited(_draft.saveNow().then((_) => _autoPush.flush()));
  }

  Future<void> _loadInitial() async {
    final token = await _store.loadToken();
    await _readingZoom.load();
    await _identity.load();
    final identityKind = _identity.personKind;
    _selectedIdentityKind = identityKind;
    final kind =
        widget.initialKind ?? identityKind ?? await _store.loadPreferredKind();
    final initialDate = widget.initialDate;
    _remote.token = token;
    _session.reset(kind: kind, date: initialDate);
    _autoPush.setDirty(await _loadDraftForCurrentContext());
    if (!mounted) return;
    setState(() => _loading = false);
    final refresh = _ctx.refresh(forcePathRefresh: widget.openConflictOnLoad);
    if (widget.openConflictOnLoad) {
      // 从同步中心来：等远端对比完成，冲突已记录后再打开处理页。
      await refresh;
      if (!mounted) return;
      if (_currentConflict != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _currentConflict != null) {
            unawaited(_openConflictResolution());
          }
        });
      }
    } else {
      unawaited(refresh);
    }

    // 后台加载搜索缓存
    if (token != null && token.isNotEmpty) {
      _search.loadInBackground(token);
    }
  }

  String _contextKey(DiaryKind kind, DateTime date) =>
      DiaryRemoteContextController.contextKeyOf(kind, date);

  /// 记录当前上下文在远端的状态并落盘。
  void _setCurrentDiaryBaseline({
    required String? path,
    required String? sha,
    required bool notFound,
  }) {
    unawaited(_remote.saveBaseline(
      key: _contextKey(_kind, _selectedDate),
      kind: _kind,
      date: _selectedDate,
      path: path,
      sha: sha,
      notFound: notFound,
    ));
  }

  Future<bool> _loadDraftForCurrentContext() async {
    final baseline = await _store.loadRemoteBaseline(
      _kind,
      _selectedDate,
    );
    final pending = await _draft.loadDraft(kind: _kind, date: _selectedDate);
    _remote.restoreBaseline(
      key: _contextKey(_kind, _selectedDate),
      baseline: baseline == null
          ? null
          : (
              path: baseline.notFound ? null : baseline.path,
              sha: baseline.notFound ? null : baseline.sha,
              notFound: baseline.notFound,
            ),
    );
    return pending;
  }

  /// 用户改了正文：置脏、计数、上报待上传、排自动推送。
  /// 落盘由 [DiaryDraftController] 的防抖负责，这里不再排定时器。
  void _handleDraftEdited() {
    _autoPush.markDirty();
    _autoPush.markPending();
    _autoPush.schedule();
  }

  void _handleDraftChanged() {
    if (mounted) setState(() {});
  }

  void _insertCurrentTime() {
    final now = DateTime.now();
    final timeStr =
        '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')} '
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}:${now.second.toString().padLeft(2, '0')}';
    final text = _draft.body.text;
    final selection = _draft.body.selection;
    final offset = selection.isValid ? selection.start : text.length;

    final before = text.substring(0, offset);
    final after = text.substring(offset);
    final insertStr = before.isEmpty ? timeStr : '\n$timeStr';

    _draft.body.text = '$before$insertStr\n$after';
    _draft.body.selection =
        TextSelection.collapsed(offset: offset + insertStr.length + 1);
  }

  Future<bool> _switchContext({
    DiaryKind? kind,
    DateTime? date,
  }) async {
    final switched = await _session.switchTo(kind: kind, date: date);
    if (!switched) {
      _showMessage('本地保存失败，暂时无法切换日记，请检查存储空间');
      return false;
    }
    if (_dualView) _syncPeerPreview();
    return true;
  }

  DiaryKind _otherKind(DiaryKind kind) =>
      kind == DiaryKind.g ? DiaryKind.j : DiaryKind.g;

  void _handlePeerPreviewChanged() {
    if (mounted) setState(() {});
  }

  /// 让只读栏跟上当前编辑的日期与另一人；并排关掉时什么都不做。
  void _syncPeerPreview() {
    if (!_dualView) return;
    _peerPreview.show(_otherKind(_kind), _selectedDate);
  }

  /// 并排期间应用身份在别处变了：空闲时把编辑器切到新身份，旧身份自动变成只读栏。
  Future<void> _followCurrentIdentity() async {
    if (_loading || _processing || _shortcutDateChanging) return;
    final identity = _selectedIdentityKind;
    if (identity == null || identity == _kind) return;
    await _switchContext(kind: identity);
  }

  Future<void> _toggleDualView(bool enabled) async {
    if (_dualViewChanging || _processing || _shortcutDateChanging || _loading) {
      return;
    }
    if (!enabled) {
      _peerPreview.hide();
      setState(() => _dualView = false);
      return;
    }
    setState(() => _dualViewChanging = true);
    try {
      // 当前身份必须落在编辑器所在的那一栏；正在看对方分区时先切回自己。
      final editable = _selectedIdentityKind;
      if (editable != null && editable != _kind) {
        final switched = await _switchContext(kind: editable);
        if (!switched || !mounted) return;
      }
      setState(() {
        _dualView = true;
        _dualViewChanging = false;
        if (_mode == _DiaryMode.split) _mode = _DiaryMode.edit;
      });
      _syncPeerPreview();
    } finally {
      if (mounted && _dualViewChanging) {
        setState(() => _dualViewChanging = false);
      }
    }
  }

  void _onDateSelected(DateTime date) async {
    await _switchContext(date: DateTime(date.year, date.month, date.day));
    if (!mounted) return;
    Navigator.pop(context);
  }

  void _showCalendarPicker() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (_) => _CalendarPickerSheet(
        selectedDate: _selectedDate,
        gDiaryDateKeys: _remote.gDateKeys,
        jDiaryDateKeys: _remote.jDateKeys,
        onDateSelected: _onDateSelected,
      ),
    );
  }

  Future<void> _changeKind(DiaryKind kind) async {
    // Windows 下允许自由切换查看对方分区（与文件树/搜索一致）；
    // 提交保护由自动上传前校验身份负责，实现"可查看不可修改"。
    if (_kind == kind) return;
    await _switchContext(kind: kind);
  }

  Future<void> _openSearch() async {
    final token = (_remote.token ?? '').trim();
    if (token.isEmpty) {
      _showMessage('请先配置当前平台同步 Token');
      return;
    }

    // 如果索引未加载且未在加载中，触发加载
    if (!_search.isLoaded && !_search.isLoading) {
      _search.loadInBackground(token);
    }

    if (!mounted) return;

    final result = await Navigator.push<DiarySearchResult>(
      context,
      MaterialPageRoute(builder: (_) => const DiarySearchScreen()),
    );

    if (result != null && mounted) {
      final switched = await _switchContext(
        kind: result.kind == 'g' ? DiaryKind.g : DiaryKind.j,
        date: result.date,
      );
      if (mounted && switched && !_isReadOnlyContext) {
        _setMode(_DiaryMode.preview);
      }
    }
  }

  DateTime? _parseStartedAtFromMarkdown(String markdown) {
    final match = RegExp(r'^---\n([\s\S]*?)\n---\n?', multiLine: false)
        .firstMatch(markdown);
    if (match == null) return null;
    final frontMatter = match.group(1) ?? '';
    final dateLine = RegExp(r'^date:\s*(.+)$', multiLine: true)
        .firstMatch(frontMatter)
        ?.group(1)
        ?.trim();
    if (dateLine == null || dateLine.isEmpty) return null;
    try {
      return DateFormat('yyyy-MM-dd HH:mm:ss').parseStrict(dateLine);
    } catch (_) {
      return DateTime.tryParse(dateLine);
    }
  }

  String _extractBodyFromMarkdown(String markdown) {
    return stripDiaryFrontMatter(markdown);
  }

  DateTime? _parseDateFromPath(String path) {
    return parseDiaryDateFromRemotePath(path);
  }

  Future<void> _loadRemoteFileToEditor(String path) async {
    // 直接从远程仓库拉取，避免陈旧搜索缓存覆盖新内容
    final result = await _tree.pullFile(token: _remote.token!, path: path);
    if (!mounted) return;
    if (!result.success) {
      _showMessage(result.error ?? '加载远程文件失败');
      return;
    }
    final raw = result.content!;

    final body = _extractBodyFromMarkdown(raw);
    final startedAt = _parseStartedAtFromMarkdown(raw);

    final fileName = path.split('/').last;
    final isG = fileName.startsWith('G');
    final isJ = fileName.startsWith('J');
    if (isG || isJ) {
      final newKind = isG ? DiaryKind.g : DiaryKind.j;
      if (_kind != newKind) {
        await _session.setContext(kind: newKind);
      }
    }
    final parsedDate = _parseDateFromPath(path);
    if (parsedDate != null) {
      await _session.setContext(date: parsedDate);
    }
    _remote.contextPathOverrides[_contextKey(_kind, _selectedDate)] = path;
    _remote.rememberPathSha(path, result.sha!);
    _setCurrentDiaryBaseline(path: path, sha: result.sha, notFound: false);
    _ctx.beginRequest();
    _autoPush.setDirty(false);

    _draft.replaceBody(body, startedAt: startedAt ?? DateTime.now());
    await _draft.saveNow();
    await _store.clearDraftPending(_kind, _selectedDate);
    if (!mounted) return;
    setState(() {});
    _showMessage('已载入：$path');
  }

  Future<void> _loadRemoteTree() async {
    if ((_remote.token ?? '').trim().isEmpty) {
      setState(() {
        _remote.treeError = '未配置当前平台同步 Token';
        _remote.treeLoading = false;
      });
      return;
    }
    setState(() {
      _remote.treeLoading = true;
      _remote.treeError = null;
    });
    final listResult = await _tree.loadListing(token: _remote.token!);
    if (!mounted) return;
    if (listResult.success) {
      _remote.applyListing(listResult.pathShaMap);
    } else {
      _remote.listingAvailable = false;
    }
    setState(() {
      _remote.treeLoading = false;
      if (listResult.success) {
        _remote.treeError = null;
      } else {
        _remote.treeError = listResult.error ?? '读取远程列表失败';
      }
    });
    if (listResult.success) {
      await _remote.updateDateKeys();
      if (mounted) setState(() {});
    }
  }

  Future<void> _openRemoteTreeDrawer() async {
    if (_processing) return;
    _scaffoldKey.currentState?.openDrawer();
    if (_remote.treeLoading) return;
    if (_remote.paths.isNotEmpty && _remote.treeError == null) return;
    await _loadRemoteTree();
  }

  Future<void> _openPathFromTree(String path) async {
    Navigator.of(context).pop();
    setState(() => _processing = true);
    try {
      // 文件树也会替换编辑器，必须和切日期一样先确认当前草稿落盘。
      if (!await _draft.saveNow()) {
        _showMessage('本地保存失败，暂时无法切换日记，请检查存储空间');
        return;
      }
      _draft.cancelPendingSave();
      if (!mounted) return;
      await _loadRemoteFileToEditor(path);
    } finally {
      if (mounted) setState(() => _processing = false);
    }
  }

  List<_RemoteFileNode> _buildRemoteTree(List<String> paths) {
    final root = <String, _RemoteFileNode>{};
    for (final path in paths) {
      final segments = path.split('/').where((e) => e.isNotEmpty).toList();
      if (segments.isEmpty) continue;
      Map<String, _RemoteFileNode> current = root;
      var currentPath = '';
      for (int i = 0; i < segments.length; i++) {
        final name = segments[i];
        currentPath = currentPath.isEmpty ? name : '$currentPath/$name';
        final isFile = i == segments.length - 1;
        final node = current.putIfAbsent(
          name,
          () => _RemoteFileNode(
            name: name,
            path: currentPath,
            isFile: isFile,
          ),
        );
        node.isFile = node.isFile && isFile;
        current = node.children;
      }
    }
    final list = root.values.toList();
    list.sort(_sortRemoteNodes);
    for (final node in list) {
      _sortChildren(node);
    }
    return list;
  }

  void _sortChildren(_RemoteFileNode node) {
    final children = node.children.values.toList();
    children.sort(_sortRemoteNodes);
    node.sortedChildren = children;
    for (final child in children) {
      _sortChildren(child);
    }
  }

  int _sortRemoteNodes(_RemoteFileNode a, _RemoteFileNode b) {
    if (a.isFile == b.isFile) {
      if (a.isFile) {
        return compareDiaryRemoteFilePaths(a.path, b.path);
      }
      return a.name.compareTo(b.name);
    }
    return a.isFile ? 1 : -1;
  }

  Widget _buildRemoteNodeWidget(_RemoteFileNode node) {
    if (node.isFile) {
      return ListTile(
        dense: true,
        leading: const Icon(Icons.description_outlined, size: 18),
        title: Text(node.name, maxLines: 1, overflow: TextOverflow.ellipsis),
        onTap: () => _openPathFromTree(node.path),
      );
    }
    final expanded = _expandedRemoteFolders.contains(node.path);
    return ExpansionTile(
      key: ValueKey(node.path),
      initiallyExpanded: expanded,
      leading: const Icon(Icons.folder_outlined, size: 18),
      title: Text(node.name),
      childrenPadding: const EdgeInsets.only(left: 12),
      onExpansionChanged: (value) {
        setState(() {
          if (value) {
            _expandedRemoteFolders.add(node.path);
          } else {
            _expandedRemoteFolders.remove(node.path);
          }
        });
      },
      children: [
        for (final child in node.sortedChildren) _buildRemoteNodeWidget(child),
      ],
    );
  }

  Widget _buildRemoteTreeContent() {
    if (_remote.treeLoading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_remote.treeError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_remote.treeError!, textAlign: TextAlign.center),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: _loadRemoteTree,
                child: const Text('重试'),
              ),
            ],
          ),
        ),
      );
    }
    if (_remote.paths.isEmpty) {
      return const Center(child: Text('暂无远程日记文件'));
    }
    final roots = _buildRemoteTree(_remote.paths);
    return ListView(
      children: [
        for (final node in roots) _buildRemoteNodeWidget(node),
      ],
    );
  }

  /// 用远端内容替换编辑器，并同步基线 / 搜索缓存 / 待上传标记。
  /// 打开冲突处理页：先落盘，再拉一次最新远端，确保对比的是当前版本。
  Future<void> _openConflictResolution() async {
    if (_processing || _conflictResolving) return;
    final entry = _currentConflict;
    if (entry == null) return;
    if (_isReadOnlyContext) {
      _showMessage('当前分区只读，请切换回自己的分区后再处理冲突');
      return;
    }
    final token = (_remote.token ?? '').trim();
    if (token.isEmpty) {
      _showMessage('请先配置当前平台同步 Token');
      return;
    }

    _draft.cancelPendingSave();
    _autoPush.cancelScheduled();
    if (!await _draft.saveNow()) {
      _showMessage('本地保存失败，暂时无法处理冲突');
      return;
    }
    if (!mounted) return;

    setState(() => _processing = true);
    _conflictResolving = true;
    _autoPush.begin();
    try {
      // 和其他日记同步共用同一把锁：回前台的自动上传可能同时在读这一天。
      final pull = await SyncOperationLock.instance.run(
        SyncModule.diary,
        () => _tree.pullFile(token: token, path: entry.remotePath),
      );
      if (!mounted) return;
      if (!pull.success && !pull.notFound) {
        _showMessage(pull.error ?? '读取远端内容失败');
        return;
      }
      final remoteRaw = pull.notFound ? '' : pull.content!;
      final remoteBody =
          remoteRaw.isEmpty ? '' : _extractBodyFromMarkdown(remoteRaw);
      final remoteSha = pull.notFound ? null : pull.sha;
      final decision = await Navigator.of(context).push<DiaryConflictDecision>(
        MaterialPageRoute(
          builder: (_) => DiaryConflictScreen(
            kind: _kind,
            date: _selectedDate,
            localBody: _draft.body.text,
            remoteBody: remoteBody,
            remoteSha: remoteSha,
          ),
        ),
      );
      if (decision == null || !mounted) return;
      await _applyConflictDecision(
        decision,
        entry: entry,
        remoteRaw: remoteRaw,
        remoteSha: remoteSha,
      );
    } finally {
      _conflictResolving = false;
      if (mounted) setState(() => _processing = false);
    }
  }

  Future<void> _applyConflictDecision(
    DiaryConflictDecision decision, {
    required DiaryConflictEntry entry,
    required String remoteRaw,
    required String? remoteSha,
  }) async {
    final contextKey = _contextKey(_kind, _selectedDate);
    if (decision is DiaryUseRemote) {
      if (remoteSha == null) {
        _showMessage('远端这篇已不存在，请改用本地或合并');
        return;
      }
      // 必须传完整的远端 Markdown：front matter 里的 date 决定这篇的归属日。
      await _ctx.applyRemoteVersion(
        raw: remoteRaw,
        path: entry.remotePath,
        sha: remoteSha,
      );
      _showMessage('已采用远端内容');
      _autoPush.report(const SyncOperationResult.success(message: '日记已采用远端内容'));
      if (mounted) setState(() {});
      return;
    }

    if (decision is DiaryKeepLocal) {
      final result = await _syncService.overwriteRemote(
        kind: _kind,
        date: _selectedDate,
        path: entry.remotePath,
        body: _draft.body.text,
      );
      _afterOverwrite(result, contextKey: contextKey);
      return;
    }

    if (decision is DiaryUseMerged) {
      _draft.replaceBody(decision.body);
      _autoPush.markDirty();
      await _store.markDraftPending(_kind, _selectedDate);
      if (!await _draft.saveNow()) {
        _showMessage('合并结果保存失败，请检查存储空间');
        return;
      }
      final result = await _syncService.overwriteRemote(
        kind: _kind,
        date: _selectedDate,
        path: entry.remotePath,
        body: decision.body,
        expectedRemoteSha: remoteSha,
        // 确认合并时远端还没有这篇：期间若被别人写出来，不能直接覆盖。
        expectRemoteAbsent: remoteSha == null,
      );
      _afterOverwrite(result, contextKey: contextKey);
    }
  }

  void _afterOverwrite(
    SyncOperationResult result, {
    required String contextKey,
  }) {
    if (result.succeeded) {
      _ctx.removeConflict(contextKey);
      _autoPush.setDirty(false);
      _showMessage('已用本地内容覆盖远端');
      _autoPush
          .report(const SyncOperationResult.success(message: '已用本地内容覆盖远端'));
      // 服务只返回结果，不含新 sha：刷新一次拿回基线，避免下一轮又报冲突。
      unawaited(_ctx.refresh(forcePathRefresh: true));
    } else {
      _showMessage(result.message ?? '覆盖远端失败');
    }
    if (mounted) setState(() {});
  }

  void _showMessage(String text) {
    if (!mounted) return;
    showAppSnackBar(context, text);
  }

  String _kindDisplayName(DiaryKind kind) {
    return kind == DiaryKind.g ? '乖乖' : '晶晶';
  }

  bool get _isReadOnlyContext {
    return _selectedIdentityKind != null && _selectedIdentityKind != _kind;
  }

  DiaryStatus get _diaryStatus => describeDiaryStatus(
        DiaryStatusSnapshot(
          processing: _processing,
          readOnly: _isReadOnlyContext,
          saveFailed: _draft.saveFailed,
          hasConflict: _currentConflict != null,
          empty: _draft.body.text.trim().isEmpty,
          hasRemoteToken: (_remote.token ?? '').trim().isNotEmpty,
          dirty: _autoPush.isDirty,
        ),
      );

  void _openSyncCenter() {
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => const SyncCenterScreen(initialModule: SyncModule.diary),
      ),
    );
  }

  Widget _buildDiaryStatus({required bool compact, required _DiaryMode mode}) {
    final scheme = Theme.of(context).colorScheme;
    // 控制器的监听先于此 builder 更新置脏状态，只刷新状态行。
    return ValueListenableBuilder<String>(
      valueListenable: _draft.text,
      builder: (context, value, _) {
        final status = _diaryStatus;
        final readOnly = _isReadOnlyContext;
        final title = readOnly && !_processing
            ? '${_kindDisplayName(_kind)}的日记 · 只读'
            : status.text;
        final color = status.isError ? scheme.error : scheme.onSurfaceVariant;
        final compactLabel =
            '${_kindDisplayName(_kind)} · ${DateFormat('M月d日').format(_selectedDate)}';
        return Row(
          children: [
            Icon(status.icon, color: color, size: AppSpacing.lg),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Tooltip(
                message: status.detail,
                child: Text(
                  compact && !status.isError && !readOnly
                      ? '$compactLabel · $title'
                      : title,
                  style: AppText.caption.copyWith(color: color),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
            if (_currentConflict != null)
              TextButton(
                onPressed: _processing ? null : _openConflictResolution,
                child: const Text('处理冲突'),
              ),
            if (compact && !readOnly) ...[
              TextButton(
                onPressed: () => _setMode(mode == _DiaryMode.preview
                    ? _DiaryMode.edit
                    : _DiaryMode.preview),
                child: Text(mode == _DiaryMode.preview ? '编辑' : '预览'),
              ),
              if (_editorFocus.hasFocus)
                IconButton(
                  tooltip: '收起键盘',
                  icon: const Icon(Icons.keyboard_hide_outlined),
                  onPressed: _editorFocus.unfocus,
                ),
            ],
          ],
        );
      },
    );
  }

  Widget _dateControls() {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          tooltip: desktopShortcutTooltip(
              context, '前一天', DesktopShortcutActionType.previousDay),
          onPressed: _dateNavigationEnabled ? _goToPreviousDay : null,
          icon: const Icon(Icons.chevron_left),
        ),
        Flexible(
          child: OutlinedButton.icon(
            onPressed: _processing ? null : _showCalendarPicker,
            icon:
                const Icon(Icons.calendar_today_outlined, size: AppSpacing.lg),
            label: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(DateFormat('yyyy年M月d日').format(_selectedDate)),
            ),
          ),
        ),
        IconButton(
          tooltip: desktopShortcutTooltip(
              context, '后一天', DesktopShortcutActionType.nextDay),
          onPressed: _dateNavigationEnabled ? _goToNextDay : null,
          icon: const Icon(Icons.chevron_right),
        ),
      ],
    );
  }

  Widget _toolbar(
    _DiaryMode mode, {
    required bool canSplit,
    required bool canDual,
    required bool dualActive,
  }) {
    final busy = _processing || _shortcutDateChanging || _dualViewChanging;
    final colorScheme = Theme.of(context).colorScheme;
    // 并排时两个人都已经显示，不再需要单独切换查看对象。
    final identity = dualActive
        ? const SizedBox.shrink()
        : SegmentedButton<DiaryKind>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: DiaryKind.g, label: Text('乖乖')),
              ButtonSegment(value: DiaryKind.j, label: Text('晶晶')),
            ],
            selected: {_kind},
            onSelectionChanged: busy
                ? null
                : (selection) => unawaited(_changeKind(selection.first)),
          );
    final modes = SegmentedButton<_DiaryMode>(
      showSelectedIcon: false,
      segments: [
        const ButtonSegment(value: _DiaryMode.edit, label: Text('编辑')),
        const ButtonSegment(value: _DiaryMode.preview, label: Text('预览')),
        if (canSplit)
          const ButtonSegment(value: _DiaryMode.split, label: Text('分栏')),
      ],
      selected: {mode},
      onSelectionChanged: (selection) => _setMode(selection.first),
    );
    // 用图标开关省出工具栏宽度；悬停提示说明它只影响桌面宽窗。
    final dualToggle = IconButton(
      tooltip: '并排看',
      isSelected: dualActive,
      onPressed: busy ? null : () => unawaited(_toggleDualView(!dualActive)),
      icon: const Icon(Icons.view_column_outlined),
      selectedIcon: const Icon(Icons.view_column),
      style: IconButton.styleFrom(
        foregroundColor: dualActive ? colorScheme.onPrimaryContainer : null,
        backgroundColor: dualActive ? colorScheme.primaryContainer : null,
      ),
    );
    final tools = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (canDual) dualToggle,
        if (canDual && !_isReadOnlyContext)
          const SizedBox(width: AppSpacing.sm),
        if (!_isReadOnlyContext) modes,
      ],
    );
    final showTools = canDual || !_isReadOnlyContext;
    return LayoutBuilder(builder: (context, constraints) {
      final scale =
          MediaQuery.textScalerOf(context).scale(AppText.body.fontSize!) /
              AppText.body.fontSize!;
      if (constraints.maxWidth >= AppSizes.desktopFormMaxWidth * scale) {
        return Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            if (!dualActive) identity else const SizedBox.shrink(),
            _dateControls(),
            if (showTools) tools else const SizedBox.shrink(),
          ],
        );
      }
      return Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              if (dualActive)
                const Spacer()
              else
                Flexible(
                    child: FittedBox(fit: BoxFit.scaleDown, child: identity)),
              if (showTools) ...[
                if (!dualActive) const SizedBox(width: AppSpacing.sm),
                Flexible(child: FittedBox(fit: BoxFit.scaleDown, child: tools)),
              ],
            ],
          ),
          _dateControls(),
        ],
      );
    });
  }

  Widget _editor() {
    final disabled = _shortcutDateChanging || _processing;
    return Stack(
      children: [
        TextField(
          controller: _draft.body,
          focusNode: _editorFocus,
          // 和只读预览共用正文字号；不显式指定会落到主题默认的 16，跟预览对不上。
          style: AppText.body.copyWith(
            color: Theme.of(context).colorScheme.onSurface,
          ),
          maxLines: null,
          expands: true,
          onTapOutside: dismissKeyboardOnTapOutside,
          readOnly: disabled,
          textAlignVertical: TextAlignVertical.top,
          decoration: const InputDecoration(
            hintText: '写下今天发生的事…',
            contentPadding: EdgeInsets.fromLTRB(
              AppSpacing.md,
              AppSpacing.lg,
              AppSizes.button,
              AppSpacing.md,
            ),
            border: OutlineInputBorder(borderRadius: AppRadius.controlAll),
          ),
        ),
        Positioned(
          top: 0,
          right: 0,
          child: IconButton(
            tooltip: '插入当前时间',
            onPressed: disabled ? null : _insertCurrentTime,
            icon: const Icon(Icons.access_time, size: AppSpacing.block),
          ),
        ),
      ],
    );
  }

  Widget _preview() {
    final surfaces = AppSurfaces.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: surfaces.card,
        borderRadius: AppRadius.controlAll,
        border: Border.all(color: surfaces.border),
      ),
      child: DiaryZoomView(
        controller: _readingZoom,
        scrollKey: PageStorageKey((_kind, _selectedDate)),
        padding: AppSpacing.cardComfortable,
        child: ValueListenableBuilder<String>(
          valueListenable: _draft.text,
          builder: (context, value, _) => value.trim().isEmpty
              ? Text('这一天还没有日记',
                  style: AppText.body.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant))
              : DiaryMarkdown(value),
        ),
      ),
    );
  }

  Widget _workspace(BuildContext context, BoxConstraints bounds) {
    final desktopWide =
        isDesktopPlatform && bounds.maxWidth >= AppSizes.diarySplitBreakpoint;
    final dualActive = desktopWide && _dualView;
    final canSplit = desktopWide && !dualActive;
    var mode = _isReadOnlyContext ? _DiaryMode.preview : _mode;
    if (mode == _DiaryMode.split && !canSplit) mode = _DiaryMode.edit;
    final split = mode == _DiaryMode.split;
    final preview = mode == _DiaryMode.preview;
    // 外层 Scaffold 可能已消费 MediaQuery.viewInsets。仅软键盘弹出时隐藏导航，
    // 桌面矮窗与手机横屏仍能翻日和切换身份。
    final compact = View.of(context).viewInsets.bottom > 0;
    final shortWindow = bounds.maxHeight < AppSizes.minTapTarget * 6;
    final padding = compact ? AppSpacing.sm : AppSpacing.lg;
    Widget toolbar() => _toolbar(
          mode,
          canSplit: canSplit,
          canDual: desktopWide,
          dualActive: dualActive,
        );
    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth:
              AppSizes.diaryColumnMaxWidth * (split || dualActive ? 2 : 1),
        ),
        child: Padding(
          padding: EdgeInsets.symmetric(
              horizontal: padding, vertical: compact ? 0 : AppSpacing.sm),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!compact)
                if (shortWindow)
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: SizedBox(
                      width: AppSizes.desktopFormMaxWidth *
                          MediaQuery.textScalerOf(context)
                              .scale(AppText.body.fontSize!) /
                          AppText.body.fontSize!,
                      child: toolbar(),
                    ),
                  )
                else
                  toolbar(),
              Padding(
                padding:
                    EdgeInsets.symmetric(vertical: compact ? 0 : AppSpacing.sm),
                child: _buildDiaryStatus(compact: compact, mode: mode),
              ),
              Expanded(
                child: ValueChangeTransition(
                  value: (_kind, _selectedDate),
                  child: _editorArea(
                    preview: preview,
                    split: split,
                    dualActive: dualActive,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _editorArea({
    required bool preview,
    required bool split,
    required bool dualActive,
  }) {
    final activePane = Stack(
      fit: StackFit.expand,
      children: [
        // 只切换可见性，让未保存的输入、选区和编辑器滚动位置保留在原处。
        if (!_isReadOnlyContext)
          Offstage(
            offstage: preview,
            child: ExcludeFocus(excluding: preview, child: _editor()),
          ),
        if (preview) _preview(),
      ],
    );
    if (!dualActive) {
      return Row(
        key: _editorAreaKey,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: activePane),
          if (split) ...[
            const SizedBox(width: AppSpacing.lg),
            Expanded(child: _preview()),
          ],
        ],
      );
    }
    return KeyedSubtree(
      key: _editorAreaKey,
      child: DiaryDualPanes(
        activeKind: _kind,
        activeEditable: !_isReadOnlyContext,
        activeChild: activePane,
        peerChild: DiaryPeerPane(
          snapshot: _peerPreview.snapshot,
          onRefresh: _peerPreview.refresh,
          zoomController: _readingZoom,
          scrollKey: PageStorageKey(('peer', _otherKind(_kind), _selectedDate)),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => DayChangeBoundary(
        onDayChanged: _handleDayChanged,
        canHandleDayChange: () =>
            !_loading && !_processing && !_shortcutDateChanging,
        builder: (_) => DesktopShortcutHost(
          autofocus: true,
          onSearchPage: () => unawaited(_openSearch()),
          onPreviousDay: () => unawaited(_changeDateByShortcut(
              _selectedDate.subtract(const Duration(days: 1)))),
          onNextDay: () => unawaited(_changeDateByShortcut(
              _selectedDate.add(const Duration(days: 1)))),
          onToday: () => unawaited(_changeDateByShortcut(DateTime.now())),
          onEscape: () {
            if (_scaffoldKey.currentState?.isDrawerOpen != true) return false;
            _scaffoldKey.currentState!.closeDrawer();
            return true;
          },
          isAvailable: (action) =>
              action == DesktopShortcutActionType.escape ||
              (!_loading && !_processing && !_shortcutDateChanging),
          // Listener 不参与手势竞技场，不会抢编辑框内的文字选择；
          // 只负责旁听指针，用于左右滑动切日（编辑区内部自行排除）。
          child: Listener(
            onPointerDown: _onSwipePointerDown,
            onPointerMove: _onSwipePointerMove,
            onPointerUp: _onSwipePointerUp,
            onPointerCancel: _onSwipePointerCancel,
            child: _buildPage(context),
          ),
        ),
      );

  /// 跨过午夜时，如果还在写“今天”的日记，就切到新的一天继续写；
  /// 用户手动翻到别的日期时不打扰。
  void _handleDayChanged(DateTime previousDay, DateTime today) {
    if (!mounted) return;
    if (!isSameLocalDay(_selectedDate, previousDay)) return;
    unawaited(_changeDateByShortcut(today));
  }

  Widget _buildPage(BuildContext context) {
    if (_loading) {
      return Scaffold(
        appBar: AppBar(title: const Text('日记')),
        body: const Center(
          child: CircularProgressIndicator(),
        ),
      );
    }

    final colorScheme = Theme.of(context).colorScheme;

    return Scaffold(
      key: _scaffoldKey,
      drawer: Drawer(
        child: SafeArea(
          child: Column(
            children: [
              ListTile(
                leading: const Icon(Icons.account_tree_outlined),
                title: const Text('远程日记文件树'),
                trailing: IconButton(
                  tooltip: '刷新',
                  onPressed: _remote.treeLoading ? null : _loadRemoteTree,
                  icon: const Icon(Icons.refresh),
                ),
              ),
              const Divider(height: 1),
              Expanded(child: _buildRemoteTreeContent()),
            ],
          ),
        ),
      ),
      appBar: AppBar(
        title: const Text('日记'),
        leading: ModalRoute.of(context)?.impliesAppBarDismissal == true
            ? const BackButton()
            : IconButton(
                tooltip: '浏览远程日记',
                onPressed: _openRemoteTreeDrawer,
                icon: const Icon(Icons.menu),
              ),
        actions: [
          if (ModalRoute.of(context)?.impliesAppBarDismissal == true)
            IconButton(
              tooltip: '浏览远程日记',
              onPressed: _openRemoteTreeDrawer,
              icon: const Icon(Icons.menu),
            ),
          IconButton(
            tooltip: desktopShortcutTooltip(
                context, '搜索日记', DesktopShortcutActionType.searchPage),
            onPressed: _openSearch,
            icon: const Icon(Icons.search),
          ),
          // 日记的拉取 / 上传都已经自动执行，这里只保留异常状态灯。
          SyncStatusButton(
            modules: const [SyncModule.diary],
            onPressed: _openSyncCenter,
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(child: LayoutBuilder(builder: _workspace)),
          ValueListenableBuilder<double>(
            valueListenable: _search.progress,
            builder: (context, value, child) {
              if (value >= 1.0 || !_search.isLoading) {
                return const SizedBox.shrink();
              }
              return Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                color: context.wallpaperFill(colorScheme.surfaceContainerHigh),
                child: Row(
                  children: [
                    Icon(Icons.search,
                        size: 16, color: colorScheme.onSurfaceVariant),
                    const SizedBox(width: 8),
                    Expanded(
                      child: LinearProgressIndicator(
                        value: value > 0 ? value : null,
                        minHeight: 4,
                        borderRadius: AppRadius.gridAll,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      value > 0 ? '${(value * 100).toInt()}%' : '准备中...',
                      style: AppText.caption.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}

class _RemoteFileNode {
  final String name;
  final String path;
  bool isFile;
  final Map<String, _RemoteFileNode> children;
  List<_RemoteFileNode> sortedChildren;

  _RemoteFileNode({
    required this.name,
    required this.path,
    required this.isFile,
  })  : children = <String, _RemoteFileNode>{},
        sortedChildren = const [];
}

class _CalendarPickerSheet extends StatefulWidget {
  const _CalendarPickerSheet({
    required this.selectedDate,
    required this.gDiaryDateKeys,
    required this.jDiaryDateKeys,
    required this.onDateSelected,
  });

  final DateTime selectedDate;
  final Set<String> gDiaryDateKeys;
  final Set<String> jDiaryDateKeys;
  final Function(DateTime) onDateSelected;

  @override
  State<_CalendarPickerSheet> createState() => _CalendarPickerSheetState();
}

class _CalendarPickerSheetState extends State<_CalendarPickerSheet> {
  late DateTime _calendarMonth;

  @override
  void initState() {
    super.initState();
    _calendarMonth = DateTime(
      widget.selectedDate.year,
      widget.selectedDate.month,
      1,
    );
  }

  void _changeMonth(int delta) {
    setState(() {
      _calendarMonth = DateTime(
        _calendarMonth.year,
        _calendarMonth.month + delta,
        1,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final year = _calendarMonth.year;
    final month = _calendarMonth.month;
    final firstDayOfMonth = DateTime(year, month, 1);
    final daysInMonth = DateTime(year, month + 1, 0).day;
    final startWeekday = firstDayOfMonth.weekday;
    final today = DateTime.now();
    final todayKey = DateFormat('yyyy-MM-dd').format(today);
    final selectedKey = DateFormat('yyyy-MM-dd').format(widget.selectedDate);

    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      decoration: BoxDecoration(
        color: AppSurfaces.of(context).overlay,
        borderRadius: const BorderRadius.vertical(top: AppRadius.rSheet),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 40,
            height: 4,
            decoration: BoxDecoration(
              color: colorScheme.onSurfaceVariant.withValues(alpha: 0.3),
              borderRadius: AppRadius.gridAll,
            ),
          ),
          const SizedBox(height: 16),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              IconButton(
                tooltip: '上个月',
                onPressed: () => _changeMonth(-1),
                icon: const Icon(Icons.chevron_left),
              ),
              Text(
                '$year年$month月',
                style: AppText.sectionTitle,
              ),
              IconButton(
                tooltip: '下个月',
                onPressed: () => _changeMonth(1),
                icon: const Icon(Icons.chevron_right),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: ['一', '二', '三', '四', '五', '六', '日']
                .map(
                  (d) => Expanded(
                    child: Center(
                      child: Text(
                        d,
                        style: AppText.caption.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                )
                .toList(),
          ),
          const SizedBox(height: 8),
          GridView.count(
            crossAxisCount: 7,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            childAspectRatio: 1.0,
            children: List.generate(42, (index) {
              final dayOffset = index - (startWeekday - 1);
              if (dayOffset < 0 || dayOffset >= daysInMonth) {
                return const SizedBox.shrink();
              }
              final day = dayOffset + 1;
              final date = DateTime(year, month, day);
              final dateKey = DateFormat('yyyy-MM-dd').format(date);
              final isSelected = dateKey == selectedKey;
              final isToday = dateKey == todayKey;
              final hasGDiary = widget.gDiaryDateKeys.contains(dateKey);
              final hasJDiary = widget.jDiaryDateKeys.contains(dateKey);
              final hasDiary = hasGDiary || hasJDiary;

              return GestureDetector(
                onTap: () => widget.onDateSelected(date),
                child: Container(
                  margin: const EdgeInsets.all(2),
                  decoration: BoxDecoration(
                    color: isSelected ? colorScheme.primaryContainer : null,
                    border: isToday
                        ? Border.all(color: colorScheme.primary, width: 1.5)
                        : null,
                    borderRadius: AppRadius.badgeAll,
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        '$day',
                        style: AppText.body.copyWith(
                          fontWeight:
                              isSelected ? FontWeight.bold : FontWeight.normal,
                          color: isSelected
                              ? colorScheme.onPrimaryContainer
                              : null,
                        ),
                      ),
                      if (hasDiary)
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            if (hasGDiary)
                              Container(
                                margin: const EdgeInsets.only(top: 2, right: 1),
                                width: 5,
                                height: 5,
                                decoration: const BoxDecoration(
                                  color: AppSemanticColors.identityGuaiGuai,
                                  shape: BoxShape.circle,
                                ),
                              ),
                            if (hasJDiary)
                              Container(
                                margin: const EdgeInsets.only(top: 2, left: 1),
                                width: 5,
                                height: 5,
                                decoration: const BoxDecoration(
                                  color: AppSemanticColors.identityJingJing,
                                  shape: BoxShape.circle,
                                ),
                              ),
                          ],
                        ),
                    ],
                  ),
                ),
              );
            }),
          ),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: const BoxDecoration(
                  color: AppSemanticColors.identityGuaiGuai,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 4),
              const Text('乖乖', style: AppText.caption),
              const SizedBox(width: 16),
              Container(
                width: 8,
                height: 8,
                decoration: const BoxDecoration(
                  color: AppSemanticColors.identityJingJing,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 4),
              const Text('晶晶', style: AppText.caption),
            ],
          ),
        ],
      ),
    );
  }
}
