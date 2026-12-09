import '../models/check_in_document.dart';
import '../models/check_in_goal.dart';

/// 打卡域的纯规则：目标保存校验与打卡请求校验。
///
/// 不依赖网络、存储或状态，调用方传入当时的文档与身份即可。
abstract final class CheckInRules {
  /// 保存/编辑目标前的业务校验。
  static String? validateGoalMutation({
    required CheckInGoal goal,
    required CheckInDocument document,
    required String userId,
    required String userEmail,
  }) {
    final start = goal.startDate;
    final end = goal.endDate;
    if (start != null &&
        end != null &&
        DateTime(end.year, end.month, end.day)
            .isBefore(DateTime(start.year, start.month, start.day))) {
      return '结束日期不能早于开始日期';
    }

    final existing = document.goals.where((g) => g.id == goal.id).firstOrNull;
    if (existing != null && !existing.isOwnedBy(userId, email: userEmail)) {
      return '只能修改自己创建的目标';
    }

    // 新建目标通常没有 owner 字段；若调用方显式携带了归属，则也必须属于当前
    // 逻辑身份，避免通过服务层直接伪造他人的目标。
    final hasOwner =
        goal.ownerId.trim().isNotEmpty || goal.ownerEmail.trim().isNotEmpty;
    if (existing == null &&
        hasOwner &&
        !goal.isOwnedBy(userId, email: userEmail)) {
      return '目标归属与当前身份不一致';
    }
    return null;
  }

  /// 提交打卡前的统一规则校验。
  ///
  /// 只校验归属、目标有效期、照片/位置等硬性要求，**不做次数限制**：
  /// `goal.targetCount` 与 `goal.period` 只用于统计展示，不参与拦截。
  static String? validateCheckInRequest({
    required CheckInGoal goal,
    required String userId,
    required String userEmail,
    required DateTime now,
    DateTime? backfillDate,
    bool hasPhoto = true,
    bool hasLocation = true,
  }) {
    if (!goal.isOwnedBy(userId, email: userEmail)) {
      return '只能在自己的目标下打卡';
    }
    if (goal.isArchived) return '已归档的目标不能打卡';

    final effectiveDate = backfillDate ?? now;
    if (effectiveDate.isAfter(now)) return '不能补打未来日期';
    if (!goal.allowsCheckInAt(effectiveDate)) {
      final start = goal.startDate;
      if (start != null &&
          DateTime(effectiveDate.year, effectiveDate.month, effectiveDate.day)
              .isBefore(DateTime(start.year, start.month, start.day))) {
        return '目标尚未开始，不能打卡';
      }
      return '已超过目标结束日期，不能打卡';
    }

    if (goal.requirePhoto && !hasPhoto) return '请先添加打卡照片';
    if (goal.requireLocation && !hasLocation) return '请先获取打卡位置';

    // 打卡不做次数限制：targetCount 只用于统计（进度、徽标、连续天数），
    // 不管目标周期内已经打过几次，都允许继续打卡 / 补打卡。
    return null;
  }
}
