import 'package:material_ui/material_ui.dart';
import '../theme/app_semantic_colors.dart';

/// 与 UI 校验保持一致的分类显示名称比较键。
String categoryLabelKey(String value) => value.trim().toLowerCase();

/// 只裁剪名称，不改变列表长度和顺序。
Category trimCategoryForStorage(Category category) {
  return category.copyWith(
    name: category.name.trim(),
    subCategories: category.subCategories.map((value) => value.trim()).toList(),
    hiddenSubCategories:
        category.hiddenSubCategories.map((value) => value.trim()).toList(),
  );
}

class Category {
  final String id;
  final String name;
  final Color color;
  final List<String> subCategories;
  final List<String> hiddenSubCategories;

  /// 已归档：事件和它的子事件不再出现在首页选择里，但分类本身仍在数据中，
  /// 历史记录继续按原事件归属（不会落进「临时」），统计照常显示。
  final bool archived;

  /// 分类最后修改时间（毫秒时间戳），用于跨端合并冲突判断。
  /// 旧数据缺省为 0，首次加载时统一迁移为当前时间。
  final int updatedAt;

  Category({
    String? id,
    required this.name,
    required this.color,
    this.subCategories = const [],
    this.hiddenSubCategories = const [],
    this.archived = false,
    this.updatedAt = 0,
  }) : id = id ?? _newId();

  /// 微秒时间戳在同一微秒内创建的多个分类会撞 id（例如备份恢复、批量
  /// 新建），一旦撞 id，统计归属与同步合并都会把它们当成同一个事件。
  static String? _lastIdMicros;
  static int _idSequence = 0;

  static String _newId() {
    final micros = DateTime.now().microsecondsSinceEpoch.toString();
    if (micros == _lastIdMicros) {
      _idSequence++;
      return '${micros}_$_idSequence';
    }
    _lastIdMicros = micros;
    _idSequence = 0;
    return micros;
  }

  Category copyWith({
    String? id,
    String? name,
    Color? color,
    List<String>? subCategories,
    List<String>? hiddenSubCategories,
    bool? archived,
    int? updatedAt,
  }) {
    return Category(
      id: id ?? this.id,
      name: name ?? this.name,
      color: color ?? this.color,
      subCategories: subCategories ?? this.subCategories,
      hiddenSubCategories: hiddenSubCategories ?? this.hiddenSubCategories,
      archived: archived ?? this.archived,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'name': name,
      'color': color.toARGB32(),
      'subCategories': subCategories,
      'hiddenSubCategories': hiddenSubCategories,
      if (archived) 'archived': true,
      'updatedAt': updatedAt,
    };
  }

  factory Category.fromJson(Map<String, dynamic> map) {
    return Category(
      id: _asString(map['id']),
      name: _asString(map['name']) ?? '',
      // 历史数据里可能存过半透明色（十六进制输入框曾接受 8 位 ARGB），
      // 这里统一收成不透明，否则时间块底色会跟着半透明。
      color: AppSemanticColors.opaque(
          Color(_asInt(map['color']) ?? AppSemanticColors.neutral.toARGB32())),
      subCategories: _asStringList(map['subCategories']),
      hiddenSubCategories: _asStringList(map['hiddenSubCategories']),
      archived: map['archived'] == true,
      updatedAt: _asInt(map['updatedAt']) ?? 0,
    );
  }

  static num? _asNum(dynamic value) {
    if (value is num) return value;
    if (value is String) return num.tryParse(value.trim());
    return null;
  }

  static int? _asInt(dynamic value) => _asNum(value)?.toInt();

  static String? _asString(dynamic value) {
    if (value == null) return null;
    if (value is String) return value;
    return value.toString();
  }

  /// 只取列表里的字符串项，忽略 null / 数字等非法项，避免整条分类解析失败。
  static List<String> _asStringList(dynamic value) {
    if (value is! List) return const [];
    return value.whereType<String>().toList();
  }
}
