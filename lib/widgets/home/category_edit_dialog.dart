import 'package:material_ui/material_ui.dart';

import '../../models/category.dart';
import '../../contracts/category_actions.dart';
import '../../contracts/category_sidebar_view.dart';
import '../../models/category_labels.dart';
import '../../theme/app_semantic_colors.dart';
import '../../theme/app_theme.dart';
import '../../theme/app_tokens.dart';
import '../../utils/app_snack_bar.dart';
import '../../utils/keyboard_dismiss.dart';
import '../../utils/platform_features.dart';
import 'reorderable_chip_wrap.dart';

/// 打开事件编辑弹窗（新建 / 编辑）。
///
/// 弹窗自己维护草稿（名称、颜色、子事件），只有点「确认 / 保存修改」才写回
/// [provider]；取消则整份丢弃。两次需要回到页面状态的动作通过回调交出去：
/// - [onCategoryCreated]：新建成功，参数是新事件 id（页面用来播入场动画）
/// - [onArchived]：归档成功，参数是被归档的事件（页面据此退出刷子模式）
void showCategoryEditDialog(
  BuildContext context,
  CategorySidebarView view,
  CategoryActions actions, {
  int? index,
  Category? existingCategory,
  ValueChanged<String>? onCategoryCreated,
  ValueChanged<Category>? onArchived,
}) {
  final colorScheme = Theme.of(context).colorScheme;
  final surfaces = AppSurfaces.of(context);
  bool isEdit = index != null && existingCategory != null;
  // 保存后靠差集找出这次新建的分类，只给它播一次入场动画。
  final knownCategoryIds =
      view.categories.map((category) => category.id).toSet();

  String catName = isEdit ? existingCategory.name : '';
  String? saveError;
  Color selectedColor =
      isEdit ? existingCategory.color : AppSemanticColors.palette.first;
  List<String> tempSubCategories =
      isEdit ? List.from(existingCategory.subCategories) : [];
  List<String> tempHiddenSubCategories =
      isEdit ? List.from(existingCategory.hiddenSubCategories) : [];
  Category? expectedCategory = existingCategory;
  final Category? archiveTarget = isEdit ? existingCategory : null;
  // 只追踪用户明确发起的改名；排序、删除和新增不能凭位置推测。
  final originalNamesByCurrent = <String, String>{
    for (final name in [...tempSubCategories, ...tempHiddenSubCategories])
      name: name,
  };

  final nameController = TextEditingController(text: catName);
  final subCatController = TextEditingController();

  String currentHex = (selectedColor.toARGB32())
      .toRadixString(16)
      .toUpperCase()
      .padLeft(8, '0')
      .substring(2);
  final hexController = TextEditingController(text: currentHex);

  // 弹窗自己的 context 在 pop 后立刻失效；需要弹完提示的动作留一份页面 context。
  final pageContext = context;
  final navigator = Navigator.of(context, rootNavigator: true);
  final route = DialogRoute<void>(
    context: context,
    themes: InheritedTheme.capture(from: context, to: navigator.context),
    barrierColor: DialogTheme.of(context).barrierColor ??
        Theme.of(context).dialogTheme.barrierColor ??
        Colors.black54,
    // 输入类弹窗不响应遮罩点击：键盘弹起后弹窗上移、上方遮罩变大，
    // 手滑点到就会连输入一起丢掉。
    barrierDismissible: false,
    builder: (context) => StatefulBuilder(
      builder: (context, setDialogState) {
        void addSubCategory(String rawValue) {
          final value = rawValue.trim();
          if (value.isEmpty) {
            setDialogState(() => saveError = '子事件名称不能为空');
            return;
          }
          final key = value.toLowerCase();
          final duplicated = [
            ...tempSubCategories,
            ...tempHiddenSubCategories,
          ].any((item) => item.trim().toLowerCase() == key);
          if (duplicated) {
            setDialogState(() => saveError = '子事件“$value”重复，请保留一个');
            return;
          }
          setDialogState(() {
            saveError = null;
            tempSubCategories.add(value);
            subCatController.clear();
          });
        }

        void showSubCategoryMenu(String subCat, int subIndex) {
          _showSubCategoryMenu(
            context: context,
            hostContext: pageContext,
            subCat: subCat,
            currentCategoryId: existingCategory?.id ?? '',
            allCategories: view.activeCategories,
            canMove: isEdit && originalNamesByCurrent[subCat] == subCat,
            onRename: () async {
              final value = await _promptSubCategoryRename(
                context,
                subCat,
                [...tempSubCategories, ...tempHiddenSubCategories],
              );
              if (!context.mounted || value == null || value == subCat) {
                return;
              }
              setDialogState(() {
                saveError = null;
                final original = originalNamesByCurrent.remove(subCat);
                tempSubCategories[subIndex] = value;
                if (original != null) {
                  originalNamesByCurrent[value] = original;
                }
              });
            },
            onDelete: () => setDialogState(() {
              saveError = null;
              tempSubCategories.removeAt(subIndex);
              originalNamesByCurrent.remove(subCat);
            }),
            onMove: (fromCategoryId, toCategoryId, name) {
              final sourceIndex = view.categories
                  .indexWhere((category) => category.id == fromCategoryId);
              final destinationIndex = view.categories
                  .indexWhere((category) => category.id == toCategoryId);
              if (sourceIndex < 0 ||
                  destinationIndex < 0 ||
                  view.categories[sourceIndex].updatedAt !=
                      expectedCategory?.updatedAt) {
                return false;
              }
              final destination = view.categories[destinationIndex];
              if ([
                ...destination.subCategories,
                ...destination.hiddenSubCategories
              ].any((item) =>
                  item.trim().toLowerCase() == name.trim().toLowerCase())) {
                return false;
              }
              actions.moveSubCategory(fromCategoryId, toCategoryId, name);
              final updated = view.categories[sourceIndex];
              if (updated.subCategories.contains(name)) return false;
              setDialogState(() {
                saveError = null;
                tempSubCategories.remove(name);
                originalNamesByCurrent.remove(name);
                expectedCategory = updated;
              });
              return true;
            },
          );
        }

        return AlertDialog(
          title: SizedBox(
            width: MediaQuery.of(context).size.width * 0.8,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(isEdit ? '编辑事件' : '添加事件',
                    style: const TextStyle(fontWeight: FontWeight.bold)),
                if (saveError != null) ...[
                  const SizedBox(height: AppSpacing.md),
                  Semantics(
                    liveRegion: true,
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(AppSpacing.sm),
                      decoration: BoxDecoration(
                        color: colorScheme.errorContainer,
                        borderRadius: AppRadius.controlAll,
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(Icons.error_outline,
                              size: 20, color: colorScheme.onErrorContainer),
                          const SizedBox(width: AppSpacing.sm),
                          Expanded(
                            child: Text(
                              saveError!,
                              softWrap: true,
                              style: AppText.body.copyWith(
                                color: colorScheme.onErrorContainer,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          content: SizedBox(
            width: MediaQuery.of(context).size.width * 0.8,
            child: SingleChildScrollView(
              // 聚焦后标签浮到输入框上沿，给放大字号留出空间，避免被滚动区裁切。
              padding: const EdgeInsets.only(top: AppSpacing.md),
              keyboardDismissBehavior:
                  ScrollViewKeyboardDismissBehavior.onDrag,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // 1. 事件名称
                  TextField(
                    controller: nameController,
                    onTapOutside: dismissKeyboardOnTapOutside,
                    decoration: const InputDecoration(labelText: '事件名称'),
                    onChanged: (value) {
                      catName = value;
                      if (saveError != null) {
                        setDialogState(() => saveError = null);
                      }
                    },
                  ),
                  const SizedBox(height: 20),

                  // 2. 颜色选择器
                  Text('选择颜色:',
                      style: AppText.body.copyWith(
                        fontWeight: FontWeight.w500,
                      )),
                  _categoryColorPalette(selectedColor, (color) {
                    setDialogState(() {
                      saveError = null;
                      selectedColor = color;
                      hexController.text = (color.toARGB32())
                          .toRadixString(16)
                          .toUpperCase()
                          .padLeft(8, '0')
                          .substring(2);
                    });
                  }),

                  // 3. 十六进制输入
                  TextField(
                    controller: hexController,
                    onTapOutside: dismissKeyboardOnTapOutside,
                    decoration: const InputDecoration(
                      labelText: '十六进制代码',
                      prefixText: '#',
                      border: InputBorder.none, // 移除自带下划线
                      isDense: true,
                    ),
                    onChanged: (value) {
                      // 用户逐字输入时先不打扰；只有达到完整长度后才校验。
                      final clean = value
                          .trim()
                          .replaceAll('#', '')
                          .replaceFirst(
                              RegExp(r'^0x', caseSensitive: false), '');
                      if (clean.length != 6 && clean.length != 8) return;

                      final parsed = AppSemanticColors.parseOpaqueHex(value);
                      if (parsed == null) {
                        showAppSnackBar(
                          context,
                          '请输入合法的6位/8位十六进制颜色值（如 #FFFFFF 或 #FFFFFFFF，透明度会被忽略）',
                        );
                        return;
                      }
                      setDialogState(() {
                        saveError = null;
                        selectedColor = parsed;
                      });
                    },
                  ),

                  // 统一的单分隔线
                  const Divider(height: 1, thickness: 1),
                  const SizedBox(height: 15),

                  // 4. 子事件区域
                  Text('编辑子事件 (点击管理，拖动到下方隐藏)',
                      style: AppText.badge.copyWith(
                        fontWeight: FontWeight.normal,
                        color: colorScheme.onSurfaceVariant,
                      )),
                  const SizedBox(height: 10),

                  // 子事件列表
                  if (tempSubCategories.isNotEmpty)
                    ReorderableChipWrap(
                      items: tempSubCategories,
                      color: selectedColor,
                      onReorder: (oldIndex, newIndex) {
                        setDialogState(() {
                          saveError = null;
                          final item = tempSubCategories.removeAt(oldIndex);
                          tempSubCategories.insert(newIndex, item);
                        });
                      },
                      onTap: showSubCategoryMenu,
                      onSecondaryTap:
                          isDesktopPlatform ? showSubCategoryMenu : null,
                    ),

                  // 隐藏区域
                  const SizedBox(height: 10),
                  DragTarget<String>(
                    onWillAcceptWithDetails: (details) {
                      return tempSubCategories.contains(details.data);
                    },
                    onAcceptWithDetails: (details) {
                      setDialogState(() {
                        saveError = null;
                        tempSubCategories.remove(details.data);
                        tempHiddenSubCategories.add(details.data);
                      });
                    },
                    builder: (context, candidateData, rejectedData) {
                      final isHovering = candidateData.isNotEmpty;
                      // 拖拽区的底是 surfaces.subtle 上一层的 warning 淡色；
                      // 文案/图标在"hover"态下不能再直接用 warning 原色（同色系低对比），
                      // 先合成底面再取可读色。
                      final hoverBg = AppSemanticColors.tint(
                          AppSemanticColors.warning, surfaces.subtle, 0.3);
                      final hoverFg = AppSemanticColors.onTint(
                          AppSemanticColors.warning, surfaces.subtle,
                          alpha: 0.3);
                      return Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 12),
                        decoration: BoxDecoration(
                          color: isHovering ? hoverBg : surfaces.subtle,
                          borderRadius: AppRadius.controlAll,
                          border: Border.all(
                            color: isHovering
                                ? AppSemanticColors.readableOn(
                                    AppSemanticColors.warning, hoverBg)
                                : surfaces.border,
                            width: 1,
                          ),
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(Icons.visibility_off,
                                color: isHovering
                                    ? hoverFg
                                    : colorScheme.onSurfaceVariant,
                                size: 16),
                            const SizedBox(width: 8),
                            Text(
                              isHovering ? '释放以隐藏' : '拖动子事件到此处隐藏',
                              style: AppText.caption.copyWith(
                                color: isHovering
                                    ? hoverFg
                                    : colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),

                  // 5. 添加子事件输入
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: subCatController,
                          onTapOutside: dismissKeyboardOnTapOutside,
                          decoration: const InputDecoration(
                              hintText: '添加子事件', isDense: true),
                          onSubmitted: addSubCategory,
                        ),
                      ),
                      IconButton(
                        tooltip: '添加子事件',
                        icon: Icon(Icons.add_circle,
                            color: Theme.of(context).colorScheme.primary),
                        onPressed: () =>
                            addSubCategory(subCatController.text),
                      ),
                    ],
                  ),

                  // 6. 隐藏的子事件区域
                  if (tempHiddenSubCategories.isNotEmpty) ...[
                    const SizedBox(height: 15),
                    const Divider(height: 1, thickness: 1),
                    const SizedBox(height: 10),
                    Text('已隐藏的子事件 (点击恢复)',
                        style: AppText.badge.copyWith(
                          fontWeight: FontWeight.normal,
                          color: colorScheme.onSurfaceVariant,
                        )),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8.0,
                      runSpacing: 8.0,
                      children: tempHiddenSubCategories.map((hiddenSubCat) {
                        return ActionChip(
                          avatar: Icon(Icons.restore,
                              size: 14, color: colorScheme.onSurfaceVariant),
                          label: Text(hiddenSubCat,
                              style: AppText.caption.copyWith(
                                color: colorScheme.onSurfaceVariant,
                              )),
                          backgroundColor: surfaces.subtle,
                          onPressed: () {
                            setDialogState(() {
                              saveError = null;
                              tempHiddenSubCategories.remove(hiddenSubCat);
                              tempSubCategories.add(hiddenSubCat);
                            });
                          },
                          shape: const RoundedRectangleBorder(
                              borderRadius: AppRadius.badgeAll),
                          side: BorderSide(color: surfaces.border),
                        );
                      }).toList(),
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            if (archiveTarget != null &&
                archiveTarget.name != temporaryCategoryName)
              TextButton(
                onPressed: () async {
                  final confirmed = await showDialog<bool>(
                    context: context,
                    builder: (dialogContext) => AlertDialog(
                      title: const Text('归档事件'),
                      content: Text(
                          '归档后「${archiveTarget.name}」和它的子事件会从首页收起，'
                          '历史记录仍按原事件统计，不会进「临时」。可以随时在「已归档」里恢复。'),
                      actions: [
                        TextButton(
                          onPressed: () =>
                              Navigator.pop(dialogContext, false),
                          child: const Text('取消'),
                        ),
                        ElevatedButton(
                          onPressed: () =>
                              Navigator.pop(dialogContext, true),
                          child: const Text('归档'),
                        ),
                      ],
                    ),
                  );
                  if (confirmed != true || !context.mounted) return;
                  if (!actions.setCategoryArchived(archiveTarget.id, true)) {
                    setDialogState(() => saveError = '归档失败，请稍后重试');
                    return;
                  }
                  onArchived?.call(archiveTarget);
                  if (context.mounted) Navigator.pop(context);
                  // 弹窗 context 已随 pop 失效，提示要走页面 context。
                  if (pageContext.mounted) {
                    showAppSnackBar(
                        pageContext, '已归档「${archiveTarget.name}」');
                  }
                },
                child: const Text('归档'),
              ),
            TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('取消')),
            ElevatedButton(
              onPressed: () {
                final currentIndex = isEdit
                    ? view.categories.indexWhere(
                        (category) => category.id == existingCategory.id)
                    : -1;
                final newCat = Category(
                  id: isEdit ? existingCategory.id : null,
                  name: catName,
                  color: selectedColor,
                  subCategories: tempSubCategories,
                  hiddenSubCategories: tempHiddenSubCategories,
                );
                final result = isEdit
                    ? actions.updateCategoryWithResult(
                        currentIndex,
                        newCat,
                        expectedCategory: expectedCategory,
                        subCategoryRenames: {
                          for (final entry in originalNamesByCurrent.entries)
                            if (entry.key != entry.value)
                              entry.value: entry.key,
                        },
                      )
                    : actions.addCategoryWithResult(newCat);
                if (!result.isSuccess) {
                  setDialogState(
                      () => saveError = result.error ?? '事件保存失败，请稍后重试');
                  return;
                }
                if (!isEdit) {
                  for (final category in view.categories) {
                    if (knownCategoryIds.contains(category.id)) continue;
                    onCategoryCreated?.call(category.id);
                    break;
                  }
                }
                Navigator.pop(context);
              },
              child: Text(isEdit ? '保存修改' : '确认添加'),
            ),
          ],
        );
      },
    ),
  );
  navigator.push(route);
  // push 的返回值在 pop 时就完成；completed 要等退场动画与子树销毁。
  route.completed.whenComplete(() {
    nameController.dispose();
    subCatController.dispose();
    hexController.dispose();
  });
}

/// 子事件的长按/右键菜单：重命名、删除、移动到其它事件。
void _showSubCategoryMenu({
  required BuildContext context,
  required BuildContext hostContext,
  required String subCat,
  required VoidCallback onRename,
  required VoidCallback onDelete,
  required bool canMove,
  required String currentCategoryId,
  required List<Category> allCategories,
  required bool Function(String fromCategoryId, String toCategoryId, String name)
      onMove,
}) {
  showModalBottomSheet(
    context: context,
    // 底部弹层的底色是 surfaces.card；亮红 #FE4A49 压在其上只有约 3.3:1
    builder: (context) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            leading: const Icon(Icons.edit_outlined),
            title: const Text('重命名'),
            onTap: () {
              Navigator.pop(context);
              onRename();
            },
          ),
          ListTile(
            leading: Icon(Icons.delete_outline,
                color: AppSemanticColors.readableOn(
                    AppSemanticColors.danger, AppSurfaces.of(context).card)),
            title: Text('删除',
                style: TextStyle(
                    color: AppSemanticColors.readableOn(
                        AppSemanticColors.danger,
                        AppSurfaces.of(context).card))),
            onTap: () {
              // 只改编辑对话框里的草稿列表，点「保存修改」才落盘、
              // 取消整份丢弃，因此不弹确认也不需要撤销入口。
              Navigator.pop(context);
              onDelete();
            },
          ),
          if (canMove)
            ListTile(
              leading: const Icon(Icons.move_to_inbox),
              title: const Text('移动到...'),
              onTap: () {
                Navigator.pop(context);
                _showMoveSubCategoryDialog(
                  context: context,
                  hostContext: hostContext,
                  subCat: subCat,
                  currentCategoryId: currentCategoryId,
                  allCategories: allCategories,
                  onMove: onMove,
                );
              },
            ),
        ],
      ),
    ),
  );
}

Future<String?> _promptSubCategoryRename(
  BuildContext context,
  String currentName,
  Iterable<String> names,
) {
  var input = currentName;
  String? error;
  return showDialog<String>(
    context: context,
    barrierDismissible: false,
    builder: (dialogContext) => StatefulBuilder(
      builder: (context, setState) {
        void submit() {
          final value = input.trim();
          final duplicate = names.any((name) =>
              name != currentName &&
              name.trim().toLowerCase() == value.toLowerCase());
          if (value.isEmpty || duplicate) {
            setState(() => error =
                value.isEmpty ? '子事件名称不能为空' : '子事件“$value”重复，请使用其他名称');
            return;
          }
          Navigator.pop(dialogContext, value);
        }

        return AlertDialog(
          title: const Text('重命名子事件'),
          content: TextFormField(
            initialValue: currentName,
            autofocus: true,
            onTapOutside: dismissKeyboardOnTapOutside,
            onChanged: (value) => input = value,
            onFieldSubmitted: (_) => submit(),
            decoration: InputDecoration(
              labelText: '子事件名称',
              helperText: '保存后更新本机已有记录、目标和模板；远端历史请先同步到本机',
              helperMaxLines: 3,
              errorText: error,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('取消'),
            ),
            FilledButton(onPressed: submit, child: const Text('确定')),
          ],
        );
      },
    ),
  );
}

void _showMoveSubCategoryDialog({
  required BuildContext context,
  required BuildContext hostContext,
  required String subCat,
  required String currentCategoryId,
  required List<Category> allCategories,
  required bool Function(String fromCategoryId, String toCategoryId, String name)
      onMove,
}) {
  String? selectedCategoryId;

  showDialog(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setDialogState) => AlertDialog(
        title: const Text('移动到...'),
        content: RadioGroup<String>(
          groupValue: selectedCategoryId,
          onChanged: (value) {
            setDialogState(() => selectedCategoryId = value);
          },
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: allCategories
                .where((c) => c.id != currentCategoryId)
                .map((category) => RadioListTile<String>(
                      title: Text(category.name),
                      value: category.id,
                    ))
                .toList(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: selectedCategoryId == null
                ? null
                : () {
                    final targetCat = allCategories
                        .firstWhere((c) => c.id == selectedCategoryId);
                    final moved = onMove(
                        currentCategoryId, selectedCategoryId!, subCat);
                    Navigator.pop(context);
                    // 弹层已经 pop，这里必须用页面层 context 展示提示。
                    showAppSnackBar(
                      hostContext,
                      moved
                          ? '已将"$subCat"移动到${targetCat.name}'
                          : '移动失败，请检查事件是否已变化或目标中已有同名子事件',
                      duration: const Duration(seconds: 2),
                    );
                  },
            child: const Text('移动'),
          ),
        ],
      ),
    ),
  );
}

/// 8×8 的颜色矩阵：水平是色调，垂直是亮度。
Widget _categoryColorPalette(
    Color currentColor, ValueChanged<Color> onColorChanged) {
  // 分类自定义颜色的色相基准，集中在语义色文件里
  final hues = AppSemanticColors.pickerHues;

  return Padding(
    padding: const EdgeInsets.all(8),
    child: Column(
      children: List.generate(8, (row) {
        return Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: Row(
            children: List.generate(8, (col) {
              Color baseColor = hues[col];
              // 根据行数调整亮度
              double brightness = 0.3 + (row / 7) * 0.7;
              Color color = Color.lerp(
                Colors.black,
                baseColor,
                brightness,
              )!;

              return Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 2),
                  child: GestureDetector(
                    onTap: () => onColorChanged(color),
                    child: Container(
                      height: 20,
                      decoration: BoxDecoration(
                        color: color,
                        border: Border.all(
                          color: currentColor == color
                              ? AppSemanticColors.onColor(color)
                              : Colors.transparent,
                          width: 2,
                        ),
                        borderRadius: AppRadius.gridAll,
                      ),
                    ),
                  ),
                ),
              );
            }),
          ),
        );
      }),
    ),
  );
}
