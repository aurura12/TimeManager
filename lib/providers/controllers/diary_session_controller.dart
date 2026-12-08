import '../../models/diary_kind.dart';

/// 日记页当前编辑的上下文（分区 + 日期）与切换编排。
///
/// 页面原来把 kind/date 存在 State 里，切换顺序（保存闸门 → 补推 → 请求作废
/// → 换上下文 → 载草稿 → 刷新）也散在屏幕方法里；这里收成一处，屏幕只负责
/// 提示与渲染。
class DiarySessionController {
  DiarySessionController({
    required this.saveDraft,
    required this.flushAutoPush,
    required this.beginRequest,
    required this.isCurrentRequest,
    required this.loadDraft,
    required this.setDirty,
    required this.savePreferredKind,
    required this.refreshRemote,
    required this.onChanged,
  });

  /// 落盘当前草稿；false 表示不能切换（切走会丢未落盘内容）。
  final Future<bool> Function() saveDraft;
  final void Function() flushAutoPush;
  final int Function() beginRequest;
  final bool Function(int requestId) isCurrentRequest;
  final Future<bool> Function() loadDraft;
  final void Function(bool dirty) setDirty;
  final Future<void> Function(DiaryKind kind) savePreferredKind;
  final void Function() refreshRemote;
  final void Function() onChanged;

  DiaryKind kind = DiaryKind.g;
  DateTime date = DateTime.now();

  /// 初始化：只设上下文，不触发保存/刷新。
  void reset({required DiaryKind kind, DateTime? date}) {
    this.kind = kind;
    if (date != null) {
      this.date = DateTime(date.year, date.month, date.day);
    }
  }

  /// 直接改上下文（打开远端文件时用），不经过保存闸门。
  Future<void> setContext({DiaryKind? kind, DateTime? date}) async {
    if (kind != null && kind != this.kind) {
      this.kind = kind;
      await savePreferredKind(kind);
    }
    if (date != null) {
      this.date = DateTime(date.year, date.month, date.day);
    }
  }

  /// 切上下文：保存失败时返回 false，调用方负责提示且不切换。
  Future<bool> switchTo({DiaryKind? kind, DateTime? date}) async {
    if (!await saveDraft()) return false;
    flushAutoPush();
    final requestId = beginRequest();
    await setContext(kind: kind, date: date);
    setDirty(await loadDraft());
    if (!isCurrentRequest(requestId)) return true;
    onChanged();
    refreshRemote();
    return true;
  }
}
