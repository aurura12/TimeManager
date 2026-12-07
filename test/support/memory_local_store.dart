import 'package:time_manager/services/local_store.dart';

/// 测试用的内存实现：不碰平台通道，行为与 SharedPreferences 对齐
/// （类型不匹配时读取返回 null，写入成功返回 true）。
class MemoryLocalStore implements LocalStore {
  MemoryLocalStore([Map<String, Object?>? initial]) : _values = {...?initial};

  final Map<String, Object?> _values;

  Map<String, Object?> get snapshot => Map.unmodifiable(_values);

  @override
  String? getString(String key) {
    final value = _values[key];
    return value is String ? value : null;
  }

  @override
  Future<bool> setString(String key, String value) async {
    _values[key] = value;
    return true;
  }

  @override
  List<String>? getStringList(String key) {
    final value = _values[key];
    return value is List<String> ? List<String>.from(value) : null;
  }

  @override
  Future<bool> setStringList(String key, List<String> value) async {
    _values[key] = List<String>.from(value);
    return true;
  }

  @override
  bool? getBool(String key) {
    final value = _values[key];
    return value is bool ? value : null;
  }

  @override
  Future<bool> setBool(String key, bool value) async {
    _values[key] = value;
    return true;
  }

  @override
  int? getInt(String key) {
    final value = _values[key];
    return value is int ? value : null;
  }

  @override
  Future<bool> setInt(String key, int value) async {
    _values[key] = value;
    return true;
  }

  @override
  Future<bool> setDouble(String key, double value) async {
    _values[key] = value;
    return true;
  }

  @override
  Object? get(String key) => _values[key];

  @override
  bool containsKey(String key) => _values.containsKey(key);

  @override
  Future<bool> remove(String key) async {
    _values.remove(key);
    return true;
  }
}
