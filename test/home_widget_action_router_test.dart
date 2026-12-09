import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:time_manager/services/home_widget_action_router.dart';
import 'package:time_manager/services/home_widget_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late GlobalKey<NavigatorState> navigatorKey;
  late List<String> calls;

  setUp(() {
    navigatorKey = GlobalKey<NavigatorState>();
    calls = <String>[];
  });

  Future<void> pumpApp(WidgetTester tester) {
    return tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigatorKey,
        home: const Scaffold(body: Text('root')),
      ),
    );
  }

  HomeWidgetActionRequest requestFor(HomeWidgetAction action) {
    if (action == HomeWidgetAction.invalid) {
      return HomeWidgetActionRequest(
        uri: Uri.parse('app://widget/invalid'),
        action: action,
      );
    }
    return HomeWidgetService.parseActionUri(
      HomeWidgetService.actionUri(action),
    )!;
  }

  Widget buildScreen(HomeWidgetAction action) {
    calls.add('build:${action.name}');
    return Scaffold(body: Text('screen-${action.name}'));
  }

  testWidgets('todayRecords 先回到今天，再打开页面', (tester) async {
    await pumpApp(tester);

    unawaited(
      HomeWidgetActionRouter.dispatch(
        navigator: navigatorKey.currentState!,
        request: requestFor(HomeWidgetAction.todayRecords),
        onTodayRecords: () => calls.add('today'),
        screenBuilder: buildScreen,
      ),
    );
    await tester.pumpAndSettle();

    expect(calls, ['today', 'build:todayRecords']);
    expect(find.text('screen-todayRecords'), findsOneWidget);
  });

  testWidgets('search 与 syncCenter 分别打开对应页面', (tester) async {
    await pumpApp(tester);

    unawaited(
      HomeWidgetActionRouter.dispatch(
        navigator: navigatorKey.currentState!,
        request: requestFor(HomeWidgetAction.search),
        onTodayRecords: () => calls.add('today'),
        screenBuilder: buildScreen,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('screen-search'), findsOneWidget);

    navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();

    unawaited(
      HomeWidgetActionRouter.dispatch(
        navigator: navigatorKey.currentState!,
        request: requestFor(HomeWidgetAction.syncCenter),
        onTodayRecords: () => calls.add('today'),
        screenBuilder: buildScreen,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('screen-syncCenter'), findsOneWidget);
    expect(calls, ['build:search', 'build:syncCenter']);
  });

  testWidgets('invalid 打开兜底页面且不触发回到今天', (tester) async {
    await pumpApp(tester);

    unawaited(
      HomeWidgetActionRouter.dispatch(
        navigator: navigatorKey.currentState!,
        request: requestFor(HomeWidgetAction.invalid),
        onTodayRecords: () => calls.add('today'),
        screenBuilder: buildScreen,
      ),
    );
    await tester.pumpAndSettle();

    expect(calls, ['build:invalid']);
    expect(find.text('screen-invalid'), findsOneWidget);
  });
}
