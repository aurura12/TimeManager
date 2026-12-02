import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:time_manager/models/check_in_goal.dart';
import 'package:time_manager/providers/desktop_layout_provider.dart';
import 'package:time_manager/theme/app_theme.dart';
import 'package:time_manager/theme/app_tokens.dart';
import 'package:time_manager/utils/platform_features.dart';
import 'package:time_manager/widgets/check_in_goal_board.dart';

CheckInGoal _goal(String id, String name) => CheckInGoal(
      id: id,
      ownerId: 'owner',
      ownerEmail: 'owner@example.com',
      name: name,
      description: '',
      color: const Color(0xFF8BC34A),
      icon: Icons.fitness_center,
      period: CheckInPeriod.daily,
      targetCount: 1,
    );

Widget _board({
  required List<CheckInGoal> goals,
  String groupId = 'group',
  required void Function(String draggedId, String targetId) onReorder,
  required void Function(CheckInGoal goal, double? height) onHeightCommitted,
}) {
  return MaterialApp(
    theme: AppTheme.light(),
    home: Scaffold(
      body: Center(
        child: SizedBox(
          width: 1000,
          child: CheckInGoalBoard(
            goals: goals,
            groupId: groupId,
            widthOf: (_) => CheckInGoalCardWidth.half,
            heightOf: (_) => null,
            onReorder: onReorder,
            onHeightCommitted: onHeightCommitted,
            tileBuilder: (context, goal,
                {required dragHandle, double? minHeight}) {
              return Container(
                height: minHeight ?? 120,
                color: const Color(0xFFEEEEEE),
                padding: const EdgeInsets.all(8),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: Text(goal.name)),
                    dragHandle,
                  ],
                ),
              );
            },
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('半栏卡片等宽并排，整行卡片独占一行', (tester) async {
    if (!isDesktopPlatform) return;
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_board(
      goals: [_goal('g1', '单杠'), _goal('g2', '拉单杠')],
      onReorder: (_, __) {},
      onHeightCommitted: (_, __) {},
    ));

    final first = tester.widget<SizedBox>(
        find.byKey(const ValueKey<String>('check-in-goal-tile-g1')));
    final second = tester.widget<SizedBox>(
        find.byKey(const ValueKey<String>('check-in-goal-tile-g2')));
    expect(first.width, second.width);
    // 容器 1000 宽、16 间距：两张半栏卡各 492，且在同一行（y 相同）。
    expect(first.width, closeTo(492, 0.5));
    expect(
      tester
          .getTopLeft(
              find.byKey(const ValueKey<String>('check-in-goal-tile-g1')))
          .dy,
      tester
          .getTopLeft(
              find.byKey(const ValueKey<String>('check-in-goal-tile-g2')))
          .dy,
    );
  });

  testWidgets('拖动排序手柄投到另一张卡上会回调被拖与目标 id', (tester) async {
    if (!isDesktopPlatform) return;
    final calls = <(String, String)>[];
    await tester.pumpWidget(_board(
      goals: [_goal('g1', '单杠'), _goal('g2', '拉单杠')],
      onReorder: (dragged, target) => calls.add((dragged, target)),
      onHeightCommitted: (_, __) {},
    ));

    final grips = find.byTooltip('拖动排序');
    expect(grips, findsNWidgets(2));
    final targetCenter = tester
        .getCenter(find.byKey(const ValueKey<String>('check-in-goal-tile-g2')));

    final gesture = await tester.startGesture(tester.getCenter(grips.first));
    await tester.pump();
    await gesture.moveTo(targetCenter);
    await tester.pump(const Duration(milliseconds: 200));
    await gesture.up();
    await tester.pumpAndSettle();

    expect(calls, [('g1', 'g2')]);
  });

  testWidgets('拖动底边把手提交更高的最小高度', (tester) async {
    if (!isDesktopPlatform) return;
    final heights = <double?>[];
    await tester.pumpWidget(_board(
      goals: [_goal('g1', '单杠')],
      onReorder: (_, __) {},
      onHeightCommitted: (goal, height) {
        expect(goal.id, 'g1');
        heights.add(height);
      },
    ));

    final handle = find.byTooltip('拖动调整高度，双击恢复默认');
    expect(handle, findsOneWidget);
    await tester.drag(handle, const Offset(0, 60));
    await tester.pumpAndSettle();

    expect(heights, hasLength(1));
    expect(heights.single, greaterThan(AppSizes.desktopCheckInGoalMinHeight));
    expect(heights.single,
        lessThanOrEqualTo(AppSizes.desktopCheckInGoalMaxHeight));
  });
}
