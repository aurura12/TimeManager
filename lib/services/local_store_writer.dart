import 'local_store.dart';

/// 一次待写入的偏好项。
class PreferenceWrite {
  const PreferenceWrite(this.key, this.value);

  PreferenceWrite.string(this.key, String this.value);
  PreferenceWrite.stringList(this.key, List<String> this.value);
  PreferenceWrite.intValue(this.key, int this.value);
  PreferenceWrite.boolValue(this.key, bool this.value);
  PreferenceWrite.doubleValue(this.key, double this.value);

  final String key;

  /// String、String 列表、int、bool 或 double 之一。
  final Object value;
}

/// 按顺序写一组偏好，并在每次写入前后检查「还能不能继续写」。
///
/// 落盘顺序和中断点是同步语义的一部分：应用切后台、身份切换、覆盖事务
/// 进行中都不允许继续写。把这套交错检查收在这里，调用方只描述要写什么。
class LocalStoreWriter {
  const LocalStoreWriter({
    required this.store,
    required this.canPersist,
  });

  final LocalStore store;

  /// 每次写入前后都会调用；返回 false 表示必须立刻中止（已写入的部分保留）。
  final bool Function() canPersist;

  /// 依次写入；任一步被中断或写入失败即返回 false。
  Future<bool> writeAll(Iterable<PreferenceWrite> writes) async {
    for (final write in writes) {
      if (!canPersist()) return false;
      final value = write.value;
      final bool ok;
      if (value is String) {
        ok = await store.setString(write.key, value);
      } else if (value is List<String>) {
        ok = await store.setStringList(write.key, value);
      } else if (value is int) {
        ok = await store.setInt(write.key, value);
      } else if (value is bool) {
        ok = await store.setBool(write.key, value);
      } else if (value is double) {
        ok = await store.setDouble(write.key, value);
      } else {
        throw ArgumentError.value(
          value,
          'value',
          '不支持的偏好值类型：${value.runtimeType}',
        );
      }
      if (!ok || !canPersist()) return false;
    }
    return true;
  }
}
