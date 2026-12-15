import 'dart:async';
import 'dart:convert' show ByteConversionSink;
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'update_mirrors.dart';
import 'update_service.dart';

/// 一次下载的结果：安装包路径与实际用到的线路。
class ApkDownloadResult {
  const ApkDownloadResult({
    required this.path,
    required this.mirrorId,
    required this.mirrorLabel,
  });

  final String path;
  final String mirrorId;
  final String mirrorLabel;
}

/// 某条线路不可用，换下一条。
class _SourceFailed implements Exception {
  const _SourceFailed(this.message);

  final String message;
}

/// APK 下载器：按线路依次尝试、Range 断点续传、流式 SHA-256。
///
/// 参考 dsh-Go：连接 15 秒超时、30 秒收不到数据算断线、
/// 同一地址断线续传最多再试 [kResumesPerSource] 次，
/// 连不上/HTTP 错误/校验失败就换下一条线路。
class ApkUpdater {
  /// 多久没收到数据算断线。
  static const Duration idleTimeout = Duration(seconds: 30);

  /// 建立连接的超时。
  static const Duration connectTimeout = Duration(seconds: 15);

  static const String _kPreferredMirror = 'mirror.txt';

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

  /// 上次下载成功的线路 id（排到下次尝试的最前面）。
  static Future<String?> preferredMirror() async {
    try {
      final Directory dir = await updateDir();
      final File f = File('${dir.path}/$_kPreferredMirror');
      if (!await f.exists()) return null;
      final String id = (await f.readAsString()).trim();
      return id.isEmpty ? null : id;
    } catch (_) {
      return null;
    }
  }

  static Future<void> savePreferredMirror(String id) async {
    try {
      final Directory dir = await updateDir();
      await File('${dir.path}/$_kPreferredMirror').writeAsString(id.trim());
    } catch (_) {}
  }

  /// 下载并返回结果。支持断开后从已下文件续传，按线路依次回落。
  static Future<ApkDownloadResult> download(
    UpdateInfo info, {
    void Function(int received, int? total, String sourceLabel)? onProgress,
    String? preferredMirror,
  }) async {
    final String rawUrl = info.apkUrl.trim();
    if (rawUrl.isEmpty) throw UpdateException('没有下载地址');
    final List<ApkDownloadSource> sources =
        apkDownloadSources(rawUrl, preferredId: preferredMirror);
    if (sources.isEmpty) throw UpdateException('没有下载地址');

    final String finalPath = await apkPathFor(info.versionCode);
    final File part = File('$finalPath.part');
    final String wantSha = info.sha256.trim().toLowerCase();
    UpdateException? lastError;

    for (final ApkDownloadSource source in sources) {
      try {
        await _fetchFromSource(
          source.url,
          part,
          onProgress: (int received, int? total) =>
              onProgress?.call(received, total, source.mirror.label),
        );
        if (wantSha.isNotEmpty) {
          final String actual = (await sha256Of(part.path)).toLowerCase();
          if (actual != wantSha) {
            await _deleteQuietly(part);
            lastError = UpdateException('安装包校验失败，请重试');
            continue;
          }
        }
        final File done = File(finalPath);
        if (await done.exists()) await done.delete();
        await part.rename(finalPath);
        return ApkDownloadResult(
          path: finalPath,
          mirrorId: source.mirror.id,
          mirrorLabel: source.mirror.label,
        );
      } on _SourceFailed catch (e) {
        lastError = UpdateException(e.message);
        // 保留 .part，下一条线路可以接着续传。
        continue;
      } catch (_) {
        lastError = UpdateException('下载失败，请稍后重试');
        await _deleteQuietly(part);
        continue;
      }
    }
    throw lastError ?? UpdateException('下载失败，请稍后重试');
  }

  static Future<void> _fetchFromSource(
    String url,
    File part, {
    required void Function(int received, int? total) onProgress,
  }) async {
    int resumes = 0;
    while (true) {
      final int have = await part.exists() ? await part.length() : 0;
      final http.Client client = http.Client();
      IOSink? sink;
      bool retry = false;
      try {
        final http.Request req = http.Request('GET', Uri.parse(url));
        req.headers['Accept-Encoding'] = 'identity';
        req.headers['User-Agent'] = 'xiaoman-updater';
        if (have > 0) req.headers['Range'] = 'bytes=$have-';

        http.StreamedResponse res;
        try {
          res = await client.send(req).timeout(connectTimeout);
        } catch (_) {
          throw const _SourceFailed('下载失败，请检查网络');
        }

        if (res.statusCode == 416) {
          if (have == 0) throw const _SourceFailed('下载失败（HTTP 416）');
          await _deleteQuietly(part);
          if (resumes >= kResumesPerSource) {
            throw const _SourceFailed('下载失败，请重试');
          }
          resumes++;
          retry = true;
        } else if (res.statusCode != 200 && res.statusCode != 206) {
          throw _SourceFailed('下载失败（HTTP ${res.statusCode}）');
        } else {
          int start = 0;
          int? total;
          if (res.statusCode == 206) {
            final ContentRange? cr =
                parseContentRange(res.headers['content-range']);
            if (cr == null || cr.start != have) {
              await _deleteQuietly(part);
              if (resumes >= kResumesPerSource) {
                throw const _SourceFailed('下载失败，请重试');
              }
              resumes++;
              retry = true;
            } else {
              start = cr.start;
              total = cr.total;
            }
          } else {
            // 200：服务器不支持续传，从头写。
            total = res.contentLength;
          }

          if (!retry) {
            final int? knownTotal = total ??
                (res.contentLength == null
                    ? null
                    : start + res.contentLength!);
            if (start == 0 && have > 0) await _deleteQuietly(part);
            sink = part.openWrite(
              mode: start > 0 ? FileMode.append : FileMode.write,
            );
            int received = start;
            try {
              await for (final List<int> chunk
                  in res.stream.timeout(idleTimeout)) {
                sink.add(chunk);
                received += chunk.length;
                if (knownTotal != null && received > knownTotal) {
                  throw const _SourceFailed('下载数据异常');
                }
                onProgress(received, knownTotal);
              }
            } on _SourceFailed {
              rethrow;
            } catch (_) {
              if (resumes >= kResumesPerSource) {
                throw const _SourceFailed('下载失败，请重试');
              }
              resumes++;
              retry = true;
            } finally {
              try {
                await sink.flush();
              } catch (_) {}
              try {
                await sink.close();
              } catch (_) {}
              sink = null;
            }

            if (!retry) {
              final int size = await part.exists() ? await part.length() : 0;
              if (size == 0) {
                throw const _SourceFailed('下载失败，请重试');
              }
              if (knownTotal != null && size != knownTotal) {
                if (resumes >= kResumesPerSource) {
                  throw const _SourceFailed('下载失败，请重试');
                }
                resumes++;
                retry = true;
              }
            }
          }
        }
      } finally {
        client.close();
      }
      if (!retry) return;
    }
  }

  static Future<void> _deleteQuietly(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {}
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
