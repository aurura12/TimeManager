import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 从 `ClassName(` 处取到配对右括号之间的文本。
String _balancedBlock(String source, int openIndex) {
  var depth = 0;
  for (var i = openIndex; i < source.length; i++) {
    final char = source[i];
    if (char == '(') depth++;
    if (char == ')' && --depth == 0) {
      return source.substring(openIndex, i + 1);
    }
  }
  throw StateError('括号不配对：$openIndex');
}

/// 对照门面接线，返回（缺失端口, 空闭包端口, 检查的端口总数）。
({List<String> missing, List<String> empty, int checked}) _findWiringProblems(
  String facade,
  Map<String, String> sources,
) {
  final missing = <String>[];
  final empty = <String>[];
  var checked = 0;

  for (final entry in sources.entries) {
    final name = entry.key;
    final source = entry.value;
    final classStart = source.indexOf('class $name');
    final classEnd = source.indexOf('\n}', classStart);
    final classBody = source.substring(classStart, classEnd);

    // 构造参数与字段一一对应：required this.foo / this.foo。
    final fields = <String>[];
    for (final match in RegExp(r'\bthis\.(\w+)').allMatches(classBody)) {
      fields.add(match.group(1)!);
    }
    if (fields.isEmpty) continue;
    checked += fields.length;

    final wiredAt = facade.indexOf('$name(');
    if (wiredAt < 0) {
      missing.add('$name（门面没有接线）');
      continue;
    }
    final wired = _balancedBlock(facade, wiredAt);
    for (final field in fields) {
      if (!RegExp('\\b$field:').hasMatch(wired)) {
        missing.add('$name.$field');
        continue;
      }
      // 空箭头块是漏接的典型形态；显式返回值（如 => false）是有意门禁，不算。
      if (RegExp(
        '\\b$field:\\s*\\([^)]*\\)\\s*(async\\s*)?\\{\\s*\\}',
      ).hasMatch(wired)) {
        empty.add('$name.$field');
      }
    }
  }
  return (missing: missing, empty: empty, checked: checked);
}

const _fakeClass = '''
class FakeEffects {
  const FakeEffects({
    required this.good,
    required this.empty,
    required this.absent,
  });

  final void Function() good;
  final void Function() empty;
  final void Function() absent;
}
''';

void main() {
  test('守卫自检：缺端口与空闭包都能被抓到', () {
    final sources = {'FakeEffects': _fakeClass};

    final clean = _findWiringProblems(
      'FakeEffects(good: () => 1, empty: () => 2, absent: () => 3);',
      sources,
    );
    expect(clean.missing, isEmpty);
    expect(clean.empty, isEmpty);
    expect(clean.checked, 3);

    final broken = _findWiringProblems(
      'FakeEffects(good: () => 1, empty: () {}, absent: () => 3);',
      sources,
    );
    expect(broken.empty, contains('FakeEffects.empty'));

    final missing = _findWiringProblems(
      'FakeEffects(good: () => 1, empty: () => 2);',
      sources,
    );
    expect(missing.missing, contains('FakeEffects.absent'));
  });

  test('所有 Effects/Callbacks 端口都在门面接线且不是空实现', () {
    // 组合根已迁到 part 文件，接线分布在 time_provider*.dart 全部片段里，
    // 只读主文件会把「已接线」误报成「缺失」。
    final facade = Directory('lib/providers')
        .listSync()
        .whereType<File>()
        .where((file) =>
            file.path.endsWith('time_provider.dart') ||
            file.path.endsWith('time_provider_assembly.dart'))
        .map((file) => file.readAsStringSync())
        .join('\n');
    final sources = <String, String>{};
    for (final file in Directory('lib').listSync(recursive: true)) {
      if (file is! File || !file.path.endsWith('.dart')) continue;
      final source = file.readAsStringSync();
      for (final match in RegExp(
        r'class\s+(\w+(?:Effects|Callbacks))\b',
      ).allMatches(source)) {
        sources[match.group(1)!] = source;
      }
    }
    expect(sources.isNotEmpty, isTrue, reason: '没有找到任何 Effects 类');

    final result = _findWiringProblems(facade, sources);
    // 防止正则因格式变化而悄悄漏扫，导致守卫形同虚设。
    expect(result.checked, greaterThan(300));

    expect(
      result.missing,
      isEmpty,
      reason: '端口在门面接线中缺失：${result.missing.join(', ')}',
    );
    expect(
      result.empty,
      isEmpty,
      reason: '端口被接成空闭包：${result.empty.join(', ')}',
    );
  });
}
