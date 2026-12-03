/// 拖动排序：把 [draggedId] 挪到 [targetId] 当前占的槽位，其余条目依次让位。
///
/// 桌面端用「投到哪张卡上」表示落点，没有独立的下拉间隙，所以统一按
/// 「占住目标原来的位置」解释：
/// - 往后拖（from < to）：目标及其后面的卡片整体前移一格，拖动卡落在目标原位；
/// - 往前拖（from > to）：目标及其前面的卡片整体后移一格，拖动卡落在目标原位。
///
/// 这样两张卡互相拖都能换位，也不会出现「拖到后面那张卡上没反应」。
/// 返回新列表，[ids] 不会被修改；自己拖到自己、或任一 id 不在列表里时返回 null，
/// 调用方据此跳过保存。
List<String>? moveCheckInGoalToSlot(
  List<String> ids, {
  required String draggedId,
  required String targetId,
}) {
  final from = ids.indexOf(draggedId);
  final to = ids.indexOf(targetId);
  if (from < 0 || to < 0 || from == to) return null;
  final next = List<String>.of(ids)..removeAt(from);
  next.insert(to, draggedId);
  return next;
}
