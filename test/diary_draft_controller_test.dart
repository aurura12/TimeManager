import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:time_manager/models/diary_kind.dart';
import 'package:time_manager/providers/controllers/diary_draft_controller.dart';
import 'package:time_manager/services/diary_local_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  final date = DateTime(2026, 12, 8);

  test('loadDraft 静默填入正文，不算用户编辑', () async {
    await defaultDiaryLocalStore.saveDraftBody(DiaryKind.g, date, '昨天的内容');
    final controller = DiaryDraftController(
      saveDelay: const Duration(hours: 1),
    );
    var edited = 0;
    controller.onEdited = () => edited++;

    final pending = await controller.loadDraft(kind: DiaryKind.g, date: date);

    expect(controller.body.text, '昨天的内容');
    expect(pending, isFalse);
    expect(edited, 0, reason: '程序写入不能触发 onEdited');
    controller.dispose();
  });

  test('选字、光标和输入法范围变化不触发编辑或待上传，远端替换后也一样', () async {
    await defaultDiaryLocalStore.saveDraftBody(DiaryKind.j, date, '本地正文');
    final draft = DiaryDraftController();
    addTearDown(draft.dispose);
    var edits = 0;
    draft.onEdited = () => edits++;
    await draft.loadDraft(kind: DiaryKind.j, date: date);
    draft.body.selection = const TextSelection.collapsed(offset: 1);
    draft.replaceBody('远端正文');
    draft.body.selection = const TextSelection(baseOffset: 1, extentOffset: 3);
    draft.body.value = draft.body.value.copyWith(
      composing: const TextRange(start: 1, end: 3),
    );
    draft.body.clearComposing();
    expect(await defaultDiaryLocalStore.isDraftPending(DiaryKind.j, date),
        isFalse);
    expect(draft.startedAt, isNull);
    expect(edits, 0);
    draft.body.text = '正文改变';
    expect(edits, 1);
  });

  test('用户编辑会置 pending、回调和排期落盘', () async {
    final controller = DiaryDraftController(
      saveDelay: const Duration(milliseconds: 10),
    );
    var edited = 0;
    controller.onEdited = () => edited++;
    await controller.loadDraft(kind: DiaryKind.g, date: date);

    controller.body.text = '今天写了点东西';
    expect(edited, 1);
    expect(controller.startedAt, isNotNull);

    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(await defaultDiaryLocalStore.loadDraftBody(DiaryKind.g, date),
        '今天写了点东西');
    expect(await defaultDiaryLocalStore.isDraftPending(DiaryKind.g, date), isTrue);
    controller.dispose();
  });

  test('正文清空后落盘会清掉 pending 标记', () async {
    final controller = DiaryDraftController(
      saveDelay: const Duration(hours: 1),
    );
    await controller.loadDraft(kind: DiaryKind.g, date: date);
    controller.body.text = '临时内容';
    await controller.saveNow();
    expect(await defaultDiaryLocalStore.isDraftPending(DiaryKind.g, date), isTrue);

    controller.body.text = '';
    await controller.saveNow();
    expect(await defaultDiaryLocalStore.isDraftPending(DiaryKind.g, date), isFalse,
        reason: '空正文不该留下待上传标记');
    controller.dispose();
  });
}
