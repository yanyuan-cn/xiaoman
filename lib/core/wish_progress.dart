/// 计划（原「想买」）的时间进度条。
///
/// 进度只看「离设定日期还有几天」，统一按 [kWishProgressHorizonDays] 天窗口算：
/// 越接近设定日期越满，到期或过期就是满格。不依赖创建日期，
/// 所以两个计划的条子可以直接比较——剩 19 天的条子一定比剩 34 天的长。
const int kWishProgressHorizonDays = 60;

double wishProgressFraction(
  int? daysLeft, {
  int horizonDays = kWishProgressHorizonDays,
}) {
  if (daysLeft == null) return 0;
  final int horizon = horizonDays <= 0 ? 1 : horizonDays;
  final double raw = (horizon - daysLeft) / horizon;
  if (raw < 0.04) return 0.04;
  if (raw > 1) return 1;
  return raw;
}
