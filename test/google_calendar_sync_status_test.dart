import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('关闭 Google 日历同步时使用正常中文提示', () {
    // 状态文案已随同步流程下沉到协调器与组合根，扫描整个 providers 目录，
    // 只读门面主文件会漏掉真正产生该提示的代码。
    final source = Directory('lib/providers')
        .listSync(recursive: true)
        .whereType<File>()
        .where((file) => file.path.endsWith('.dart'))
        .map((file) => file.readAsStringSync())
        .join('\n');

    expect(source, contains("'Google 日历同步已关闭'"));
    expect(source, isNot(contains('Google 鏃ュ巻鍚屾宸插叧闂?')));
  });
}
