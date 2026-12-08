import '../models/schedule_template.dart';

/// 模板条的写入面与冲突判定。
///
/// 冲突判定和套用动作成对出现（先问能不能套，再套），所以放在同一个接口里，
/// 但不进入读视图，避免模板条以外的地方被动拿到写能力。
abstract interface class TemplateActions {
  void applyTemplate(String id, ApplyTemplateMode mode);

  bool saveTemplateFromCurrentDay(String name);

  void renameTemplate(String id, String newName);

  void deleteTemplate(String id);

  bool undoDeleteTemplate(ScheduleTemplate template);

  bool copyFromYesterday({
    ApplyTemplateMode mode = ApplyTemplateMode.fillEmptyOnly,
  });

  bool hasTemplateConflictWithCurrentDay(String id);

  bool get hasYesterdayToCopy;

  bool hasCopyYesterdayConflict();
}
