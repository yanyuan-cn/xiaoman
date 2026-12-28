import 'dart:async';

import 'package:flutter/material.dart';

import '../core/auto_book.dart';
import '../core/money.dart';
import '../core/theme.dart';
import '../data/repo.dart';
import '../features/record/record_page.dart';
import '../state/data_bus.dart';
import 'motion.dart';

/// 小满在前台时检查「自动记账」识别到的待确认账单，直接弹出完整的记账面板；
/// 面板可以收成底部小胶囊，点小胶囊再次展开。
class AutoBillHost extends StatefulWidget {
  const AutoBillHost({super.key, required this.repo, required this.child});

  final Repo repo;
  final Widget child;

  @override
  State<AutoBillHost> createState() => _AutoBillHostState();
}

class _AutoBillHostState extends State<AutoBillHost>
    with WidgetsBindingObserver {
  bool _busy = false;
  bool _showing = false;
  Timer? _bootTimer;
  Timer? _poll;
  AutoBillDraft? _collapsed;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // 等开屏和更新检查先完成，避免两个弹层打架。
    _bootTimer = Timer(const Duration(milliseconds: 2600), () {
      _check();
      _startPoll();
    });
  }

  @override
  void dispose() {
    _bootTimer?.cancel();
    _poll?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _startPoll() {
    _poll?.cancel();
    // 支付结果可能在小满已经在前台时才出现，只靠 resume 会漏掉；前台时定时看一眼。
    _poll = Timer.periodic(const Duration(milliseconds: 1500), (_) => _check());
  }

  void _stopPoll() {
    _poll?.cancel();
    _poll = null;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _check();
      _startPoll();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached ||
        state == AppLifecycleState.inactive) {
      _stopPoll();
    }
  }

  Future<void> _check() async {
    if (_busy || _showing || _collapsed != null || !mounted) return;
    _busy = true;
    try {
      final AutoBookStatus? s = await AutoBook.status();
      final AutoBillDraft? b = s?.pending;
      if (b == null) return;
      // 太久之前的认领卡片会过期，避免弹出几天前的账单。
      if (b.amountCents <= 0 ||
          DateTime.now().difference(b.time).inMinutes > 180) {
        await AutoBook.clearPending();
        return;
      }
      await AutoBook.clearDirectRecord();
      if (!mounted) return;
      _showing = true;
      await _present(b);
    } finally {
      _showing = false;
      _busy = false;
    }
  }

  Future<void> _present(AutoBillDraft b) async {
    bool collapsing = false;
    final bool? saved = await showXmExpandSheet<bool>(
      context: context,
      heightFactor: RecordPage.heightFactor,
      builder: (BuildContext ctx) => RecordPage(
        repo: widget.repo,
        initialKind: b.isIncome
            ? 'income'
            : (b.isTransfer ? 'transfer' : 'expense'),
        initialAmount: formatCentsPlain(b.amountCents),
        initialNote: b.note.isNotEmpty ? b.note : b.source,
        initialAccountHint: b.paymentMethod,
        initialMerchant: b.merchant,
        initialSource: 'auto_access',
        initialExternalId: b.orderNo.isEmpty ? null : b.orderNo,
        onCollapse: () {
          collapsing = true;
          Navigator.of(ctx).pop(null);
        },
      ),
    );
    if (!mounted) return;
    if (collapsing) {
      setState(() => _collapsed = b);
      return;
    }
    if (saved == true) DataBus.instance.bump();
    await AutoBook.clearPending();
  }

  Future<void> _expandCollapsed() async {
    final AutoBillDraft? b = _collapsed;
    if (b == null || _busy || _showing) return;
    _busy = true;
    setState(() => _collapsed = null);
    try {
      _showing = true;
      await _present(b);
    } finally {
      _showing = false;
      _busy = false;
    }
  }

  Future<void> _ignoreCollapsed() async {
    if (_busy) return;
    setState(() => _collapsed = null);
    await AutoBook.clearPending();
  }

  @override
  Widget build(BuildContext context) {
    final AutoBillDraft? b = _collapsed;
    if (b == null) return widget.child;
    return Stack(
      children: <Widget>[
        widget.child,
        Positioned(
          left: 16,
          right: 16,
          bottom: 24,
          child: SafeArea(
            top: false,
            child: _CollapsedBar(
              bill: b,
              onExpand: _expandCollapsed,
              onIgnore: _ignoreCollapsed,
            ),
          ),
        ),
      ],
    );
  }
}

class _CollapsedBar extends StatelessWidget {
  const _CollapsedBar({
    required this.bill,
    required this.onExpand,
    required this.onIgnore,
  });

  final AutoBillDraft bill;
  final VoidCallback onExpand;
  final VoidCallback onIgnore;

  @override
  Widget build(BuildContext context) {
    final bool income = bill.isIncome;
    final bool transfer = bill.isTransfer;
    final String kind = transfer ? '转账' : (income ? '收入' : '支出');
    final Color color = transfer ? Xm.gold : (income ? Xm.income : Xm.expense);
    final String merchant =
        bill.merchant.isNotEmpty ? bill.merchant : '未识别商户';
    return Material(
      color: Xm.surface,
      elevation: 8,
      shadowColor: Colors.black26,
      borderRadius: BorderRadius.circular(22),
      child: InkWell(
        onTap: onExpand,
        borderRadius: BorderRadius.circular(22),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
          child: Row(
            children: <Widget>[
              Container(
                width: 28,
                height: 28,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: color,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Text(
                  kind.substring(0, 1),
                  style: Xm.text(13, FontWeight.w600, color: Colors.white),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      '待确认$kind ¥${formatCents(bill.amountCents)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Xm.text(13.5, FontWeight.w600),
                    ),
                    Text(
                      '$merchant · 点一下展开记账',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Xm.text(11, FontWeight.w400, color: Xm.ink3),
                    ),
                  ],
                ),
              ),
              TextButton(
                onPressed: onIgnore,
                style: TextButton.styleFrom(
                  foregroundColor: Xm.ink3,
                  minimumSize: const Size(44, 36),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                child: const Text('忽略'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
