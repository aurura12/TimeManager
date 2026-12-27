import 'package:material_ui/material_ui.dart';

import '../../theme/app_semantic_colors.dart';
import '../../theme/app_theme.dart';
import '../../theme/app_tokens.dart';

/// 日期头的高度。左侧时间轴顶端留白与三列列头共用这个高度才能对齐刻度。
const double kDayHeaderHeight = 40;

const List<String> _kWeekdayLabels = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];

/// Windows 三列视图下的单列日期头：显示日期 + 星期，今天的列高亮。
class DayHeader extends StatelessWidget {
  final DateTime date;

  const DayHeader({super.key, required this.date});

  bool get _isToday {
    final now = DateTime.now();
    return now.year == date.year &&
        now.month == date.month &&
        now.day == date.day;
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final today = _isToday;
    final pageSurface = AppSurfaces.of(context).page;
    // primary 压在 12% primary 淡底上要压深才够对比
    final todayBg =
        AppSemanticColors.tint(colorScheme.primary, pageSurface, 0.24);
    final onTodayBg =
        AppSemanticColors.onTint(colorScheme.primary, pageSurface, alpha: 0.24);
    return SizedBox(
      height: kDayHeaderHeight,
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 2, vertical: 4),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: today ? todayBg : null,
          borderRadius: AppRadius.badgeAll,
        ),
        child: Text(
          '${today ? '今天 · ' : ''}${date.month}月${date.day}日 ${_kWeekdayLabels[date.weekday - 1]}',
          style: AppText.caption.copyWith(
            fontWeight: today ? FontWeight.bold : FontWeight.w500,
            color: today ? onTodayBg : colorScheme.onSurfaceVariant,
          ),
          overflow: TextOverflow.ellipsis,
        ),
      ),
    );
  }
}
