import 'package:flutter/material.dart';

import '../../core/theme.dart';
import '../../data/models.dart';
import '../../data/repo.dart';
import '../../ui/components.dart';

/// 设置里的「默认付款账户」：一个全局默认，外加每个一级分类可以单独指定。
///
/// 新建账单时的账户顺序：分类指定 → 这个分类最近用过的 → 全局默认 →
/// 最近一次记账用的 → 这个点常用的 → 第一个账户。
class PaymentDefaultsPage extends StatefulWidget {
  const PaymentDefaultsPage({super.key, required this.repo});

  final Repo repo;

  @override
  State<PaymentDefaultsPage> createState() => _PaymentDefaultsPageState();
}

class _PaymentDefaultsPageState extends State<PaymentDefaultsPage> {
  bool _loading = true;
  List<Account> _accounts = const <Account>[];
  List<TxnCategory> _categories = const <TxnCategory>[];
  int? _defaultAccount;
  Map<int, int> _catAccounts = const <int, int>{};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final List<Account> accounts = await widget.repo.accounts();
    final List<TxnCategory> cats = await widget.repo.categories();
    final int? def = await widget.repo.defaultPaymentAccount();
    final Map<int, int> byCat = await widget.repo.categoryDefaultAccounts();
    if (!mounted) return;
    setState(() {
      _accounts = accounts;
      _categories = cats
          .where((TxnCategory c) => c.kind == 'expense' && c.parentId == null)
          .toList(growable: false);
      _defaultAccount = def;
      _catAccounts = byCat;
      _loading = false;
    });
  }

  Account? _accountById(int? id) {
    if (id == null) return null;
    for (final Account a in _accounts) {
      if (a.id == id) return a;
    }
    return null;
  }

  Future<int?> _pickAccount({required String title, required int? current}) async {
    final int? picked = await showModalBottomSheet<int?>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (BuildContext ctx) => Container(
        decoration: BoxDecoration(
          color: Xm.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
        ),
        padding: EdgeInsets.fromLTRB(
            16, 14, 16, MediaQuery.paddingOf(ctx).bottom + 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(title, style: Xm.text(15, FontWeight.w600)),
            const SizedBox(height: 4),
            Text('留空则按「这个分类最近用过的账户 → 全局默认 → 最近一次记账」来选。',
                style: Xm.text(11.5, FontWeight.w400, color: Xm.ink3)),
            const SizedBox(height: 12),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: <Widget>[
                  _accountOption(
                    ctx,
                    title: '不指定（跟随习惯）',
                    selected: current == null,
                    onTap: () => Navigator.of(ctx).pop(-1),
                  ),
                  for (final Account a in _accounts)
                    _accountOption(
                      ctx,
                      title: a.displayName,
                      selected: current == a.id,
                      onTap: () => Navigator.of(ctx).pop(a.id),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
    if (picked == null) return current;
    return picked == -1 ? null : picked;
  }

  Widget _accountOption(
    BuildContext ctx, {
    required String title,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return ListTile(
      dense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
      title: Text(title, style: Xm.text(14, FontWeight.w500)),
      trailing: selected
          ? Icon(Icons.check_rounded, size: 18, color: Xm.brand)
          : null,
      onTap: onTap,
    );
  }

  Future<void> _pickDefault() async {
    final int? picked = await _pickAccount(
      title: '默认付款账户',
      current: _defaultAccount,
    );
    if (!mounted) return;
    if (picked == _defaultAccount) return;
    await widget.repo.setDefaultPaymentAccount(picked);
    if (!mounted) return;
    setState(() => _defaultAccount = picked);
  }

  Future<void> _pickCategory(TxnCategory c) async {
    final int? picked = await _pickAccount(
      title: '「${c.name}」默认付款账户',
      current: _catAccounts[c.id],
    );
    if (!mounted) return;
    if (picked == _catAccounts[c.id]) return;
    await widget.repo.setCategoryDefaultAccount(c.id, picked);
    if (!mounted) return;
    setState(() {
      final Map<int, int> next = Map<int, int>.from(_catAccounts);
      if (picked == null) {
        next.remove(c.id);
      } else {
        next[c.id] = picked;
      }
      _catAccounts = next;
    });
  }

  @override
  Widget build(BuildContext context) {
    final Account? def = _accountById(_defaultAccount);
    return Scaffold(
      backgroundColor: Xm.bg,
      appBar: AppBar(
        titleSpacing: 0,
        title: Text('付款账户默认值',
            style: Xm.text(16, FontWeight.w600, spacing: -0.1)),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
              children: <Widget>[
                Text(
                  '新建账单时会先看分类指定，再看最近用过的账户。'
                  '这里设的默认值主要给新分类或没历史记录的情况兜底。',
                  style: Xm.text(12, FontWeight.w400, color: Xm.ink3, height: 1.6),
                ),
                const SizedBox(height: 14),
                Material(
                  color: Xm.surface,
                  borderRadius: BorderRadius.circular(18),
                  child: ListTile(
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(18)),
                    leading: const Icon(Icons.account_balance_wallet_outlined,
                        size: 20),
                    title: Text('默认付款账户',
                        style: Xm.text(14, FontWeight.w500)),
                    subtitle: Text(
                      def?.displayName ?? '未指定（按最近使用）',
                      style: Xm.text(11.5, FontWeight.w400, color: Xm.ink3),
                    ),
                    trailing: Icon(Icons.chevron_right_rounded,
                        size: 18, color: Xm.ink3),
                    onTap: _pickDefault,
                  ),
                ),
                const SizedBox(height: 20),
                Padding(
                  padding: const EdgeInsets.only(left: 4, bottom: 8),
                  child: Text('每个分类的默认账户', style: Xm.text(12, FontWeight.w600)),
                ),
                Material(
                  color: Xm.surface,
                  borderRadius: BorderRadius.circular(18),
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    children: <Widget>[
                      for (int i = 0; i < _categories.length; i++)
                        _catRow(_categories[i], first: i == 0),
                    ],
                  ),
                ),
              ],
            ),
    );
  }

  Widget _catRow(TxnCategory c, {bool first = false}) {
    final Account? a = _accountById(_catAccounts[c.id]);
    return Container(
      decoration: BoxDecoration(
        border: first
            ? null
            : Border(top: BorderSide(color: Xm.line, width: 0.6)),
      ),
      child: ListTile(
        dense: true,
        leading: XmColorBlock(c.name, color: Xm.catColor(c.id), size: 30),
        title: Text(c.name, style: Xm.text(13.5, FontWeight.w500)),
        subtitle: Text(
          a?.displayName ?? '跟随最近使用',
          style: Xm.text(11, FontWeight.w400, color: Xm.ink3),
        ),
        trailing: Icon(Icons.chevron_right_rounded, size: 18, color: Xm.ink3),
        onTap: () => _pickCategory(c),
      ),
    );
  }
}
