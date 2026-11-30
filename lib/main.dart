import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:url_launcher/url_launcher.dart';
import 'services/inkframe_ble.dart';
import 'services/inkframe_album_http.dart';
import 'services/inkframe_pipeline.dart';
import 'services/release_service.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const InkFrameApp());
}

class InkFrameApp extends StatelessWidget {
  const InkFrameApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'InkFrame',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorSchemeSeed: const Color(0xFF2563EB),
        useMaterial3: true,
        brightness: Brightness.light,
      ),
      darkTheme: ThemeData(
        colorSchemeSeed: const Color(0xFF2563EB),
        useMaterial3: true,
        brightness: Brightness.dark,
      ),
      home: const HomeShell(),
    );
  }
}

class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  final InkFrameBleClient _ble = InkFrameBleClient();
  int _tabIndex = 0;

  @override
  void initState() {
    super.initState();
    _ble.init();
  }

  @override
  void dispose() {
    _ble.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _ble,
      builder: (context, _) {
        return Scaffold(
          body: IndexedStack(
            index: _tabIndex,
            children: [
              PhotoTransferTab(ble: _ble),
              AlbumTab(ble: _ble),
              DeviceControlTab(ble: _ble),
            ],
          ),
          bottomNavigationBar: NavigationBar(
            selectedIndex: _tabIndex,
            onDestinationSelected: (i) => setState(() => _tabIndex = i),
            destinations: const [
              NavigationDestination(
                icon: Icon(Icons.photo_library_outlined),
                selectedIcon: Icon(Icons.photo_library),
                label: '传图',
              ),
              NavigationDestination(
                icon: Icon(Icons.collections_bookmark_outlined),
                selectedIcon: Icon(Icons.collections_bookmark),
                label: '相册',
              ),
              NavigationDestination(
                icon: Icon(Icons.developer_board_outlined),
                selectedIcon: Icon(Icons.developer_board),
                label: '设备',
              ),
            ],
          ),
        );
      },
    );
  }
}

// MARK: - Tab 1: Photo Picker + OKLab Preview + BLE Push

class PhotoTransferTab extends StatefulWidget {
  const PhotoTransferTab({super.key, required this.ble});
  final InkFrameBleClient ble;

  @override
  State<PhotoTransferTab> createState() => _PhotoTransferTabState();
}

class _PhotoTransferTabState extends State<PhotoTransferTab> {
  final ImagePicker _picker = ImagePicker();
  Uint8List? _sourceBytes;
  InkFrameRenderedFrame? _rendered;
  bool _isRendering = false;
  bool _showOriginal = false;
  bool _followDeviceRotation = true;
  InkFrameRenderOptions _options = const InkFrameRenderOptions();
  int _renderTicket = 0;
  int? _lastDeviceRot;
  Timer? _sliderDebounce;

  @override
  void dispose() {
    _sliderDebounce?.cancel();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant PhotoTransferTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    final rot = widget.ble.status?.rot;
    if (_followDeviceRotation && rot != null && rot != _lastDeviceRot) {
      _lastDeviceRot = rot;
      if (_options.rotation != rot) {
        _options = _options.copyWith(rotation: rot);
        if (_sourceBytes != null) {
          _triggerRender();
        }
      }
    }
  }

  Future<void> _pickImage() async {
    try {
      final XFile? picked = await _picker.pickImage(source: ImageSource.gallery);
      if (picked == null) return;
      final bytes = await picked.readAsBytes();
      if (!mounted) return;
      final devRot = widget.ble.status?.rot;
      setState(() {
        _sourceBytes = bytes;
        _showOriginal = false;
        if (_followDeviceRotation && devRot != null) {
          _options = _options.copyWith(rotation: devRot);
        }
      });
      await _triggerRender();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('选图失败：$e')),
      );
    }
  }

  Future<void> _triggerRender() async {
    final src = _sourceBytes;
    if (src == null) return;
    final ticket = ++_renderTicket;
    final opts = _options;
    setState(() => _isRendering = true);
    try {
      final res = await InkFramePipeline.renderAsync(src, opts);
      if (!mounted || ticket != _renderTicket) return;
      setState(() {
        _rendered = res;
        _isRendering = false;
      });
    } catch (e) {
      if (!mounted || ticket != _renderTicket) return;
      setState(() => _isRendering = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('图像处理失败：$e')),
      );
    }
  }

  void _updateOptions(InkFrameRenderOptions next, {bool debounce = false}) {
    setState(() => _options = next);
    _sliderDebounce?.cancel();
    if (debounce) {
      _sliderDebounce = Timer(const Duration(milliseconds: 140), _triggerRender);
    } else {
      _triggerRender();
    }
  }

  @override
  Widget build(BuildContext context) {
    final ble = widget.ble;
    final cs = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: const Text('InkFrame'),
        actions: [
          FilledButton.tonalIcon(
            onPressed: _pickImage,
            icon: const Icon(Icons.add_photo_alternate_outlined, size: 18),
            label: const Text('选图'),
          ),
          const SizedBox(width: 12),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          _buildConnCard(ble, cs),
          const SizedBox(height: 12),
          _buildPreviewCard(cs),
          if (_sourceBytes != null) ...[
            const SizedBox(height: 12),
            _buildOptionsCard(ble),
            const SizedBox(height: 10),
            _buildSlidersCard(),
            const SizedBox(height: 14),
            _buildSendSection(ble),
          ],
        ],
      ),
    );
  }

  Widget _buildConnCard(InkFrameBleClient ble, ColorScheme cs) {
    final Color dotColor = ble.isConnected
        ? Colors.green
        : (ble.connPhase == BleConnPhase.scanning ||
                ble.connPhase == BleConnPhase.connecting
            ? Colors.orange
            : Colors.grey);

    return Card(
      elevation: 0,
      color: cs.surfaceContainerHighest.withValues(alpha: 0.55),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            Container(
              width: 10,
              height: 10,
              decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    ble.isConnected ? ble.deviceName : ble.connDetail,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    ble.status != null
                        ? '电量 ${ble.status!.soc}% · ${ble.status!.rot}° · MTU ${ble.status!.mtu}B'
                        : 'BLE 5.0 直连，无需 Wi-Fi 局域网',
                    style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                  ),
                ],
              ),
            ),
            if (ble.isConnected)
              OutlinedButton(
                onPressed: ble.disconnect,
                child: const Text('断开'),
              )
            else
              FilledButton(
                onPressed: (ble.connPhase == BleConnPhase.scanning ||
                        ble.connPhase == BleConnPhase.connecting)
                    ? null
                    : ble.scanAndConnect,
                child: Text(ble.connPhase == BleConnPhase.scanning
                    ? '扫描中…'
                    : '连接蓝牙'),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildPreviewCard(ColorScheme cs) {
    final Uint8List? displayBytes =
        _showOriginal ? _sourceBytes : (_rendered?.previewPng ?? _sourceBytes);

    return Column(
      children: [
        GestureDetector(
          onTap: _sourceBytes == null ? _pickImage : null,
          child: Container(
            width: double.infinity,
            constraints: const BoxConstraints(minHeight: 300, maxHeight: 420),
            decoration: BoxDecoration(
              color: const Color(0xFF111412),
              borderRadius: BorderRadius.circular(16),
            ),
            padding: const EdgeInsets.all(10),
            child: Stack(
              alignment: Alignment.center,
              children: [
                if (displayBytes != null)
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: Image.memory(
                      displayBytes,
                      fit: BoxFit.contain,
                      filterQuality: _showOriginal
                          ? FilterQuality.medium
                          : FilterQuality.none,
                      gaplessPlayback: true,
                    ),
                  )
                else
                  const Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.photo_outlined, size: 46, color: Colors.white70),
                      SizedBox(height: 10),
                      Text(
                        '点击从相册选择照片',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      SizedBox(height: 4),
                      Text(
                        '本地 OKLab 六色算法实时预览 · 3 秒蓝牙刷屏',
                        style: TextStyle(color: Colors.white60, fontSize: 12),
                      ),
                    ],
                  ),
                if (_isRendering)
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 16, vertical: 12),
                    decoration: BoxDecoration(
                      color: Colors.black87,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        ),
                        SizedBox(width: 10),
                        Text('六色抖动计算中…',
                            style: TextStyle(color: Colors.white)),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
        if (_rendered != null) ...[
          const SizedBox(height: 8),
          Row(
            children: [
              Text(
                '${_rendered!.logicalWidth}×${_rendered!.logicalHeight} · ${_rendered!.elapsedMs}ms · ${_rendered!.fnvHex}',
                style: TextStyle(
                  fontSize: 12,
                  fontFamily: 'monospace',
                  color: cs.onSurfaceVariant,
                ),
              ),
              const Spacer(),
              OutlinedButton.icon(
                onPressed: () => setState(() => _showOriginal = !_showOriginal),
                icon: const Icon(Icons.compare, size: 16),
                label: Text(_showOriginal ? '看六色效果' : '对比原图'),
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildOptionsCard(InkFrameBleClient ble) {
    final cs = Theme.of(context).colorScheme;
    return Card(
      elevation: 0,
      color: cs.surfaceContainerHighest.withValues(alpha: 0.55),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          children: [
            Row(
              children: [
                const Text('色彩驱动', style: TextStyle(fontWeight: FontWeight.w500)),
                const Spacer(),
                SegmentedButton<InkFrameColorMode>(
                  showSelectedIcon: false,
                  segments: InkFrameColorMode.values
                      .map((m) => ButtonSegment(value: m, label: Text(m.label)))
                      .toList(),
                  selected: {_options.colorMode},
                  onSelectionChanged: (s) =>
                      _updateOptions(_options.copyWith(colorMode: s.first)),
                ),
              ],
            ),
            const Divider(height: 14),
            Row(
              children: [
                const Text('调色预设', style: TextStyle(fontWeight: FontWeight.w500)),
                const Spacer(),
                DropdownButton<InkFrameTonePreset>(
                  value: _options.preset,
                  underline: const SizedBox.shrink(),
                  onChanged: (v) {
                    if (v != null) _updateOptions(_options.copyWith(preset: v));
                  },
                  items: InkFrameTonePreset.values
                      .map((p) => DropdownMenuItem(value: p, child: Text(p.label)))
                      .toList(),
                ),
              ],
            ),
            const Divider(height: 12),
            Row(
              children: [
                const Text('蛇形抖动', style: TextStyle(fontWeight: FontWeight.w500)),
                const Spacer(),
                DropdownButton<InkFrameDitherKernel>(
                  value: _options.kernel,
                  underline: const SizedBox.shrink(),
                  onChanged: (v) {
                    if (v != null) _updateOptions(_options.copyWith(kernel: v));
                  },
                  items: InkFrameDitherKernel.values
                      .map((k) => DropdownMenuItem(value: k, child: Text(k.label)))
                      .toList(),
                ),
              ],
            ),
            const Divider(height: 12),
            Row(
              children: [
                const Text('环境光色板', style: TextStyle(fontWeight: FontWeight.w500)),
                const Spacer(),
                DropdownButton<InkFrameLightProfile>(
                  value: _options.lightProfile,
                  underline: const SizedBox.shrink(),
                  onChanged: (v) {
                    if (v != null) {
                      _updateOptions(_options.copyWith(lightProfile: v));
                    }
                  },
                  items: InkFrameLightProfile.values
                      .map((lp) => DropdownMenuItem(value: lp, child: Text(lp.label)))
                      .toList(),
                ),
              ],
            ),
            const Divider(height: 12),
            Row(
              children: [
                const Text('画框白边', style: TextStyle(fontWeight: FontWeight.w500)),
                const Spacer(),
                SegmentedButton<InkFrameBorderStyle>(
                  showSelectedIcon: false,
                  segments: InkFrameBorderStyle.values
                      .map((b) => ButtonSegment(value: b, label: Text(b.label)))
                      .toList(),
                  selected: {_options.border},
                  onSelectionChanged: (s) =>
                      _updateOptions(_options.copyWith(border: s.first)),
                ),
              ],
            ),
            const SizedBox(height: 10),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('快速黑白刷新（实验）',
                  style: TextStyle(fontWeight: FontWeight.w500)),
              subtitle: const Text('约 3 秒、仅黑白；首次先做一次完整黑白刷新，之后每次约 3 秒；多次后建议完整刷新一次'),
              value: _options.fastMono,
              onChanged: (ble.status?.fmCapable ?? false)
                  ? (v) => _updateOptions(_options.copyWith(fastMono: v))
                  : null,
            ),
            const Divider(height: 16),
            Row(
              children: [
                const Text('刷新速度', style: TextStyle(fontWeight: FontWeight.w500)),
                const Spacer(),
                SegmentedButton<InkFrameSpeed>(
                  showSelectedIcon: false,
                  segments: InkFrameSpeed.values
                      .map((d) => ButtonSegment(
                          value: d,
                          enabled: d != InkFrameSpeed.turbo ||
                              _options.colorMode == InkFrameColorMode.otp6,
                          label: Text(d.label)))
                      .toList(),
                  selected: {_options.effectiveSpeed},
                  onSelectionChanged: (s) =>
                      _updateOptions(_options.copyWith(speed: s.first)),
                ),
              ],
            ),
            const Divider(height: 16),
            Row(
              children: [
                const Text('灰阶降噪', style: TextStyle(fontWeight: FontWeight.w500)),
                const Spacer(),
                SegmentedButton<InkFrameDenoiseLevel>(
                  showSelectedIcon: false,
                  segments: InkFrameDenoiseLevel.values
                      .map((d) => ButtonSegment(value: d, label: Text(d.label)))
                      .toList(),
                  selected: {_options.denoise},
                  onSelectionChanged: (s) =>
                      _updateOptions(_options.copyWith(denoise: s.first)),
                ),
              ],
            ),
            const Divider(height: 16),
            Row(
              children: [
                const Text('屏幕方向', style: TextStyle(fontWeight: FontWeight.w500)),
                const Spacer(),
                DropdownButton<int>(
                  value: _followDeviceRotation ? -1 : _options.rotation,
                  underline: const SizedBox.shrink(),
                  onChanged: (v) {
                    if (v == null) return;
                    if (v == -1) {
                      setState(() => _followDeviceRotation = true);
                      _updateOptions(
                          _options.copyWith(rotation: ble.status?.rot ?? 0));
                    } else {
                      setState(() => _followDeviceRotation = false);
                      _updateOptions(_options.copyWith(rotation: v));
                    }
                  },
                  items: const [
                    DropdownMenuItem(value: -1, child: Text('跟随设备')),
                    DropdownMenuItem(value: 0, child: Text('竖 0° (480×720)')),
                    DropdownMenuItem(value: 90, child: Text('横 90° (720×480)')),
                    DropdownMenuItem(value: 180, child: Text('竖 180° (480×720)')),
                    DropdownMenuItem(value: 270, child: Text('横 270° (720×480)')),
                  ],
                ),
              ],
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('异色噪点抑制（干净天空/肤色）',
                  style: TextStyle(fontWeight: FontWeight.w500, fontSize: 14)),
              value: _options.antiSpeckle,
              onChanged: (v) =>
                  _updateOptions(_options.copyWith(antiSpeckle: v)),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('黑白墨水模式',
                  style: TextStyle(fontWeight: FontWeight.w500, fontSize: 14)),
              value: _options.grayscale,
              onChanged: (v) => _updateOptions(_options.copyWith(grayscale: v)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSlidersCard() {
    final cs = Theme.of(context).colorScheme;
    return Card(
      elevation: 0,
      color: cs.surfaceContainerHighest.withValues(alpha: 0.55),
      child: ExpansionTile(
        shape: const Border(),
        title: Row(
          children: [
            const Text('画质微调（曝光 / 锐化 / 点扩大）',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
            const Spacer(),
            if (_options.hasManualTweaks)
              TextButton(
                onPressed: () => _updateOptions(
                  _options.copyWith(
                    exposure: 0.0,
                    contrast: 0.0,
                    saturation: 1.0,
                    sharpness: 0.35,
                    warmth: 0.0,
                    dotGain: 0.45,
                    shadows: 0.20,
                    localContrast: 0.25,
                  ),
                ),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
                child: const Text('重置'),
              ),
          ],
        ),
        childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
        children: [
          _sliderRow(
            label: '曝光',
            valueText: '${_options.exposure >= 0 ? '+' : ''}${_options.exposure.toStringAsFixed(2)} EV',
            value: _options.exposure,
            min: -1.0,
            max: 1.0,
            onChanged: (v) => _updateOptions(_options.copyWith(exposure: v), debounce: true),
          ),
          _sliderRow(
            label: '对比度',
            valueText: '${(_options.contrast * 100).round()}%',
            value: _options.contrast,
            min: -0.5,
            max: 0.5,
            onChanged: (v) => _updateOptions(_options.copyWith(contrast: v), debounce: true),
          ),
          _sliderRow(
            label: '饱和度',
            valueText: '${(_options.saturation * 100).round()}%',
            value: _options.saturation,
            min: 0.5,
            max: 1.8,
            onChanged: (v) => _updateOptions(_options.copyWith(saturation: v), debounce: true),
          ),
          _sliderRow(
            label: '局部立体反差 (CLAHE)',
            valueText: '${(_options.localContrast * 100).round()}%',
            value: _options.localContrast,
            min: 0.0,
            max: 1.0,
            onChanged: (v) =>
                _updateOptions(_options.copyWith(localContrast: v), debounce: true),
          ),
          _sliderRow(
            label: '边缘锐化',
            valueText: '${(_options.sharpness * 100).round()}%',
            value: _options.sharpness,
            min: 0.0,
            max: 1.0,
            onChanged: (v) => _updateOptions(_options.copyWith(sharpness: v), debounce: true),
          ),
          _sliderRow(
            label: '色温冷暖',
            valueText: _options.warmth.abs() < 0.03
                ? '标准'
                : (_options.warmth > 0
                    ? '暖 +${(_options.warmth * 100).round()}'
                    : '冷 ${(_options.warmth * 100).round()}'),
            value: _options.warmth,
            min: -1.0,
            max: 1.0,
            onChanged: (v) => _updateOptions(_options.copyWith(warmth: v), debounce: true),
          ),
          _sliderRow(
            label: '阴影提亮',
            valueText: '${(_options.shadows * 100).round()}%',
            value: _options.shadows,
            min: 0.0,
            max: 1.0,
            onChanged: (v) => _updateOptions(_options.copyWith(shadows: v), debounce: true),
          ),
          _sliderRow(
            label: '点扩大补偿',
            valueText: '${(_options.dotGain * 100).round()}%',
            value: _options.dotGain,
            min: 0.0,
            max: 1.0,
            onChanged: (v) => _updateOptions(_options.copyWith(dotGain: v), debounce: true),
          ),
        ],
      ),
    );
  }

  Widget _sliderRow({
    required String label,
    required String valueText,
    required double value,
    required double min,
    required double max,
    required ValueChanged<double> onChanged,
  }) {
    return Column(
      children: [
        Row(
          children: [
            Text(label, style: const TextStyle(fontSize: 13)),
            const Spacer(),
            Text(
              valueText,
              style: TextStyle(
                fontSize: 12,
                fontFamily: 'monospace',
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: 3,
            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
          ),
          child: Slider(
            value: value.clamp(min, max),
            min: min,
            max: max,
            onChanged: onChanged,
          ),
        ),
      ],
    );
  }

  Widget _buildSendSection(InkFrameBleClient ble) {
    final canSend =
        ble.isConnected && _rendered != null && !_isRendering && !ble.isBusy;

    String btnText = '蓝牙极速发送到屏幕';
    if (ble.transferPhase == BleTransferPhase.requestingReady) {
      btnText = '准备接收…';
    } else if (ble.transferPhase == BleTransferPhase.uploading) {
      btnText = '蓝牙传输中…';
    } else if (ble.transferPhase == BleTransferPhase.refreshing) {
      btnText = '墨水屏刷新中…';
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: FilledButton.icon(
                onPressed:
                    canSend
                        ? () {
                            final r = _rendered!;
                            if (r.fastMono) {
                              final ready = ble.status?.fastMono ?? false;
                              // Glass not pure B/W yet -> one normal (fast-PLL) B/W refresh first.
                              return ble.sendPasses(
                                  ready ? r.passes : [r.monoFullPass!],
                                  speed: r.speed.index,
                                  fastMono: ready);
                            }
                            return ble.sendPasses(r.passes,
                                speed: r.speed.index);
                          }
                        : null,
                icon: const Icon(Icons.bolt),
                label: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Text(btnText,
                      style: const TextStyle(
                          fontSize: 15, fontWeight: FontWeight.w600)),
                ),
              ),
            ),
            if (ble.isBusy) ...[
              const SizedBox(width: 8),
              OutlinedButton(
                onPressed: ble.abortTransfer,
                style: OutlinedButton.styleFrom(foregroundColor: Colors.red),
                child: const Padding(
                  padding: EdgeInsets.symmetric(vertical: 12),
                  child: Text('中止'),
                ),
              ),
            ],
          ],
        ),
        if (ble.transferPhase == BleTransferPhase.uploading) ...[
          const SizedBox(height: 10),
          LinearProgressIndicator(value: ble.uploadProgress),
        ] else if (ble.transferPhase == BleTransferPhase.refreshing ||
            ble.transferPhase == BleTransferPhase.requestingReady) ...[
          const SizedBox(height: 10),
          const LinearProgressIndicator(),
        ],
        if (ble.transferDetail.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(
            ble.transferDetail,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 13,
              color: ble.transferPhase == BleTransferPhase.failed
                  ? Colors.red
                  : (ble.transferPhase == BleTransferPhase.done
                      ? Colors.green
                      : Theme.of(context).colorScheme.onSurfaceVariant),
            ),
          ),
        ],
      ],
    );
  }
}

// MARK: - Tab 2: Device Telemetry, Offline Controls & Multi-Wi-Fi Provisioning

class DeviceControlTab extends StatefulWidget {
  const DeviceControlTab({super.key, required this.ble});
  final InkFrameBleClient ble;

  @override
  State<DeviceControlTab> createState() => _DeviceControlTabState();
}

class _DeviceControlTabState extends State<DeviceControlTab> {
  final TextEditingController _ssidCtrl = TextEditingController();
  final TextEditingController _passCtrl = TextEditingController();
  final TextEditingController _otaHostCtrl = TextEditingController(text: 'inkframe.local');
  ReleaseCheckResult? _releases;
  bool _checkingReleases = false;

  @override
  void initState() {
    super.initState();
    _checkReleases();
  }

  @override
  void dispose() {
    _ssidCtrl.dispose();
    _passCtrl.dispose();
    _otaHostCtrl.dispose();
    super.dispose();
  }

  Future<void> _checkReleases() async {
    if (_checkingReleases) return;
    setState(() => _checkingReleases = true);
    final res = await ReleaseService.checkLatestReleases();
    if (!mounted) return;
    setState(() {
      _releases = res;
      _checkingReleases = false;
    });
  }

  Future<void> _openExternalUrl(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
      _toast('无法打开链接：$url');
    }
  }

  String _resolvedOtaHost(InkFrameStatus? st) {
    final typed = _otaHostCtrl.text.trim();
    if (typed.isNotEmpty && typed != 'inkframe.local') return typed;
    if (st != null && st.ip.isNotEmpty) return st.ip;
    return 'inkframe.local';
  }

  Future<Uint8List?> _pickFirmwareBin() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.any,
      withData: true,
    );
    if (result == null || result.files.isEmpty) return null;
    final f = result.files.first;
    Uint8List? bytes = f.bytes;
    if (bytes == null && f.path != null) {
      bytes = await File(f.path!).readAsBytes();
    }
    if (bytes == null || !ReleaseService.isValidFirmwareBytes(bytes)) {
      _toast('请选择有效的 InkFrame 固件 (.ebin / .bin)');
      return null;
    }
    return bytes;
  }

  void _toast(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  @override
  Widget build(BuildContext context) {
    final ble = widget.ble;
    final st = ble.status;

    return Scaffold(
      appBar: AppBar(
        title: const Text('设备管理'),
        actions: [
          if (ble.isConnected)
            IconButton(
              onPressed: ble.refreshStatus,
              icon: const Icon(Icons.refresh),
              tooltip: '刷新状态',
            ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          _sectionTitle('蓝牙连接'),
          Card(
            elevation: 0,
            child: Column(
              children: [
                ListTile(
                  title: const Text('当前状态'),
                  trailing: Text(ble.connDetail),
                ),
                if (ble.rssi != null && ble.isConnected)
                  ListTile(
                    title: const Text('信号强度'),
                    trailing: Text('${ble.rssi} dBm'),
                  ),
                SwitchListTile(
                  title: const Text('打开 App 时自动连接蓝牙'),
                  subtitle: const Text('默认开启，启动后自动搜索并连接 InkFrame-E6'),
                  value: ble.autoConnect,
                  onChanged: ble.setAutoConnect,
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: Row(
                    children: [
                      Expanded(
                        child: ble.isConnected
                            ? OutlinedButton(
                                onPressed: ble.disconnect,
                                child: const Text('断开连接'),
                              )
                            : FilledButton(
                                onPressed: ble.isConnecting ? null : ble.scanAndConnect,
                                child: Text(ble.isConnecting ? ble.connDetail : '扫描并连接 InkFrame-E6'),
                              ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          if (st != null) ...[
            _sectionTitle('硬件状态'),
            Card(
              elevation: 0,
              child: Column(
                children: [
                  _kvTile('固件版本 / 分区',
                      '${st.ver.isEmpty ? st.fw : st.ver}${st.slot.isNotEmpty ? ' · ${st.slot}' : ''}'),
                  _kvTile('电量', '${st.soc}% (${st.vbat} mV · ${st.chg})'),
                  _kvTile('USB 供电', st.vbus ? '已接入' : '电池供电'),
                  _kvTile('RTC 时钟', st.rtc),
                  _kvTile('Wi-Fi', '${st.wifi.toUpperCase()} · ${st.ssid}'),
                  _kvTile('局域网地址', '${st.ip} / inkframe.local'),
                  _kvTile('TF 存储卡', st.tf ? '已挂载 (/sdcard)' : '未插入'),
                  _kvTile('屏幕方向 / MTU', '${st.rot}° · ${st.mtu}B'),
                ],
              ),
            ),
          ],
          _sectionTitle('无线固件升级 (GitHub 在线发布 + 本地 .bin)'),
          _buildFirmwareOtaCard(ble, st),
          _sectionTitle('App 版本与在线更新'),
          _buildAppUpdateCard(),
          _sectionTitle('离线快捷控制'),
          Card(
            elevation: 0,
            child: Column(
              children: [
                ListTile(
                  leading: const Icon(Icons.access_time),
                  title: const Text('离线同步手机时间'),
                  enabled: ble.isConnected,
                  onTap: () async {
                    await ble.syncTime();
                    _toast('已同步当前时间到设备 RTC');
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.cleaning_services_outlined),
                  title: const Text('清屏变白'),
                  enabled: ble.isConnected,
                  onTap: () async {
                    await ble.clearScreen();
                    _toast('已发送清屏指令');
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.qr_code),
                  title: const Text('在屏幕显示二维码'),
                  enabled: ble.isConnected,
                  onTap: () async {
                    await ble.showQR();
                    _toast('已请求显示访问二维码');
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.wifi_tethering),
                  title: const Text('立即开启设备热点 (AP)'),
                  enabled: ble.isConnected,
                  onTap: () async {
                    await ble.enterAPMode();
                    _toast('设备已切换为热点模式');
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.restart_alt, color: Colors.red),
                  title: const Text('重启设备', style: TextStyle(color: Colors.red)),
                  enabled: ble.isConnected,
                  onTap: () async {
                    await ble.reboot();
                    _toast('设备正在重启…');
                  },
                ),
              ],
            ),
          ),
          _sectionTitle('蓝牙多 Wi-Fi 配网（最多 4 组，支持 5G WPA3）'),
          Card(
            elevation: 0,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                children: [
                  TextField(
                    controller: _ssidCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Wi-Fi 名称（如手机个人热点）',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _passCtrl,
                    obscureText: true,
                    decoration: const InputDecoration(
                      labelText: 'Wi-Fi 密码（无密码留空）',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: ble.isConnected
                              ? () async {
                                  final ssid = _ssidCtrl.text.trim();
                                  if (ssid.isEmpty) return;
                                  await ble.addBackupWiFi(ssid, _passCtrl.text);
                                  _toast('已将 "$ssid" 加入备用 Wi-Fi 列表');
                                }
                              : null,
                          child: const Text('加入备用列表'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: FilledButton(
                          onPressed: ble.isConnected
                              ? () async {
                                  final ssid = _ssidCtrl.text.trim();
                                  if (ssid.isEmpty) return;
                                  await ble.configureWiFi(ssid, _passCtrl.text);
                                  _toast('正在连接 "$ssid"，稍后刷新状态查看 IP');
                                }
                              : null,
                          child: const Text('保存并连接'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          _sectionTitle('蓝牙通信日志'),
          Card(
            elevation: 0,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: ble.logs.isEmpty
                  ? const Text('暂无日志', style: TextStyle(color: Colors.grey))
                  : Text(
                      ble.logs.reversed.take(25).join('\n'),
                      style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
                    ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFirmwareOtaCard(InkFrameBleClient ble, InkFrameStatus? st) {
    final fw = _releases?.latestFirmware;
    final hasUpdate = fw != null && ReleaseService.isFirmwareNewer(fw.tag, st?.ver);

    return Card(
      elevation: 0,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        fw != null ? '最新在线固件：${fw.tag}' : '在线固件发布',
                        style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        _checkingReleases
                            ? '正在检查 GitHub Releases…'
                            : (fw != null
                                ? '${fw.publishedAt}${fw.assetSize > 0 ? ' · ${(fw.assetSize / 1024).toStringAsFixed(0)} KB' : ''}${st != null ? (hasUpdate ? ' · 有新版本' : ' · 已是最新') : ''}'
                                : (_releases?.error != null
                                    ? '检查失败：${_releases!.error}'
                                    : '暂无在线发布固件，可使用下方本地 .bin 升级')),
                        style: TextStyle(
                          fontSize: 12,
                          color: hasUpdate
                              ? Colors.green
                              : Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  onPressed: _checkingReleases ? null : _checkReleases,
                  icon: _checkingReleases
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.refresh),
                  tooltip: '检查最新固件',
                ),
              ],
            ),
            if (fw != null && fw.notes.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                fw.notes,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            if (fw != null) ...[
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: ble.isBusy
                          ? null
                          : () => ble.downloadAndFlashRelease(
                                fw,
                                viaWifi: true,
                                host: _resolvedOtaHost(st),
                              ),
                      icon: const Icon(Icons.cloud_download, size: 18),
                      label: const Text('在线 Wi-Fi 升级'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton.tonalIcon(
                      onPressed: (ble.isConnected && !ble.isBusy)
                          ? () => ble.downloadAndFlashRelease(fw, viaWifi: false)
                          : null,
                      icon: const Icon(Icons.bluetooth, size: 18),
                      label: const Text('在线蓝牙升级'),
                    ),
                  ),
                ],
              ),
            ],
            const Divider(height: 22),
            TextField(
              controller: _otaHostCtrl,
              decoration: InputDecoration(
                labelText: 'Wi-Fi 升级地址（默认用设备 IP 或 inkframe.local）',
                hintText: st?.ip.isNotEmpty == true ? st!.ip : 'inkframe.local',
                border: const OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: ble.isBusy
                        ? null
                        : () async {
                            final bin = await _pickFirmwareBin();
                            if (bin == null) return;
                            await ble.sendOtaViaWifi(bin, host: _resolvedOtaHost(st));
                          },
                    icon: const Icon(Icons.folder_open, size: 17),
                    label: const Text('本地 Wi-Fi'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: (ble.isConnected && !ble.isBusy)
                        ? () async {
                            final bin = await _pickFirmwareBin();
                            if (bin == null) return;
                            await ble.sendOtaViaBle(bin);
                          }
                        : null,
                    icon: const Icon(Icons.bluetooth_searching, size: 17),
                    label: const Text('本地蓝牙'),
                  ),
                ),
              ],
            ),
            if (ble.isBusy) ...[
              const SizedBox(height: 10),
              LinearProgressIndicator(
                value: ble.transferPhase == BleTransferPhase.uploading
                    ? ble.uploadProgress
                    : null,
              ),
              const SizedBox(height: 6),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: ble.abortTransfer,
                  style: TextButton.styleFrom(foregroundColor: Colors.red),
                  child: const Text('中止升级'),
                ),
              ),
            ],
            if (ble.transferDetail.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                ble.transferDetail,
                style: TextStyle(
                  fontSize: 12,
                  color: ble.transferPhase == BleTransferPhase.failed
                      ? Colors.red
                      : (ble.transferPhase == BleTransferPhase.done
                          ? Colors.green
                          : Theme.of(context).colorScheme.onSurfaceVariant),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildAppUpdateCard() {
    final app = _releases?.latestApp;
    final hasUpdate = app != null && ReleaseService.isAppNewer(app.tag);

    return Card(
      elevation: 0,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'InkFrame App v$kInkFrameAppVersion',
                        style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        _checkingReleases
                            ? '正在检查新版本…'
                            : (app != null
                                ? (hasUpdate
                                    ? '发现新版 ${app.tag}（${app.publishedAt}）'
                                    : '已是最新版本（线上 ${app.tag}）')
                                : '通过 GitHub Releases 自动分发 Android APK 与 iOS IPA'),
                        style: TextStyle(
                          fontSize: 12,
                          color: hasUpdate
                              ? Colors.green
                              : Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                OutlinedButton(
                  onPressed: _checkingReleases ? null : _checkReleases,
                  child: const Text('检查更新'),
                ),
              ],
            ),
            if (app != null && app.notes.isNotEmpty && hasUpdate) ...[
              const SizedBox(height: 8),
              Text(
                app.notes,
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            if (app != null) ...[
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: hasUpdate
                        ? FilledButton.icon(
                            onPressed: () => _openExternalUrl(
                                Platform.isAndroid ? app.assetUrl : app.htmlUrl),
                            icon: const Icon(Icons.system_update, size: 18),
                            label: Text(Platform.isAndroid
                                ? '下载新版 APK (${app.tag})'
                                : '前往下载新版 IPA (${app.tag})'),
                          )
                        : OutlinedButton.icon(
                            onPressed: () => _openExternalUrl(app.htmlUrl),
                            icon: const Icon(Icons.open_in_new, size: 16),
                            label: const Text('查看 GitHub Release 页面'),
                          ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _sectionTitle(String text) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 14, 4, 6),
        child: Text(
          text,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: Theme.of(context).colorScheme.primary,
          ),
        ),
      );

  Widget _kvTile(String k, String v) => ListTile(
        dense: true,
        title: Text(k),
        trailing: Text(v, style: const TextStyle(fontWeight: FontWeight.w500)),
      );
}


// MARK: - Tab 2: Device Photo Album Manager (Wi-Fi HTTP + BOOT Button Quick-Switch)

class AlbumTab extends StatefulWidget {
  const AlbumTab({super.key, required this.ble});
  final InkFrameBleClient ble;

  @override
  State<AlbumTab> createState() => _AlbumTabState();
}

class _AlbumTabState extends State<AlbumTab> {
  final _hostCtrl = TextEditingController(text: '192.168.5.241');
  AlbumSnapshot? _snap;
  bool _loading = false;
  String? _statusMsg;

  InkFrameAlbumHttp get _api => InkFrameAlbumHttp(_hostCtrl.text.trim());

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  @override
  void dispose() {
    _hostCtrl.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    setState(() {
      _loading = true;
      _statusMsg = null;
    });
    try {
      final snap = await _api.list();
      if (mounted) setState(() => _snap = snap);
    } catch (e) {
      if (mounted) setState(() => _statusMsg = '连接设备失败：$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _addPhoto() async {
    final picker = ImagePicker();
    final x = await picker.pickImage(source: ImageSource.gallery);
    if (x == null) return;
    setState(() {
      _loading = true;
      _statusMsg = '正在渲染照片（6色快速存入，支持按键1秒预览）...';
    });
    try {
      final bytes = await x.readAsBytes();
      final res = await InkFramePipeline.renderAsync(
        bytes,
        const InkFrameRenderOptions(
          colorMode: InkFrameColorMode.otp6,
          preset: InkFrameTonePreset.portrait,
        ),
      );
      await _api.saveAndDisplay(
        name: x.name.split('.').first,
        passes: res.passes,
        speed: 1,
        onProgress: (m) {
          if (mounted) setState(() => _statusMsg = m);
        },
      );
      await _refresh();
    } catch (e) {
      if (mounted) setState(() => _statusMsg = '写入失败：$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _show(AlbumItem it, {bool preview = false}) async {
    setState(() {
      _loading = true;
      _statusMsg = preview ? '正在 1s 黑白预览「${it.name}」...' : '正在全彩刷新「${it.name}」...';
    });
    try {
      await _api.show(it.id, preview: preview);
      await _refresh();
    } catch (e) {
      if (mounted) setState(() => _statusMsg = '切图失败：$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _delete(AlbumItem it) async {
    setState(() => _loading = true);
    try {
      await _api.delete(it.id);
      await _refresh();
    } catch (e) {
      if (mounted) setState(() => _statusMsg = '删除失败：$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final snap = _snap;
    return Scaffold(
      appBar: AppBar(
        title: const Text('设备相册'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: _loading ? null : _refresh,
          ),
          FilledButton.icon(
            onPressed: _loading ? null : _addPhoto,
            icon: const Icon(Icons.add_photo_alternate_outlined, size: 18),
            label: const Text('存入'),
          ),
          const SizedBox(width: 12),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _hostCtrl,
                  decoration: const InputDecoration(
                    labelText: '设备 IP（同一 Wi-Fi）',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton(
                onPressed: _loading ? null : _refresh,
                child: const Text('刷新'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (snap != null)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '已存 ${snap.items.length} 张 · 已用 ${snap.usedKb} KB / ${snap.totalKb} KB',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 6),
                    LinearProgressIndicator(
                      value: snap.totalKb > 0 ? (snap.usedKb / snap.totalKb).clamp(0.0, 1.0) : 0,
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '短按机身 BOOT 键可 1.5s 黑白预览切图，停手 3 秒自动全彩刷新',
                      style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
            ),
          if (_statusMsg != null) ...[
            const SizedBox(height: 8),
            Text(_statusMsg!, style: TextStyle(color: cs.primary, fontSize: 13)),
          ],
          const SizedBox(height: 12),
          if (snap != null && snap.items.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 40),
              child: Center(child: Text('设备相册为空，点右上角「存入」添加照片')),
            ),
          if (snap != null)
            for (final it in snap.items)
              Card(
                child: ListTile(
                  leading: Icon(
                    it.id == snap.activeId ? Icons.check_circle : Icons.image_outlined,
                    color: it.id == snap.activeId ? cs.primary : null,
                  ),
                  title: Text(it.name),
                  subtitle: Text('${it.passes == 1 ? "6色" : "${it.passes} Pass"} · ${it.sizeKb} KB'),
                  trailing: Wrap(
                    spacing: 4,
                    children: [
                      TextButton(
                        onPressed: _loading ? null : () => _show(it, preview: true),
                        child: const Text('1s预览'),
                      ),
                      FilledButton.tonal(
                        onPressed: _loading ? null : () => _show(it, preview: false),
                        child: const Text('显示'),
                      ),
                      IconButton(
                        icon: const Icon(Icons.delete_outline),
                        onPressed: _loading ? null : () => _delete(it),
                      ),
                    ],
                  ),
                ),
              ),
        ],
      ),
    );
  }
}
