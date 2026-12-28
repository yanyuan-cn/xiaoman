import '../data/models.dart';

const List<List<String>> _banks = <List<String>>[
  <String>['招商银行', '招行'],
  <String>['工商银行', '工行'],
  <String>['建设银行', '建行'],
  <String>['农业银行', '农行'],
  <String>['中国银行', '中行'],
  <String>['交通银行', '交行'],
  <String>['邮储银行', '邮政储蓄', '邮储'],
  <String>['中信银行', '中信'],
  <String>['民生银行', '民生'],
  <String>['光大银行', '光大'],
  <String>['平安银行', '平安'],
  <String>['浦发银行', '浦发'],
  <String>['广发银行', '广发'],
  <String>['华夏银行', '华夏'],
  <String>['兴业银行', '兴业'],
  <String>['北京银行'],
  <String>['上海银行'],
  <String>['宁波银行'],
  <String>['重庆农村商业银行', '重庆农商行', '农村商业银行', '农商行'],
];

/// 根据屏幕识别到的支付卡 / 付款方式（必要时结合来源）给小满的账户打分匹配。
///
/// 规则优先级：卡号后四位 > 银行名 > 余额宝/花呗/零钱等渠道 > 来源（支付宝/微信）。
int? matchAccountIdForAuto(
  List<Account> accounts, {
  String paymentMethod = '',
  String source = '',
}) {
  if (accounts.isEmpty) return null;
  final String pm = paymentMethod.trim();
  final String src = source.trim();

  final Set<String> digits = <String>{
    for (final Match m in RegExp(r'\d{4}').allMatches(pm)) m.group(0)!,
  };

  final List<String> pmBanks = <String>[
    for (final List<String> group in _banks)
      for (final String alias in group)
        if (pm.contains(alias)) alias,
  ];

  // 括号里的备注，如「支付宝小荷包(😘私房钱)」→ 私房钱
  final Match? remarkMatch = RegExp(r'[（(]([^()（）]{1,16})[)）]').firstMatch(pm);
  final String remark = remarkMatch == null
      ? ''
      : remarkMatch.group(1)!.replaceAll(RegExp(r'[^\u4e00-\u9fa5A-Za-z0-9]'), '');

  int score(Account a) {
    final String name = a.displayName;
    int s = 0;
    for (final String d in digits) {
      if (name.contains(d)) s += 100;
    }
    for (final String b in pmBanks) {
      if (name.contains(b)) {
        s += 40;
        break;
      }
    }
    // 同一家银行的简写（招行 ↔ 招商银行）
    for (final List<String> group in _banks) {
      if (!group.any((String x) => pm.contains(x))) continue;
      if (group.any((String x) => name.contains(x))) s += 30;
    }
    if (pm.contains('余额宝')) {
      if (name.contains('余额宝')) {
        s += 60;
      } else if (name.contains('支付宝')) {
        s += 30;
      }
    }
    if (pm.contains('花呗')) {
      if (name.contains('花呗')) {
        s += 60;
      } else if (name.contains('支付宝')) {
        s += 30;
      }
    }
    if (pm.contains('小荷包')) {
      if (name.contains('小荷包')) {
        s += 60;
      } else if (name.contains('支付宝')) {
        s += 30;
      }
    }
    if (remark.length >= 2 && name.contains(remark)) s += 80;
    if (pm.contains('零钱') || pm.contains('微信')) {
      if (name.contains('零钱')) {
        s += 60;
      } else if (name.contains('微信')) {
        s += 30;
      }
    }
    if (pm.contains('云闪付') && name.contains('云闪付')) s += 40;
    if (pm.contains('数字人民币') && name.contains('数字人民币')) s += 40;

    if (s == 0 && src.isNotEmpty) {
      if (src.contains('支付宝') && name.contains('支付宝')) s += 25;
      if ((src.contains('微信') || src == '微信') && name.contains('微信')) s += 25;
      if (src.contains('云闪付') && name.contains('云闪付')) s += 25;
      for (final List<String> group in _banks) {
        if (!group.any((String x) => src.contains(x))) continue;
        if (group.any((String x) => name.contains(x))) {
          s += 25;
          break;
        }
      }
    }
    return s;
  }

  Account? best;
  int bestScore = 0;
  for (final Account a in accounts) {
    final int s = score(a);
    if (s > bestScore) {
      bestScore = s;
      best = a;
    }
  }
  return best?.id;
}
