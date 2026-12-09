import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:intl/intl.dart';

import '../models/check_in_goal.dart';
import '../models/check_in_reminder.dart';
import 'package:provider/provider.dart';

import '../contracts/log_sink.dart';
import '../contracts/check_in_reminder_port.dart';
import '../services/reminder_platform.dart';
import '../theme/app_semantic_colors.dart';
import '../theme/app_theme.dart';
import '../theme/app_tokens.dart';
import '../utils/app_snack_bar.dart';
import '../utils/keyboard_dismiss.dart';
import '../widgets/time_wheel_sheet.dart';
import '../widgets/desktop_shortcut_host.dart';
import '../utils/platform_features.dart';

class AddCheckInGoalScreen extends StatefulWidget {
  const AddCheckInGoalScreen({super.key, this.goal});

  final CheckInGoal? goal;

  @override
  State<AddCheckInGoalScreen> createState() => _AddCheckInGoalScreenState();
}

class _AddCheckInGoalScreenState extends State<AddCheckInGoalScreen> {
  late final CheckInReminderPort _checkInReminder =
      context.read<CheckInReminderPort>();

  late final LogSink _log = context.read<LogSink>();
  final _nameController = TextEditingController();
  final _descController = TextEditingController();
  final _countController = TextEditingController(text: '1');

  int _selectedColorIndex = 3;
  int _selectedIconIndex = 0;
  CheckInPeriod _period = CheckInPeriod.daily;
  bool _requireLocation = true;
  bool _requirePhoto = true;
  DateTime? _startDate;
  DateTime? _endDate;
  int? _selectedDurationDays;

  /// 打卡提醒是**设备本地**设置（不随目标同步），所以和表单其它字段分开管理。
  bool _reminderEnabled = false;
  int _reminderHour = CheckInReminderSettings.defaultHour;
  int _reminderMinute = CheckInReminderSettings.defaultMinute;

  /// 保存过程中禁止重复提交：保存要等提醒排程，不是瞬时操作。
  bool _saving = false;

  String get _reminderLabel => '${_reminderHour.toString().padLeft(2, '0')}:'
      '${_reminderMinute.toString().padLeft(2, '0')}';

  static const _themeColors = AppSemanticColors.palette;

  static const _colorLabels = [
    '粉红色',
    '橙色',
    '黄色',
    '绿色',
    '蓝色',
    '紫色',
    '玫红色',
  ];

  static const _icons = CheckInGoalIcons.options;

  static const _iconLabels = [
    '跑步',
    '健身',
    '阅读',
    '冥想',
    '游泳',
    '骑行',
    '睡眠',
    '饮食',
    '工作',
    '宠物',
  ];

  static const _durationOptions = [
    _DurationOption(label: '1周', days: 7),
    _DurationOption(label: '2周', days: 14),
    _DurationOption(label: '1个月', days: 30),
    _DurationOption(label: '2个月', days: 60),
    _DurationOption(label: '3个月', days: 90),
    _DurationOption(label: '6个月', days: 180),
    _DurationOption(label: '1年', days: 365),
  ];

  /// 生效的开始日期：未选择时界面显示"今天"，这里必须用同一语义，
  /// 否则选了时长却算不出结束日期，选择会被静默丢弃。
  DateTime _effectiveStartDate() {
    final start = _startDate;
    final base = start ?? DateTime.now();
    return DateTime(base.year, base.month, base.day);
  }

  void _onDurationSelected(int? days) {
    setState(() {
      _selectedDurationDays = days;
      if (days == null) {
        // 取消选择时长 = 不再限制结束日期，避免留下"未选中却仍显示结束日期"
        _endDate = null;
        return;
      }
      final start = _effectiveStartDate();
      // 把"今天"落成具体日期，保证开始/结束/时长三者一致
      _startDate = start;
      // 开始日和结束日都算在时长内，所以 1 天的结束日就是开始日。
      _endDate = start.add(Duration(days: days - 1));
    });
  }

  void _onStartDateChanged(DateTime? date) {
    setState(() {
      _startDate =
          date == null ? null : DateTime(date.year, date.month, date.day);
      if (_selectedDurationDays != null) {
        // 开始日期变化（或清空回"今天"）时按选定时长重算结束日期
        _endDate = _effectiveStartDate().add(
          Duration(days: _selectedDurationDays! - 1),
        );
      }
    });
  }

  @override
  void initState() {
    super.initState();
    if (widget.goal != null) {
      final g = widget.goal!;
      _nameController.text = g.name;
      _descController.text = g.description;
      _countController.text = g.targetCount.toString();
      _period = g.period;
      _requireLocation = g.requireLocation;
      _requirePhoto = g.requirePhoto;
      _startDate = g.startDate;
      _endDate = g.endDate;
      if (_startDate != null && _endDate != null) {
        // 使用 UTC 日期计算，避免夏令时导致本地 DateTime 的 inDays 少一天。
        final start = DateTime.utc(
          _startDate!.year,
          _startDate!.month,
          _startDate!.day,
        );
        final end = DateTime.utc(
          _endDate!.year,
          _endDate!.month,
          _endDate!.day,
        );
        final durationDays = end.difference(start).inDays + 1;
        _selectedDurationDays = durationDays > 0 ? durationDays : null;
      }
      final ci =
          _themeColors.indexWhere((c) => c.toARGB32() == g.color.toARGB32());
      if (ci >= 0) _selectedColorIndex = ci;
      final ii = _icons.indexOf(g.icon);
      if (ii >= 0) _selectedIconIndex = ii;
      // 提醒设置存在本机，按目标 id 读回。仅 Android 有提醒能力，
      // 其它平台连读都没有意义（开关也不会渲染）。
      if (ReminderPlatform.isAndroid) {
        unawaited(_loadReminderSettings(g.id));
      }
    }
  }

  Future<void> _loadReminderSettings(String goalId) async {
    try {
      final settings = await _checkInReminder.loadSettings(goalId);
      if (!mounted) return;
      setState(() {
        _reminderEnabled = settings.enabled;
        _reminderHour = settings.hour;
        _reminderMinute = settings.minute;
      });
    } catch (error, stackTrace) {
      // 读不到就按未开启处理，不能因此让编辑页打不开
      _log.warning(
        '读取打卡提醒设置失败',
        source: _checkInReminder.logSource,
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  Future<void> _pickReminderTime() async {
    final picked = await showTimeWheelSheet(
      context,
      initialTime: TimeOfDay(hour: _reminderHour, minute: _reminderMinute),
      title: '提醒时间',
    );
    if (picked == null || !mounted) return;
    setState(() {
      _reminderHour = picked.hour;
      _reminderMinute = picked.minute;
    });
  }

  @override
  void dispose() {
    _nameController.dispose();
    _descController.dispose();
    _countController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    final name = _nameController.text.trim();
    if (name.isEmpty) {
      showAppSnackBar(context, '请输入目标名称');
      return;
    }
    if (_startDate != null &&
        _endDate != null &&
        _endDate!.isBefore(_startDate!)) {
      showAppSnackBar(context, '结束日期不能早于开始日期');
      return;
    }
    final count = int.tryParse(_countController.text) ?? 1;
    final goal = CheckInGoal(
      id: widget.goal?.id ?? DateTime.now().millisecondsSinceEpoch.toString(),
      ownerId: widget.goal?.ownerId ?? '',
      ownerEmail: widget.goal?.ownerEmail ?? '',
      ownerDisplayName: widget.goal?.ownerDisplayName,
      name: name,
      description: _descController.text.trim(),
      color: _themeColors[_selectedColorIndex],
      icon: _icons[_selectedIconIndex],
      period: _period,
      targetCount: count.clamp(1, 99),
      records: widget.goal?.records ?? [],
      requireLocation: _requireLocation,
      requirePhoto: _requirePhoto,
      startDate: _startDate,
      endDate: _endDate,
      isArchived: widget.goal?.isArchived ?? false,
      archivedAt: widget.goal?.archivedAt,
    );

    setState(() => _saving = true);

    // 提醒设置存在本机、按目标 id 索引，不写进 CheckInGoal（目标模型是白名单序列化，
    // 加上去会被老版本的任意一次推送抹掉）。这里用刚确定的 goal.id 存下来。
    // 非 Android 平台没有提醒能力，不调用也不提示——否则每次保存目标都会弹
    // 一句「当前平台不支持提醒」。
    var reminderResult = const CheckInReminderResult();
    if (ReminderPlatform.isAndroid) {
      try {
        reminderResult = await _checkInReminder.saveSettings(
          CheckInReminderSettings(
            goalId: goal.id,
            enabled: _reminderEnabled,
            hour: _reminderHour,
            minute: _reminderMinute,
            goalName: goal.name,
            startDateMs: goal.startDate?.millisecondsSinceEpoch,
            endDateMs: goal.endDate?.millisecondsSinceEpoch,
            archived: goal.isArchived,
          ),
        );
      } catch (error, stackTrace) {
        _log.error(
          '保存打卡提醒设置失败',
          source: _checkInReminder.logSource,
          error: error,
          stackTrace: stackTrace,
        );
        reminderResult = const CheckInReminderResult.failed('提醒设置保存失败，请查看运行日志');
      }
    }

    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    Navigator.pop(context, goal);

    final message = reminderResult.message;
    if (message != null) {
      showAppSnackBarOn(messenger, message);
    }
  }

  @override
  Widget build(BuildContext context) => DesktopShortcutHost(
        autofocus: true,
        onSaveForm: () => unawaited(_save()),
        isAvailable: (_) => !_saving,
        child: _buildPage(context),
      );

  Widget _buildPage(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final isEdit = widget.goal != null;
    // 图标网格所在的底：选中态是"主题色淡涂 20%"，图标再叠上去，
    // 所以图标色必须按涂后的底取（onTint），不能直接用主题色原色。
    final pageSurface = AppSurfaces.of(context).page;
    final accent = _themeColors[_selectedColorIndex];

    return Scaffold(
      appBar: AppBar(
        title: Text(isEdit ? '编辑打卡目标' : '新建打卡目标'),
        centerTitle: true,
        actions: [
          TextButton(onPressed: () => _save(), child: const Text('保存')),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        children: [
          _buildPreview(colorScheme),
          const SizedBox(height: 24),
          _sectionTitle('基本信息'),
          const SizedBox(height: 8),
          TextField(
            controller: _nameController,
            autofocus: isDesktopPlatform,
            onTapOutside: dismissKeyboardOnTapOutside,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(
              labelText: '目标名称',
              hintText: '例如：晨跑、健身、阅读',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _descController,
            onTapOutside: dismissKeyboardOnTapOutside,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(
              labelText: '描述（可选）',
              hintText: '简单描述打卡要求',
              border: OutlineInputBorder(),
            ),
            maxLines: 2,
          ),
          const SizedBox(height: 24),
          _sectionTitle('打卡周期'),
          const SizedBox(height: 8),
          SegmentedButton<CheckInPeriod>(
            segments: CheckInPeriod.values
                .map((p) => ButtonSegment(value: p, label: Text(p.label)))
                .toList(),
            selected: {_period},
            onSelectionChanged: (s) => setState(() => _period = s.first),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _countController,
            onTapOutside: dismissKeyboardOnTapOutside,
            onChanged: (_) => setState(() {}),
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
              labelText: '${_period.label}目标次数',
              hintText: '1',
              border: const OutlineInputBorder(),
              suffixText: '次',
            ),
          ),
          const SizedBox(height: 24),
          _sectionTitle('图标'),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: List.generate(_icons.length, (i) {
              final selected = i == _selectedIconIndex;
              return Semantics(
                button: true,
                selected: selected,
                label: '图标：${_iconLabels[i]}',
                hint: '双击选择',
                child: GestureDetector(
                  onTap: () => setState(() => _selectedIconIndex = i),
                  child: Container(
                    width: 48,
                    height: 48,
                    decoration: BoxDecoration(
                      color: selected
                          ? AppSemanticColors.tint(accent, pageSurface, 0.2)
                          : context.wallpaperFill(
                              colorScheme.surfaceContainerHighest),
                      borderRadius: AppRadius.controlAll,
                      border: selected
                          ? Border.all(
                              color: AppSemanticColors.onTint(
                                  accent, pageSurface,
                                  alpha: 0.2),
                              width: 2)
                          : null,
                    ),
                    child: Icon(
                      _icons[i],
                      color: selected
                          ? AppSemanticColors.onTint(accent, pageSurface,
                              alpha: 0.2)
                          : colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              );
            }),
          ),
          const SizedBox(height: 24),
          _sectionTitle('主题色'),
          const SizedBox(height: 8),
          Wrap(
            spacing: 10,
            children: List.generate(_themeColors.length, (i) {
              final selected = i == _selectedColorIndex;
              return Semantics(
                button: true,
                selected: selected,
                label: '主题色：${_colorLabels[i]}',
                hint: '双击选择',
                child: GestureDetector(
                  onTap: () => setState(() => _selectedColorIndex = i),
                  child: SizedBox(
                    width: 48,
                    height: 48,
                    child: Center(
                      child: Container(
                        width: 36,
                        height: 36,
                        decoration: BoxDecoration(
                          color: _themeColors[i],
                          shape: BoxShape.circle,
                          border: selected
                              ? Border.all(
                                  color: colorScheme.onSurface, width: 2)
                              : null,
                        ),
                        child: selected
                            ? Icon(
                                Icons.check,
                                color: AppSemanticColors.onColor(
                                  _themeColors[i],
                                ),
                                size: 18,
                              )
                            : null,
                      ),
                    ),
                  ),
                ),
              );
            }),
          ),
          const SizedBox(height: 24),
          _sectionTitle('打卡要求'),
          const SizedBox(height: 4),
          SwitchListTile(
            title: const Text('需要照片'),
            subtitle: const Text('打卡时必须添加照片（可拍摄或从相册选择）'),
            value: _requirePhoto,
            onChanged: (v) => setState(() => _requirePhoto = v),
            contentPadding: EdgeInsets.zero,
          ),
          SwitchListTile(
            title: const Text('记录位置'),
            subtitle: const Text('自动获取 GPS 位置并在地图显示'),
            value: _requireLocation,
            onChanged: (v) => setState(() => _requireLocation = v),
            contentPadding: EdgeInsets.zero,
          ),
          const SizedBox(height: 24),
          // 提醒只有 Android 具备本地通知能力，其它平台整块不渲染
          // （与设置抽屉里写日记提醒的处理一致），免得显示一个点了没用的开关。
          if (ReminderPlatform.isAndroid) ...[
            _sectionTitle('提醒'),
            const SizedBox(height: 4),
            SwitchListTile(
              title: const Text('打卡提醒'),
              subtitle: const Text('每天到点提醒你完成这个目标（仅本机生效）'),
              value: _reminderEnabled,
              onChanged: (v) => setState(() => _reminderEnabled = v),
              contentPadding: EdgeInsets.zero,
            ),
            ListTile(
              title: const Text('提醒时间'),
              subtitle: Text(_reminderLabel),
              trailing: const Icon(Icons.chevron_right),
              enabled: _reminderEnabled,
              onTap: _pickReminderTime,
              contentPadding: EdgeInsets.zero,
            ),
            const SizedBox(height: 24),
          ],
          _sectionTitle('打卡时长（可选）'),
          const SizedBox(height: 8),
          GestureDetector(
            onTap: () => _pickDate(isStart: true),
            child: InputDecorator(
              decoration: InputDecoration(
                labelText: '开始日期',
                border: const OutlineInputBorder(),
                suffixIcon: _startDate != null
                    ? IconButton(
                        tooltip: '清除开始日期',
                        icon: const Icon(Icons.close, size: 18),
                        onPressed: () => _onStartDateChanged(null),
                      )
                    : const Icon(Icons.calendar_today, size: 18),
              ),
              child: Text(
                _startDate != null
                    ? DateFormat('yyyy-MM-dd').format(_startDate!)
                    : '今天',
                style: TextStyle(
                  color:
                      _startDate != null ? null : colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ..._durationOptions.map((opt) {
                final selected = _selectedDurationDays == opt.days;
                return ChoiceChip(
                  label: Text(opt.label),
                  selected: selected,
                  onSelected: (_) => _onDurationSelected(
                    selected ? null : opt.days,
                  ),
                );
              }),
              ChoiceChip(
                label: const Text('自定义'),
                selected: _selectedDurationDays != null &&
                    !_durationOptions
                        .any((o) => o.days == _selectedDurationDays),
                onSelected: (_) => _showCustomDurationDialog(),
              ),
            ],
          ),
          if (_endDate != null) ...[
            const SizedBox(height: 12),
            Text(
              '结束日期：${DateFormat('yyyy-MM-dd').format(_endDate!)}',
              style: AppText.caption.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
          const SizedBox(height: 32),
        ],
      ),
    );
  }

  Widget _sectionTitle(String text) {
    return Text(
      text,
      style: AppText.body.copyWith(fontWeight: FontWeight.bold),
    );
  }

  Widget _buildPreview(ColorScheme colorScheme) {
    final color = _themeColors[_selectedColorIndex];
    final icon = _icons[_selectedIconIndex];
    final name =
        _nameController.text.trim().isEmpty ? '打卡目标' : _nameController.text;
    final description = _descController.text.trim();
    final count = _countController.text.isEmpty ? '1' : _countController.text;

    final onColor = AppSemanticColors.onColor(color);
    // 图标块的底是 onColor 淡涂 20%，所以图标色要按涂后的底重算 ——
    // 直接用 onColor 会在黑白切换点附近掉到 3.6:1。
    final iconChipBg = AppSemanticColors.tint(onColor, color, 0.2);
    // 背景启用时预览卡填充变半透明；文字色仍按不透明的 color 算
    final cardFill = context.wallpaperFill(color);
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: cardFill,
        borderRadius: AppRadius.cardAll,
      ),
      child: Row(
        children: [
          Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(
              color: iconChipBg,
              borderRadius: AppRadius.cardAll,
            ),
            child: Icon(icon,
                color: AppSemanticColors.onColor(iconChipBg), size: 28),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  style: AppText.sectionTitle.copyWith(
                    fontWeight: FontWeight.bold,
                    color: onColor,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '${_period.label} $count 次',
                  style: AppText.caption.copyWith(
                    color: onColor.withValues(alpha: 0.85),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  description.isEmpty ? '暂无描述' : description,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.caption.copyWith(
                    color: onColor.withValues(alpha: 0.85),
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    _previewTag(
                      color: onColor,
                      icon: Icons.photo_camera_outlined,
                      label: _requirePhoto ? '需要照片' : '照片可选',
                    ),
                    _previewTag(
                      color: onColor,
                      icon: Icons.location_on_outlined,
                      label: _requireLocation ? '记录位置' : '不记录位置',
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _previewTag({
    required Color color,
    required IconData icon,
    required String label,
  }) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 15, color: color.withValues(alpha: 0.9)),
        const SizedBox(width: 4),
        Text(
          label,
          style: AppText.caption.copyWith(
            color: color.withValues(alpha: 0.9),
          ),
        ),
      ],
    );
  }

  Future<void> _pickDate({required bool isStart}) async {
    final initial = isStart
        ? (_startDate ?? DateTime.now())
        : (_endDate ?? DateTime.now().add(const Duration(days: 30)));
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime.now().subtract(const Duration(days: 365)),
      lastDate: DateTime.now().add(const Duration(days: 365 * 3)),
    );
    if (picked != null && mounted) {
      if (isStart) {
        _onStartDateChanged(picked);
      } else {
        if (_startDate != null && picked.isBefore(_startDate!)) {
          showAppSnackBar(context, '结束日期不能早于开始日期');
          return;
        }
        setState(() {
          _endDate = picked;
          _selectedDurationDays = null;
        });
      }
    }
  }

  Future<void> _showCustomDurationDialog() async {
    final controller = TextEditingController(
      text: _selectedDurationDays?.toString() ?? '',
    );
    final result = await showDialog<int>(
      context: context,
      // 输入类弹窗不响应遮罩点击：键盘弹起后弹窗上移、上方遮罩变大，
      // 手滑点到就会连输入一起丢掉。
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: const Text('自定义天数'),
        content: TextField(
          controller: controller,
          keyboardType: TextInputType.number,
          autofocus: true,
          onTapOutside: dismissKeyboardOnTapOutside,
          decoration: const InputDecoration(
            labelText: '打卡天数',
            suffixText: '天',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () {
              final days = int.tryParse(controller.text);
              if (days != null && days > 0) {
                Navigator.pop(context, days);
              }
            },
            child: const Text('确定'),
          ),
        ],
      ),
    );
    if (result != null && mounted) {
      _onDurationSelected(result);
    }
  }
}

class _DurationOption {
  final String label;
  final int days;

  const _DurationOption({required this.label, required this.days});
}
