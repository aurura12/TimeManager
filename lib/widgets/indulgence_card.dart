import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../models/daily_time_record.dart';
import '../models/diary_kind.dart';
import '../models/sync_center_state.dart';
import '../providers/indulgence_provider.dart';
import '../theme/app_theme.dart';
import '../theme/app_tokens.dart';
import '../utils/app_snack_bar.dart';
import '../utils/confirm_dialog.dart';
import '../utils/haptics.dart';
import 'day_change_boundary.dart';
import 'time_wheel_sheet.dart';

class IndulgenceCard extends StatefulWidget {
  const IndulgenceCard({super.key});

  @override
  State<IndulgenceCard> createState() => _IndulgenceCardState();
}

class _IndulgenceCardState extends State<IndulgenceCard> {
  bool _expanded = false;

  Future<void> _pickDate(IndulgenceProvider provider) async {
    final now = provider.now;
    final date = await showDatePicker(
      context: context,
      initialDate: DateTime(now.year, now.month, now.day - 1),
      currentDate: now,
      firstDate: DateTime(1900),
      lastDate: now,
      helpText: '选择放纵记录日期',
      confirmText: '下一步',
      cancelText: '取消',
    );
    if (!mounted || date == null || !provider.canRecord) return;
    await _edit(provider, date);
  }

  Future<void> _edit(IndulgenceProvider provider, DateTime date) async {
    final existing = provider.recordFor(date);
    final picked = await showTimeWheelSheet(
      context,
      initialTime: TimeOfDay.fromDateTime(existing?.time ?? provider.now),
      title: '${existing == null ? '补填' : '修改'}${date.month}月${date.day}日放纵时间',
    );
    if (!mounted || picked == null) return;
    final time =
        DateTime(date.year, date.month, date.day, picked.hour, picked.minute);
    await _save(
        () => provider.record(time,
            expectedKind: DiaryKind.g, replaceExisting: existing != null),
        message: '已保存 ${DailyTimeRecord.keyForDate(time)} 的放纵记录');
  }

  Future<void> _delete(
      IndulgenceProvider provider, DailyTimeRecord record) async {
    final confirmed = await showConfirmDialog(
      context,
      title: '删除放纵记录？',
      message: '将删除 ${record.dateKey} ${record.timeLabel} 的记录。',
      confirmLabel: '删除',
      destructive: true,
    );
    if (!mounted || !confirmed) return;
    await _save(() => provider.remove(record.time, expectedKind: DiaryKind.g));
  }

  Future<void> _save(Future<void> Function() action, {String? message}) async {
    try {
      await action();
      if (!mounted) return;
      playHaptic(context, HapticStrength.light);
      if (message != null) showAppSnackBar(context, message);
    } on ArgumentError catch (error) {
      if (mounted) showAppSnackBar(context, error.message.toString());
    } on StateError catch (error) {
      if (mounted) showAppSnackBar(context, error.message);
    } catch (_) {
      if (mounted) showAppSnackBar(context, '放纵记录保存失败，请重试');
    }
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<IndulgenceProvider>();
    return DayChangeBoundary(
      clock: () => provider.now,
      builder: (context) => _card(context, provider),
    );
  }

  Widget _card(BuildContext context, IndulgenceProvider provider) {
    final scheme = Theme.of(context).colorScheme;
    final hint = AppText.caption.copyWith(color: scheme.onSurfaceVariant);
    final now = provider.now;
    final today = provider.recordFor(now);
    final months = provider.monthlyRecords(now);
    final total = months.values.fold<int>(0, (sum, days) => sum + days.length);
    return Container(
      padding: AppSpacing.cardComfortable,
      decoration: BoxDecoration(
        color: context.wallpaperFill(AppSurfaces.of(context).card),
        borderRadius: AppRadius.cardAll,
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Icon(Icons.spa_outlined, color: scheme.primary),
            const SizedBox(width: AppSpacing.sm),
            const Expanded(
                child: Text('佳琪今天放纵了吗？', style: AppText.sectionTitle)),
            if (provider.readOnly) Text('只读', style: hint),
          ]),
          const SizedBox(height: AppSpacing.md),
          if (provider.loadError != null) ...[
            Text(provider.loadError!, style: AppText.body),
            TextButton(onPressed: provider.reload, child: const Text('重试')),
          ] else if (!provider.isLoaded)
            const Text('正在读取放纵记录…', style: AppText.body)
          else if (provider.kind == null)
            const Text('请先在“我的”中选择身份', style: AppText.body)
          else ...[
            Wrap(
              spacing: AppSpacing.lg,
              runSpacing: AppSpacing.sm,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(today == null ? '今天还未记录' : '今天已记录 · ${today.timeLabel}',
                    style: AppText.body),
                if (!provider.readOnly) ...[
                  if (today == null)
                    FilledButton.icon(
                      onPressed: provider.canRecord
                          ? () => _save(() => provider.markToday(DiaryKind.g))
                          : null,
                      icon: const Icon(Icons.add),
                      label: const Text('今天放纵了'),
                    )
                  else ...[
                    TextButton.icon(
                      onPressed: provider.canRecord
                          ? () => _edit(provider, today.time)
                          : null,
                      icon: const Icon(Icons.edit_outlined),
                      label: const Text('修改时间'),
                    ),
                    TextButton.icon(
                      onPressed: provider.canRecord
                          ? () => _save(() => provider.remove(today.time,
                              expectedKind: DiaryKind.g))
                          : null,
                      icon: const Icon(Icons.undo),
                      label: const Text('撤销今天的记录'),
                    ),
                  ],
                  TextButton.icon(
                    onPressed:
                        provider.canRecord ? () => _pickDate(provider) : null,
                    icon: const Icon(Icons.calendar_month_outlined),
                    label: const Text('补填记录'),
                  ),
                ],
              ],
            ),
            if (provider.syncEnabled &&
                provider.syncStatus != SyncModuleStatus.success)
              Text(provider.syncStatus.label, style: hint),
            Divider(color: scheme.outlineVariant),
            Wrap(
              spacing: AppSpacing.xl,
              runSpacing: AppSpacing.sm,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                _metric('近 7 天', provider.recentRecords(now).length, hint),
                _metric('近 30 天', provider.last30Days(now), hint),
                _metric('累计', total, hint),
                if (months.isNotEmpty)
                  TextButton.icon(
                    onPressed: () => setState(() => _expanded = !_expanded),
                    icon:
                        Icon(_expanded ? Icons.expand_less : Icons.expand_more),
                    label: Text(_expanded ? '收起明细' : '每月明细'),
                  ),
              ],
            ),
            if (_expanded)
              for (final month in months.entries)
                Padding(
                  padding: const EdgeInsets.only(top: AppSpacing.md),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('${month.key} · ${month.value.length} 天',
                          style: AppText.body),
                      for (final record in month.value)
                        Row(children: [
                          Expanded(
                              child: Text('${record.time.day} 日', style: hint)),
                          if (provider.readOnly)
                            Text(record.timeLabel, style: AppText.body)
                          else ...[
                            TextButton.icon(
                              key:
                                  ValueKey('indulgence-edit-${record.dateKey}'),
                              onPressed: provider.canRecord
                                  ? () => _edit(provider, record.time)
                                  : null,
                              icon: const Icon(Icons.edit_outlined),
                              label: Text(record.timeLabel),
                            ),
                            IconButton(
                              tooltip: '删除${record.dateKey}的放纵记录',
                              onPressed: provider.canRecord
                                  ? () => _delete(provider, record)
                                  : null,
                              icon: const Icon(Icons.delete_outline),
                            ),
                          ],
                        ]),
                    ],
                  ),
                ),
          ],
        ],
      ),
    );
  }

  Widget _metric(String label, int count, TextStyle hint) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: hint),
          Text('$count 天', style: AppText.sectionTitle),
        ],
      );
}
