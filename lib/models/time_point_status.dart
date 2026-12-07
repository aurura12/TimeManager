/// 目标在某天某个统计区间内的达成状态。
///
/// 只描述结果，不含计算逻辑；计算在 TimeProvider.getTimePointStatus 里完成。
/// 放在 models 是为了让统计缓存和 UI 不必为了一个枚举 import 整个 TimeProvider。
enum TimePointStatus { onTime, late, notDone }
