import 'dart:convert';

import 'package:http/http.dart' as http;

import '../core/version.dart';

/// 版本清单 version.json 的解析结果。
class UpdateInfo {
  const UpdateInfo({
    required this.versionCode,
    required this.versionName,
    required this.notes,
    required this.apkUrl,
    this.sha256 = '',
    this.pageUrl = kReleasePageUrl,
  });

  final int versionCode;
  final String versionName;
  final String notes;

  /// APK 下载地址（清单里 apkUrl 原样使用，不再套镜像）
  final String apkUrl;

  /// APK 的 SHA-256（可选）
  final String sha256;

  /// 发布页 / 下载页
  final String pageUrl;

  Map<String, Object?> toJson() => <String, Object?>{
        'versionCode': versionCode,
        'versionName': versionName,
        'notes': notes,
        'apkUrl': apkUrl,
        'sha256': sha256,
        'pageUrl': pageUrl,
      };

  static UpdateInfo? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final Map<String, dynamic> m = Map<String, dynamic>.from(raw);
    final int code = (m['versionCode'] as num?)?.toInt() ?? 0;
    final String name = (m['versionName'] as String?) ?? '';
    final String apk = (m['apkUrl'] as String?) ?? '';
    if (code <= 0 || name.isEmpty || apk.isEmpty) return null;
    return UpdateInfo(
      versionCode: code,
      versionName: name,
      notes: (m['notes'] as String?) ?? '',
      apkUrl: apk,
      sha256: (m['sha256'] as String?) ?? '',
      pageUrl: (m['pageUrl'] as String?) ?? (m['url'] as String?) ?? kReleasePageUrl,
    );
  }
}

class UpdateException implements Exception {
  UpdateException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 检查更新：只请求一个清单地址，失败就直接报错，不再多线路并发尝试。
class UpdateService {
  static Future<UpdateInfo> fetchLatest() async {
    final Uri base = Uri.parse(kUpdateManifestUrl);
    final Uri url = base.replace(queryParameters: <String, String>{
      ...base.queryParameters,
      't': DateTime.now().millisecondsSinceEpoch.toString(),
    });

    final http.Response res;
    try {
      res = await http.get(
        url,
        headers: const <String, String>{'Cache-Control': 'no-cache'},
      ).timeout(const Duration(seconds: 12));
    } catch (_) {
      throw UpdateException('检查更新失败，请检查网络后重试');
    }
    if (res.statusCode != 200) {
      throw UpdateException('检查更新失败（HTTP ${res.statusCode}）');
    }

    Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(res.bodyBytes));
    } catch (_) {
      throw UpdateException('更新信息解析失败');
    }
    final UpdateInfo? info = UpdateInfo.fromJson(decoded);
    if (info == null) throw UpdateException('更新信息不完整');
    return info;
  }
}
