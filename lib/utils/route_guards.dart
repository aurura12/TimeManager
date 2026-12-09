import 'package:material_ui/material_ui.dart';

/// 根层 Esc 只允许关闭真正可关闭的顶层弹层。
///
/// 页面路由（例如添加/编辑表单）即使可以 pop，也不能被这个快捷键
/// 当作临时弹层关闭；输入框中的 Esc 因此不会静默丢弃整页表单。
bool isDismissiblePopupRoute(Route<dynamic>? route) {
  return route is PopupRoute && route.isCurrent && route.barrierDismissible;
}
