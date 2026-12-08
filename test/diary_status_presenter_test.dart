import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:time_manager/utils/diary_status_presenter.dart';

DiaryStatusSnapshot _snapshot({
  bool processing = false,
  bool readOnly = false,
  bool saveFailed = false,
  bool hasConflict = false,
  bool empty = false,
  bool hasRemoteToken = true,
  bool dirty = false,
}) =>
    DiaryStatusSnapshot(
      processing: processing,
      readOnly: readOnly,
      saveFailed: saveFailed,
      hasConflict: hasConflict,
      empty: empty,
      hasRemoteToken: hasRemoteToken,
      dirty: dirty,
    );

void main() {
  test('处理中优先于其它状态', () {
    final status = describeDiaryStatus(_snapshot(processing: true, saveFailed: true));
    expect(status.text, '正在同步…');
    expect(status.icon, Icons.sync);
    expect(status.isError, isFalse);
  });

  test('只读模式给出切换提示', () {
    final status = describeDiaryStatus(_snapshot(readOnly: true, hasConflict: true));
    expect(status.text, '只读查看模式');
    expect(status.detail, contains('切换回自己的分区'));
  });

  test('保存失败标记为错误态', () {
    final status = describeDiaryStatus(_snapshot(saveFailed: true));
    expect(status.text, '本地保存失败，请重试');
    expect(status.isError, isTrue);
  });

  test('冲突状态给出处理入口说明', () {
    final status = describeDiaryStatus(_snapshot(hasConflict: true));
    expect(status.text, '远端已被其他设备更新');
    expect(status.icon, Icons.sync_problem);
    expect(status.isError, isTrue);
  });

  test('空稿与无 token 的图标保持原样', () {
    expect(describeDiaryStatus(_snapshot(empty: true)).icon,
        Icons.edit_note_outlined);
    expect(describeDiaryStatus(_snapshot(hasRemoteToken: false)).icon,
        Icons.save_outlined);
  });

  test('有未同步修改与已同步收尾', () {
    expect(describeDiaryStatus(_snapshot(dirty: true)).text, '本地有未同步修改');
    final done = describeDiaryStatus(_snapshot());
    expect(done.text, '草稿已保存，可同步');
    expect(done.icon, Icons.cloud_done_outlined);
    expect(done.isError, isFalse);
  });
}
