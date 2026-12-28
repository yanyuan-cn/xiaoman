import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/auto_book.dart';
import '../../core/dates.dart';
import '../../core/theme.dart';
import '../../ui/components.dart';

/// 自动记账设置页：总开关、系统权限、识别来源、去重时间和详细设置说明。
class AutoBookPage extends StatefulWidget {
  const AutoBookPage({super.key});

  @override
  State<AutoBookPage> createState() => _AutoBookPageState();
}

class _AutoBookPageState extends State<AutoBookPage>
    with WidgetsBindingObserver {
  AutoBookStatus? _status;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _load();
  }

  Future<void> _load() async {
    final AutoBookStatus? s = await AutoBook.status();
    if (!mounted) return;
    setState(() {
      _status = s;
      _loading = false;
    });
  }

  Future<void> _testRead() async {
    if (mounted) {
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => const _TestReadDialog(),
      );
    }
    // 倒计时结束后轮询无障碍服务 dump 的结果（最多 6 秒）。
    for (int i = 0; i < 12; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
      final AutoBookStatus? s = await AutoBook.status();
      if (s?.lastEvent?.result.startsWith('测试读屏') == true) break;
    }
    await _load();
  }

  Future<void> _toggleEnabled(bool value) async {
    await AutoBook.setEnabled(value);
    if (value && _status != null && !_status!.notificationsEnabled) {
      await AutoBook.requestNotifications();
    }
    if (value && _status != null && !_status!.accessibilityEnabled) {
      await AutoBook.openAccessibilitySettings();
    } else if (value &&
        _status != null &&
        _status!.accessibilityEnabled &&
        !_status!.overlayAllowed) {
      await AutoBook.openOverlaySettings();
    }
    await _load();
  }

  Future<void> _setDedup(int seconds) async {
    await AutoBook.setDedup(seconds);
    await _load();
  }

  Future<void> _toggleSource(String pkg) async {
    final AutoBookStatus? s = _status;
    if (s == null) return;
    final List<String> next = List<String>.from(s.packages);
    if (next.contains(pkg)) {
      next.remove(pkg);
    } else {
      next.add(pkg);
    }
    await AutoBook.setPackages(next);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final AutoBookStatus? s = _status;
    return Scaffold(
      backgroundColor: Xm.bg,
      appBar: AppBar(
        titleSpacing: 0,
        title: Text('自动记账', style: Xm.text(16, FontWeight.w600, spacing: -0.1)),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : s == null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Text(
                      '自动记账目前只支持 Android。',
                      style: Xm.text(13, FontWeight.w400, color: Xm.ink2),
                    ),
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 48),
                  children: <Widget>[
                    _switchCard(s),
                    const SizedBox(height: 16),
                    _permissionCard(s),
                    const SizedBox(height: 16),
                    _eventCard(s),
                    const SizedBox(height: 16),
                    _sourceCard(s),
                    const SizedBox(height: 16),
                    _dedupCard(s),
                    const SizedBox(height: 16),
                    _helpCard(),
                  ],
                ),
    );
  }

  Widget _switchCard(AutoBookStatus s) {
    final String sub;
    if (!s.enabled) {
      sub = '已关闭';
    } else if (!s.accessibilityEnabled) {
      sub = '已开启，但还没给「无障碍服务」权限，暂时不会识别';
    } else if (!s.overlayAllowed) {
      sub = '识别中；开启「悬浮窗」后可直接在当前屏幕弹出记账面板';
    } else {
      sub = '运行中：识别到支付后直接在当前屏幕弹出记账面板';
    }
    return XmCard(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text('自动记账', style: Xm.text(15, FontWeight.w600)),
                const SizedBox(height: 4),
                Text(sub,
                    style: Xm.text(11.5, FontWeight.w400, color: Xm.ink3)),
              ],
            ),
          ),
          Switch(
            value: s.enabled,
            activeThumbColor: Xm.brand,
            onChanged: _toggleEnabled,
          ),
        ],
      ),
    );
  }

  Widget _permissionCard(AutoBookStatus s) {
    return XmCard(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Column(
        children: <Widget>[
          _permissionRow(
            icon: Icons.accessibility_new_rounded,
            title: '无障碍服务',
            subtitle: '读取微信 / 支付宝支付结果页面的文字',
            ok: s.accessibilityEnabled,
            onTap: () async {
              await AutoBook.openAccessibilitySettings();
            },
          ),
          const XmDivider(indent: 48),
          _permissionRow(
            icon: Icons.notification_add_outlined,
            title: '发送通知',
            subtitle: '没有悬浮窗时，用通知提醒你确认记账',
            ok: s.notificationsEnabled,
            onTap: () async {
              if (!s.notificationsEnabled) {
                await AutoBook.requestNotifications();
              } else {
                await AutoBook.openAppNotificationSettings();
              }
              await _load();
            },
          ),
          const XmDivider(indent: 48),
          _permissionRow(
            icon: Icons.picture_in_picture_alt_outlined,
            title: '显示悬浮窗',
            subtitle: '识别到支付后直接在当前屏幕弹出完整记账面板',
            ok: s.overlayAllowed,
            onTap: () async {
              await AutoBook.openOverlaySettings();
              await _load();
            },
          ),
        ],
      ),
    );
  }

  Widget _permissionRow({
    required IconData icon,
    required String title,
    required String subtitle,
    required bool ok,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: <Widget>[
            Icon(icon, size: 22, color: ok ? Xm.brand : Xm.ink3),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(title, style: Xm.text(14.5, FontWeight.w500)),
                  const SizedBox(height: 3),
                  Text(subtitle,
                      style: Xm.text(11.5, FontWeight.w400, color: Xm.ink3)),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Text(
              ok ? '已开启' : '去开启',
              style: Xm.text(12.5, FontWeight.w600,
                  color: ok ? Xm.brand : Xm.ink2),
            ),
            if (!ok)
              Padding(
                padding: const EdgeInsets.only(left: 2),
                child: Icon(Icons.chevron_right_rounded,
                    size: 18, color: Xm.ink3),
              ),
          ],
        ),
      ),
    );
  }

  String _pkgLabel(String pkg) {
    for (final AutoSource src in kAutoSources) {
      if (src.packageName == pkg) return src.label;
    }
    return pkg;
  }

  Widget _eventCard(AutoBookStatus s) {
    final AutoEvent? e = s.lastEvent;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 8),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Text('最近识别', style: Xm.text(12, FontWeight.w600)),
              ),
              InkWell(
                onTap: _testRead,
                borderRadius: BorderRadius.circular(8),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                  child: Text(
                    '测试读屏',
                    style: Xm.text(12, FontWeight.w600, color: Xm.brand),
                  ),
                ),
              ),
              InkWell(
                onTap: _load,
                borderRadius: BorderRadius.circular(8),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                  child: Text(
                    '刷新',
                    style: Xm.text(12, FontWeight.w600, color: Xm.brand),
                  ),
                ),
              ),
            ],
          ),
        ),
        XmCard(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
          child: e == null
              ? Text(
                  '还没有识别到支付。开启后在微信 / 支付宝支付一次，这里会显示最近读到的页面文字和处理结果，方便排查没弹窗的原因。',
                  style: Xm.text(12, FontWeight.w400, color: Xm.ink3,
                      height: 1.55),
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      '${_pkgLabel(e.packageName)} · ${fmtDateTime(e.time)}',
                      style: Xm.text(12, FontWeight.w600, color: Xm.ink2),
                    ),
                    if (e.title.isNotEmpty) ...<Widget>[
                      const SizedBox(height: 6),
                      Text(e.title, style: Xm.text(12.5, FontWeight.w500)),
                    ],
                    if (e.text.isNotEmpty) ...<Widget>[
                      const SizedBox(height: 2),
                      Text(
                        e.text,
                        style: Xm.text(12, FontWeight.w400, color: Xm.ink3,
                            height: 1.45),
                      ),
                    ],
                    const SizedBox(height: 8),
                    Row(
                      children: <Widget>[
                        Icon(
                          e.result.startsWith('已识别')
                              ? Icons.check_circle_outline
                              : Icons.info_outline,
                          size: 15,
                          color: e.result.startsWith('已识别')
                              ? Xm.brand
                              : Xm.ink3,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            e.result,
                            style: Xm.text(12, FontWeight.w500,
                                color: e.result.startsWith('已识别')
                                    ? Xm.brand
                                    : Xm.ink2),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
        ),
      ],
    );
  }

  Widget _sourceCard(AutoBookStatus s) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 8),
          child: Text('识别来源', style: Xm.text(12, FontWeight.w600)),
        ),
        XmCard(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
          child: Column(
            children: <Widget>[
              for (int i = 0; i < kAutoSources.length; i++) ...<Widget>[
                if (i > 0) const XmDivider(indent: 0, endIndent: 0),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(kAutoSources[i].label,
                          style: Xm.text(14.5, FontWeight.w500)),
                    ),
                    Checkbox(
                      value: s.packages.contains(kAutoSources[i].packageName),
                      activeColor: Xm.brand,
                      visualDensity: VisualDensity.compact,
                      onChanged: (_) => _toggleSource(kAutoSources[i].packageName),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _dedupCard(AutoBookStatus s) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 8),
          child: Text('重复识别间隔', style: Xm.text(12, FontWeight.w600)),
        ),
        XmCard(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              XmSegmented<int>(
                values: const <int>[0, 30, 60, 120, 300],
                labels: const <String>['不合并', '30 秒', '60 秒', '2 分钟', '5 分钟'],
                value: s.dedupSeconds,
                onChanged: _setDedup,
              ),
              const SizedBox(height: 8),
              Text(
                '同一条支付被重复读到（例如支付成功页刷新）时，这个时间内只记一次。',
                style: Xm.text(11.5, FontWeight.w400, color: Xm.ink3),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _helpCard() {
    const List<String> steps = <String>[
      '打开上面的「自动记账」开关。',
      '第一次打开开关会跳到「无障碍」设置页，在「已下载的服务 / 已安装的服务」里找到「小满自动记账」并打开。只勾选微信和支付宝，小满只看支付结果页面的文字。',
      '点「发送通知」→ 允许小满发通知；再点「显示悬浮窗」→ 允许小满显示在其他应用上层，这样识别到支付后才能直接在当前屏幕弹出确认卡片。',
      '在微信 / 支付宝完成支付、看到「支付成功」页面后，小满会直接在当前屏幕弹出完整的记账面板，并自动填好金额、商户、付款账户/账户和来源，点「完成」保存即可，不需要再切到小满里。',
      '面板挡到页面时，按住顶部横条往下拖（或点一下横条）会收成屏幕底部的小胶囊，点小胶囊可以再次展开；小胶囊右侧「忽略」不记账。没有悬浮窗权限时会退化成一条通知提醒。',
      '识别不了怎么办：先看上面的「最近识别」卡，确认页面文字有没有被读到、解析结果是什么；也可以点「测试读屏」，然后切到微信 / 支付宝的支付结果页面等 5 秒，小满会把那个页面读到的文字记到「最近识别」里。再到手机「设置 → 应用设置 → 小满」把省电策略设为「无限制」并允许「自启动」，部分系统还要在最近任务里锁定小满。',
      '小满不会点击任何界面、不会输入任何内容，也不会把页面文字上传到网络；识别结果只保存在本机，等你确认后才会写入账本。',
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 8),
          child: Text('设置说明', style: Xm.text(12, FontWeight.w600)),
        ),
        XmCard(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              for (int i = 0; i < steps.length; i++)
                Padding(
                  padding: EdgeInsets.only(bottom: i == steps.length - 1 ? 0 : 10),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      SizedBox(
                        width: 20,
                        child: Text('${i + 1}.',
                            style: Xm.text(12.5, FontWeight.w600,
                                color: Xm.brand)),
                      ),
                      Expanded(
                        child: Text(
                          steps[i],
                          style: Xm.text(12.5, FontWeight.w400,
                              color: Xm.ink2, height: 1.55),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _TestReadDialog extends StatefulWidget {
  const _TestReadDialog();

  @override
  State<_TestReadDialog> createState() => _TestReadDialogState();
}

class _TestReadDialogState extends State<_TestReadDialog> {
  int _left = 5;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    AutoBook.requestTestRead();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      setState(() => _left--);
      if (_left <= 0) {
        _timer?.cancel();
        Navigator.of(context).pop();
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('测试读屏'),
      content: Text(
        '已通知无障碍服务。请切换到微信或支付宝的支付结果页面（或任意想测试的页面）停留几秒，小满会在 $_left 秒后把这个页面读到的文字记到「最近识别」里。',
        style: Xm.text(13, FontWeight.w400, color: Xm.ink2, height: 1.55),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('我知道了'),
        ),
      ],
    );
  }
}
