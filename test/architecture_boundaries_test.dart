import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 源码守卫：保持单向依赖。
///
/// screens/widgets → providers → services → models
/// 服务层一旦回头 import Provider，编排逻辑就再也无法脱离状态层测试。
/// 需要宿主状态时，在 providers/adapters/ 下写适配器，把能力传进服务。
void main() {
  final servicesDir = Directory('lib/services');
  final modelsDir = Directory('lib/models');

  List<File> dartFilesIn(Directory dir) => dir
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('.dart'))
      .toList();

  /// 取出文件里所有 import/export 的目标。
  Iterable<String> dependencyTargets(File file) => file
      .readAsLinesSync()
      .where((line) =>
          line.trimLeft().startsWith('import ') ||
          line.trimLeft().startsWith("export "))
      .toList();

  test('服务层不得依赖 providers', () {
    final violations = <String>[];
    for (final file in dartFilesIn(servicesDir)) {
      for (final line in dependencyTargets(file)) {
        if (line.contains("providers/") ||
            line.contains('package:time_manager/providers')) {
          violations.add('${file.path}: $line');
        }
      }
    }
    expect(
      violations,
      isEmpty,
      reason: '服务层不允许依赖表现层，请把 Provider 相关逻辑放到 lib/providers/adapters/：\n'
          '${violations.join('\n')}',
    );
  });

  test('模型层不得依赖 services 或 providers', () {
    final violations = <String>[];
    for (final file in dartFilesIn(modelsDir)) {
      for (final line in dependencyTargets(file)) {
        if (line.contains("services/") ||
            line.contains("providers/") ||
            line.contains('package:time_manager/services') ||
            line.contains('package:time_manager/providers')) {
          violations.add('${file.path}: $line');
        }
      }
    }
    expect(
      violations,
      isEmpty,
      reason: '模型层必须是最底层的纯数据，不允许依赖服务或表现层：\n'
          '${violations.join('\n')}',
    );
  });
}
