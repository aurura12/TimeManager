import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:time_manager/widgets/profile/update_dialogs.dart';

Future<void> _pumpHost(
  WidgetTester tester, {
  required Future<bool> Function() openReleasePage,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showUpdateDownloadFailedDialog(
              context,
              version: '1.0.0',
              openReleasePage: openReleasePage,
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  testWidgets('打开发布页失败时由页面提示', (tester) async {
    var opened = false;
    await _pumpHost(tester, openReleasePage: () async {
      opened = true;
      return false;
    });

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('下载失败'), findsOneWidget);

    await tester.tap(find.text('打开发布页'));
    await tester.pumpAndSettle();

    expect(opened, isTrue);
    expect(find.text('下载失败'), findsNothing);
    expect(find.text('无法打开发布页，请稍后重试'), findsOneWidget);
  });

  testWidgets('打开发布页成功时不提示', (tester) async {
    await _pumpHost(tester, openReleasePage: () async => true);

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开发布页'));
    await tester.pumpAndSettle();

    expect(find.text('无法打开发布页，请稍后重试'), findsNothing);
  });

  testWidgets('取消不调用打开发布页', (tester) async {
    var opened = false;
    await _pumpHost(tester, openReleasePage: () async {
      opened = true;
      return true;
    });

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();

    expect(opened, isFalse);
    expect(find.text('下载失败'), findsNothing);
  });
}
