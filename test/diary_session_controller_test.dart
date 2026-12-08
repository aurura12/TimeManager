import 'package:flutter_test/flutter_test.dart';
import 'package:time_manager/models/diary_kind.dart';
import 'package:time_manager/providers/controllers/diary_session_controller.dart';

({DiarySessionController session, List<String> calls}) _session({
  bool saveSucceeds = true,
}) {
  final calls = <String>[];
  var dirty = false;
  final session = DiarySessionController(
    saveDraft: () async {
      calls.add('save');
      return saveSucceeds;
    },
    flushAutoPush: () => calls.add('flush'),
    beginRequest: () {
      calls.add('begin');
      return 1;
    },
    isCurrentRequest: (_) => true,
    loadDraft: () async {
      calls.add('loadDraft');
      return dirty;
    },
    setDirty: (value) {
      dirty = value;
      calls.add('setDirty:' + value.toString());
    },
    savePreferredKind: (kind) async => calls.add('preferred:' + kind.code),
    refreshRemote: () => calls.add('refresh'),
    onChanged: () => calls.add('changed'),
  );
  return (session: session, calls: calls);
}

void main() {
  test('保存失败时不切换上下文', () async {
    final f = _session(saveSucceeds: false);
    final before = f.session.date;
    final ok = await f.session.switchTo(date: DateTime(2026, 2, 2));
    expect(ok, isFalse);
    expect(f.session.date, before);
    expect(f.calls, ['save']);
  });

  test('切换成功按保存→补推→作废→载草稿→通知→刷新顺序执行', () async {
    final f = _session();
    final ok = await f.session.switchTo(
      kind: DiaryKind.j,
      date: DateTime(2026, 3, 3),
    );
    expect(ok, isTrue);
    expect(f.session.kind, DiaryKind.j);
    expect(f.session.date, DateTime(2026, 3, 3));
    expect(f.calls, [
      'save',
      'flush',
      'begin',
      'preferred:j',
      'loadDraft',
      'setDirty:false',
      'changed',
      'refresh',
    ]);
  });

  test('直接设上下文只在分区变化时写入偏好', () async {
    final f = _session();
    await f.session.setContext(kind: DiaryKind.g);
    await f.session.setContext(date: DateTime(2026, 4, 4));
    expect(f.calls, isEmpty);
    expect(f.session.date, DateTime(2026, 4, 4));
    await f.session.setContext(kind: DiaryKind.j);
    expect(f.calls, ['preferred:j']);
  });
}
