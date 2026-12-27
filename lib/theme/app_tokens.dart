/// 设计令牌 —— 只放"数值"。
///
/// 包含间距、圆角、控件高度、文字层级与动效时长/曲线；页面不得自己写字面量。
/// 这里不定义任何颜色，颜色分两处：
/// - 主题色 / 表面层级：`app_theme.dart`
/// - 身份色、分类色、图表色等语义色：`app_semantic_colors.dart`
///
/// 规则见 `docs/design-system.md`。
library;

import 'package:material_ui/material_ui.dart';

/// 间距。手机版只用这一套：4 / 8 / 12 / 16 / 24。
abstract final class AppSpacing {
  /// 4 —— 徽标内边距、图标与文字之间
  static const double xs = 4;

  /// 8 —— 紧邻控件之间
  static const double sm = 8;

  /// 12 —— 模块之间（紧凑）
  static const double md = 12;

  /// 16 —— 页面左右边距、卡片内边距、模块之间
  static const double lg = 16;

  /// 24 —— 区块之间
  static const double xl = 24;

  /// 手机版页面左右边距
  static const double pageHorizontal = lg;

  /// 列表 / 网格行之间的分隔高度
  static const double rowGap = sm;

  /// 20 —— 页面内模块之间的间距（我的页：趋势 / 时段 / 概览 / 统计）
  static const double block = 20;

  static const EdgeInsets page =
      EdgeInsets.symmetric(horizontal: pageHorizontal);
  static const EdgeInsets card = EdgeInsets.all(md);
  static const EdgeInsets cardComfortable = EdgeInsets.all(lg);
  static const EdgeInsets chip = EdgeInsets.symmetric(horizontal: sm);
  static const EdgeInsets sheet = EdgeInsets.fromLTRB(lg, md, lg, lg);
}

/// 圆角。按用途分档，不做"一刀切"。
abstract final class AppRadius {
  /// 4 —— 时间块、网格、极小控件
  static const double grid = 4;

  /// 6 —— 徽标、模板 chip、子分类条
  static const double badge = 6;

  /// 12 —— 普通按钮、输入框、分段控件
  static const double control = 12;

  /// 16 —— 普通卡片、面板
  static const double card = 16;

  /// 20 —— 底部面板、弹窗
  static const double sheet = 20;

  /// 0 —— 连续时间块的连接处（必须为 0，否则出现缺口）
  static const double joined = 0;

  static const Radius rGrid = Radius.circular(grid);
  static const Radius rBadge = Radius.circular(badge);
  static const Radius rControl = Radius.circular(control);
  static const Radius rCard = Radius.circular(card);
  static const Radius rSheet = Radius.circular(sheet);
  static const Radius rJoined = Radius.circular(joined);

  static const BorderRadius gridAll = BorderRadius.all(rGrid);
  static const BorderRadius badgeAll = BorderRadius.all(rBadge);
  static const BorderRadius controlAll = BorderRadius.all(rControl);
  static const BorderRadius cardAll = BorderRadius.all(rCard);
  static const BorderRadius sheetAll = BorderRadius.all(rSheet);

  /// 底部面板 / 弹窗：只有上方两角
  static const BorderRadius sheetTop = BorderRadius.vertical(top: rSheet);

  /// 日期选择器面板：底部两角
  static const BorderRadius panelBottom = BorderRadius.vertical(bottom: rCard);
}

/// 控件尺寸。
abstract final class AppSizes {
  /// 可点击控件最小高度（无障碍触摸目标）
  static const double minTapTarget = 48;

  /// 普通按钮高度
  static const double button = 44;

  /// 手机端事件栏：事件行 / 子事件行高度（比通用按钮矮一些，一屏能看更多事件）
  static const double phoneEventRow = 36;
  static const double phoneSubEventRow = 30;

  /// 输入框高度
  static const double input = 48;

  /// 小按钮 / 图标按钮的**视觉**尺寸。
  ///
  /// 触摸目标由 [minTapTarget] 保证，两者不要混用：视觉可以更紧凑，
  /// 但可点击区域不得小于 44。
  static const double iconButton = 40;

  /// 模板 / 分类 chip 高度
  static const double chip = 30;

  /// 菜单栏双转盘：单行高度（不小于最小触摸目标）
  static const double dialRowHeight = 44;

  /// 菜单栏双转盘：可见行数（中间一行 + 上下各三行）
  ///
  /// 浮层不占面板底部高度，所以一次能看 7 行；上下还有隐藏项时由
  /// 渐隐 + 箭头提示方向（见 [dialCueFade]）。
  static const int dialVisibleRows = 7;

  /// 菜单栏双转盘：两列之间的间距
  static const double dialColumnGap = 8;

  /// 菜单栏双转盘浮层宽度：两列并排，贴着选区弹出
  static const double dialOverlayWidth = 264;

  /// 菜单栏双转盘浮层高度（[dialVisibleRows] 行）
  static const double dialOverlayHeight = dialRowHeight * dialVisibleRows;

  /// 菜单栏双转盘浮层宽度下限：视口更窄时允许压到这个宽度
  static const double dialOverlayMinWidth = 200;

  /// 菜单栏双转盘浮层圆角与投影高度
  static const double dialOverlayElevation = 8;

  /// 菜单栏双转盘：上下「还有隐藏项」渐隐带高度
  static const double dialCueFade = dialRowHeight / 2;

  /// 菜单栏双转盘：方向箭头视觉尺寸（只做提示，不可点）
  static const double dialCueIcon = 12;

  /// 分段控件高度
  static const double segmented = 36;

  /// 列表行高
  static const double listRow = 52;

  /// AppBar 高度
  static const double appBar = 56;

  /// 底部导航高度
  static const double navBar = 68;

  /// 时间网格行高（10 分钟格，保持不变）
  static const double gridRow = 45;

  /// 时间网格左侧时间轴宽度
  static const double gridTimeAxis = 55;

  /// 「现在」小圆点标记的直径
  static const double nowMarkerSize = 7;

  /// 同步状态灯：顶栏图标与角标圆点
  static const double appBarActionIcon = 23;
  static const double statusDot = 8;

  /// 桌面端常显滚动条的粗细
  static const double scrollbarThickness = 8;

  /// 时间块边缘拖拽热区（桌面鼠标）
  static const double gridResizeMouseEdge = 8;

  /// 时间块边缘拖拽热区（触摸把手，实际还会被格宽收敛）
  static const double gridResizeTouchEdge = 32;

  /// 时间块边缘可见竖条宽 / 高
  static const double gridResizeBarWidth = 3;
  static const double gridResizeBarHeight = 18;

  /// 日期列间隔，包含两侧留白
  static const double dayGutter = 6;
  static const double dayDivider = 2;

  /// 描边宽度
  static const double border = 1;

  /// 顶部边界（导航栏）的细线
  static const double hairline = 1;

  /// 弹窗最大宽度（手机版）
  static const double dialogMaxWidth = 400;

  /// 桌面列表与编辑表单的内容宽度，避免控件铺满宽窗口。
  static const double desktopContentMaxWidth = 1080;
  static const double desktopFormMaxWidth = 640;

  /// 日记单栏的阅读宽度和左右对照所需的最小窗口宽度。
  static const double diaryColumnMaxWidth = 760;
  static const double diarySplitBreakpoint = 880;
  static const double diaryQuoteBorder = 3;
  static const double desktopTargetRowBreakpoint = 720;
  static const double desktopTargetProgressWidth = 240;

  /// 打卡页桌面布局：内容限宽（目标卡最多两列）、放大的地图高度、
  /// 目标卡最小列宽（再窄底部「补打卡 / 打卡」一行会挤）。
  static const double desktopCheckInContentMaxWidth = 1120;
  static const double desktopCheckInMapHeight = 440;
  static const double desktopCheckInGoalMinColumnWidth = 420;

  /// 打卡目标卡在桌面端可拖动的高度区间与底边拖拽条。
  static const double desktopCheckInGoalMinHeight = 180;
  static const double desktopCheckInGoalMaxHeight = 480;
  static const double desktopCheckInResizeHandleHeight = 14;
  static const double desktopCheckInResizeHandleWidth = 36;
  static const double desktopCheckInResizeHandleThickness = 4;

  /// 目标详情月历：窄屏一月、宽屏多月，日期格保留可点击面积。
  static const double targetCalendarMonthMinWidth = 308;
  static const double targetCalendarDaySize = 40;
  static const double targetCalendarStatusIcon = 12;
  static const double targetCalendarDetailMaxWidth = 480;

  /// 桌面出行统计：圆环为悬停加粗预留空间，图例按文字缩放分栏。
  static const double travelMetricWidth = 200;
  static const double travelLegendWidth = 196;
  static const double travelLegendRow = 34;
  static const double travelShareWidth = 64;
  static const double travelRingHole = 44;
  static const double travelRingStroke = 20;
  static const double travelRingSize =
      (travelRingHole + travelRingStroke + AppSpacing.xs) * 2;
  static const double travelRingLabel = 72;
  static const double travelOverviewHeight = travelRingSize + 2 * AppSpacing.lg;
  static const double travelOverviewMinHeight = 136;
  static const double travelOverviewMaxHeight = 288;
  static const double travelMonthlyMinWidth = 420;
  static const double travelGripLength = 36;
  static const double travelGripThickness = 4;

  /// 出行页表格与月历的桌面布局。
  static const double travelDateColumnWidth = 86;
  static const double travelMonthColumnWidth = 80;
  static const double travelCountColumnWidth = 50;
  static const double desktopTravelLayoutBreakpoint = 720;
  static const double desktopTravelDateColumnWidth = 144;
  static const double desktopTravelCountColumnWidth = 104;
  static const double desktopTravelRowHeight = 64;

  /// 出行表格桌面拖拽列宽：日期 / 地点 / 事件三列的最小宽度（显示时再乘文字缩放）。
  static const double travelDateColumnMinWidth = 96;
  static const double travelLocationColumnMinWidth = 72;
  static const double travelEventColumnMinWidth = 120;

  /// 未拖动时地点 / 事件按 2:3 分配剩余宽度，与旧的 Expanded(flex: 2/3) 等价。
  static const int travelLocationFlex = 2;
  static const int travelEventFlex = 3;
  static const double desktopTravelDetailsBreakpoint = 1280;
  static const double desktopTravelThreeMonthBreakpoint = 760;
  static const double desktopTravelTwoMonthBreakpoint = 540;
  static const double desktopTravelDetailsWidth = 320;
  static const double desktopTravelCalendarHeight = 720;
  static const double desktopTravelCalendarCellHeight = 96;

  /// 单月日号的最小占位：给「今天」的圆环留出直径，数字放大也不会挤掉农历。
  static const double travelCalendarDayNumberSize = 30;
  static const double desktopTravelMultiMonthCardHeight = 300;
  static const double desktopTravelMultiMonthToolbarHeight = 48;

  /// 桌面宽屏导航与可拖宽事件栏的布局边界。
  static const double desktopNavigationBreakpoint = 1000;
  static const double desktopNavigationWidth = 176;
  static const double desktopNavigationButtonHeight = 64;
  static const double desktopNavigationIcon = 28;
  static const double desktopCalendarMinWidth = 600;

  /// 我的页桌面布局：内容宽 900 - 页边距 48 - 概览列 300 - 栏间距 24 = 528，
  /// 趋势图还剩 528 宽才放得下 30 个日点。窗口 1000 + 侧栏 176 时内容只有
  /// 824，因此停在单列是刻意的。
  static const double desktopProfileTwoColumnBreakpoint = 900;
  static const double desktopProfileSummaryWidth = 300;
  static const double desktopProfilePeriodWidth = 520;
  static const double desktopProfileTrendChartHeight = 280;
  static const double desktopProfilePieMaxWidth = 520;

  /// 桌面端设置抽屉宽度（手机/平板沿用 Drawer 默认值）
  static const double desktopSettingsDrawerWidth = 380;

  /// 我的页趋势图高度（窄档）
  static const double profileTrendChartHeight = 220;

  /// 时段 TabBar 高度
  static const double tabBar = 45;
  static const double categoryPanelMinWidth = 100;
  static const double categoryPanelMaxWidth = 600;
  static const double desktopCategoryPanelDefaultWidth = 240;
  static const double phoneCategoryPanelMaxWidth = 120;

  /// 手机竖屏扣掉时间轴后，六个时间格与事件栏按 6:3 分配。
  /// 使用 Flutter 实际可用宽度，兼容同一台设备不同的系统显示大小。
  static double phoneCategoryPanelWidth(double width) =>
      ((width - gridTimeAxis) / 3)
          .clamp(categoryPanelMinWidth, phoneCategoryPanelMaxWidth)
          .toDouble();

  /// 标准字号下，含内边距与列间距的事件栏在 208 / 312 宽时分成两 / 三列。
  static const double desktopCategoryTileMinWidth = 96;

  /// 可视化取色面板及选中圆环。
  static const double colorPickerPlane = 160;
  static const double colorPickerIndicator = 20;
}

/// 文字层级。页面只引用语义层级，不自己写字号。
///
/// 这些 TextStyle 不带颜色，颜色由 Theme / colorScheme 决定；
/// 叠在实色块上的文字（如时间块标签）才显式给 [onColor]。
abstract final class AppText {
  /// 展示数字（统计卡片里的大数字）
  static const TextStyle display = TextStyle(
    fontSize: 24,
    fontWeight: FontWeight.w700,
    height: 1.1,
  );

  /// 页面标题（AppBar / 大标题）
  static const TextStyle pageTitle = TextStyle(
    fontSize: 20,
    fontWeight: FontWeight.w600,
    height: 1.3,
  );

  /// 模块标题
  static const TextStyle sectionTitle = TextStyle(
    fontSize: 16,
    fontWeight: FontWeight.w600,
    height: 1.3,
  );

  /// 正文
  static const TextStyle body = TextStyle(
    fontSize: 14,
    height: 1.4,
  );

  /// 辅助信息
  static const TextStyle caption = TextStyle(
    fontSize: 12,
    height: 1.35,
  );

  /// 网格文字（10 分钟格 / 时间轴）
  static const TextStyle gridLabel = TextStyle(
    fontSize: 11,
    fontWeight: FontWeight.w700,
    height: 1.1,
  );

  /// 标签 / 徽标文字
  static const TextStyle badge = TextStyle(
    fontSize: 11,
    fontWeight: FontWeight.w500,
    height: 1.2,
  );

  /// 按钮文字
  static const TextStyle button = TextStyle(
    fontSize: 14,
    fontWeight: FontWeight.w600,
    height: 1.2,
  );
}

/// 动效。全站只留一档转场时长，避免「这里该用几百毫秒」的漂移。
///
/// 减小动效由 `appMotionDuration(context, AppMotion.transition)` 统一降级为
/// `Duration.zero`，页面与组件都不要自己判断 `disableAnimations`。
abstract final class AppMotion {
  /// 200ms —— 切 Tab、切日期、列表条目进出的唯一转场时长（160–200ms 区间上限）。
  static const Duration transition = Duration(milliseconds: 200);

  /// 转场曲线：两头缓、中间快。
  ///
  /// 透明度的过渡不能用 `easeOutCubic`——它前 100ms 就走完 90%，整段淡入看起来
  /// 只是闪了一下。用 easeInOut 让变化均匀铺满全程，用户才看得出「内容换了一批」。
  static const Curve curve = Curves.easeInOutCubic;

  /// 8 —— 新增列表条目入场时向上位移的像素，纯装饰、不影响布局。
  static const double listEnterOffset = 8;
}
