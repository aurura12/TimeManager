import 'package:material_ui/material_ui.dart';

import '../services/home_widget_service.dart';
import 'global_search_screen.dart';
import 'home_screen.dart';
import 'invalid_home_widget_action_screen.dart';
import 'sync_center_screen.dart';

/// 把小组件动作映射到具体页面。
///
/// 放在 screens 层，让 HomeWidgetActionRouter 只负责路由编排，
/// 不反向依赖任何界面。
Widget buildHomeWidgetActionScreen(HomeWidgetAction action) {
  return switch (action) {
    HomeWidgetAction.todayRecords => const HomeScreen(),
    HomeWidgetAction.search => const GlobalSearchScreen(),
    HomeWidgetAction.syncCenter => const SyncCenterScreen(),
    HomeWidgetAction.invalid => const InvalidHomeWidgetActionScreen(),
  };
}
