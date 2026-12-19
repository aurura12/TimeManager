import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../../models/diary_kind.dart';
import '../../services/diary_local_store.dart';

/// 一页日记的草稿状态：正文、起始时间、本地落盘与「保存失败」标记。
///
/// 原来这些东西和远端基线、冲突表、目录树缓存全挤在 `_DiaryScreenState` 里，
/// 正文编辑器既被草稿逻辑读写、又被远端覆盖逻辑读写，判断「这次改动是不是
/// 用户编辑」只能靠一个布尔量在七八处手工置位。收进来之后：
///
/// - 程序写入正文一律走 [replaceBody] / [loadDraft]，静默完成；
/// - 用户编辑由 [TextEditingController] 的监听识别，自动排防抖落盘；
/// - 页面只需要通过 [onEdited] 接住「用户改了字」这件事去做置脏和自动上传。
class DiaryDraftController extends ChangeNotifier {
  DiaryDraftController({Duration saveDelay = const Duration(milliseconds: 350)})
      : _saveDelay = saveDelay {
    body.addListener(_handleBodyChanged);
  }

  /// 正文编辑器。页面直接把它挂到 TextField 上。
  final TextEditingController body = TextEditingController();

  final Duration _saveDelay;

  DiaryKind _kind = DiaryKind.g;
  DateTime _date = DateTime.now();
  DateTime? _startedAt;
  // 阅读视图和状态条只订阅正文，移动光标时无需重新构建整篇 Markdown。
  final _text = ValueNotifier<String>('');
  ValueListenable<String> get text => _text;

  bool _saveFailed = false;
  bool _disposed = false;
  Timer? _saveDebounce;

  /// 用户修改正文后的回调：页面据此置脏、排自动上传、上报同步中心。
  VoidCallback? onEdited;

  DateTime? get startedAt => _startedAt;

  /// 最近一次本地落盘是否失败（界面据此提示「本地保存失败」）。
  bool get saveFailed => _saveFailed;

  /// 切到某一天：静默读入草稿，返回这一天是否还有未上传的内容。
  Future<bool> loadDraft({
    required DiaryKind kind,
    required DateTime date,
  }) async {
    _kind = kind;
    _date = DateTime(date.year, date.month, date.day);
    final text = await defaultDiaryLocalStore.loadDraftBody(kind, _date);
    final startedAt = await defaultDiaryLocalStore.loadDraftStartedAt(kind, _date);
    final pending = await defaultDiaryLocalStore.isDraftPending(kind, _date);
    _replaceTextSilently(text ?? '');
    _startedAt = startedAt;
    return pending;
  }

  /// 静默替换正文：远端覆盖、打开远端文件、冲突决策都不会被当成用户编辑。
  void replaceBody(String text, {DateTime? startedAt}) {
    _replaceTextSilently(text);
    if (startedAt != null) _startedAt = startedAt;
  }

  /// 落盘当前草稿；失败时置位 [saveFailed] 并通知页面。
  Future<bool> saveNow() async {
    final bodySaved = await defaultDiaryLocalStore.saveDraftBody(
      _kind,
      _date,
      body.text,
    );
    var startedSaved = true;
    if (_startedAt != null) {
      startedSaved = await defaultDiaryLocalStore.saveDraftStartedAt(
        _kind,
        _date,
        _startedAt!,
      );
    }
    final saved = bodySaved && startedSaved;
    // 正文清空后没有可上传内容；pending 标记留着会让自动推送每次回前台都
    // 空跑一次同步，并顺带刷新整份日记索引。
    if (bodySaved && body.text.trim().isEmpty) {
      await defaultDiaryLocalStore.clearDraftPending(_kind, _date);
    }
    if (_saveFailed != !saved) {
      _saveFailed = !saved;
      _notify();
    }
    return saved;
  }

  /// 取消尚未触发的防抖落盘（切日、离开页面、放回远端版本时用）。
  void cancelPendingSave() {
    _saveDebounce?.cancel();
    _saveDebounce = null;
  }

  void _handleBodyChanged() {
    // 选区、光标和输入法的 composing 范围也会触发通知。
    if (_disposed || body.text == _text.value) return;
    _text.value = body.text;
    _startedAt ??= DateTime.now();
    unawaited(defaultDiaryLocalStore.markDraftPending(_kind, _date));
    _saveDebounce?.cancel();
    _saveDebounce = Timer(_saveDelay, () => unawaited(saveNow()));
    // 只在「保存失败」状态变化时通知页面；每次按键都通知会让整页重建。
    onEdited?.call();
  }

  void _replaceTextSilently(String text) {
    _text.value = text;
    body.text = text;
  }

  void _notify() {
    if (_disposed) return;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    cancelPendingSave();
    body.removeListener(_handleBodyChanged);
    _text.dispose();
    body.dispose();
    super.dispose();
  }
}
