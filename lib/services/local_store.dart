import 'package:shared_preferences/shared_preferences.dart';

/// 键值持久化的端口。
///
/// 状态层只依赖这个抽象：生产用 SharedPreferences 实现，测试可以换成内存实现，
/// 不必再装插件或 mock 平台通道。
///
/// 读操作是同步的——实现必须从已加载的状态直接返回（SharedPreferences 的实例
/// 本身就是缓存，内存实现是一张表）。异步只留给真正落盘的写操作。
abstract class LocalStore {
  String? getString(String key);
  Future<bool> setString(String key, String value);

  List<String>? getStringList(String key);
  Future<bool> setStringList(String key, List<String> value);

  bool? getBool(String key);
  Future<bool> setBool(String key, bool value);

  int? getInt(String key);
  Future<bool> setInt(String key, int value);

  Future<bool> setDouble(String key, double value);

  /// 读任意已存值（迁移 / 快照回滚用）。
  Object? get(String key);

  bool containsKey(String key);

  Future<bool> remove(String key);
}

/// [LocalStore] 的 SharedPreferences 实现。
class SharedPreferencesStore implements LocalStore {
  SharedPreferencesStore(this._prefs);

  static Future<SharedPreferencesStore> open() async =>
      SharedPreferencesStore(await SharedPreferences.getInstance());

  final SharedPreferences _prefs;

  @override
  String? getString(String key) => _prefs.getString(key);

  @override
  Future<bool> setString(String key, String value) =>
      _prefs.setString(key, value);

  @override
  List<String>? getStringList(String key) => _prefs.getStringList(key);

  @override
  Future<bool> setStringList(String key, List<String> value) =>
      _prefs.setStringList(key, value);

  @override
  bool? getBool(String key) => _prefs.getBool(key);

  @override
  Future<bool> setBool(String key, bool value) => _prefs.setBool(key, value);

  @override
  int? getInt(String key) => _prefs.getInt(key);

  @override
  Future<bool> setInt(String key, int value) => _prefs.setInt(key, value);

  @override
  Future<bool> setDouble(String key, double value) =>
      _prefs.setDouble(key, value);

  @override
  Object? get(String key) => _prefs.get(key);

  @override
  bool containsKey(String key) => _prefs.containsKey(key);

  @override
  Future<bool> remove(String key) => _prefs.remove(key);
}
