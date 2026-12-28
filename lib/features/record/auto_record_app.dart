import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import '../../core/auto_book.dart';
import '../../core/money.dart';
import '../../core/theme.dart';
import '../../data/repo.dart';
import '../../state/data_bus.dart';
import '../../ui/motion.dart';
import 'record_page.dart';

/// 透明 Activity（AutoRecordActivity）里的独立小 App：
/// 直接在别的应用上方弹出完整的记账面板；往下收可以变成底部小胶囊。
class AutoRecordApp extends StatefulWidget {
  const AutoRecordApp({super.key, required this.repo});

  final Repo repo;

  @override
  State<AutoRecordApp> createState() => _AutoRecordAppState();
}

class _AutoRecordAppState extends State<AutoRecordApp> {
  bool _started = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_started) return;
      _started = true;
      _run();
    });
  }

  Future<void> _finish() async {
    await AutoBook.closeRecord();
    if (mounted) {
      try {
        await SystemNavigator.pop();
      } catch (_) {}
    }
  }

  Future<void> _run() async {
    while (mounted) {
      final AutoBookStatus? s = await AutoBook.status();
      final AutoBillDraft? b = s?.pending;
      if (b == null || b.amountCents <= 0) {
        await AutoBook.clearPending();
        await _finish();
        return;
      }
      if (DateTime.now().difference(b.time).inMinutes > 180) {
        await AutoBook.clearPending();
        await _finish();
        return;
      }
      if (!mounted) return;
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
        final bool ok = await AutoBook.collapseToPill();
        if (ok) {
          await _finish();
          return;
        }
        // 没有悬浮窗权限时继续展开，别把账单弄丢。
        await Future<void>.delayed(const Duration(milliseconds: 200));
        continue;
      }
      if (saved == true) DataBus.instance.bump();
      await AutoBook.clearPending();
      await _finish();
      return;
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '小满',
      debugShowCheckedModeBanner: false,
      locale: const Locale('zh', 'CN'),
      supportedLocales: const <Locale>[Locale('zh', 'CN'), Locale('en')],
      localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      theme: Xm.theme(),
      home: const Scaffold(
        backgroundColor: Colors.transparent,
        body: SizedBox.expand(),
      ),
    );
  }
}
