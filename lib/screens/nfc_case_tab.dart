import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import '../services/nfc_case_service.dart';

class NfcCaseTab extends StatefulWidget {
  const NfcCaseTab({super.key});

  @override
  State<NfcCaseTab> createState() => _NfcCaseTabState();
}

class _NfcCaseTabState extends State<NfcCaseTab> {
  final ImagePicker _picker = ImagePicker();

  NfcCaseConfig? _caseConfig;
  Uint8List? _sourceBytes;
  NfcCaseRendered? _rendered;

  bool _probing = false;
  bool _rendering = false;
  bool _writing = false;
  bool _showOriginal = false;
  bool _coverFit = false;
  bool _columnMajor = true;
  bool _flipHorizontal = false;
  bool _flipVertical = false;
  bool _forceBw = false;
  bool _useLzo = true;
  bool _refreshAlt = true;
  int _rotation = 0;

  // Resolution preset: 'auto' uses auto-detected screen geometry from NFC probe
  String _preset = 'auto';
  static const Map<String, List<int>> _presets = {
    'auto': [528, 768],
    '528x768': [528, 768],
    '400x600': [400, 600],
    '240x416': [240, 416],
    '200x320': [200, 320],
    '128x296': [128, 296],
  };

  String? _statusMsg;
  bool _statusIsError = false;
  String _debugLog = '';

  @override
  void initState() {
    super.initState();
    _loadSavedConfig();
  }

  Future<void> _loadSavedConfig() async {
    final saved = await NfcCaseService.loadSavedConfig();
    if (!mounted || saved == null) return;
    setState(() {
      _caseConfig = saved;
      _columnMajor = saved.isColumnMajor;
      _flipHorizontal = !saved.isColumnMajor;
      _flipVertical = saved.flipVertical;
      _useLzo = saved.isCompress || (saved.width * saved.height ~/ 4 > 63750);
    });
  }

  int get _targetW {
    if (_preset == 'auto' && _caseConfig != null) return _caseConfig!.width;
    return (_presets[_preset] ?? const [528, 768])[0];
  }

  int get _targetH {
    if (_preset == 'auto' && _caseConfig != null) return _caseConfig!.height;
    return (_presets[_preset] ?? const [528, 768])[1];
  }

  int get _colorCount {
    if (_forceBw) return 2;
    return _caseConfig?.colorCount ?? 4;
  }

  Future<void> _probeCase() async {
    if (_probing || _writing) return;
    setState(() {
      _probing = true;
      _statusMsg = '请将手机顶部 NFC 区域贴近墨水屏手机壳…';
      _statusIsError = false;
    });
    try {
      final cfg = await NfcCaseService.probeCase();
      if (cfg.recognizedFmsc) {
        await NfcCaseService.saveConfig(cfg);
      }
      if (!mounted) return;
      setState(() {
        _caseConfig = cfg;
        _preset = 'auto';
        _columnMajor = cfg.isColumnMajor;
        _flipHorizontal = !cfg.isColumnMajor;
        _flipVertical = cfg.flipVertical;
        _useLzo = cfg.isCompress || (cfg.width * cfg.height ~/ 4 > 63750);
        _debugLog = cfg.rawLog;
        _probing = false;
        _statusIsError = false;
        _statusMsg = cfg.recognizedFmsc
            ? '已自动适配 ${cfg.width}×${cfg.height} · ${cfg.colorLabel} · ${cfg.isColumnMajor ? "按列扫描" : "按行扫描"}'
            : '已读到 ISO 7816 标签（UID ${cfg.uid}），未返回标准配置，请查看下方日志';
      });
      if (_sourceBytes != null) {
        await _reRender();
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _probing = false;
        _statusIsError = true;
        _statusMsg = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Future<void> _pickPhoto() async {
    final picked = await _picker.pickImage(source: ImageSource.gallery);
    if (picked == null) return;
    final bytes = await picked.readAsBytes();
    setState(() {
      _sourceBytes = bytes;
      _showOriginal = false;
      _statusMsg = null;
    });
    await _reRender();
  }

  Future<void> _reRender() async {
    final src = _sourceBytes;
    if (src == null) return;
    setState(() => _rendering = true);
    try {
      final res = await NfcCaseService.renderAsync(
        src,
        NfcCaseRenderOptions(
          width: _targetW,
          height: _targetH,
          colorCount: _colorCount,
          hasRed: !_forceBw && (_caseConfig?.hasRed ?? true),
          hasYellow: !_forceBw && (_caseConfig?.hasYellow ?? true),
          coverFit: _coverFit,
          rotation: _rotation,
          columnMajor: _columnMajor,
          flipHorizontal: _flipHorizontal,
          flipVertical: _flipVertical,
        ),
      );
      if (!mounted) return;
      setState(() {
        _rendered = res;
        _rendering = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _rendering = false;
        _statusIsError = true;
        _statusMsg = '画面渲染失败：$e';
      });
    }
  }

  Future<void> _writeNow() async {
    final r = _rendered;
    if (r == null || _writing || _probing) return;
    // If never probed any NFC screen yet and in auto mode, probe first to guarantee exact screen size
    if (_caseConfig == null && _preset == 'auto') {
      await _probeCase();
      if (!mounted) return;
      if (_caseConfig != null && _caseConfig!.recognizedFmsc) {
        setState(() {
          _statusIsError = false;
          _statusMsg = '已自动适配 ${_caseConfig!.width}×${_caseConfig!.height}（${_caseConfig!.colorLabel}），请再次点击下方按钮贴近写入';
        });
      }
      return;
    }
    setState(() {
      _writing = true;
      _statusIsError = false;
      _statusMsg = '请将手机顶部紧贴 NFC 墨水屏不要移开（传输 + 刷新约 18 秒）…';
    });
    try {
      final res = await NfcCaseService.writeCase(
        wireBytes: r.wireBytes,
        section: 0,
        refreshAlt: _refreshAlt,
        useLzo: _useLzo,
      );
      if (!mounted) return;
      setState(() {
        _writing = false;
        _statusIsError = !res.ok;
        _statusMsg = res.message;
        if (res.log.isNotEmpty) _debugLog = res.log;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _writing = false;
        _statusIsError = true;
        _statusMsg = '写入异常：${e.toString().replaceFirst('Exception: ', '')}';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final busy = _probing || _rendering || _writing;
    final cfg = _caseConfig;

    return Scaffold(
      appBar: AppBar(
        title: const Text('NFC 手机壳', style: TextStyle(fontWeight: FontWeight.w600)),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: ActionChip(
              avatar: Icon(
                Icons.nfc,
                size: 16,
                color: cfg != null ? Colors.green : cs.primary,
              ),
              label: Text(
                _probing ? '识别中…' : (cfg != null ? '${cfg.width}×${cfg.height}' : '识别手机壳'),
                style: const TextStyle(fontSize: 12),
              ),
              onPressed: busy ? null : _probeCase,
            ),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
        children: [
          // Device status banner
          Card(
            elevation: 0,
            color: cs.surfaceContainerHighest.withValues(alpha: 0.45),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        cfg != null ? Icons.check_circle : Icons.contactless_outlined,
                        color: cfg != null ? Colors.green : cs.primary,
                        size: 20,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          cfg != null
                              ? '${cfg.width}×${cfg.height} · ${cfg.colorLabel}'
                              : '支持各类标准 NFC 墨水屏手机壳与铭牌（自动适配尺寸与色盘）',
                          style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                        ),
                      ),
                    ],
                  ),
                  if (cfg != null) ...[
                    const SizedBox(height: 6),
                    Text(
                      'UID: ${cfg.uid} · ${cfg.isColumnMajor ? "按列扫描" : "按行扫描"} · ${cfg.isCompress ? "LZO 分块" : "RAW 直写"} · 槽位: ${cfg.pictureCapacity}',
                      style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
                    ),
                  ] else ...[
                    const SizedBox(height: 4),
                    Text(
                      '首次使用点右上角「识别手机壳」（或直接点写入）即可自动读取任意屏幕尺寸并记住参数。',
                      style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 14),

          // E-Ink Case Preview
          Center(
            child: GestureDetector(
              onTap: _rendered != null
                  ? () => setState(() => _showOriginal = !_showOriginal)
                  : _pickPhoto,
              child: Container(
                constraints: const BoxConstraints(maxWidth: 260, maxHeight: 420),
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: const Color(0xFF1F2228),
                  borderRadius: BorderRadius.circular(28),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.30),
                      blurRadius: 20,
                      offset: const Offset(0, 8),
                    ),
                  ],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(14),
                  child: AspectRatio(
                    aspectRatio: _targetW / _targetH,
                    child: _sourceBytes == null
                        ? Container(
                            color: const Color(0xFFF3F2EE),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(Icons.add_photo_alternate_outlined,
                                    size: 44, color: cs.outline),
                                const SizedBox(height: 8),
                                Text('轻触选择照片',
                                    style: TextStyle(
                                        color: cs.onSurfaceVariant,
                                        fontWeight: FontWeight.w500)),
                                const SizedBox(height: 4),
                                Text('$_targetW × $_targetH · ${_forceBw ? "黑白" : "4色"}',
                                    style: TextStyle(fontSize: 11, color: cs.outline)),
                              ],
                            ),
                          )
                        : Stack(
                            fit: StackFit.expand,
                            children: [
                              Image.memory(
                                (_showOriginal || _rendered == null)
                                    ? _sourceBytes!
                                    : _rendered!.previewPng,
                                fit: BoxFit.contain,
                                gaplessPlayback: true,
                              ),
                              if (_rendering)
                                Container(
                                  color: Colors.black38,
                                  child: const Center(
                                    child: CircularProgressIndicator(strokeWidth: 2.5),
                                  ),
                                ),
                              Positioned(
                                right: 8,
                                bottom: 8,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                  decoration: BoxDecoration(
                                    color: Colors.black54,
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: Text(
                                    _showOriginal ? '原图' : '墨水屏模拟',
                                    style: const TextStyle(color: Colors.white, fontSize: 10.5),
                                  ),
                                ),
                              ),
                            ],
                          ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 14),

          // Quick controls
          Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.center,
            children: [
              OutlinedButton.icon(
                onPressed: busy ? null : _pickPhoto,
                icon: const Icon(Icons.photo_library_outlined, size: 18),
                label: Text(_sourceBytes == null ? '选照片' : '换照片'),
              ),
              OutlinedButton.icon(
                onPressed: (_sourceBytes == null || busy)
                    ? null
                    : () {
                        setState(() => _rotation = (_rotation + 90) % 360);
                        _reRender();
                      },
                icon: const Icon(Icons.rotate_right, size: 18),
                label: const Text('旋转'),
              ),
              FilterChip(
                label: Text(_coverFit ? '满屏裁剪' : '完整留白'),
                selected: _coverFit,
                onSelected: busy
                    ? null
                    : (v) {
                        setState(() => _coverFit = v);
                        _reRender();
                      },
              ),
              FilterChip(
                label: const Text('仅黑白'),
                selected: _forceBw,
                onSelected: busy
                    ? null
                    : (v) {
                        setState(() => _forceBw = v);
                        _reRender();
                      },
              ),
            ],
          ),
          const SizedBox(height: 16),

          // Primary CTA
          FilledButton.icon(
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: 14),
            ),
            onPressed: (_rendered == null || busy) ? null : _writeNow,
            icon: _writing
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                  )
                : const Icon(Icons.nfc),
            label: Text(
              _writing
                  ? '正在贴壳写入…'
                  : '贴近手机壳写入画面（${((_rendered?.wireBytes.length ?? 0) / 1024).toStringAsFixed(1)} KB）',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),

          if (_statusMsg != null) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: _statusIsError
                    ? cs.errorContainer.withValues(alpha: 0.7)
                    : cs.secondaryContainer.withValues(alpha: 0.6),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                _statusMsg!,
                style: TextStyle(
                  fontSize: 12.5,
                  color: _statusIsError ? cs.onErrorContainer : cs.onSecondaryContainer,
                ),
              ),
            ),
          ],

          const SizedBox(height: 16),
          // Advanced / Debug options
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: const Text('高级选项与 APDU 诊断日志', style: TextStyle(fontSize: 13.5)),
            children: [
              Row(
                children: [
                  const Text('分辨率规格：', style: TextStyle(fontSize: 13)),
                  const SizedBox(width: 8),
                  DropdownButton<String>(
                    value: _preset,
                    items: const [
                      DropdownMenuItem(value: 'auto', child: Text('自动适配（推荐）')),
                      DropdownMenuItem(value: '528x768', child: Text('528 × 768（大屏 4 色）')),
                      DropdownMenuItem(value: '400x600', child: Text('400 × 600（4.0 寸）')),
                      DropdownMenuItem(value: '240x416', child: Text('240 × 416（3.7 寸）')),
                      DropdownMenuItem(value: '200x320', child: Text('200 × 320（3.1 寸）')),
                      DropdownMenuItem(value: '128x296', child: Text('128 × 296（2.9 寸）')),
                    ],
                    onChanged: busy
                        ? null
                        : (v) {
                            if (v == null) return;
                            setState(() => _preset = v);
                            _reRender();
                          },
                  ),
                ],
              ),
              SwitchListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text('按列扫描（竖向显存）', style: TextStyle(fontSize: 13)),
                value: _columnMajor,
                onChanged: busy
                    ? null
                    : (v) {
                        setState(() => _columnMajor = v);
                        _reRender();
                      },
              ),
              SwitchListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text('水平镜像', style: TextStyle(fontSize: 13)),
                value: _flipHorizontal,
                onChanged: busy
                    ? null
                    : (v) {
                        setState(() => _flipHorizontal = v);
                        _reRender();
                      },
              ),
              SwitchListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text('垂直翻转', style: TextStyle(fontSize: 13)),
                value: _flipVertical,
                onChanged: busy
                    ? null
                    : (v) {
                        setState(() => _flipVertical = v);
                        _reRender();
                      },
              ),
              SwitchListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text('使用 F0D3 LZO 分块传输（大屏必开）', style: TextStyle(fontSize: 13)),
                value: _useLzo,
                onChanged: busy ? null : (v) => setState(() => _useLzo = v),
              ),
              SwitchListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text('使用标准 4 色刷新指令（F0D485）', style: TextStyle(fontSize: 13)),
                value: _refreshAlt,
                onChanged: busy ? null : (v) => setState(() => _refreshAlt = v),
              ),
              if (_debugLog.isNotEmpty) ...[
                const SizedBox(height: 6),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: cs.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: SelectableText(
                    _debugLog,
                    style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
                  ),
                ),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton.icon(
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: _debugLog));
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('已复制 NFC APDU 诊断日志')),
                      );
                    },
                    icon: const Icon(Icons.copy, size: 16),
                    label: const Text('复制诊断日志'),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}
