import 'dart:io' show Platform;

import 'package:flutter/services.dart';

/// 自动记账识别到的一笔待确认账单（来自原生无障碍/通知识别）。
class AutoBillDraft {
  const AutoBillDraft({
    required this.type,
    required this.amountCents,
    required this.merchant,
    required this.note,
    required this.source,
    required this.packageName,
    required this.timeMs,
    this.orderNo = '',
    this.paymentMethod = '',
  });

  final String type; // 'expense' | 'income' | 'transfer'
  final int amountCents;
  final String merchant;
  final String note;
  final String source;
  final String packageName;
  final int timeMs;
  final String orderNo;

  /// 支付卡 / 付款方式（如「余额宝」「招商银行储蓄卡(6264)」）。
  final String paymentMethod;

  DateTime get time => DateTime.fromMillisecondsSinceEpoch(timeMs);

  factory AutoBillDraft.fromMap(Map<Object?, Object?> m) {
    return AutoBillDraft(
      type: (m['type'] as String?) ?? 'expense',
      amountCents: (m['amountCents'] as num?)?.toInt() ?? 0,
      merchant: (m['merchant'] as String?) ?? '',
      note: (m['note'] as String?) ?? '',
      source: (m['source'] as String?) ?? '',
      packageName: (m['packageName'] as String?) ?? '',
      timeMs: (m['timeMs'] as num?)?.toInt() ?? 0,
      orderNo: (m['orderNo'] as String?) ?? '',
      paymentMethod: (m['paymentMethod'] as String?) ?? '',
    );
  }

  bool get isIncome => type == 'income';

  bool get isTransfer => type == 'transfer';
}

/// 一个可监听的支付/银行 App。
class AutoSource {
  const AutoSource(this.packageName, this.label);

  final String packageName;
  final String label;
}

const List<AutoSource> kAutoSources = <AutoSource>[
  AutoSource('com.tencent.mm', '微信'),
  AutoSource('com.eg.android.AlipayGphone', '支付宝'),
  AutoSource('com.unionpay', '云闪付'),
  AutoSource('com.icbc', '工商银行'),
  AutoSource('com.android.bankabc', '农业银行'),
  AutoSource('com.chinamworld.main', '建设银行'),
  AutoSource('com.chinamworld.bocmbci', '中国银行'),
  AutoSource('com.bankcomm.Bankcomm', '交通银行'),
  AutoSource('cmb.pb', '招商银行'),
  AutoSource('com.cmbchina.ccd.pluto.cmbActivity', '掌上生活'),
  AutoSource('com.yitong.mbank.psbc', '邮储银行'),
  AutoSource('com.citiccard.mobilebank', '中信银行'),
  AutoSource('com.cmbc.cc.mbank', '民生银行'),
  AutoSource('com.cebbank.mobile.cemb', '光大银行'),
  AutoSource('com.pingan.paces.ccms', '平安银行'),
  AutoSource('com.spdbccc.app', '浦发银行'),
  AutoSource('com.cgbchina.xpt', '广发银行'),
  AutoSource('com.sankuai.meituan', '美团'),
  AutoSource('com.jingdong.app.mall', '京东'),
  AutoSource('com.jd.jrapp', '京东金融'),
  AutoSource('com.xunmeng.pinduoduo', '拼多多'),
  AutoSource('com.taobao.taobao', '淘宝'),
  AutoSource('com.ss.android.ugc.aweme', '抖音'),
  AutoSource('cn.gov.pbc.dcep', '数字人民币'),
];

/// 原生自动记账桥的状态快照。
class AutoBookStatus {
  const AutoBookStatus({
    required this.enabled,
    required this.accessibilityEnabled,
    required this.notificationsEnabled,
    required this.dedupSeconds,
    required this.packages,
    required this.pending,
    this.lastEvent,
    this.overlayAllowed = false,
    this.overlayVisible = false,
    this.directRecord = false,
  });

  final bool enabled;
  final bool accessibilityEnabled;
  final bool notificationsEnabled;
  final int dedupSeconds;
  final List<String> packages;
  final AutoBillDraft? pending;
  final AutoEvent? lastEvent;
  final bool overlayAllowed;
  final bool overlayVisible;
  final bool directRecord;

  bool get running => enabled && accessibilityEnabled;

  factory AutoBookStatus.fromMap(Map<Object?, Object?> m) {
    final Object? rawPkgs = m['packages'];
    final List<String> pkgs = rawPkgs is List
        ? rawPkgs.whereType<String>().toList(growable: false)
        : const <String>[];
    final Object? rawPending = m['pending'];
    final Object? rawEvent = m['lastEvent'];
    return AutoBookStatus(
      enabled: m['enabled'] == true,
      accessibilityEnabled: m['accessibilityEnabled'] == true,
      notificationsEnabled: m['notificationsEnabled'] == true,
      dedupSeconds: (m['dedupSeconds'] as num?)?.toInt() ?? 60,
      packages: pkgs,
      pending: rawPending is Map
          ? AutoBillDraft.fromMap(rawPending.cast<Object?, Object?>())
          : null,
      lastEvent: rawEvent is Map
          ? AutoEvent.fromMap(rawEvent.cast<Object?, Object?>())
          : null,
      overlayAllowed: m['overlayAllowed'] == true,
      overlayVisible: m['overlayVisible'] == true,
      directRecord: m['directRecord'] == true,
    );
  }
}

/// 最近一次收到的候选通知及其处理结果，用于排查「为什么没有弹窗」。
class AutoEvent {
  const AutoEvent({
    required this.packageName,
    required this.title,
    required this.text,
    required this.result,
    required this.timeMs,
  });

  final String packageName;
  final String title;
  final String text;
  final String result;
  final int timeMs;

  DateTime get time => DateTime.fromMillisecondsSinceEpoch(timeMs);

  factory AutoEvent.fromMap(Map<Object?, Object?> m) {
    return AutoEvent(
      packageName: (m['packageName'] as String?) ?? '',
      title: (m['title'] as String?) ?? '',
      text: (m['text'] as String?) ?? '',
      result: (m['result'] as String?) ?? '',
      timeMs: (m['timeMs'] as num?)?.toInt() ?? 0,
    );
  }
}

/// 自动记账（Android）：原生监听支付通知并解析，这里读状态/改设置/清待确认。
class AutoBook {
  AutoBook._();

  static const MethodChannel _ch = MethodChannel('xiaoman/auto');

  static Future<AutoBookStatus?> status() async {
    if (!Platform.isAndroid) return null;
    try {
      final Map<Object?, Object?>? m =
          await _ch.invokeMethod<Map<Object?, Object?>>('getStatus');
      if (m == null) return null;
      return AutoBookStatus.fromMap(m);
    } catch (_) {
      return null;
    }
  }

  static Future<bool> _call(String method, [Map<String, Object?>? args]) async {
    if (!Platform.isAndroid) return false;
    try {
      final bool? ok = await _ch.invokeMethod<bool>(method, args);
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> setEnabled(bool enabled) =>
      _call('setEnabled', <String, Object?>{'enabled': enabled});

  static Future<bool> setDedup(int seconds) =>
      _call('setDedup', <String, Object?>{'seconds': seconds});

  static Future<bool> setPackages(List<String> packages) =>
      _call('setPackages', <String, Object?>{'packages': packages});

  static Future<bool> openAccessibilitySettings() =>
      _call('openAccessibilitySettings');

  static Future<bool> openAppNotificationSettings() =>
      _call('openAppNotificationSettings');

  static Future<bool> requestNotifications() => _call('requestNotifications');

  static Future<bool> clearPending() => _call('clearPending');

  static Future<bool> clearAllPending() => _call('clearAllPending');

  /// 把记账面板收成底部小胶囊（记录保持待确认，点击胶囊可再次展开）。
  static Future<bool> collapseToPill() => _call('collapseToPill');

  /// 关闭透明记账面板（结束 AutoRecordActivity）。
  static Future<void> closeRecord() async {
    try {
      await _call('closeRecord');
    } catch (_) {}
  }

  static Future<bool> openOverlaySettings() => _call('openOverlaySettings');

  static Future<bool> clearDirectRecord() => _call('clearDirectRecord');

  /// 通知无障碍服务：5 秒后把当前窗口的文字 dump 到「最近识别」里（测试读屏）。
  static Future<bool> requestTestRead() => _call('testRead');
}
