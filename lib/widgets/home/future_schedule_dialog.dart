import 'package:material_ui/material_ui.dart';

import '../../contracts/schedule_query.dart';
import '../../theme/app_tokens.dart';
import '../../utils/schedule_date_key.dart';
import '../../utils/time_slot_segment.dart';

/// 按自然日合并连续的相同事件，供未来日程列表展示。
class FutureScheduleEntry {
  const FutureScheduleEntry(this.date, this.start, this.end, this.label);

  final DateTime date;
  final int start;
  final int end;
  final String label;
}

List<FutureScheduleEntry> futureScheduleEntries(
    ScheduleQuery query, DateTime now,
    {int days = 30}) {
  final entries = <FutureScheduleEntry>[];
  final today = DateTime(now.year, now.month, now.day);
  final minuteNow = now.hour * 60 + now.minute;
  for (var day = 0; day < days; day++) {
    final date = DateTime(today.year, today.month, today.day + day);
    final slots = query.getSlotsForDate(scheduleDateKeyOf(date));
    if (slots == null) continue;
    for (var i = 0; i < slots.length;) {
      final slot = slots[i];
      if (!slot.recorded || slot.label == null) {
        i++;
        continue;
      }
      var end = i + 1;
      while (end < slots.length && canJoinTimeSlots(slot, slots[end])) {
        end++;
      }
      if (day > 0 || end * 10 > minuteNow) {
        entries.add(FutureScheduleEntry(date, i * 10, end * 10, slot.label!));
      }
      i = end;
    }
  }
  return entries;
}

String _clock(int minutes) =>
    '${(minutes ~/ 60).toString().padLeft(2, '0')}:${(minutes % 60).toString().padLeft(2, '0')}';

/// 只读取当前身份已加载的日程，点击条目可回到记录页定位。
class FutureScheduleDialog extends StatelessWidget {
  const FutureScheduleDialog({
    super.key,
    required this.query,
    required this.now,
    required this.onSelect,
  });

  final ScheduleQuery query;
  final DateTime now;
  final void Function(DateTime date, int minutes) onSelect;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('未来日程'),
      content: SizedBox(
        width: AppSizes.dialogMaxWidth,
        height: MediaQuery.sizeOf(context).height * 0.55,
        child: ListenableBuilder(
          listenable: query,
          builder: (context, _) {
            final entries = futureScheduleEntries(query, now);
            if (entries.isEmpty) {
              return const Center(child: Text('未来 30 天暂无日程'));
            }
            return ListView.builder(
              itemCount: entries.length,
              itemBuilder: (context, index) {
                final entry = entries[index];
                final date = entry.date;
                final previous = index == 0 ? null : entries[index - 1].date;
                final showDate = previous != date;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (showDate)
                      Padding(
                        padding: const EdgeInsets.only(top: AppSpacing.sm),
                        child: Text(
                          '${date.month}月${date.day}日',
                          style: AppText.caption,
                        ),
                      ),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(entry.label),
                      subtitle:
                          Text('${_clock(entry.start)}–${_clock(entry.end)}'),
                      onTap: () => onSelect(date, entry.start),
                    ),
                  ],
                );
              },
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}
