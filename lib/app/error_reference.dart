import 'dart:convert';

/// 把异常折算成可在日志里搜索的短编号。
///
/// 编号只由作用域、异常文本与栈推导，不含原始内容，可以直接展示给用户。
String buildErrorReferenceCode({
  required String scope,
  required Object error,
  StackTrace? stackTrace,
}) {
  String errorText;
  try {
    errorText = error.toString();
  } catch (_) {
    errorText = error.runtimeType.toString();
  }
  final fingerprint = _errorFingerprint(
    '${_normalizedErrorScope(scope)}|$errorText|${stackTrace ?? ''}',
  ).toRadixString(16).toUpperCase().padLeft(8, '0');
  return '${_normalizedErrorScope(scope)}-$fingerprint';
}

/// 把用户贴回来的编号规范化；格式不符时返回兜底编号。
String normalizeErrorReferenceCode(String value) {
  final normalized = value.trim().toUpperCase();
  final match = RegExp(r'^[A-Z][A-Z0-9]{0,7}-[0-9A-F]{8}$').firstMatch(
    normalized,
  );
  return match?.group(0) ?? 'ERR-00000000';
}

String _normalizedErrorScope(String scope) {
  final normalized = scope.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
  if (normalized.isEmpty) return 'ERR';
  return normalized.length > 8 ? normalized.substring(0, 8) : normalized;
}

int _errorFingerprint(String value) {
  var hash = 0x811C9DC5;
  for (final byte in utf8.encode(value)) {
    hash ^= byte;
    hash = (hash * 0x01000193) & 4294967295;
  }
  return hash;
}
