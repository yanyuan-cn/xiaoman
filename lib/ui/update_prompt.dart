import 'package:flutter/material.dart';

import '../core/theme.dart';
import '../core/update_manager.dart';
import '../core/version.dart';
import '../data/update_service.dart';
import 'components.dart';

/// 更新弹层当前是否盖在屏幕上（主机用它避免重复弹层）。
bool _sheetVisible = false;

String _mb(int bytes) => (bytes / 1048576).toStringAsFixed(1);

/// 发现新版本/下载/安装统一的底部弹层，样式参考 dsh-Go 的更新弹层。
///
/// 关闭弹层不会打断下载：若此时还没开始下载，会在关闭后转入后台下载。
Future<void> showUpdateSheet(BuildContext context) async {
  if (_sheetVisible) return;
  final UpdateManager m = UpdateManager.instance;
  if (m.available == null) return;
  _sheetVisible = true;
  try {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (BuildContext ctx) => _UpdateSheet(manager: m),
    );
  } finally {
    _sheetVisible = false;
  }
  if (!m.ready && m.available != null && !m.downloading) {
    m.startDownload();
  }
}

/// 兼容旧调用：都走同一个底部弹层。
Future<void> showAvailableUpdateDialog(BuildContext context) =>
    showUpdateSheet(context);

Future<void> showDownloadProgressDialog(BuildContext context) =>
    showUpdateSheet(context);

Future<void> showInstallUpdateDialog(BuildContext context) =>
    showUpdateSheet(context);

class _UpdateSheet extends StatefulWidget {
  const _UpdateSheet({required this.manager});

  final UpdateManager manager;

  @override
  State<_UpdateSheet> createState() => _UpdateSheetState();
}

class _UpdateSheetState extends State<_UpdateSheet> {
  String? _installError;

  @override
  void initState() {
    super.initState();
    widget.manager.addListener(_onChanged);
  }

  @override
  void dispose() {
    widget.manager.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _install() async {
    final String? err = await widget.manager.install();
    if (!mounted) return;
    if (err != null) {
      setState(() => _installError = err);
    } else {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final UpdateManager m = widget.manager;
    final UpdateInfo? info = m.available;
    if (info == null) return const SizedBox.shrink();

    final bool hasError = m.downloadError && m.error != null && !m.downloading;
    final bool ready = m.ready;
    final bool downloading = m.downloading;
    final double? progress = m.progress;
    final int percent = ((progress ?? 0) * 100).round();

    final Widget notice;
    final Widget buttons;
    if (hasError) {
      notice = _Notice(
        icon: Icons.error_outline_rounded,
        color: Xm.expense,
        title: '更新失败',
        text: _installError ?? m.error!,
      );
      buttons = _pair(
        leftLabel: '稍后',
        onLeft: () => Navigator.of(context).pop(),
        rightLabel: '重试',
        onRight: () => m.retryDownload(),
      );
    } else if (ready) {
      notice = _Notice(
        icon: Icons.check_circle_outline_rounded,
        color: Xm.brand,
        title: '安装包已下载',
        text: _installError ?? '可以安装了，安装会保留你的数据。',
      );
      buttons = _pair(
        leftLabel: '稍后',
        onLeft: () => Navigator.of(context).pop(),
        rightLabel: '立即安装',
        onRight: _install,
      );
    } else if (downloading) {
      notice = _Notice(
        icon: Icons.downloading_rounded,
        color: Xm.brand,
        title: '正在下载 $percent%',
        text: m.total != null && m.total! > 0
            ? '已下载 ${_mb(m.received)} / ${_mb(m.total!)} MB'
            : (m.received > 0
                ? '已下载 ${_mb(m.received)} MB'
                : '正在连接线路…'),
      );
      buttons = Row(
        children: <Widget>[
          Expanded(
            child: FilledButton(
              onPressed: () => Navigator.of(context).pop(),
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(46),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(Xm.rButton),
                ),
              ),
              child: const Text('后台下载'),
            ),
          ),
        ],
      );
    } else {
      notice = _Notice(
        icon: Icons.new_releases_outlined,
        color: Xm.brand,
        title: '发现新版本 ${info.versionName}',
        text: '当前版本 $kAppVersion（$kAppBuild）。版本说明见下方，确认后可直接下载安装。',
      );
      buttons = _pair(
        leftLabel: '稍后',
        onLeft: () => Navigator.of(context).pop(),
        rightLabel: '立即更新',
        onRight: () => m.startDownload(),
      );
    }

    final String notes = info.notes.trim();
    return SafeArea(
      top: false,
      child: Container(
        decoration: BoxDecoration(
          color: Xm.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(26)),
        ),
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.86,
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              XmSheetHeader(
                title: '发现新版本',
                subtitle: '当前版本 $kAppVersion（$kAppBuild）',
                onClose: () => Navigator.of(context).pop(),
              ),
              const SizedBox(height: 16),
              Row(
                children: <Widget>[
                  XmColorBlock('满', color: Xm.brand, size: 52),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text('小满 ${info.versionName}',
                            style: Xm.text(18, FontWeight.w700, spacing: -0.2)),
                        const SizedBox(height: 3),
                        Text(
                          '版本号 ${info.versionCode}',
                          style: Xm.text(11.5, FontWeight.w400, color: Xm.ink3),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              notice,
              if (downloading) ...<Widget>[
                const SizedBox(height: 12),
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: progress,
                    minHeight: 4,
                    backgroundColor: Xm.line,
                    color: Xm.brand,
                  ),
                ),
                if (m.source != null) ...<Widget>[
                  const SizedBox(height: 8),
                  Row(
                    children: <Widget>[
                      Icon(Icons.route_outlined, size: 14, color: Xm.ink3),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          '线路：${m.source} · 可在后台下载',
                          style:
                              Xm.text(11.5, FontWeight.w400, color: Xm.ink3),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
              if (notes.isNotEmpty) ...<Widget>[
                const SizedBox(height: 16),
                Text('版本说明', style: Xm.text(12.5, FontWeight.w600)),
                const SizedBox(height: 6),
                XmCard(
                  padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                  child: Text(
                    notes,
                    style: Xm.text(12.5, FontWeight.w400,
                        color: Xm.ink2, height: 1.6),
                  ),
                ),
              ],
              const SizedBox(height: 12),
              Row(
                children: <Widget>[
                  Icon(Icons.verified_user_outlined, size: 13, color: Xm.ink3),
                  const SizedBox(width: 5),
                  Expanded(
                    child: Text(
                      '安装会保留账目与设置',
                      style: Xm.text(11, FontWeight.w400, color: Xm.ink3),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              buttons,
            ],
          ),
        ),
      ),
    );
  }

  Widget _pair({
    required String leftLabel,
    required VoidCallback onLeft,
    required String rightLabel,
    required VoidCallback onRight,
  }) {
    return Row(
      children: <Widget>[
        Expanded(
          child: OutlinedButton(
            onPressed: onLeft,
            style: OutlinedButton.styleFrom(
              minimumSize: const Size.fromHeight(46),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(Xm.rButton),
              ),
            ),
            child: Text(leftLabel),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: FilledButton(
            onPressed: onRight,
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(46),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(Xm.rButton),
              ),
            ),
            child: Text(rightLabel),
          ),
        ),
      ],
    );
  }
}

class _Notice extends StatelessWidget {
  const _Notice({
    required this.icon,
    required this.color,
    required this.title,
    required this.text,
  });

  final IconData icon;
  final Color color;
  final String title;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 11, 12, 11),
      decoration: BoxDecoration(
        color: color.withValues(alpha: Xm.isDark ? 0.18 : 0.09),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withValues(alpha: 0.25), width: 0.8),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(icon, size: 20, color: color),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(title,
                    style: Xm.text(13, FontWeight.w600, color: Xm.ink)),
                const SizedBox(height: 2),
                Text(text,
                    style: Xm.text(12, FontWeight.w400,
                        color: Xm.ink2, height: 1.45)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 启动后自动检查更新，并在有新版/已下载时弹出底部更新弹层。
class UpdatePromptHost extends StatefulWidget {
  const UpdatePromptHost({super.key, required this.child});

  final Widget child;

  @override
  State<UpdatePromptHost> createState() => _UpdatePromptHostState();
}

class _UpdatePromptHostState extends State<UpdatePromptHost> {
  bool _booted = false;
  bool _prompted = false;
  bool _installPrompted = false;
  bool _busy = false;
  String? _seenError;

  @override
  void initState() {
    super.initState();
    UpdateManager.instance.addListener(_onChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) => _boot());
  }

  @override
  void dispose() {
    UpdateManager.instance.removeListener(_onChanged);
    super.dispose();
  }

  Future<void> _boot() async {
    final UpdateManager m = UpdateManager.instance;
    await m.restore();
    // 等开屏动画结束再检查/弹窗，避免弹窗盖在开屏上。
    await Future<void>.delayed(const Duration(milliseconds: 1800));
    if (!mounted) return;
    _booted = true;
    _maybePrompt();
    await m.check();
  }

  void _onChanged() {
    if (!mounted) return;
    final UpdateManager m = UpdateManager.instance;
    if (m.downloadError && m.error != null && m.error != _seenError) {
      _seenError = m.error;
      if (!_sheetVisible) {
        _toast('更新下载失败：${m.error}');
      }
    }
    _maybePrompt();
  }

  void _toast(String text) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(SnackBar(content: Text(text)));
    });
  }

  Future<void> _openSheet() async {
    if (_busy) return;
    _busy = true;
    try {
      await showUpdateSheet(context);
    } finally {
      _busy = false;
    }
    if (mounted) _maybePrompt();
  }

  void _maybePrompt() {
    if (!_booted || _busy || _sheetVisible) return;
    final UpdateManager m = UpdateManager.instance;
    if (m.downloading) return;

    if (m.ready && !_installPrompted) {
      _installPrompted = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _openSheet();
      });
      return;
    }

    if (m.available != null && !m.ready && !_prompted) {
      _prompted = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _openSheet();
      });
      return;
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
