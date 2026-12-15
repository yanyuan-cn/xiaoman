import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoman/data/update_mirrors.dart';

void main() {
  const String githubUrl =
      'https://github.com/yanyuan-cn/xiaoman/releases/download/v2.10.0/app-release.apk';

  test('GitHub 地址按镜像顺序展开，末尾是直连', () {
    final List<ApkDownloadSource> sources = apkDownloadSources(githubUrl);
    expect(sources.map((ApkDownloadSource s) => s.mirror.id).toList(),
        <String>['gh-proxy', 'ghfast', 'github']);
    expect(sources[0].url, 'https://gh-proxy.com/$githubUrl');
    expect(sources[1].url, 'https://ghfast.top/$githubUrl');
    expect(sources[2].url, githubUrl);
  });

  test('上次成功的线路排到最前', () {
    final List<ApkDownloadSource> sources =
        apkDownloadSources(githubUrl, preferredId: 'ghfast');
    expect(sources.first.mirror.id, 'ghfast');
    expect(sources.length, 3);
  });

  test('未知线路 id 不改变顺序', () {
    final List<ApkDownloadSource> sources =
        apkDownloadSources(githubUrl, preferredId: 'nope');
    expect(sources.first.mirror.id, 'gh-proxy');
  });

  test('非 GitHub 地址保持原样，只给一条直连', () {
    final List<ApkDownloadSource> sources =
        apkDownloadSources('https://example.com/app.apk');
    expect(sources.length, 1);
    expect(sources.first.url, 'https://example.com/app.apk');
    expect(sources.first.mirror.id, 'direct');
  });

  test('空地址没有下载源', () {
    expect(apkDownloadSources('  '), isEmpty);
  });

  test('解析 Content-Range', () {
    final ContentRange? cr = parseContentRange('bytes 100-199/200');
    expect(cr?.start, 100);
    expect(cr?.end, 199);
    expect(cr?.total, 200);
    expect(parseContentRange('bytes 0-9/*')?.total, isNull);
    expect(parseContentRange('bytes 5-2/10'), isNull);
    expect(parseContentRange('nonsense'), isNull);
    expect(parseContentRange(null), isNull);
  });
}
