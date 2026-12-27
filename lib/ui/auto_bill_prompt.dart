import 'dart:async';

import 'package:flutter/material.dart';

import '../core/auto_book.dart';
import '../core/money.dart';
import '../core/theme.dart';
import '../data/repo.dart';
import '../features/record/record_page.dart';
import '../state/data_bus.dart';
import 'components.dart';
import 'motion.dart';

/// 启动/回到前台时检查「自动记账」识别到的待确认账单，弹确认卡片。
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
    // 支付通知可能在小满已经在前台时才到，只靠 resume 会漏掉；前台时定时看一眼。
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
    if (_busy || _showing || !mounted) return;
    _busy = true;
    try {
      final AutoBookStatus? s = await AutoBook.status();
      final AutoBillDraft? b = s?.pending;
      if (b == null) return;
      // 原生悬浮卡片已经在当前屏幕上了，别再叠一层 App 内弹层。
      if (s!.overlayVisible) return;
      // 太久之前的认领卡片会过期，避免弹出几天前的账单。
      if (b.amountCents <= 0 ||
          DateTime.now().difference(b.time).inMinutes > 180) {
        await AutoBook.clearPending();
        return;
      }
      if (!mounted) return;
      // 用户点了悬浮卡片的「记一笔」：直接打开预填好的记账面板。
      if (s.directRecord) {
        await AutoBook.clearDirectRecord();
        _showing = true;
        final bool? saved = await _openRecord(b);
        if (!mounted) return;
        await AutoBook.clearPending();
        if (saved == true) DataBus.instance.bump();
        return;
      }
      _showing = true;
      final bool? record = await showXmExpandSheet<bool>(
        context: context,
        heightFactor: 0.58,
        builder: (BuildContext ctx) => _AutoBillSheet(bill: b),
      );
      if (!mounted) return;
      await AutoBook.clearPending();
      if (!mounted) return;
      if (record == true) {
        final bool? saved = await _openRecord(b);
        if (saved == true) DataBus.instance.bump();
      }
    } finally {
      _showing = false;
      _busy = false;
    }
  }

  Future<bool?> _openRecord(AutoBillDraft b) {
    return showXmExpandSheet<bool>(
      context: context,
      heightFactor: RecordPage.heightFactor,
      builder: (BuildContext _) => RecordPage(
        repo: widget.repo,
        initialKind: b.isIncome
            ? 'income'
            : (b.isTransfer ? 'transfer' : 'expense'),
        initialAmount: formatCentsPlain(b.amountCents),
        initialNote: b.note.isNotEmpty ? b.note : b.source,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _AutoBillSheet extends StatelessWidget {
  const _AutoBillSheet({required this.bill});

  final AutoBillDraft bill;

  @override
  Widget build(BuildContext context) {
    final bool income = bill.isIncome;
    final bool transfer = bill.isTransfer;
    final String source =
        bill.source.isNotEmpty ? bill.source : '识别';
    final String merchant =
        bill.merchant.isNotEmpty ? bill.merchant : '未识别商户';
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            XmSheetHeader(
              title: '自动记账',
              subtitle: '识别到一笔${transfer ? '转账' : (income ? '收入' : '支出')}，确认后才会记账',
              onClose: () => Navigator.of(context).pop(false),
            ),
            const SizedBox(height: 18),
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: <Widget>[
                XmColorBlock(
                  source.isNotEmpty ? source.substring(0, 1) : '记',
                  color: transfer
                      ? Xm.gold
                      : (income ? Xm.income : Xm.expense),
                  size: 44,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(transfer ? '转账' : (income ? '收入' : '支出'),
                          style: Xm.text(12, FontWeight.w500, color: Xm.ink3)),
                      const SizedBox(height: 2),
                      Text(
                        '¥${formatCents(bill.amountCents)}',
                        style: Xm.text(
                          32,
                          FontWeight.w700,
                          spacing: -0.6,
                          color: transfer
                              ? Xm.gold
                              : (income ? Xm.income : Xm.expense),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            XmCard(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
              child: Column(
                children: <Widget>[
                  _row('商户', merchant),
                  const XmDivider(indent: 0, endIndent: 0),
                  _row('来源', source),
                  if (bill.note.isNotEmpty && bill.note != source)
                    const XmDivider(indent: 0, endIndent: 0),
                  if (bill.note.isNotEmpty && bill.note != source)
                    _row('备注', bill.note),
                ],
              ),
            ),
            const Spacer(),
            Row(
              children: <Widget>[
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => Navigator.of(context).pop(false),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size.fromHeight(48),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(Xm.rButton),
                      ),
                    ),
                    child: const Text('忽略'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton(
                    onPressed: () => Navigator.of(context).pop(true),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size.fromHeight(48),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(Xm.rButton),
                      ),
                    ),
                    child: const Text('记一笔'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _row(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 11),
      child: Row(
        children: <Widget>[
          SizedBox(
            width: 54,
            child: Text(label, style: Xm.text(12.5, FontWeight.w400, color: Xm.ink3)),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: Xm.text(13.5, FontWeight.w500),
            ),
          ),
        ],
      ),
    );
  }
}
