import 'package:material_ui/material_ui.dart';

import 'package:provider/provider.dart';

import '../../contracts/app_identity_query.dart';
import '../../models/schedule_template.dart';
import '../../contracts/category_sidebar_view.dart';
import '../../contracts/template_actions.dart';
import '../../theme/app_semantic_colors.dart';
import '../../theme/app_theme.dart';
import '../../theme/app_tokens.dart';
import '../../utils/app_snack_bar.dart';
import '../../utils/keyboard_dismiss.dart';

// 模板相关的入口与弹窗：套用 / 复制昨天 / 模板管理 / 保存 / 重命名 / 删除。
//
// 全部走显式参数（页面 context + TimeProvider），不引用首页的 State。

/// 点模板：没有冲突直接套用，有冲突先问套用方式。
void handleTemplateTap(
  BuildContext context,
  ScheduleTemplate template,
  TemplateActions actions,
) {
  if (actions.hasTemplateConflictWithCurrentDay(template.id)) {
    _showApplyTemplateDialog(context, template, actions);
  } else {
    actions.applyTemplate(template.id, ApplyTemplateMode.fillEmptyOnly);
  }
}

/// 复制昨天：昨天没记录直接提示，有冲突先问复制方式。
void handleCopyYesterday(BuildContext context, TemplateActions actions) {
  if (!actions.hasYesterdayToCopy) {
    showAppSnackBar(
      context,
      '昨天没有可复制的记录',
      duration: const Duration(seconds: 2),
    );
    return;
  }
  if (actions.hasCopyYesterdayConflict()) {
    _showCopyYesterdayDialog(context, actions);
  } else {
    actions.copyFromYesterday();
  }
}

void _showCopyYesterdayDialog(BuildContext context, TemplateActions actions) {
  showDialog(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('复制昨天安排'),
      content: const Text('当天部分时段已有不同记录，请选择复制方式：'),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        TextButton(
          onPressed: () {
            actions.copyFromYesterday(mode: ApplyTemplateMode.fillEmptyOnly);
            Navigator.pop(context);
          },
          child: const Text('仅填充空白'),
        ),
        ElevatedButton(
          onPressed: () {
            actions.copyFromYesterday(mode: ApplyTemplateMode.replaceAll);
            Navigator.pop(context);
          },
          child: const Text('覆盖全天'),
        ),
      ],
    ),
  );
}

void _showApplyTemplateDialog(
  BuildContext context,
  ScheduleTemplate template,
  TemplateActions actions,
) {
  showDialog(
    context: context,
    builder: (context) => AlertDialog(
      title: Text('套用「${template.name}」'),
      content: const Text('当天部分时段已有不同记录，请选择套用方式：'),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        TextButton(
          onPressed: () {
            actions.applyTemplate(
                template.id, ApplyTemplateMode.fillEmptyOnly);
            Navigator.pop(context);
          },
          child: const Text('仅填充空白'),
        ),
        ElevatedButton(
          onPressed: () {
            actions.applyTemplate(template.id, ApplyTemplateMode.replaceAll);
            Navigator.pop(context);
          },
          child: const Text('覆盖全天'),
        ),
      ],
    ),
  );
}

/// 模板管理面板：列表 + 重命名 / 删除 / 「从今日保存」。
void showTemplateManageSheet(
  BuildContext context,
  TemplateActions actions,
  CategorySidebarView categories,
) {
  // 面板内的子对话框 pop 后还要弹提示，用页面层 context。
  final pageContext = context;
  showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: AppRadius.rCard),
    ),
    builder: (sheetContext) {
      return StatefulBuilder(
        builder: (context, setSheetState) {
          final colorScheme = Theme.of(context).colorScheme;
          final templates = categories.templates;
          return SafeArea(
            child: Padding(
              padding: EdgeInsets.only(
                bottom: MediaQuery.of(context).viewInsets.bottom,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 16, 8, 8),
                    child: Row(
                      children: [
                        Text(
                          '模板管理',
                          style: AppText.pageTitle.copyWith(
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const Spacer(),
                        IconButton(
                          tooltip: '关闭',
                          icon: const Icon(Icons.close),
                          onPressed: () => Navigator.pop(context),
                        ),
                      ],
                    ),
                  ),
                  if (templates.isEmpty)
                    Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        '暂无模板，可从今日记录保存',
                        style: TextStyle(color: colorScheme.onSurfaceVariant),
                      ),
                    )
                  else
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxHeight: MediaQuery.of(context).size.height * 0.4,
                      ),
                      child: ListView.separated(
                        shrinkWrap: true,
                        itemCount: templates.length,
                        separatorBuilder: (_, __) => const Divider(height: 1),
                        itemBuilder: (context, index) {
                          final t = templates[index];
                          return ListTile(
                            title: Text(t.name),
                            subtitle: Text('共 ${t.slots.length} 格'),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  tooltip: '重命名模板',
                                  icon: const Icon(Icons.edit_outlined,
                                      size: 20),
                                  onPressed: () {
                                    _showRenameTemplateDialog(
                                      pageContext,
                                      t,
                                      actions,
                                      onRenamed: () => setSheetState(() {}),
                                    );
                                  },
                                ),
                                IconButton(
                                  tooltip: '删除模板',
                                  icon: Icon(Icons.delete_outline,
                                      size: 20,
                                      color: AppSemanticColors.readableOn(
                                          AppSemanticColors.danger,
                                          AppSurfaces.of(context).card)),
                                  onPressed: () {
                                    _deleteTemplate(
                                      pageContext,
                                      t,
                                      actions,
                                      onDeleted: () => setSheetState(() {}),
                                    );
                                  },
                                ),
                              ],
                            ),
                          );
                        },
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: SizedBox(
                      width: double.infinity,
                      child: ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 12),
                        ),
                        icon: const Icon(Icons.save_alt),
                        label: const Text('从今日保存新模板'),
                        onPressed: () {
                          _showSaveTemplateDialog(
                            pageContext,
                            actions,
                            onSaved: () => setSheetState(() {}),
                          );
                        },
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      );
    },
  );
}

void _showSaveTemplateDialog(
  BuildContext context,
  TemplateActions actions, {
  VoidCallback? onSaved,
}) {
  final pageContext = context;
  final nameController = TextEditingController();

  showDialog(
    context: context,
    // 输入类弹窗不响应遮罩点击：键盘弹起后弹窗上移、上方遮罩变大，
    // 手滑点到就会连输入一起丢掉。
    barrierDismissible: false,
    builder: (context) => AlertDialog(
      title: const Text('保存为模板'),
      content: TextField(
        controller: nameController,
        onTapOutside: dismissKeyboardOnTapOutside,
        decoration: const InputDecoration(
          hintText: '例如：周一、工作日',
        ),
        autofocus: true,
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        ElevatedButton(
          onPressed: () {
            final ok =
                actions.saveTemplateFromCurrentDay(nameController.text);
            Navigator.pop(context);
            if (!ok) {
              // 弹窗已 pop，提示走页面层 context
              showAppSnackBar(
                pageContext,
                '今天还没有可保存的记录',
                duration: const Duration(seconds: 2),
              );
            } else {
              onSaved?.call();
            }
          },
          child: const Text('保存'),
        ),
      ],
    ),
  ).whenComplete(() => nameController.dispose());
}

void _showRenameTemplateDialog(
  BuildContext context,
  ScheduleTemplate template,
  TemplateActions actions, {
  VoidCallback? onRenamed,
}) {
  final nameController = TextEditingController(text: template.name);

  showDialog(
    context: context,
    // 输入类弹窗不响应遮罩点击：键盘弹起后弹窗上移、上方遮罩变大，
    // 手滑点到就会连输入一起丢掉。
    barrierDismissible: false,
    builder: (context) => AlertDialog(
      title: const Text('重命名模板'),
      content: TextField(
        controller: nameController,
        onTapOutside: dismissKeyboardOnTapOutside,
        autofocus: true,
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        ElevatedButton(
          onPressed: () {
            actions.renameTemplate(template.id, nameController.text);
            Navigator.pop(context);
            onRenamed?.call();
          },
          child: const Text('保存'),
        ),
      ],
    ),
  ).whenComplete(() => nameController.dispose());
}

/// 即时删除模板，提示条提供撤销入口（模板为纯本机数据，可直接恢复）。
void _deleteTemplate(
  BuildContext context,
  ScheduleTemplate template,
  TemplateActions actions, {
  VoidCallback? onDeleted,
}) {
  actions.deleteTemplate(template.id);
  onDeleted?.call();
  showAppUndoSnackBar(
    context,
    message: '已删除模板“${template.name}”',
    identityToken: context.read<AppIdentityQuery>().identityStamp,
    onUndo: () async {
      if (!actions.undoDeleteTemplate(template)) {
        throw StateError('模板已被重建，无法撤销');
      }
    },
  );
}