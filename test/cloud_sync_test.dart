import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoman/core/cloud_sync.dart';

void main() {
  group('sanitizeCloudToken', () {
    test('去掉粘贴 JSON 时带进来的引号和逗号', () {
      expect(sanitizeCloudToken('"abc_DEF-123"'), 'abc_DEF-123');
      expect(sanitizeCloudToken('  "abc" ,\n'), 'abc');
      expect(sanitizeCloudToken("'abc'"), 'abc');
    });

    test('普通令牌保持原样，空字符串返回空', () {
      expect(sanitizeCloudToken('abc_DEF-123'), 'abc_DEF-123');
      expect(sanitizeCloudToken('   '), '');
      expect(sanitizeCloudToken('""'), '');
    });
  });

  group('cloudSyncCandidates', () {
    test('默认地址后依次追加 Cloudflare 备用 HTTPS 端口', () {
      final List<String> list = cloudSyncCandidates(kCloudSyncDefaultBaseUrl);
      expect(list.first, kCloudSyncDefaultBaseUrl);
      expect(list, contains('https://xm.shijian.bond:8443'));
      expect(list, contains('https://xm.shijian.bond:2096'));
      expect(list.length, 1 + kCloudSyncFallbackPorts.length);
    });

    test('末尾斜杠会被去掉，空地址回落到默认地址', () {
      expect(cloudSyncCandidates('https://xm.shijian.bond/').first,
          'https://xm.shijian.bond');
      expect(cloudSyncCandidates('').first, kCloudSyncDefaultBaseUrl);
    });

    test('带路径的地址不追加端口线路', () {
      final List<String> list =
          cloudSyncCandidates('https://example.com/proxy');
      expect(list.length, 1);
    });
  });
}
