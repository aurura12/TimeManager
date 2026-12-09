import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../utils/platform_features.dart';

import '../models/sync_center_state.dart';
import '../models/travel_record.dart';
import '../contracts/app_identity_query.dart';
import '../services/sync_center_service.dart';
import '../providers/controllers/travel_page_controller.dart';

import '../theme/app_semantic_colors.dart';
import '../theme/app_theme.dart';
import '../theme/app_tokens.dart';
import '../utils/app_snack_bar.dart';
import '../utils/keyboard_dismiss.dart';
import '../utils/local_day_range.dart';
import '../widgets/day_change_boundary.dart';
import '../widgets/desktop_shortcut_host.dart';
import '../widgets/motion_transitions.dart';
import '../widgets/travel_date_details.dart';
import '../widgets/travel_desktop_calendar.dart';
import '../widgets/travel_tables.dart';
import '../widgets/sync_status_button.dart';
import 'sync_center_screen.dart';

enum _TravelViewMode { table, calendar, stats }

enum _TravelRecordAction { edit, delete }

class TravelScreen extends StatefulWidget {
  const TravelScreen({super.key});

  @override
  State<TravelScreen> createState() => _TravelScreenState();
}

class _TravelScreenState extends State<TravelScreen> {
  late final AppIdentityQuery _identity =
      context.read<AppIdentityQuery>();
  DateTime _selectedDate = DateTime.now();
  DateTime _calendarMonth = DateTime.now();
  bool _multiMonthCalendar = true;

  /// 多月视图当前实际展示的月份数量，由 [TravelDesktopCalendar] 在 build 时回写。
  /// 只作缓存、不触发重建，供 [build] 之外的导航吸附使用。
  int _visibleMonthCount = TravelDesktopCalendar.maxMultiMonthCount;
  _TravelViewMode _viewMode = _TravelViewMode.table;

  /// 桌面表格的列宽，只在本机本次运行内有效：切视图、切主 Tab 都保留，
  /// 重启回默认；不写 SharedPreferences，也不进同步或备份。
  double? _tableDateColumnWidth;
  double? _tableLocationColumnWidth;

  int _touchedIndex = -1;

  late final TravelPageController _controller;

  /// 本次新增、需要播放一次入场动画的出行记录日期。
  String? _enteringDateKey;

  /// 正在播放退场动画、还没真正删除的出行记录日期。
  String? _removingDateKey;

  /// 日历上识别双击用的定时器与上一次单击的日期。
  ///
  /// 不给日期格挂 [InkWell.onDoubleTap]：同一个识别器同时挂 onTap 时，单击要
  /// 等双击超时（约 300ms）才生效，点日期选中的反馈会明显变慢。这里保持单击
  /// 立即选中，只把 [_calendarDoubleTapWindow] 内对同一天的第二次单击当作双击。
  Timer? _calendarDoubleTapTimer;
  String? _pendingCalendarTapKey;

  /// 双击判定窗口。比系统 300ms 稍宽，缩小窗口内第二次点击被吞掉的可能。
  static const Duration _calendarDoubleTapWindow =
      Duration(milliseconds: 350);

  @override
  void initState() {
    super.initState();
    _controller = TravelPageController(
      // 允许为空：独立构建出行页（例如页面级测试）时没有 Provider 树，
      // 此时只跳过状态上报。
      statusCoordinator: context.read<SyncStatusCoordinator?>(),
      // 同步中心的拉取跑在它自己的服务实例上，只写本地存储：不订阅这个信号，
      // 页面会一直用旧副本渲染，改动后的推送又会被判成内容冲突而中止。
      pullCompleted: context.read<SyncCenterController?>()?.pullCompleted,
      onMessage: _showMessage,
    )..addListener(_handleControllerChanged);
    _selectedDate = _normalizedDate(DateTime.now());
    _calendarMonth = DateTime(_selectedDate.year, _selectedDate.month);
    unawaited(_controller.loadInitial());
  }

  @override
  void dispose() {
    _calendarDoubleTapTimer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  /// 数据变了就重画；记录怎么增删、什么时候推远端在 [TravelPageController] 里。
  void _handleControllerChanged() {
    if (mounted) setState(() {});
  }

  DateTime _normalizedDate(DateTime date) =>
      TravelPageController.normalize(date);

  String _selectedDateText() => DateFormat('yyyy-MM-dd').format(_selectedDate);

  Future<bool> _confirmReplaceExistingRecord({
    required TravelRecord existing,
    required TravelRecord replacement,
  }) async {
    if (!mounted) return false;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: const Text('目标日期已有记录'),
          content: Text(
            '${replacement.dateKey} 已有「${existing.location}」的出行记录，'
            '继续保存会覆盖原记录，是否继续？',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('覆盖并保存'),
            ),
          ],
        );
      },
    );
    return confirmed == true;
  }

  Future<DateTime?> _pickDate({
    required DateTime initialDate,
    DatePickerMode initialMode = DatePickerMode.day,
  }) async {
    final picked = await showDatePicker(
      context: context,
      initialDate: initialDate,
      firstDate: DateTime(2020),
      lastDate: DateTime(2100),
      initialDatePickerMode: initialMode,
    );
    if (picked == null) return null;
    return _normalizedDate(picked);
  }

  /// 保存一条记录：数据写入与同步交给控制器，这里只处理选中日期。
  Future<bool> _saveRecord({
    required DateTime date,
    required String location,
    required String event,
    DateTime? previousDate,
  }) async {
    final result = await _controller.saveRecord(
      date: date,
      location: location,
      event: event,
      previousDate: previousDate,
      confirmOverwrite: _confirmReplaceExistingRecord,
    );
    if (result == TravelSaveResult.cancelled) return false;
    if (!mounted) return false;
    final normalizedDate = _normalizedDate(date);
    setState(() {
      _selectedDate = normalizedDate;
      _calendarMonth = DateTime(normalizedDate.year, normalizedDate.month);
    });
    return result == TravelSaveResult.saved;
  }

  /// 即时删除出行记录，提示条提供撤销入口。
  ///
  /// 表格视图下先让这一行收高，塌到 0 才真正删除（见 [ListItemRemoval]）；
  /// 日历 / 统计视图看不到表格行，直接删即可。
  void _deleteRecord(DateTime date) {
    if (_controller.processing || _removingDateKey != null) return;
    final record = _controller.recordForDate(_normalizedDate(date));
    if (record == null) return;
    if (_viewMode != _TravelViewMode.table) {
      unawaited(_deleteRecordNow(date));
      return;
    }
    setState(() => _removingDateKey = record.dateKey);
  }

  /// 数据先删、落盘失败由控制器回滚；这里只负责动画收尾和撤销提示条。
  Future<void> _deleteRecordNow(DateTime date) async {
    final record = await _controller.deleteRecord(date);
    if (!mounted) return;
    setState(() => _removingDateKey = null);
    if (record == null) return;
    if (_selectedDateText() == record.dateKey) {
      final records = _controller.document.records;
      setState(() {
        _selectedDate = records.isNotEmpty
            ? records.first.date
            : _normalizedDate(DateTime.now());
        _calendarMonth = DateTime(_selectedDate.year, _selectedDate.month);
      });
    }
    // 本地已经落盘，撤销入口立刻给出来；远端推送放到后台，慢网络下不能
    // 拖着提示条一起等（等太久用户已经离开这一屏，撤销就白给了）。
    showAppUndoSnackBar(
      context,
      message: '已删除 ${record.dateKey} 的出行记录',
      identityToken: _identity.identityStamp,
      onUndo: () async {
        if (!mounted) return;
        // 该日期已被用户写入新记录时撤销失效。
        if (_controller.recordForDate(record.date) != null) {
          throw StateError('该日期已有新记录，撤销已失效');
        }
        if (!await _controller.restoreRecord(record)) {
          throw StateError('撤销保存失败');
        }
      },
    );
    unawaited(_controller.push());
  }

  Future<void> _showAddRecordDialog({DateTime? initialDate}) async {
    var tempDate = _normalizedDate(initialDate ?? DateTime.now());
    final knownDateKeys =
        _controller.document.records.map((record) => record.dateKey).toSet();
    final locationController = TextEditingController();
    final eventController = TextEditingController();
    String? locationError;
    ModalRoute<bool>? dialogRoute;

    final shouldSave = await showDialog<bool>(
      context: context,
      // 输入类弹窗不响应遮罩点击：键盘弹起后弹窗上移、上方遮罩变大，
      // 手滑点到就会连输入一起丢掉。
      barrierDismissible: false,
      builder: (context) {
        dialogRoute = ModalRoute.of<bool>(context);
        return StatefulBuilder(
          builder: (context, setDialogState) {
            void submit() {
              if (locationController.text.trim().isEmpty) {
                setDialogState(() => locationError = '地点不能为空');
                return;
              }
              Navigator.of(context).pop(true);
            }

            return DesktopShortcutHost(
              onSaveForm: submit,
              child: AlertDialog(
                title: const Text('新增出行记录'),
                content: SingleChildScrollView(
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      OutlinedButton.icon(
                        onPressed: () async {
                          final picked = await _pickDate(initialDate: tempDate);
                          if (picked == null) return;
                          setDialogState(() => tempDate = picked);
                        },
                        icon:
                            const Icon(Icons.calendar_today_outlined, size: 16),
                        label: Text(DateFormat('yyyy-MM-dd').format(tempDate)),
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: locationController,
                        autofocus: isDesktopPlatform,
                        onTapOutside: dismissKeyboardOnTapOutside,
                        onChanged: (_) {
                          if (locationError != null) {
                            setDialogState(() => locationError = null);
                          }
                        },
                        decoration: InputDecoration(
                          labelText: '地点',
                          border: const OutlineInputBorder(),
                          isDense: true,
                          errorText: locationError,
                        ),
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: eventController,
                        onTapOutside: dismissKeyboardOnTapOutside,
                        decoration: const InputDecoration(
                          labelText: '事件',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ],
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(false),
                    child: const Text('取消'),
                  ),
                  FilledButton(
                    onPressed: submit,
                    child: const Text('保存'),
                  ),
                ],
              ),
            );
          },
        );
      },
    );

    if (shouldSave == true) {
      final saved = await _saveRecord(
        date: tempDate,
        location: locationController.text,
        event: eventController.text,
      );
      if (saved) {
        for (final record in _controller.document.records) {
          if (knownDateKeys.contains(record.dateKey)) continue;
          setState(() => _enteringDateKey = record.dateKey);
          break;
        }
        await _controller.push();
      }
    }
    // pop 的结果早于退出动画结束，控件仍挂载时不能销毁它们的 controller。
    await dialogRoute?.completed;
    locationController.dispose();
    eventController.dispose();
  }

  Future<void> _showEditRecordDialog(DateTime date) async {
    final normalizedDate = _normalizedDate(date);
    final existing = _controller.recordForDate(normalizedDate);
    var tempDate = normalizedDate;
    final locationController =
        TextEditingController(text: existing?.location ?? '');
    final eventController = TextEditingController(text: existing?.event ?? '');
    String? locationError;
    ModalRoute<bool>? dialogRoute;

    final shouldSave = await showDialog<bool>(
      context: context,
      // 输入类弹窗不响应遮罩点击：键盘弹起后弹窗上移、上方遮罩变大，
      // 手滑点到就会连输入一起丢掉。
      barrierDismissible: false,
      builder: (context) {
        dialogRoute = ModalRoute.of<bool>(context);
        return StatefulBuilder(
          builder: (context, setDialogState) {
            void submit() {
              if (locationController.text.trim().isEmpty) {
                setDialogState(() => locationError = '地点不能为空');
                return;
              }
              Navigator.of(context).pop(true);
            }

            return DesktopShortcutHost(
              onSaveForm: submit,
              child: AlertDialog(
                title: const Text('编辑出行记录'),
                content: SingleChildScrollView(
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      OutlinedButton.icon(
                        onPressed: () async {
                          final picked = await _pickDate(initialDate: tempDate);
                          if (picked == null) return;
                          setDialogState(() => tempDate = picked);
                        },
                        icon:
                            const Icon(Icons.calendar_today_outlined, size: 16),
                        label: Text(DateFormat('yyyy-MM-dd').format(tempDate)),
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: locationController,
                        autofocus: isDesktopPlatform,
                        onTapOutside: dismissKeyboardOnTapOutside,
                        onChanged: (_) {
                          if (locationError != null) {
                            setDialogState(() => locationError = null);
                          }
                        },
                        decoration: InputDecoration(
                          labelText: '地点',
                          border: const OutlineInputBorder(),
                          isDense: true,
                          errorText: locationError,
                        ),
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: eventController,
                        onTapOutside: dismissKeyboardOnTapOutside,
                        decoration: const InputDecoration(
                          labelText: '事件',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ],
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(false),
                    child: const Text('取消'),
                  ),
                  FilledButton(
                    onPressed: submit,
                    child: const Text('保存'),
                  ),
                ],
              ),
            );
          },
        );
      },
    );

    if (shouldSave == true) {
      final saved = await _saveRecord(
        date: tempDate,
        location: locationController.text,
        event: eventController.text,
        previousDate: normalizedDate,
      );
      if (saved) await _controller.push();
    }
    await dialogRoute?.completed;
    locationController.dispose();
    eventController.dispose();
  }

  void _showMessage(String text) {
    if (!mounted) return;
    showAppSnackBar(context, text);
  }

  void _handleRecordAction(_TravelRecordAction action, DateTime date) {
    switch (action) {
      case _TravelRecordAction.edit:
        unawaited(_showEditRecordDialog(date));
      case _TravelRecordAction.delete:
        _deleteRecord(date);
    }
  }

  Widget _buildViewSwitch() {
    return SegmentedButton<_TravelViewMode>(
      segments: const [
        ButtonSegment(
          value: _TravelViewMode.table,
          label: Text('表格'),
          icon: Icon(Icons.table_rows_outlined),
        ),
        ButtonSegment(
          value: _TravelViewMode.calendar,
          label: Text('日历'),
          icon: Icon(Icons.calendar_month_outlined),
        ),
        ButtonSegment(
          value: _TravelViewMode.stats,
          label: Text('统计'),
          icon: Icon(Icons.insights_outlined),
        ),
      ],
      selected: {_viewMode},
      onSelectionChanged: (selection) {
        if (selection.isEmpty) return;
        setState(() {
          _viewMode = selection.first;
          _touchedIndex = -1;
        });
      },
    );
  }

  void _handleTableColumnWidthsChanged(double? dateWidth, double? locationWidth) {
    if (_tableDateColumnWidth == dateWidth &&
        _tableLocationColumnWidth == locationWidth) {
      return;
    }
    setState(() {
      _tableDateColumnWidth = dateWidth;
      _tableLocationColumnWidth = locationWidth;
    });
  }

  Widget _buildTableView() {
    final colorScheme = Theme.of(context).colorScheme;
    final rows = _controller.document.records;
    if (rows.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.luggage_outlined,
              size: 42,
              color: colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: 12),
            const Text('还没有出行记录'),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: _controller.processing ? null : () => _showAddRecordDialog(),
              icon: const Icon(Icons.add),
              label: const Text('新增记录'),
            ),
          ],
        ),
      );
    }
    return TravelRecordTable(
      records: rows,
      selectedDateKey: _selectedDateText(),
      onSelectDate: _selectTravelDate,
      actionsBuilder: _buildRecordActions,
      enteringDateKey: _enteringDateKey,
      removingDateKey: _removingDateKey,
      onEntranceEnd: () {
        if (_enteringDateKey == null) return;
        setState(() => _enteringDateKey = null);
      },
      onRemovalCollapsed: (record) {
        unawaited(_deleteRecordNow(record.date).whenComplete(() {
          // 删除被提前挡下（并发操作 / 记录已消失）时也要让行恢复，别卡在塌陷态。
          if (!mounted || _removingDateKey != record.dateKey) return;
          setState(() => _removingDateKey = null);
        }));
      },
      onRemovalInterrupted: (record) {
        // 退场动画被卸载打断：删除不提交，清掉「待删」标记让行恢复，
        // 否则 _removingDateKey 卡住会把后续删除全部静默拦掉。
        if (!mounted || _removingDateKey != record.dateKey) return;
        setState(() => _removingDateKey = null);
      },
      dateColumnWidth: _tableDateColumnWidth,
      locationColumnWidth: _tableLocationColumnWidth,
      onColumnWidthsChanged: _handleTableColumnWidthsChanged,
    );
  }

  void _selectTravelDate(DateTime date) {
    setState(() {
      _selectedDate = _normalizedDate(date);
      _calendarMonth = DateTime(date.year, date.month);
    });
  }

  void _selectCalendarDate(DateTime date) {
    final normalizedDate = _normalizedDate(date);
    setState(() {
      _selectedDate = normalizedDate;
      if (!_multiMonthCalendar &&
          (normalizedDate.year != _calendarMonth.year ||
              normalizedDate.month != _calendarMonth.month)) {
        _calendarMonth = DateTime(normalizedDate.year, normalizedDate.month);
      }
    });
    _handleCalendarDoubleTap(normalizedDate);
  }

  /// 双击日期：已有记录进入编辑，没有记录直接按该日期新增。
  void _handleCalendarDoubleTap(DateTime date) {
    final dateKey = DateFormat('yyyy-MM-dd').format(date);
    if (_pendingCalendarTapKey == dateKey) {
      _calendarDoubleTapTimer?.cancel();
      _calendarDoubleTapTimer = null;
      _pendingCalendarTapKey = null;
      unawaited(_openRecordEditorForDate(date));
      return;
    }
    _calendarDoubleTapTimer?.cancel();
    _pendingCalendarTapKey = dateKey;
    _calendarDoubleTapTimer = Timer(_calendarDoubleTapWindow, () {
      _calendarDoubleTapTimer = null;
      _pendingCalendarTapKey = null;
    });
  }

  Future<void> _openRecordEditorForDate(DateTime date) async {
    if (!mounted || _controller.loading || _controller.processing) return;
    if (_controller.recordForDate(date) == null) {
      await _showAddRecordDialog(initialDate: date);
    } else {
      await _showEditRecordDialog(date);
    }
  }

  Widget _buildRecordActions(TravelRecord record) {
    return PopupMenuButton<_TravelRecordAction>(
      tooltip: '记录操作',
      padding: EdgeInsets.zero,
      style: IconButton.styleFrom(
        minimumSize: const Size(AppSizes.minTapTarget, AppSizes.minTapTarget),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      onSelected: (action) => _handleRecordAction(action, record.date),
      itemBuilder: (context) => const [
        PopupMenuItem(
          value: _TravelRecordAction.edit,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.edit_outlined),
              SizedBox(width: AppSpacing.md),
              Text('编辑'),
            ],
          ),
        ),
        PopupMenuItem(
          value: _TravelRecordAction.delete,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.delete_outline),
              SizedBox(width: AppSpacing.md),
              Text('删除'),
            ],
          ),
        ),
      ],
    );
  }

  void _changeCalendarMonth(int delta) {
    final nextMonth =
        DateTime(_calendarMonth.year, _calendarMonth.month + delta);
    final monthCount = _multiMonthCalendar ? _visibleMonthCount : 1;
    final selectedMonthOffset = (_selectedDate.year - nextMonth.year) * 12 +
        _selectedDate.month -
        nextMonth.month;
    setState(() {
      _calendarMonth = nextMonth;
      if (selectedMonthOffset < 0 || selectedMonthOffset >= monthCount) {
        final lastDay = DateTime(nextMonth.year, nextMonth.month + 1, 0).day;
        _selectedDate = DateTime(
          nextMonth.year,
          nextMonth.month,
          _selectedDate.day > lastDay ? lastDay : _selectedDate.day,
        );
      }
    });
  }

  void _setMultiMonthCalendar(bool multiMonth) {
    if (_multiMonthCalendar == multiMonth) return;
    setState(() {
      _multiMonthCalendar = multiMonth;
      if (!multiMonth) {
        _calendarMonth = DateTime(_selectedDate.year, _selectedDate.month);
      }
    });
  }

  Future<void> _pickCalendarMonth() async {
    final picked = await _showMonthPickerDialog(
      initialMonth: DateTime(_calendarMonth.year, _calendarMonth.month, 1),
    );
    if (picked == null) return;
    setState(() {
      _calendarMonth = DateTime(picked.year, picked.month);
      final maxDay = DateTime(picked.year, picked.month + 1, 0).day;
      final nextDay = _selectedDate.day > maxDay ? maxDay : _selectedDate.day;
      _selectedDate = DateTime(picked.year, picked.month, nextDay);
    });
  }

  Future<DateTime?> _showMonthPickerDialog({
    required DateTime initialMonth,
  }) async {
    var selectedYear = initialMonth.year;
    var selectedMonth = initialMonth.month;
    final years = List<int>.generate(81, (i) => 2020 + i);

    return showDialog<DateTime>(
      context: context,
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              title: const Text('选择年月'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  DropdownButton<int>(
                    value: selectedYear,
                    isExpanded: true,
                    items: years
                        .map(
                          (year) => DropdownMenuItem<int>(
                            value: year,
                            child: Text('$year 年'),
                          ),
                        )
                        .toList(),
                    onChanged: (value) {
                      if (value == null) return;
                      setDialogState(() => selectedYear = value);
                    },
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: List.generate(12, (index) {
                      final month = index + 1;
                      return ChoiceChip(
                        label: Text('$month月'),
                        selected: month == selectedMonth,
                        onSelected: (_) {
                          setDialogState(() => selectedMonth = month);
                        },
                      );
                    }),
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: () {
                    Navigator.of(
                      context,
                    ).pop(DateTime(selectedYear, selectedMonth, 1));
                  },
                  child: const Text('确定'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Widget _buildCalendarContent() {
    if (isDesktopPlatform) {
      return TravelDesktopCalendar(
        month: _calendarMonth,
        selectedDate: _selectedDate,
        records: _controller.document.records,
        multiMonth: _multiMonthCalendar,
        selectedDateDetails:
            _buildSelectedDateCard(_controller.recordForDate(_selectedDate)),
        onSelectDate: _selectCalendarDate,
        onChangeMonth: _changeCalendarMonth,
        onToggleMultiMonth: _setMultiMonthCalendar,
        onVisibleMonthCount: (count) => _visibleMonthCount = count,
        onPickMonth: () => unawaited(_pickCalendarMonth()),
        onToday: () => _selectTravelDate(DateTime.now()),
      );
    }
    return _buildCalendarView();
  }

  Widget _buildCalendarView() {
    final colorScheme = Theme.of(context).colorScheme;
    final selectedRecord = _controller.recordForDate(_selectedDate);
    final year = _calendarMonth.year;
    final month = _calendarMonth.month;
    final firstDayOfMonth = DateTime(year, month, 1);
    final daysInMonth = DateTime(year, month + 1, 0).day;
    final startWeekday = firstDayOfMonth.weekday;
    final today = DateTime.now();
    final todayKey = DateFormat('yyyy-MM-dd').format(today);

    return ListView(
      padding: EdgeInsets.zero,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            IconButton(
              tooltip: '上个月',
              onPressed: () => _changeCalendarMonth(-1),
              icon: const Icon(Icons.chevron_left),
            ),
            InkWell(
              onTap: _pickCalendarMonth,
              borderRadius: AppRadius.badgeAll,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                child: Row(
                  children: [
                    Text(
                      '$year年$month月',
                      style: AppText.sectionTitle,
                    ),
                    const SizedBox(width: 4),
                    const Icon(Icons.unfold_more, size: 16),
                  ],
                ),
              ),
            ),
            IconButton(
              tooltip: '下个月',
              onPressed: () => _changeCalendarMonth(1),
              icon: const Icon(Icons.chevron_right),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Row(
          children: ['一', '二', '三', '四', '五', '六', '日']
              .map(
                (d) => Expanded(
                  child: Center(
                    child: Text(
                      d,
                      style: AppText.caption.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              )
              .toList(),
        ),
        const SizedBox(height: 4),
        GridView.count(
          crossAxisCount: 7,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          childAspectRatio: 1.0,
          children: List.generate(42, (index) {
            final dayOffset = index - (startWeekday - 1);
            if (dayOffset < 0 || dayOffset >= daysInMonth) {
              return const SizedBox.shrink();
            }
            final day = dayOffset + 1;
            final date = DateTime(year, month, day);
            final dateKey = DateFormat('yyyy-MM-dd').format(date);
            final isSelected = dateKey == _selectedDateText();
            final isToday = dateKey == todayKey;
            final hasEvent = _controller.recordDateKeys.contains(dateKey);

            return GestureDetector(
              onTap: () => _selectCalendarDate(date),
              child: Container(
                margin: const EdgeInsets.all(2),
                decoration: BoxDecoration(
                  color: isSelected
                      ? context.wallpaperFill(colorScheme.primaryContainer)
                      : hasEvent
                          ? context
                              .wallpaperFill(colorScheme.surfaceContainerHigh)
                          : null,
                  border: isToday
                      ? Border.all(color: colorScheme.primary, width: 1.5)
                      : null,
                  borderRadius: AppRadius.badgeAll,
                ),
                child: Center(
                  child: Text(
                    '$day',
                    style: AppText.body.copyWith(
                      fontWeight:
                          isSelected ? FontWeight.bold : FontWeight.normal,
                      color: isSelected ? colorScheme.onPrimaryContainer : null,
                    ),
                  ),
                ),
              ),
            );
          }),
        ),
        const SizedBox(height: 12),
        _buildSelectedDateCard(selectedRecord),
      ],
    );
  }

  Widget _buildSelectedDateCard(TravelRecord? record) => ValueChangeTransition(
        value: _selectedDate,
        child: TravelDateDetails(
          date: _selectedDate,
          record: record,
          enabled: !_controller.processing,
          onAdd: () =>
              unawaited(_showAddRecordDialog(initialDate: _selectedDate)),
          onEdit: () => unawaited(_showEditRecordDialog(_selectedDate)),
          onDelete: () => _deleteRecord(_selectedDate),
        ),
      );

  Widget _buildStatsView() {
    final colorScheme = Theme.of(context).colorScheme;
    final records = _controller.document.records;

    if (records.isEmpty) {
      return const Center(child: Text('暂无出行记录，无法统计'));
    }

    // 按地点统计（空格分隔的多个地点分别计数）
    final locationCounts = <String, int>{};
    for (final r in records) {
      for (final loc in r.location.split(RegExp(r'\s+'))) {
        final trimmed = loc.trim();
        if (trimmed.isNotEmpty) {
          locationCounts[trimmed] = (locationCounts[trimmed] ?? 0) + 1;
        }
      }
    }
    final sortedLocations = locationCounts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    // 按月统计
    final monthCounts = <String, int>{};
    final monthLocations = <String, Set<String>>{};
    for (final r in records) {
      final key = DateFormat('yyyy-MM').format(r.date);
      monthCounts[key] = (monthCounts[key] ?? 0) + 1;
      for (final loc in r.location.split(RegExp(r'\s+'))) {
        final trimmed = loc.trim();
        if (trimmed.isNotEmpty) {
          monthLocations.putIfAbsent(key, () => {}).add(trimmed);
        }
      }
    }
    final sortedMonths = monthCounts.entries.toList()
      ..sort((a, b) => b.key.compareTo(a.key));

    // 饼图数据：Top 7 + 其他
    final topLocations = sortedLocations.take(7).toList();
    final otherCount = sortedLocations.length > 7
        ? sortedLocations.skip(7).fold(0, (sum, e) => sum + e.value)
        : 0;
    final pieData = [...topLocations];
    if (otherCount > 0) {
      pieData.add(MapEntry('其他', otherCount));
    }
    final total = records.length;

    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 汇总信息
          Row(
            children: [
              _buildStatCard(
                colorScheme: colorScheme,
                value: '$total',
                label: '出行次数',
                accentColor: colorScheme.primary,
              ),
              const SizedBox(width: 12),
              _buildStatCard(
                colorScheme: colorScheme,
                value: '${locationCounts.length}',
                label: '到访地点',
                accentColor: AppSemanticColors.info,
              ),
            ],
          ),
          const SizedBox(height: 20),

          // 地点分布饼图
          Text(
            '地点分布',
            style: AppText.body.copyWith(
              fontWeight: FontWeight.w600,
              color: colorScheme.onSurface,
            ),
          ),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: colorScheme.surfaceContainerLowest,
              borderRadius: AppRadius.cardAll,
            ),
            child: Column(
              children: [
                SizedBox(
                  height: 220,
                  child: PieChart(
                    PieChartData(
                      pieTouchData: PieTouchData(
                        touchCallback: (FlTouchEvent event, pieTouchResponse) {
                          setState(() {
                            if (!event.isInterestedForInteractions ||
                                pieTouchResponse == null ||
                                pieTouchResponse.touchedSection == null) {
                              if (event is FlTapUpEvent) {
                                _touchedIndex = -1;
                              }
                              return;
                            }
                            _touchedIndex = pieTouchResponse
                                .touchedSection!.touchedSectionIndex;
                          });
                        },
                      ),
                      sectionsSpace: 2,
                      centerSpaceRadius: 36,
                      sections: List.generate(pieData.length, (i) {
                        final entry = pieData[i];
                        final color = AppSemanticColors.chartAt(i);
                        final percentage = entry.value / total * 100;
                        final isTouched = i == _touchedIndex;
                        return PieChartSectionData(
                          color: color,
                          value: entry.value.toDouble(),
                          title: isTouched
                              ? '${entry.key}\n${percentage.toStringAsFixed(1)}%'
                              : (percentage < 5
                                  ? ''
                                  : '${percentage.toStringAsFixed(1)}%'),
                          radius: isTouched ? 56.0 : 48.0,
                          titlePositionPercentageOffset: isTouched ? 1.5 : 0.5,
                          titleStyle:
                              (isTouched ? AppText.caption : AppText.badge)
                                  .copyWith(
                            fontWeight: FontWeight.bold,
                            color: isTouched
                                ? colorScheme.onSurface
                                : AppSemanticColors.onColor(color),
                          ),
                        );
                      }),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 14,
                  runSpacing: 6,
                  alignment: WrapAlignment.center,
                  children: List.generate(pieData.length, (i) {
                    final entry = pieData[i];
                    final color = AppSemanticColors.chartAt(i);
                    return Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 10,
                          height: 10,
                          decoration: BoxDecoration(
                            color: color,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 4),
                        Text(
                          entry.key,
                          style: AppText.caption.copyWith(
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    );
                  }),
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),

          // 月度统计表格
          Text(
            '月度统计',
            style: AppText.body.copyWith(
              fontWeight: FontWeight.w600,
              color: colorScheme.onSurface,
            ),
          ),
          const SizedBox(height: 8),
          TravelMonthlyTable(
            monthCounts: sortedMonths,
            locationsByMonth: monthLocations,
          ),
          const SizedBox(height: 16),
        ],
      ),
    );
  }

  Widget _buildStatCard({
    required ColorScheme colorScheme,
    required String value,
    required String label,
    required Color accentColor,
  }) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 12),
        decoration: BoxDecoration(
          color: colorScheme.surfaceContainerLowest,
          borderRadius: AppRadius.cardAll,
        ),
        child: Column(
          children: [
            Text(
              value,
              style: AppText.display.copyWith(
                fontWeight: FontWeight.bold,
                color: accentColor,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              label,
              style: AppText.caption.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => DayChangeBoundary(
        onDayChanged: _handleDayChanged,
        canHandleDayChange: () => !_controller.loading && !_controller.processing,
        builder: (_) => DesktopShortcutHost(
          autofocus: true,
          onNewItem: () => unawaited(_showAddRecordDialog()),
          isAvailable: (_) => !_controller.loading && !_controller.processing,
          child: _buildPage(context),
        ),
      );

  /// 跨过午夜且仍停在“今天”时，把选中日期和日历月份推进到新的一天。
  void _handleDayChanged(DateTime previousDay, DateTime today) {
    if (!mounted || _controller.loading || _controller.processing) return;
    if (!isSameLocalDay(_selectedDate, previousDay)) return;
    setState(() {
      _selectedDate = today;
      _calendarMonth = DateTime(today.year, today.month);
    });
  }

  void _openSyncCenter() {
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) =>
            const SyncCenterScreen(initialModule: SyncModule.travel),
      ),
    );
  }

  Widget _buildPage(BuildContext context) {
    if (_controller.loading) {
      return Scaffold(
        appBar: AppBar(title: const Text('出行')),
        body: const Center(child: CircularProgressIndicator()),
      );
    }
    return Scaffold(
      appBar: AppBar(
        title: const Text('出行'),
        actions: [
          SyncStatusButton(
            modules: const [SyncModule.travel],
            onPressed: _openSyncCenter,
          ),
          IconButton(
            tooltip: desktopShortcutTooltip(
                context, '新增记录', DesktopShortcutActionType.newItem),
            onPressed: _controller.processing ? null : () => _showAddRecordDialog(),
            icon: const Icon(Icons.add),
          ),
        ],
      ),
      body: Padding(
        padding: AppSpacing.cardComfortable,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildViewSwitch(),
            const SizedBox(height: AppSpacing.md),
            Expanded(
              child: ValueChangeTransition(
                value: _viewMode,
                child: _viewMode == _TravelViewMode.table
                    ? _buildTableView()
                    : _viewMode == _TravelViewMode.calendar
                        ? _buildCalendarContent()
                        : _buildStatsView(),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
