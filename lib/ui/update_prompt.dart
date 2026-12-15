import 'package:flutter/material.dart';

import '../core/theme.dart';
import '../core/update_manager.dart';
import '../core/version.dart';
import '../data/update_service.dart';

bool _progressVisible = false;

String _mb(int bytes) => (bytes / 1048576).toStringAsFixed(1);

/// 有新版本时的选择弹窗。
///
/// 「立即更新」打开进度弹窗；点「后台下载」或直接关闭弹窗则转入后台下载。
Future<void> showAvailableUpdateDialog(BuildContext context) async {
  final UpdateManager m = UpdateManager.instance;
  final UpdateInfo? info = m.available;
  if (info == null) return;
  if (m.ready) {
    await showInstallUpdateDialog(context);
    return;
  }

  final bool? now = await showDialog<bool>(
    context: context,
    builder: (BuildContext ctx) => AlertDialog(
      title: Text('发现新版本 ${info.versionName}'),
      content: SizedBox(
        width: double.maxFinite,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                '当前版本 $kAppVersion',
                style: TextStyle(fontSize: 12, color: Xm.ink3),
              ),
              const SizedBox(height: 12),
              Text(
                info.notes.trim().isEmpty ? '有新版本可用。' : info.notes.trim(),
                style: const TextStyle(fontSize: 13, height: 1.6),
              ),
            ],
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(false),
          child: const Text('后台下载'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(ctx).pop(true),
          child: const Text('立即更新'),
        ),
      ],
    ),
  );

  if (now == true) {
    if (context.mounted) await showDownloadProgressDialog(context);
  } else {
    // 关闭或选后台下载：不打断使用，下好后再提示安装。
    m.startDownload();
  }
}

/// 下载进度弹窗。可关闭/后台下载，任务不会中断。
Future<void> showDownloadProgressDialog(BuildContext context) async {
  final UpdateManager m = UpdateManager.instance;
  m.startDownload();
  _progressVisible = true;
  try {
    await showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (BuildContext ctx) => _DownloadingDialog(manager: m),
    );
  } finally {
    _progressVisible = false;
  }
}

/// 下载完成后的安装确认弹窗。
Future<void> showInstallUpdateDialog(BuildContext context) async {
  final UpdateManager m = UpdateManager.instance;
  final UpdateInfo? info = m.available;
  if (info == null || !m.ready) return;
  final bool? install = await showDialog<bool>(
    context: context,
    builder: (BuildContext ctx) => AlertDialog(
      title: Text('新版本 ${info.versionName} 已下载'),
      content: const Text('安装包已下载完成，现在安装吗？'),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(false),
          child: const Text('稍后'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(ctx).pop(true),
          child: const Text('立即安装'),
        ),
      ],
    ),
  );
  if (install == true) {
    final String? err = await m.install();
    if (err != null && context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(err)));
    }
  }
}

class _DownloadingDialog extends StatefulWidget {
  const _DownloadingDialog({required this.manager});

  final UpdateManager manager;

  @override
  State<_DownloadingDialog> createState() => _DownloadingDialogState();
}

class _DownloadingDialogState extends State<_DownloadingDialog> {
  bool _closed = false;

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
    if (!mounted) return;
    final UpdateManager m = widget.manager;
    if (m.ready && !_closed) {
      _closed = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) Navigator.of(context).pop();
      });
      return;
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final UpdateManager m = widget.manager;
    final double? p = m.progress;
    final String? error = m.error;
    final String version = m.available?.versionName ?? '';
    final String status;
    if (error != null) {
      status = error;
    } else if (m.total != null && m.total! > 0) {
      status = '${((p ?? 0) * 100).round()}% · '
          '${_mb(m.received)} / ${_mb(m.total!)} MB';
    } else if (m.received > 0) {
      status = '已下载 ${_mb(m.received)} MB';
    } else {
      status = '正在连接…';
    }
    final bool failed = error != null && !m.downloading;
    return AlertDialog(
      title: Text('正在更新 $version'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          LinearProgressIndicator(value: failed ? null : p),
          const SizedBox(height: 12),
          Text(
            status,
            style: TextStyle(fontSize: 12, color: Xm.ink3),
          ),
          if (!failed && m.source != null) ...<Widget>[
            const SizedBox(height: 4),
            Text(
              '线路：${m.source}',
              style: TextStyle(fontSize: 11, color: Xm.ink3),
            ),
          ],
        ],
      ),
      actions: <Widget>[
        if (failed)
          TextButton(
            onPressed: () => m.retryDownload(),
            child: const Text('重试'),
          ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(failed || m.downloading ? '关闭' : '后台下载'),
        ),
      ],
    );
  }
}

/// 启动后自动检查更新，并在有新版/已下载时提示。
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
      if (!_progressVisible) {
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

  void _maybePrompt() {
    if (!_booted || _busy || _progressVisible) return;
    final UpdateManager m = UpdateManager.instance;
    if (m.downloading) return;

    if (m.ready && !_installPrompted) {
      _installPrompted = true;
      _busy = true;
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) {
          _busy = false;
          return;
        }
        await showInstallUpdateDialog(context);
        _busy = false;
        if (mounted) _maybePrompt();
      });
      return;
    }

    if (m.available != null && !m.ready && !_prompted) {
      _prompted = true;
      _busy = true;
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) {
          _busy = false;
          return;
        }
        _prompted = true;
        await showAvailableUpdateDialog(context);
        _busy = false;
        if (mounted) _maybePrompt();
      });
      return;
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
