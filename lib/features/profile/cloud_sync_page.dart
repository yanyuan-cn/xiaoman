import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/cloud_sync.dart';
import '../../core/dates.dart';
import '../../core/theme.dart';
import '../../data/repo.dart';
import '../../ui/components.dart';

/// 云端同步设置页：把本机账本快照上传到 Cloudflare Worker，供 Muse 只读查询。
class CloudSyncPage extends StatefulWidget {
  const CloudSyncPage({super.key, required this.repo});

  final Repo repo;

  @override
  State<CloudSyncPage> createState() => _CloudSyncPageState();
}

class _CloudSyncPageState extends State<CloudSyncPage> {
  final TextEditingController _url = TextEditingController();
  final TextEditingController _sync = TextEditingController();
  final TextEditingController _read = TextEditingController();

  bool _enabled = false;
  bool _loading = true;
  bool _busy = false;
  bool _showSync = false;
  bool _showRead = false;
  String? _message;

  CloudSyncManager get _manager => CloudSyncManager.instance;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _url.dispose();
    _sync.dispose();
    _read.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    await _manager.reload();
    if (!mounted) return;
    _url.text = _manager.baseUrl;
    _sync.text = _manager.syncToken;
    _read.text = _manager.readToken;
    setState(() {
      _enabled = _manager.enabled;
      _loading = false;
    });
  }

  Future<void> _save() async {
    await _manager.saveConfig(
      enabled: _enabled,
      baseUrl: _url.text,
      syncToken: _sync.text,
      readToken: _read.text,
    );
    // 回写清理后的值，避免粘贴带进来的引号/逗号留在输入框里。
    if (!mounted) return;
    if (_sync.text != _manager.syncToken) _sync.text = _manager.syncToken;
    if (_read.text != _manager.readToken) _read.text = _manager.readToken;
    if (_url.text != _manager.baseUrl) _url.text = _manager.baseUrl;
  }

  Future<void> _setEnabled(bool v) async {
    setState(() => _enabled = v);
    await _save();
  }

  Future<void> _syncNow() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    await _save();
    final CloudSyncResult r = await _manager.syncNow();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _message = r.message;
    });
    _toast(r.ok ? r.message : '同步失败：${r.message}');
  }

  Future<void> _test() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    await _save();
    final String msg = await _manager.checkHealth();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _message = msg;
    });
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), duration: const Duration(seconds: 3)),
    );
  }

  Future<void> _copy(String text, String label) async {
    if (text.trim().isEmpty) {
      _toast('$label还没有填写');
      return;
    }
    await Clipboard.setData(ClipboardData(text: text.trim()));
    _toast('已复制$label');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Xm.bg,
      appBar: AppBar(
        titleSpacing: 0,
        title: Text('云端同步', style: Xm.text(16, FontWeight.w600, spacing: -0.1)),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 48),
              children: <Widget>[
                _statusCard(),
                const SizedBox(height: 16),
                _configCard(),
                const SizedBox(height: 16),
                _actionCard(),
                const SizedBox(height: 16),
                _museCard(),
                const SizedBox(height: 16),
                _helpCard(),
              ],
            ),
    );
  }

  Widget _statusCard() {
    final DateTime? at = _manager.lastSyncAt;
    final String sub;
    if (!_enabled) {
      sub = '已关闭，不会自动上传';
    } else if (!_manager.configured) {
      sub = '已开启，但还没填写同步令牌';
    } else if (at == null) {
      sub = '已开启，还没有同步过';
    } else {
      sub = '自动同步中 · 上次 ${fmtDateTime(at)}';
    }
    return XmCard(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text('同步到云端', style: Xm.text(15, FontWeight.w600)),
                const SizedBox(height: 4),
                Text(sub,
                    style: Xm.text(11.5, FontWeight.w400, color: Xm.ink3)),
              ],
            ),
          ),
          Switch(
            value: _enabled,
            activeThumbColor: Xm.brand,
            onChanged: _setEnabled,
          ),
        ],
      ),
    );
  }

  Widget _configCard() {
    return XmCard(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text('连接设置', style: Xm.text(14.5, FontWeight.w600)),
          const SizedBox(height: 10),
          _field(
            controller: _url,
            label: '服务地址',
            hint: kCloudSyncDefaultBaseUrl,
            keyboardType: TextInputType.url,
          ),
          const SizedBox(height: 10),
          _field(
            controller: _sync,
            label: '同步令牌（手机上传用）',
            hint: 'worker 的 SYNC_TOKEN',
            obscure: !_showSync,
            suffix: IconButton(
              icon: Icon(
                  _showSync ? Icons.visibility_off : Icons.visibility_outlined,
                  size: 18,
                  color: Xm.ink3),
              onPressed: () => setState(() => _showSync = !_showSync),
            ),
          ),
          const SizedBox(height: 10),
          _field(
            controller: _read,
            label: '读取令牌（Muse 查询用）',
            hint: 'worker 的 READ_TOKEN',
            obscure: !_showRead,
            suffix: IconButton(
              icon: Icon(
                  _showRead ? Icons.visibility_off : Icons.visibility_outlined,
                  size: 18,
                  color: Xm.ink3),
              onPressed: () => setState(() => _showRead = !_showRead),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            '两把令牌分开：手机用同步令牌上传，Muse 只用读取令牌。令牌只存在手机本机，不会进 JSON 备份。',
            style: Xm.text(11, FontWeight.w400, color: Xm.ink3),
          ),
        ],
      ),
    );
  }

  Widget _field({
    required TextEditingController controller,
    required String label,
    required String hint,
    bool obscure = false,
    Widget? suffix,
    TextInputType? keyboardType,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(label, style: Xm.text(11.5, FontWeight.w500, color: Xm.ink2)),
        const SizedBox(height: 6),
        TextField(
          controller: controller,
          obscureText: obscure,
          keyboardType: keyboardType,
          style: Xm.text(13.5, FontWeight.w400),
          decoration: InputDecoration(
            hintText: hint,
            suffixIcon: suffix,
            isDense: true,
            filled: true,
            fillColor: Xm.isDark ? Xm.surface2 : Xm.bg,
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide.none,
            ),
          ),
        ),
      ],
    );
  }

  Widget _actionCard() {
    return XmCard(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: FilledButton(
                  onPressed: _busy ? null : _syncNow,
                  child: Text(_busy ? '同步中…' : '立即同步'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton(
                  onPressed: _busy ? null : _test,
                  child: const Text('检查服务'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (_message != null)
            Text(_message!,
                style: Xm.text(12, FontWeight.w400, color: Xm.ink2)),
          if (_manager.lastError != null && _manager.lastError!.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                '上次错误：${_manager.lastError}',
                style: Xm.text(11.5, FontWeight.w400, color: Xm.gold),
              ),
            ),
          if (_manager.lastSyncAt != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                '上次同步：${fmtDateTime(_manager.lastSyncAt!)}',
                style: Xm.text(11.5, FontWeight.w400, color: Xm.ink3),
              ),
            ),
          const SizedBox(height: 4),
          Text(
            '开启同步后，每次记账/改账后会自动上传一次（5 秒防抖）；也可以手动点「立即同步」。',
            style: Xm.text(11, FontWeight.w400, color: Xm.ink3),
          ),
        ],
      ),
    );
  }

  Widget _museCard() {
    final String base = _manager.normalizedBaseUrl;
    return XmCard(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text('Muse 接入', style: Xm.text(14.5, FontWeight.w600)),
              ),
              TextButton.icon(
                onPressed: () => _copy(_read.text, '读取令牌'),
                icon: const Icon(Icons.copy_rounded, size: 15),
                label: const Text('复制令牌'),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          _infoRow('接口地址', base, copy: base),
          _infoRow('OpenAPI', '$base/openapi.json', copy: '$base/openapi.json'),
          const SizedBox(height: 8),
          Text(
            '只读接口列表：',
            style: Xm.text(12, FontWeight.w500, color: Xm.ink2),
          ),
          const SizedBox(height: 4),
          Text(
            '/v1/meta  /v1/summary  /v1/breakdown  /v1/monthly\n'
            '/v1/transactions  /v1/accounts  /v1/categories\n'
            '/v1/budgets  /v1/wishes  /v1/recurring  /v1/snapshot',
            style: Xm.text(11.5, FontWeight.w400, color: Xm.ink3),
          ),
          const SizedBox(height: 8),
          Text(
            'Muse 访问时带请求头：Authorization: Bearer <读取令牌>。手机只上传、云端只读；Muse 不能改手机里的账。',
            style: Xm.text(11, FontWeight.w400, color: Xm.ink3),
          ),
        ],
      ),
    );
  }

  Widget _infoRow(String label, String value, {String? copy}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: <Widget>[
          SizedBox(
            width: 68,
            child: Text(label,
                style: Xm.text(11.5, FontWeight.w400, color: Xm.ink3)),
          ),
          Expanded(
            child: Text(
              value,
              style: Xm.text(12, FontWeight.w500, tabular: true),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (copy != null)
            InkWell(
              onTap: () => _copy(copy, label),
              borderRadius: BorderRadius.circular(8),
              child: Padding(
                padding: const EdgeInsets.all(4),
                child: Icon(Icons.copy_rounded, size: 15, color: Xm.ink3),
              ),
            ),
        ],
      ),
    );
  }

  Widget _helpCard() {
    return XmCard(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text('怎么用', style: Xm.text(14.5, FontWeight.w600)),
          const SizedBox(height: 8),
          Text(
            '1. 服务地址默认填好（xm.shijian.bond），不用改。\n'
            '2. 把部署 Worker 时拿到的 SYNC_TOKEN 填进「同步令牌」，READ_TOKEN 填进「读取令牌」。\n'
            '3. 打开「同步到云端」，点一次「立即同步」；之后每次记账或回到小满都会自动上传。\n'
            '4. 把接口地址和读取令牌交给 Muse，它就能按 OpenAPI 文档查账、做统计。\n'
            '5. 想暂停时关掉「同步到云端」即可；云端已上传的旧快照不会被删除。',
            style: Xm.text(12, FontWeight.w400, color: Xm.ink2),
          ),
        ],
      ),
    );
  }
}
