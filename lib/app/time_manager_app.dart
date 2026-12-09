import 'dart:async';

import 'dart:io';
import 'package:home_widget/home_widget.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:time_manager/providers/theme_mode_provider.dart';
import 'package:time_manager/providers/background_image_provider.dart';
import '../providers/menu_bar_provider.dart';
import 'package:time_manager/theme/app_scroll_behavior.dart';
import 'package:time_manager/theme/app_theme.dart';
import '../models/time_block_reminder.dart';
import '../contracts/schedule_actions.dart';
import '../contracts/sync_actions.dart';
import '../providers/time_provider.dart';
import 'package:time_manager/screens/main_screen.dart';
import '../screens/check_in_screen.dart';
import '../screens/diary_screen.dart';
import '../screens/global_search_screen.dart';
import '../services/app_log_service.dart';
import '../services/check_in_reminder_service.dart';
import '../services/diary_reminder_service.dart';
import '../screens/home_widget_action_screens.dart';
import '../services/home_widget_action_router.dart';
import '../services/home_widget_service.dart';
import '../services/reminder_platform.dart';
import '../services/time_block_reminder_service.dart';
import '../utils/local_day_range.dart';
import '../utils/route_guards.dart';
import '../utils/time_block_reminder_plan.dart';
import '../widgets/app_root_shell.dart';
import '../widgets/desktop_shortcut_host.dart';
import '../widgets/background_image_layer.dart';
import '../widgets/home_widget_appearance_sync.dart';

final GlobalKey<NavigatorState> rootNavigatorKey = GlobalKey<NavigatorState>();

/// 供时间块提醒读取「今天 + 未来两天」的槽位快照。
///
/// 返回 null 表示数据尚未就绪（初始化中 / 身份切换 / 正在查看对方日程）：
/// 服务会原样保留现有排程，不能把「读不到」当成「没有事件」。
List<TimeBlockReminderDay>? timeBlockReminderDays(TimeProvider provider) {
  if (!provider.shellStatus.isInitialLoadFinished) return null;
  if (!provider.shellStatus.isTimeBlockReminderSourceReady) return null;
  final today = localDayOf(DateTime.now());
  return <TimeBlockReminderDay>[
    for (var offset = 0; offset < timeBlockReminderDayCount; offset++)
      TimeBlockReminderDay(
        date: today.add(Duration(days: offset)),
        slots: provider.scheduleQuery.getSlotsForDate(
              provider.scheduleActions.dateKeyFor(today.add(Duration(days: offset))),
            ) ??
            const [],
      ),
  ];
}

class _RootRouteTracker extends NavigatorObserver {
  Route<dynamic>? _topRoute;

  Route<dynamic>? get topRoute => _topRoute;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _topRoute = route;
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _topRoute = previousRoute;
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (_topRoute == route) _topRoute = previousRoute;
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    if (_topRoute == oldRoute || oldRoute == null) _topRoute = newRoute;
  }
}

class TimeManagerApp extends StatefulWidget {
  const TimeManagerApp({super.key});

  @override
  State<TimeManagerApp> createState() => _TimeManagerAppState();
}

class _TimeManagerAppState extends State<TimeManagerApp> {
  StreamSubscription<Uri?>? _homeWidgetClicks;
  HomeWidgetActionRequest? _pendingHomeWidgetAction;
  bool _pendingDiaryReminderRoute = false;
  bool _pendingCheckInReminderRoute = false;
  DateTime? _pendingTimeBlockReminderDate;
  final _RootRouteTracker _rootRouteTracker = _RootRouteTracker();
  final _mainScreenKey = GlobalKey<MainScreenState>();
  static const _desktopCommands =
      MethodChannel('time_manager/desktop_commands');

  @override
  void initState() {
    super.initState();
    // 菜单栏「退出」要求先落盘再终止进程。
    final menuBar = context.read<MenuBarProvider?>();
    menuBar?.onQuitRequested = () async {
      await context.read<SyncActions>().onAppBackgrounded();
    };
    if (Platform.isMacOS) {
      _desktopCommands.setMethodCallHandler((call) async {
        if (call.method == 'openSettings') {
          _mainScreenKey.currentState?.openSettings();
        }
      });
    }
    // home_widget 只在 Android 注册小组件点击通道；其他平台不触碰该
    // platform channel，避免启动时出现 MissingPluginException。
    if (Platform.isAndroid) {
      _homeWidgetClicks = HomeWidget.widgetClicked.listen(
        _handleHomeWidgetUri,
        onError: (Object error, StackTrace stackTrace) {
          debugPrint('监听小组件动作失败: $error');
        },
      );
      WidgetsBinding.instance.addPostFrameCallback((_) {
        unawaited(_readInitialHomeWidgetUri());
      });

      // 提醒：绑定各自的点击路由并读取冷启动来源。
      // registerTapHandler 会补发「初始化早于本次绑定」时收到的点击；
      // 插件只能初始化一次，所以冷启动读取由 ReminderPlatform 统一负责。
      DiaryReminderService.bindTapHandler(_openDiaryFromReminder);
      CheckInReminderService.bindTapHandler(_openCheckInFromReminder);
      TimeBlockReminderService.bindTapHandler(_openTimeBlockFromReminder);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        unawaited(_readInitialReminderLaunch());
      });
    }
  }

  @override
  void dispose() {
    if (Platform.isMacOS) _desktopCommands.setMethodCallHandler(null);
    _homeWidgetClicks?.cancel();
    super.dispose();
  }

  Future<void> _readInitialHomeWidgetUri() async {
    try {
      final uri = await HomeWidget.initiallyLaunchedFromHomeWidget();
      if (mounted) _handleHomeWidgetUri(uri);
    } catch (error) {
      debugPrint('读取小组件启动动作失败: $error');
    }
  }

  void _handleHomeWidgetUri(Uri? uri) {
    final request = HomeWidgetService.parseActionUri(uri);
    if (request == null) return;

    _pendingHomeWidgetAction = request;
    _dispatchPendingHomeWidgetAction();
  }

  void _dispatchPendingHomeWidgetAction() {
    final request = _pendingHomeWidgetAction;
    if (request == null || !mounted) return;

    final navigator = rootNavigatorKey.currentState;
    if (navigator == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _dispatchPendingHomeWidgetAction();
      });
      return;
    }

    _pendingHomeWidgetAction = null;
    unawaited(
      HomeWidgetActionRouter.dispatch(
        navigator: navigator,
        request: request,
        onTodayRecords: () =>
            context.read<ScheduleActions>().goToDate(DateTime.now()),
        screenBuilder: buildHomeWidgetActionScreen,
      ),
    );
  }

  /// 通知冷启动跳转。两类提醒共用同一个入口，按 payload 分发到已注册的路由。
  Future<void> _readInitialReminderLaunch() async {
    try {
      await ReminderPlatform.handleColdStartNavigation();
    } catch (error, stackTrace) {
      AppLogService.instance.warning(
        '读取提醒启动动作失败',
        source: DiaryReminderService.logSource,
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  void _openDiaryFromReminder() {
    _pendingDiaryReminderRoute = true;
    _dispatchPendingDiaryReminderRoute();
  }

  /// 打卡提醒的点击落点。
  ///
  /// 刻意 push 打卡首页而不是某个目标的详情页：`CheckInScreen` 无参、自带
  /// `CheckInSyncService`，冷启动时也能直接打开；而详情页需要先异步查出目标并
  /// 自己构造 syncService，冷启动路径很容易失败。payload 里的 goalId 只用于
  /// 日志定位，不参与路由。
  void _openCheckInFromReminder(String? _) {
    _pendingCheckInReminderRoute = true;
    _dispatchPendingCheckInReminderRoute();
  }

  void _dispatchPendingCheckInReminderRoute() {
    if (!_pendingCheckInReminderRoute || !mounted) return;

    final navigator = rootNavigatorKey.currentState;
    if (navigator == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _dispatchPendingCheckInReminderRoute();
      });
      return;
    }

    _pendingCheckInReminderRoute = false;
    unawaited(navigator.push<void>(
      MaterialPageRoute<void>(
        settings: const RouteSettings(name: '/check-in-reminder'),
        builder: (_) => const CheckInScreen(),
      ),
    ));
  }

  /// 点通知后 push 一个独立的日记页路由，而不是切换底部 Tab。
  /// 与 HomeWidgetActionRouter 同一范式：返回时仍回到点通知前的页面，
  /// 也不需要给 MainScreen 的内部状态开口子。
  void _dispatchPendingDiaryReminderRoute() {
    if (!_pendingDiaryReminderRoute || !mounted) return;

    final navigator = rootNavigatorKey.currentState;
    if (navigator == null) {
      // 导航器还没就绪（冷启动时可能早于首帧），下一帧重试
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _dispatchPendingDiaryReminderRoute();
      });
      return;
    }

    _pendingDiaryReminderRoute = false;
    unawaited(navigator.push<void>(
      MaterialPageRoute<void>(
        settings: const RouteSettings(name: '/diary-reminder'),
        builder: (_) => const DiaryScreen(),
      ),
    ));
  }

  /// 时间块提醒的点击落点：切到「记录」页并跳到事件所在日期。
  void _openTimeBlockFromReminder(TimeBlockReminderTap tap) {
    final date = tap.date;
    if (date == null) return;
    _pendingTimeBlockReminderDate = date;
    _dispatchPendingTimeBlockReminderRoute();
  }

  void _dispatchPendingTimeBlockReminderRoute() {
    if (!mounted) return;
    final date = _pendingTimeBlockReminderDate;
    if (date == null) return;

    final navigator = rootNavigatorKey.currentState;
    if (navigator == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _dispatchPendingTimeBlockReminderRoute();
      });
      return;
    }

    _pendingTimeBlockReminderDate = null;
    // 点击可能发生在日记 / 搜索等 push 路由上：先回根路由再切 Tab。
    navigator.popUntil((route) => route.isFirst);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _mainScreenKey.currentState?.openRecordAtDate(date);
    });
  }

  @override
  Widget build(BuildContext context) {
    final themeSettings = context.watch<ThemeModeProvider>();
    final backgroundImage = context.watch<BackgroundImageProvider>();
    return MaterialApp(
      navigatorKey: rootNavigatorKey,
      // 桌面端给所有纵向列表挂常显滚动条；移动端不受影响。
      scrollBehavior: const AppScrollBehavior(),
      navigatorObservers: <NavigatorObserver>[_rootRouteTracker],
      theme: AppTheme.light(
        seedColor: themeSettings.themeColor,
        backgroundEnabled: backgroundImage.isActive,
        surfaceOpacity: backgroundImage.surfaceOpacity,
      ),
      darkTheme: AppTheme.dark(
        seedColor: themeSettings.themeColor,
        backgroundEnabled: backgroundImage.isActive,
        surfaceOpacity: backgroundImage.surfaceOpacity,
      ),
      themeMode: themeSettings.themeMode,
      // material_ui 自带的 delegates 已含 Cupertino 与 Widgets 两套，
      // 与 flutter_localizations 的旧三件套类型不兼容，不能混用。
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      supportedLocales: const [
        Locale('zh', 'CN'),
        Locale('en', 'US'),
      ],
      // 放在 Navigator 外层，保证 Dialog/BottomSheet 等临时路由也能用
      // Esc 关闭；HomeScreen 内层还会处理日期面板、刷子和时间选择。
      builder: (context, child) => DesktopShortcutHost(
        pageScoped: false,
        onOpenSettings: () => _mainScreenKey.currentState?.openSettings(),
        isAvailable: (action) {
          // 菜单栏面板或只剩图标时，快捷键不能作用到不可见的主界面。
          // Esc 例外：面板自身用 Esc 收起。
          final menuBar = context.read<MenuBarProvider?>();
          if (action != DesktopShortcutActionType.escape &&
              !(menuBar?.isMainSurfaceActive ?? true)) {
            return false;
          }
          return action == DesktopShortcutActionType.escape ||
              _rootRouteTracker.topRoute?.isFirst == true;
        },
        onOpenSearch: () {
          final navigator = rootNavigatorKey.currentState;
          if (navigator == null) return;
          navigator.push(
            MaterialPageRoute(
              settings: const RouteSettings(name: 'global-search'),
              builder: (_) => const GlobalSearchScreen(),
            ),
          );
        },
        onEscapeWithContext: (_) {
          final navigator = rootNavigatorKey.currentState;
          final topRoute = _rootRouteTracker.topRoute;
          if (navigator == null ||
              !navigator.canPop() ||
              !isDismissiblePopupRoute(topRoute)) {
            return false;
          }
          // 不以焦点所在路由作为关闭条件：部分弹层不会主动抢焦点，
          // 但只要顶层确实是可关闭 PopupRoute，Esc 就应保持可用。
          navigator.pop();
          return true;
        },
        child: HomeWidgetAppearanceSync(
          seedColor: themeSettings.themeColor,
          followsSystem: themeSettings.themeMode == ThemeMode.system,
          child: BackgroundImageLayer(
            child: child ?? const SizedBox.shrink(),
          ),
        ),
      ),
      home: AppRootShell(child: MainScreen(key: _mainScreenKey)),
    );
  }
}
