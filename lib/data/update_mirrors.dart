/// 更新安装包的下载线路。
///
/// 参考 dsh-Go 的做法：同一个 GitHub 地址按固定顺序套公共加速镜像，
/// 上一个成功的线路下次优先；非 GitHub 地址保持原样。失败就换下一条，
/// 每条线路内用 Range 断点续传、最多续传 [kResumesPerSource] 次。
class ApkMirror {
  const ApkMirror({
    required this.id,
    required this.label,
    required this.prefix,
  });

  final String id;
  final String label;

  /// 镜像前缀；直连时为空串。
  final String prefix;

  String apply(String url) => prefix.isEmpty ? url : '$prefix$url';
}

/// 顺序：公共加速镜像在前，GitHub 直连兜底。
const List<ApkMirror> kApkMirrors = <ApkMirror>[
  ApkMirror(id: 'gh-proxy', label: 'gh-proxy.com', prefix: 'https://gh-proxy.com/'),
  ApkMirror(id: 'ghfast', label: 'ghfast.top', prefix: 'https://ghfast.top/'),
  ApkMirror(id: 'github', label: 'GitHub', prefix: ''),
];

/// 同一地址断线后续传重试的次数（不算第一次）。
const int kResumesPerSource = 2;

class ApkDownloadSource {
  const ApkDownloadSource({required this.url, required this.mirror});

  final String url;
  final ApkMirror mirror;
}

/// 给一个 APK 地址生成按顺序尝试的下载源。
///
/// 只对 github.com 的地址套镜像；[preferredId] 是上次成功的线路，会排到最前。
List<ApkDownloadSource> apkDownloadSources(
  String apkUrl, {
  String? preferredId,
}) {
  final String raw = apkUrl.trim();
  if (raw.isEmpty) return const <ApkDownloadSource>[];
  final Uri? uri = Uri.tryParse(raw);
  if (uri == null) return const <ApkDownloadSource>[];

  if (uri.host.toLowerCase() != 'github.com') {
    return <ApkDownloadSource>[
      ApkDownloadSource(
        url: raw,
        mirror: const ApkMirror(id: 'direct', label: '直连', prefix: ''),
      ),
    ];
  }

  final List<ApkMirror> list = List<ApkMirror>.of(kApkMirrors);
  if (preferredId != null) {
    final int idx = list.indexWhere((ApkMirror m) => m.id == preferredId);
    if (idx > 0) list.insert(0, list.removeAt(idx));
  }

  final Set<String> seen = <String>{};
  final List<ApkDownloadSource> out = <ApkDownloadSource>[];
  for (final ApkMirror m in list) {
    final String url = m.apply(raw);
    if (seen.add(url)) out.add(ApkDownloadSource(url: url, mirror: m));
  }
  return out;
}

/// 解析 `Content-Range: bytes start-end/total`。
class ContentRange {
  const ContentRange({required this.start, required this.end, this.total});

  final int start;
  final int end;

  /// `*` 或解析失败时为 null。
  final int? total;
}

final RegExp _contentRangeRe = RegExp(r'^bytes (\d+)-(\d+)/(\d+|\*)$');

ContentRange? parseContentRange(String? value) {
  if (value == null) return null;
  final RegExpMatch? m = _contentRangeRe.firstMatch(value.trim());
  if (m == null) return null;
  final int? start = int.tryParse(m.group(1)!);
  final int? end = int.tryParse(m.group(2)!);
  if (start == null || end == null || end < start) return null;
  final String totalText = m.group(3)!;
  final int? total = totalText == '*' ? null : int.tryParse(totalText);
  return ContentRange(start: start, end: end, total: total);
}
