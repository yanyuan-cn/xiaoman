import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'core/display.dart';
import 'core/cloud_sync.dart';
import 'core/theme.dart';
import 'core/theme_mode.dart';
import 'data/db.dart';
import 'data/repo.dart';
import 'features/home/root_page.dart';
import 'features/record/auto_record_app.dart';
import 'state/data_bus.dart';
import 'ui/auto_bill_prompt.dart';
import 'ui/splash.dart';
import 'ui/update_prompt.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final Repo repo = Repo(await openLedgerDb());
  ThemeController.instance
      .setMode(ThemeController.parse(await repo.getSetting('theme_mode')));
  try {
    await repo.runDueRecurringRules();
  } catch (_) {
    // 定期扣款失败不影响启动。
  }
  await CloudSyncManager.instance.attach(repo);
  await applyHighRefreshRate();
  runApp(XiaomanApp(repo: repo));
}

/// 透明 Activity（AutoRecordActivity）的独立入口：
/// 不启动主界面，只弹完整的记账面板，保存后关闭回到原来的应用。
@pragma('vm:entry-point')
Future<void> autoRecordMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  final Repo repo = Repo(await openLedgerDb());
  final XmThemeMode mode =
      ThemeController.parse(await repo.getSetting('theme_mode'));
  final bool platformDark =
      WidgetsBinding.instance.platformDispatcher.platformBrightness ==
          Brightness.dark;
  Xm.setDark(mode == XmThemeMode.dark ||
      (mode == XmThemeMode.system && platformDark));
  runApp(AutoRecordApp(repo: repo));
}

class XiaomanApp extends StatefulWidget {
  const XiaomanApp({super.key, required this.repo});

  final Repo repo;

  @override
  State<XiaomanApp> createState() => _XiaomanAppState();
}

class _XiaomanAppState extends State<XiaomanApp> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    ThemeController.instance.addListener(_onThemeChanged);
    DataBus.instance.addListener(_onDataChanged);
    CloudSyncManager.instance.onDataChanged();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 回到前台时刷新一次数据，避免跨天（比如凌晨记账）后首页还是昨天的
    if (state == AppLifecycleState.resumed) DataBus.instance.bump();
    if (state == AppLifecycleState.resumed) {
      CloudSyncManager.instance.onDataChanged();
    }
  }

  @override
  void dispose() {
    ThemeController.instance.removeListener(_onThemeChanged);
    DataBus.instance.removeListener(_onDataChanged);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _onThemeChanged() {
    if (mounted) setState(() {});
  }

  void _onDataChanged() {
    CloudSyncManager.instance.onDataChanged();
  }

  @override
  void didChangePlatformBrightness() {
    // 「跟随系统」时，系统切换深浅色要立刻生效
    if (mounted && ThemeController.instance.mode == XmThemeMode.system) {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final XmThemeMode mode = ThemeController.instance.mode;
    final bool platformDark =
        WidgetsBinding.instance.platformDispatcher.platformBrightness ==
            Brightness.dark;
    Xm.setDark(mode == XmThemeMode.dark ||
        (mode == XmThemeMode.system && platformDark));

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
      home: AutoBillHost(
        repo: widget.repo,
        child: UpdatePromptHost(child: _SplashGate(repo: widget.repo)),
      ),
    );
  }
}

/// 先让首页在开屏动画下面加载，动画播完就把它拿掉，不会白屏等数据。
class _SplashGate extends StatefulWidget {
  const _SplashGate({required this.repo});

  final Repo repo;

  @override
  State<_SplashGate> createState() => _SplashGateState();
}

class _SplashGateState extends State<_SplashGate> {
  bool _showSplash = true;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        RootPage(repo: widget.repo),
        if (_showSplash)
          Positioned.fill(
            child: XmSplash(
              onDone: () {
                if (mounted) setState(() => _showSplash = false);
              },
            ),
          ),
      ],
    );
  }
}
