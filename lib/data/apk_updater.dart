import 'dart:async';
import 'dart:convert' show ByteConversionSink;
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'update_service.dart';

/// APK 下载器：单一地址、断点续传、流式 SHA-256。
class ApkUpdater {
  /// 多久没收到数据算卡死。
  static const Duration idleTimeout = Duration(seconds: 30);

  /// 建立连接的超时。
  static const Duration connectTimeout = Duration(seconds: 15);

  /// 下载目录：应用私有目录，卸载才会清空，系统清缓存不会动它。
  static Future<Directory> updateDir() async {
    final Directory base = await getApplicationSupportDirectory();
    final Directory dir = Directory('${base.path}/updates');
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  /// 某版本最终的安装包路径。
  static Future<String> apkPathFor(int versionCode) async {
    final Directory dir = await updateDir();
    return '${dir.path}/xiaoman-$versionCode.apk';
  }

  /// 下载并返回 APK 路径。支持断开后从已下文件续传。
  static Future<String> download(
    UpdateInfo info, {
    void Function(int received, int? total)? onProgress,
  }) async {
    final String url = info.apkUrl.trim();
    if (url.isEmpty) throw UpdateException('没有下载地址');

    final String finalPath = await apkPathFor(info.versionCode);
    final File part = File('$finalPath.part');

    try {
      await _downloadTo(url, part, onProgress);
      final File done = File(finalPath);
      if (await done.exists()) await done.delete();
      await part.rename(finalPath);
      return finalPath;
    } on UpdateException {
      rethrow;
    } catch (_) {
      throw UpdateException('下载失败，请稍后重试');
    } finally {
      // 下载成功时 part 已被改名；失败时保留，方便下次续传。
    }
  }

  static Future<void> _downloadTo(
    String url,
    File part,
    void Function(int received, int? total)? onProgress,
  ) async {
    int have = 0;
    if (await part.exists()) {
      have = await part.length();
    }

    final http.Client client = http.Client();
    IOSink? sink;
    try {
      Future<http.StreamedResponse> send(int start) {
        final http.Request req = http.Request('GET', Uri.parse(url));
        req.headers['Accept-Encoding'] = 'identity';
        req.headers['User-Agent'] = 'xiaoman-updater';
        if (start > 0) req.headers['Range'] = 'bytes=$start-';
        return client.send(req).timeout(connectTimeout);
      }

      http.StreamedResponse res = await send(have);
      // 续传请求被拒绝（文件已变/服务器不支持），从头来过
      if (res.statusCode == 416 && have > 0) {
        have = 0;
        res = await send(0);
      }
      if (res.statusCode != 200 && res.statusCode != 206) {
        throw UpdateException('下载失败（HTTP ${res.statusCode}）');
      }

      final bool append = res.statusCode == 206 && have > 0;
      final int receivedBefore = append ? have : 0;
      final int? bodyLength = res.contentLength;
      final int? total =
          bodyLength == null ? null : receivedBefore + bodyLength;

      sink = part.openWrite(mode: append ? FileMode.append : FileMode.write);
      int received = receivedBefore;

      try {
        await for (final List<int> chunk in res.stream.timeout(idleTimeout)) {
          sink.add(chunk);
          received += chunk.length;
          onProgress?.call(received, total);
        }
      } finally {
        await sink.flush();
        await sink.close();
        sink = null;
      }

      final int size = await part.length();
      if (total != null && size != total) {
        throw UpdateException('下载不完整，请重试');
      }
    } finally {
      client.close();
    }
  }

  /// 流式计算 SHA-256：60MB 也只占一个缓冲区。
  static Future<String> sha256Of(String path) async {
    final _DigestSink sink = _DigestSink();
    final ByteConversionSink input = sha256.startChunkedConversion(sink);
    await for (final List<int> chunk in File(path).openRead()) {
      input.add(chunk);
    }
    input.close();
    final Digest? digest = sink.value;
    if (digest == null) throw StateError('哈希计算失败');
    return digest.toString();
  }
}

class _DigestSink implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) => value = data;

  @override
  void close() {}
}
