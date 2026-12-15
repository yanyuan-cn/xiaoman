import 'package:flutter/material.dart';

import '../../core/budget_period.dart';
import '../../core/dates.dart';
import '../../core/money.dart';
import '../../core/theme.dart';
import '../../data/models.dart';
import '../../data/repo.dart';
import '../../state/data_bus.dart';
import '../../ui/components.dart';
import '../detail/txn_detail_page.dart';

/// 某个一级分类的完整流水：可以按月看，也可以按当前预算周期看。
///
/// 首页「这三项花得最多」里每张分类卡展开后只放最近 3 笔，
/// 点进来的这里才是这个分类的全部账。
class CategoryTxnsPage extends StatefulWidget {
  const CategoryTxnsPage({
    super.key,
    required this.repo,
    required this.categoryId,
    required this.categoryName,
    required this.month,
    required this.budgetType,
    required this.budgetStartDay,
  });

  final Repo repo;
  final int categoryId;
  final String categoryName;
  final DateTime month;
  final String budgetType;
  final int budgetStartDay;

  @override
  State<CategoryTxnsPage> createState() => _CategoryTxnsPageState();
}

class _CategoryTxnsPageState extends State<CategoryTxnsPage> {
  String _mode = 'month';
  bool _loading = true;
  List<Txn> _txns = const <Txn>[];
  Map<int, TxnCategory> _cats = const <int, TxnCategory>{};
  Map<int, Account> _accounts = const <int, Account>{};

  @override
  void initState() {
    super.initState();
    DataBus.instance.addListener(_onDataChanged);
    _load();
  }

  @override
  void dispose() {
    DataBus.instance.removeListener(_onDataChanged);
    super.dispose();
  }

  void _onDataChanged() => _load();

  Future<void> _load() async {
    setState(() => _loading = true);
    final List<TxnCategory> cats = await widget.repo.categories();
    final List<Account> accounts = await widget.repo.accounts();
    final Map<int, TxnCategory> catMap = <int, TxnCategory>{
      for (final TxnCategory c in cats) c.id: c,
    };
    DateTime from;
    DateTime to;
    if (_mode == 'budget') {
      final BudgetPeriod p =
          budgetPeriodOf(widget.budgetType, widget.budgetStartDay);
      from = p.start;
      to = p.end;
    } else {
      from = DateTime(widget.month.year, widget.month.month);
      to = DateTime(widget.month.year, widget.month.month + 1);
    }
    final List<Txn> all = await widget.repo.txnsBetween(from, to);
    final List<Txn> list = <Txn>[
      for (final Txn t in all)
        if (t.isExpense &&
            t.categoryId != null &&
            (catMap[t.categoryId!]?.parentId ?? catMap[t.categoryId!]?.id) ==
                widget.categoryId)
          t,
    ];
    if (!mounted) return;
    setState(() {
      _cats = catMap;
      _accounts = <int, Account>{for (final Account a in accounts) a.id: a};
      _txns = list;
      _loading = false;
    });
  }

  Future<void> _openDetail(Txn t) async {
    final bool? changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (BuildContext _) =>
            TxnDetailPage(repo: widget.repo, txn: t),
      ),
    );
    if (changed == true) DataBus.instance.bump();
  }

  String get _periodLabel {
    if (_mode == 'month') {
      return '${widget.month.year}年${widget.month.month}月';
    }
    final BudgetPeriod p =
        budgetPeriodOf(widget.budgetType, widget.budgetStartDay);
    return budgetPeriodLabel(p, widget.budgetType);
  }

  @override
  Widget build(BuildContext context) {
    final int total =
        _txns.fold<int>(0, (int s, Txn t) => s + t.amount);
    return Scaffold(
      backgroundColor: Xm.bg,
      appBar: AppBar(
        titleSpacing: 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(widget.categoryName,
                style: Xm.text(16, FontWeight.w600, spacing: -0.1)),
            Text('${_txns.length} 笔 · 共 ¥${formatCents(total)}',
                style: Xm.text(11.5, FontWeight.w400, color: Xm.ink3)),
          ],
        ),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(58),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
            child: XmSegmented<String>(
              values: const <String>['month', 'budget'],
              labels: const <String>['本月', '本预算'],
              value: _mode,
              onChanged: (String v) {
                if (v == _mode) return;
                setState(() => _mode = v);
                _load();
              },
            ),
          ),
        ),
      ),
      body: Column(
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 4),
            child: Row(
              children: <Widget>[
                Text(_periodLabel, style: Xm.caption),
                const Spacer(),
                Text('支出 ¥${formatCents(total)}', style: Xm.captionS),
              ],
            ),
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _txns.isEmpty
                    ? Center(
                        child: Text(
                          '这段时间还没有这个分类的记录',
                          style: Xm.text(13, FontWeight.w400, color: Xm.ink3),
                        ),
                      )
                    : ListView.builder(
                        padding: const EdgeInsets.fromLTRB(16, 6, 16, 40),
                        itemCount: _txns.length,
                        itemBuilder: (BuildContext _, int i) =>
                            _row(_txns[i], first: i == 0),
                      ),
          ),
        ],
      ),
    );
  }

  Widget _row(Txn t, {bool first = false}) {
    final TxnCategory? c =
        t.categoryId == null ? null : _cats[t.categoryId];
    final TxnCategory? parent =
        (c == null || c.parentId == null) ? null : _cats[c.parentId];
    final String sub = c == null
        ? '未分类'
        : (parent == null ? c.name : '${parent.name} · ${c.name}');
    final Account? a = _accounts[t.accountId];
    final String meta = <String>[
      fmtMonthDay(t.occurredAt),
      if (a != null) a.name,
      if ((t.note ?? '').isNotEmpty) t.note!,
    ].join(' · ');
    return Padding(
      padding: EdgeInsets.only(top: first ? 0 : 1),
      child: Material(
        color: Xm.surface,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () => _openDetail(t),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
            child: Row(
              children: <Widget>[
                XmColorBlock(widget.categoryName,
                    color: Xm.catColor(widget.categoryId), size: 34),
                const SizedBox(width: 11),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(sub,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Xm.text(13.5, FontWeight.w500)),
                      const SizedBox(height: 2),
                      Text(meta,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Xm.text(11, FontWeight.w400, color: Xm.ink3)),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                Text('-¥${formatCents(t.amount)}',
                    style: Xm.text(13.5, FontWeight.w600, tabular: true)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
