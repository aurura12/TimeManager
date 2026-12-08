import 'package:material_ui/material_ui.dart';

/// 日记编辑区顶部状态条需要的输入。
///
/// 只是一个纯数据快照：页面把「处理中 / 只读 / 保存失败 / 冲突 / 空稿 /
/// 有无 token / 是否有未同步修改」七件事填进来，文案与图标的判断集中在这里，
/// 不再散落在 State 的 getter 里。
class DiaryStatusSnapshot {
  const DiaryStatusSnapshot({
    required this.processing,
    required this.readOnly,
    required this.saveFailed,
    required this.hasConflict,
    required this.empty,
    required this.hasRemoteToken,
    required this.dirty,
  });

  final bool processing;
  final bool readOnly;
  final bool saveFailed;
  final bool hasConflict;
  final bool empty;
  final bool hasRemoteToken;
  final bool dirty;
}

/// 状态条的文案、说明与图标。
class DiaryStatus {
  const DiaryStatus({
    required this.text,
    required this.detail,
    required this.icon,
    required this.isError,
  });

  final String text;
  final String detail;
  final IconData icon;
  final bool isError;
}

/// 把快照翻译成状态条内容。纯函数，可脱离页面单测。
DiaryStatus describeDiaryStatus(DiaryStatusSnapshot snapshot) {
  if (snapshot.processing) {
    return const DiaryStatus(
      text: '正在同步…',
      detail: '输入内容会自动保存到本机',
      icon: Icons.sync,
      isError: false,
    );
  }
  if (snapshot.readOnly) {
    return const DiaryStatus(
      text: '只读查看模式',
      detail: '可刷新远端内容；切换回自己的分区后才能提交',
      icon: Icons.visibility_outlined,
      isError: false,
    );
  }
  if (snapshot.saveFailed) {
    return const DiaryStatus(
      text: '本地保存失败，请重试',
      detail: '内容仍在编辑框里，确认存储空间后继续输入会自动重试',
      icon: Icons.error_outline,
      isError: true,
    );
  }
  if (snapshot.hasConflict) {
    return const DiaryStatus(
      text: '远端已被其他设备更新',
      detail: '本地修改仍保留；可继续编辑，或改用远端内容',
      icon: Icons.sync_problem,
      isError: true,
    );
  }
  if (snapshot.empty) {
    return const DiaryStatus(
      text: '今天还没有内容',
      detail: '输入内容会自动保存到本机',
      icon: Icons.edit_note_outlined,
      isError: false,
    );
  }
  if (!snapshot.hasRemoteToken) {
    return const DiaryStatus(
      text: '仅保存在本机',
      detail: '输入内容会自动保存到本机',
      icon: Icons.save_outlined,
      isError: false,
    );
  }
  if (snapshot.dirty) {
    return const DiaryStatus(
      text: '本地有未同步修改',
      detail: '输入内容会自动保存到本机',
      icon: Icons.edit_note_outlined,
      isError: false,
    );
  }
  return const DiaryStatus(
    text: '草稿已保存，可同步',
    detail: '输入内容会自动保存到本机',
    icon: Icons.cloud_done_outlined,
    isError: false,
  );
}