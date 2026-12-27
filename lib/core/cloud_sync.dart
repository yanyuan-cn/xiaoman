import 'dart:async';
import 'dart:convert';
import 'dart:io' show gzip;

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../data/repo.dart';
import '../data/repo_snapshot.dart';

/// 云端只读接口默认地址（Cloudflare Worker：xm.shijian.bond）。
const String kCloudSyncDefaultBaseUrl = 'https://xm.shijian.bond';

const String kCloudSyncEnabledKey = 'cloud_sync_enabled';
const String kCloudSyncBaseUrlKey = 'cloud_sync_base_url';
const String kCloudSyncTokenKey = 'cloud_sync_token';
const String kCloudSyncReadTokenKey = 'cloud_sync_read_token';
const String kCloudSyncLastAtKey = 'cloud_sync_last_at';
const String kCloudSyncLastErrorKey = 'cloud_sync_last_error';

/// 清理粘贴进来的令牌：去掉首尾空白、引号、逗号等 JSON 残留字符。
String sanitizeCloudToken(String raw) {
  String s = raw.trim();
  s = s.replaceAll(RegExp(r'''^[\s"'`,，]+'''), '');
  s = s.replaceAll(RegExp(r'''[\s"'`,，]+$'''), '');
  return s.trim();
}

/// Cloudflare 代理额外支持的 HTTPS 端口；443 被网络限速/拦截时作为备用线路。
const List<int> kCloudSyncFallbackPorts = <int>[8443, 2096, 2053, 2083, 2087];

/// 生成候选线路：先原地址，再依次尝试 Cloudflare 的备用 HTTPS 端口。
List<String> cloudSyncCandidates(String baseUrl) {
  String u = baseUrl.trim();
  if (u.isEmpty) u = kCloudSyncDefaultBaseUrl;
  while (u.endsWith('/')) {
    u = u.substring(0, u.length - 1);
  }
  final List<String> out = <String>[u];
  final Uri? uri = Uri.tryParse(u);
  if (uri != null &&
      uri.host.isNotEmpty &&
      (uri.path.isEmpty || uri.path == '/')) {
    for (final int port in kCloudSyncFallbackPorts) {
      final String withPort = '${uri.scheme}://${uri.host}:$port';
      if (!out.contains(withPort)) out.add(withPort);
    }
  }
  return out;
}

String _describeSyncError(Object e) {
  if (e is TimeoutException) return '连接超时（网络到云端不稳定）';
  return e.toString();
}

class CloudSyncResult {
  const CloudSyncResult({
    required this.ok,
    required this.message,
    this.txnCount,
    this.syncedAt,
  });

  final bool ok;
  final String message;
  final int? txnCount;
  final DateTime? syncedAt;
}

/// 把本机账本快照上传到自己的 Cloudflare Worker，供 Muse 通过只读接口查询。
///
/// 只上传、不下载：云端永远只是本机数据的一份只读副本，恢复/编辑仍以手机为准。
class CloudSyncManager extends ChangeNotifier {
  CloudSyncManager._();

  static final CloudSyncManager instance = CloudSyncManager._();

  Repo? _repo;
  Timer? _debounce;
  String _activeBaseUrl = '';

  bool enabled = false;
  String baseUrl = kCloudSyncDefaultBaseUrl;
  String syncToken = '';
  String readToken = '';
  DateTime? lastSyncAt;
  String? lastError;
  bool syncing = false;

  bool get configured => sanitizeCloudToken(syncToken).isNotEmpty;
  bool get hasReadToken => sanitizeCloudToken(readToken).isNotEmpty;

  String get normalizedBaseUrl {
    String u = baseUrl.trim();
    if (u.isEmpty) u = kCloudSyncDefaultBaseUrl;
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    return u;
  }

  List<String> _candidates() {
    final List<String> out = <String>[];
    if (_activeBaseUrl.isNotEmpty) out.add(_activeBaseUrl);
    for (final String c in cloudSyncCandidates(normalizedBaseUrl)) {
      if (!out.contains(c)) out.add(c);
    }
    return out;
  }

  Future<void> attach(Repo repo) async {
    _repo = repo;
    await reload();
  }

  Future<void> reload() async {
    final Repo? repo = _repo;
    if (repo == null) return;
    enabled = (await repo.getSetting(kCloudSyncEnabledKey)) == '1';
    baseUrl = ((await repo.getSetting(kCloudSyncBaseUrlKey)) ??
            kCloudSyncDefaultBaseUrl)
        .trim();
    syncToken =
        sanitizeCloudToken((await repo.getSetting(kCloudSyncTokenKey)) ?? '');
    readToken =
        sanitizeCloudToken((await repo.getSetting(kCloudSyncReadTokenKey)) ?? '');
    final int? lastMs =
        int.tryParse((await repo.getSetting(kCloudSyncLastAtKey)) ?? '');
    lastSyncAt = lastMs == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(lastMs);
    lastError = await repo.getSetting(kCloudSyncLastErrorKey);
    notifyListeners();
  }

  Future<void> saveConfig({
    required bool enabled,
    required String baseUrl,
    required String syncToken,
    required String readToken,
  }) async {
    final Repo? repo = _repo;
    if (repo == null) return;
    final String nextBase = baseUrl.trim().isEmpty
        ? kCloudSyncDefaultBaseUrl
        : baseUrl.trim();
    if (nextBase != this.baseUrl) _activeBaseUrl = '';
    this.enabled = enabled;
    this.baseUrl = nextBase;
    this.syncToken = sanitizeCloudToken(syncToken);
    this.readToken = sanitizeCloudToken(readToken);
    await repo.setSetting(kCloudSyncEnabledKey, enabled ? '1' : null);
    await repo.setSetting(
        kCloudSyncBaseUrlKey,
        this.baseUrl == kCloudSyncDefaultBaseUrl ? null : this.baseUrl);
    await repo.setSetting(kCloudSyncTokenKey, this.syncToken);
    await repo.setSetting(kCloudSyncReadTokenKey, this.readToken);
    notifyListeners();
  }

  /// 数据有变动时调用，防抖 5 秒后上传一次快照。
  void onDataChanged() {
    if (!enabled || !configured) return;
    _debounce?.cancel();
    _debounce = Timer(const Duration(seconds: 5), () {
      // 同步失败不打扰用户，错误会留在设置页里。
      // ignore: discarded_futures
      syncNow();
    });
  }

  void disposeTimers() {
    _debounce?.cancel();
  }

  Future<CloudSyncResult> syncNow() async {
    final Repo? repo = _repo;
    if (repo == null) {
      return const CloudSyncResult(ok: false, message: '尚未连接账本');
    }
    final String token = sanitizeCloudToken(syncToken);
    if (token.isEmpty) {
      return const CloudSyncResult(ok: false, message: '还没有填写同步令牌');
    }
    if (syncing) {
      return const CloudSyncResult(ok: false, message: '正在同步中');
    }
    syncing = true;
    notifyListeners();
    try {
      final Map<String, Object?> snapshot = await repo.buildSyncSnapshot();
      final String body = jsonEncode(snapshot);
      final List<int> compressed = gzip.encode(utf8.encode(body));
      String lastMsg = '';
      for (final String base in _candidates()) {
        final Uri uri = Uri.parse('$base/v1/sync');
        try {
          final http.Response resp = await http
              .put(
                uri,
                headers: <String, String>{
                  'Content-Type': 'application/json; charset=utf-8',
                  'Content-Encoding': 'gzip',
                  'Authorization': 'Bearer $token',
                },
                body: compressed,
              )
              .timeout(const Duration(seconds: 25));
          final String text =
              utf8.decode(resp.bodyBytes, allowMalformed: true);
          if (resp.statusCode >= 200 && resp.statusCode < 300) {
            final DateTime at = DateTime.now();
            await repo.setSetting(
                kCloudSyncLastAtKey, at.millisecondsSinceEpoch.toString());
            await repo.setSetting(kCloudSyncLastErrorKey, null);
            lastSyncAt = at;
            lastError = null;
            _activeBaseUrl = base;
            syncing = false;
            notifyListeners();
            int? txnCount;
            try {
              final Object? j = jsonDecode(text);
              if (j is Map) {
                final Object? counts = j['counts'];
                if (counts is Map) {
                  txnCount =
                      (counts['transactions'] as num?)?.toInt();
                }
              }
            } catch (_) {}
            if (txnCount == null) {
              final Object? countsObj = snapshot['counts'];
              if (countsObj is Map) {
                txnCount =
                    (countsObj['transactions'] as num?)?.toInt();
              }
            }
            return CloudSyncResult(
              ok: true,
              message: '已同步 ${txnCount ?? 0} 条流水',
              txnCount: txnCount,
              syncedAt: at,
            );
          }
          String msg = 'HTTP ${resp.statusCode}';
          try {
            final Object? j = jsonDecode(text);
            if (j is Map && j['error'] is Map) {
              msg = '${(j['error'] as Map)['message'] ?? msg}';
            }
          } catch (_) {}
          lastMsg = msg;
          // 服务已经回应：令牌或参数问题，换端口也一样。
          if (resp.statusCode >= 400 && resp.statusCode < 500) break;
        } catch (e) {
          lastMsg = _describeSyncError(e);
        }
      }
      final DateTime errAt = DateTime.now();
      final String err = '${errAt.toIso8601String()} 同步失败：$lastMsg';
      await repo.setSetting(kCloudSyncLastErrorKey, err);
      lastError = err;
      syncing = false;
      notifyListeners();
      return CloudSyncResult(ok: false, message: lastMsg);
    } catch (e) {
      final String msg = e.toString();
      final DateTime at = DateTime.now();
      await repo.setSetting(
          kCloudSyncLastErrorKey, '${at.toIso8601String()} 同步失败：$msg');
      lastError = await repo.getSetting(kCloudSyncLastErrorKey);
      syncing = false;
      notifyListeners();
      return CloudSyncResult(ok: false, message: msg);
    }
  }

  /// 检查 Worker 是否在线，以及云端有没有快照。
  Future<String> checkHealth() async {
    String last = '';
    for (final String base in _candidates()) {
      try {
        final Uri uri = Uri.parse('$base/v1/health');
        final http.Response resp =
            await http.get(uri).timeout(const Duration(seconds: 12));
        if (resp.statusCode != 200) {
          last = '服务返回 HTTP ${resp.statusCode}';
          continue;
        }
        final Object? j = jsonDecode(utf8.decode(resp.bodyBytes));
        _activeBaseUrl = base;
        if (j is Map) {
          final bool has = j['hasSnapshot'] == true;
          return has ? '服务在线，云端已有快照' : '服务在线，但云端还没有快照';
        }
        return '服务在线';
      } catch (e) {
        last = '连不上同步服务：${_describeSyncError(e)}';
      }
    }
    return last.isEmpty ? '连不上同步服务' : last;
  }
}
