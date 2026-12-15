import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:open_filex/open_filex.dart';

import '../data/apk_updater.dart';
import '../data/update_service.dart';
import 'version.dart';

/// 全局更新状态：启动检查、弹窗、后台下载共用这一份。
class UpdateManager extends ChangeNotifier {
  UpdateManager._();

  static final UpdateManager instance = UpdateManager._();

  static const String _kPending = 'pending.json';

  UpdateInfo? _available;
  bool _checking = false;
  bool _downloading = false;
  String? _error;
  bool _downloadError = false;
  int _received = 0;
  int? _total;
  String? _source;
  String? _apkPath;
  Future<bool>? _downloadFuture;
  DateTime _lastProgressNotify = DateTime.fromMillisecondsSinceEpoch(0);

  /// 有新的可用版本（可能已经下载好）。
  UpdateInfo? get available => _available;

  bool get checking => _checking;
  bool get downloading => _downloading;
  String? get error => _error;
  /// 当前错误是否来自下载（检查更新的错误不弹提示）。
  bool get downloadError => _downloadError;
  int get received => _received;
  int? get total => _total;
  /// 当前下载走的是哪条线路（用于进度弹窗显示）。
  String? get source => _source;
  String? get apkPath => _apkPath;

  /// 安装包已下载完成，等待用户确认安装。
  bool get ready => _apkPath != null;

  bool get hasUpdate => _available != null;

  double? get progress {
    final int? t = _total;
    if (t == null || t <= 0) return null;
    return (_received / t).clamp(0.0, 1.0);
  }

  /// 启动时恢复上次下载好的安装包（离线也能提示安装）。
  Future<void> restore() async {
    try {
      final Directory dir = await ApkUpdater.updateDir();
      final File meta = File('${dir.path}/$_kPending');
      if (!await meta.exists()) return;
      final UpdateInfo? info = UpdateInfo.fromJson(
        jsonDecode(await meta.readAsString()),
      );
      if (info == null || info.versionCode <= kAppBuild) {
        await _deleteQuietly(meta);
        return;
      }
      final String path = await ApkUpdater.apkPathFor(info.versionCode);
      if (!await File(path).exists()) {
        await _deleteQuietly(meta);
        return;
      }
      _available = info;
      _apkPath = path;
      notifyListeners();
    } catch (_) {
      // 恢复失败就当没有，不影响启动。
    }
  }

  /// 检查更新。返回可用版本，null 表示已是最新或检查失败（错误看 [error]）。
  Future<UpdateInfo?> check() async {
    if (_checking) return _available;
    _checking = true;
    _error = null;
    _downloadError = false;
    notifyListeners();
    try {
      final UpdateInfo info = await UpdateService.fetchLatest();
      if (info.versionCode <= kAppBuild) {
        _available = null;
        _apkPath = null;
        _error = null;
        _cleanup();
        return null;
      }
      _available = info;
      await _syncDownloaded(info);
      return info;
    } on UpdateException catch (e) {
      _error = e.message;
      return null;
    } catch (_) {
      _error = '检查更新失败，请检查网络后重试';
      return null;
    } finally {
      _checking = false;
      notifyListeners();
    }
  }

  Future<void> _syncDownloaded(UpdateInfo info) async {
    final String path = await ApkUpdater.apkPathFor(info.versionCode);
    final File file = File(path);
    if (await file.exists() && await file.length() > 0) {
      _apkPath = path;
    } else {
      _apkPath = null;
    }
    await _cleanup(keep: info.versionCode);
  }

  /// 清掉过期的安装包和半个文件，保留 [keep] 版本。
  Future<void> _cleanup({int? keep}) async {
    try {
      final Directory dir = await ApkUpdater.updateDir();
      final String? keepPath =
          keep == null ? null : await ApkUpdater.apkPathFor(keep);
      await for (final FileSystemEntity e in dir.list()) {
        if (e is! File) continue;
        final String p = e.path;
        if (keepPath != null &&
            (p == keepPath || p == '$keepPath.part')) {
          continue;
        }
        if (p.endsWith('.apk') ||
            p.endsWith('.apk.part') ||
            p.endsWith(_kPending)) {
          await _deleteQuietly(e);
        }
      }
    } catch (_) {}
  }

  Future<void> _deleteQuietly(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }

  /// 开始下载（重复调用复用同一个任务）；返回是否成功。
  Future<bool> startDownload() {
    final Future<bool>? running = _downloadFuture;
    if (running != null) return running;
    final UpdateInfo? info = _available;
    if (info == null) return Future<bool>.value(false);
    final String? p = _apkPath;
    if (p != null && File(p).existsSync()) return Future<bool>.value(true);

    _downloading = true;
    _error = null;
    _downloadError = false;
    _received = 0;
    _total = null;
    _source = null;
    notifyListeners();
    final Future<bool> task = _runDownload(info);
    _downloadFuture = task;
    task.whenComplete(() {
      if (identical(_downloadFuture, task)) _downloadFuture = null;
    });
    return task;
  }

  Future<bool> _runDownload(UpdateInfo info) async {
    try {
      final String? preferred = await ApkUpdater.preferredMirror();
      final ApkDownloadResult result = await ApkUpdater.download(
        info,
        preferredMirror: preferred,
        onProgress: _onProgress,
      );
      final String path = result.path;
      await ApkUpdater.savePreferredMirror(result.mirrorId);
      if (info.sha256.isNotEmpty) {
        final String actual = await ApkUpdater.sha256Of(path);
        if (actual.toLowerCase() != info.sha256.toLowerCase()) {
          await _deleteQuietly(File(path));
          throw UpdateException('安装包校验失败，请重试');
        }
      }
      _apkPath = path;
      await _writePending(info);
      return true;
    } on UpdateException catch (e) {
      _error = e.message;
      _downloadError = true;
      return false;
    } catch (_) {
      _error = '下载失败，请稍后重试';
      _downloadError = true;
      return false;
    } finally {
      _downloading = false;
      notifyListeners();
    }
  }

  void _onProgress(int received, int? total, String source) {
    _received = received;
    _total = total;
    _source = source;
    final DateTime now = DateTime.now();
    final bool finish = total != null && received >= total;
    if (finish ||
        now.difference(_lastProgressNotify) >
            const Duration(milliseconds: 150)) {
      _lastProgressNotify = now;
      notifyListeners();
    }
  }

  Future<void> _writePending(UpdateInfo info) async {
    try {
      final Directory dir = await ApkUpdater.updateDir();
      await File('${dir.path}/$_kPending')
          .writeAsString(jsonEncode(info.toJson()));
    } catch (_) {}
  }

  /// 重试下载（清掉上次错误后重新开始）。
  Future<bool> retryDownload() {
    _error = null;
    _downloadError = false;
    notifyListeners();
    return startDownload();
  }

  /// 调起系统安装器，返回错误文案；null 表示已调起。
  Future<String?> install() async {
    final String? path = _apkPath;
    if (path == null) return '安装包还没下载好';
    if (!await File(path).exists()) {
      _apkPath = null;
      notifyListeners();
      return '安装包不见了，请重新下载';
    }
    final OpenResult res = await OpenFilex.open(path);
    return res.type == ResultType.done ? null : '无法打开安装程序：${res.message}';
  }

  void clearError() {
    if (_error == null) return;
    _error = null;
    notifyListeners();
  }
}
