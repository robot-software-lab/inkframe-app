import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:url_launcher/url_launcher.dart';
import 'screens/nfc_case_tab.dart';
import 'services/hotspot_bridge.dart';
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
      title: '墨兜',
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
              const NfcCaseTab(),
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
                icon: Icon(Icons.nfc_outlined),
                selectedIcon: Icon(Icons.nfc),
                label: '手机壳',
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

// MARK: - Tab 1: Consumer Photo Display (Pure-W 30-Color Default + Smart BLE/Wi-Fi Auto Transport)

class PhotoTransferTab extends StatefulWidget {
  const PhotoTransferTab({super.key, required this.ble});
  final InkFrameBleClient ble;

  @override
  State<PhotoTransferTab> createState() => _PhotoTransferTabState();
}

class _PhotoTransferTabState extends State<PhotoTransferTab> {
  final ImagePicker _picker = ImagePicker();
  Uint8List? _sourceBytes;
  String _photoName = 'Photo';
  InkFrameRenderedFrame? _rendered;
  bool _rendering = false;
  bool _showOriginal = false;
  bool _coverFit = true;
  int _rotation = 0;
  String? _localError;

  Future<void> _pickPhoto() async {
    final picked = await _picker.pickImage(source: ImageSource.gallery);
    if (picked == null) return;
    final bytes = await picked.readAsBytes();
    widget.ble.resetTransferUi();
    setState(() {
      _sourceBytes = bytes;
      _photoName = picked.name.split('.').first;
      _showOriginal = false;
      _localError = null;
    });
    await _reRender();
  }

  Future<void> _reRender() async {
    final src = _sourceBytes;
    if (src == null) return;
    setState(() => _rendering = true);
    try {
      final res = await InkFramePipeline.renderAsync(
        src,
        InkFrameRenderOptions(
          colorMode: InkFrameColorMode.lut30,
          fitMode: _coverFit ? InkFrameFitMode.cover : InkFrameFitMode.contain,
          rotation: _rotation,
        ),
      );
      if (mounted) {
        setState(() {
          _rendered = res;
          _rendering = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _rendering = false;
          _localError = '照片处理失败，请重试';
        });
      }
    }
  }

  Future<void> _sendNow() async {
    final r = _rendered;
    if (r == null) return;
    final ble = widget.ble;
    if (!ble.isBound) {
      await showBindDeviceSheet(context, ble);
      return;
    }
    if (!ble.isConnected) {
      setState(() => _localError = '相框未连接，请先点击右上角连接相框');
      return;
    }
    setState(() => _localError = null);
    await ble.sendPasses(r.passes, speed: 1, photoName: _photoName);
  }

  @override
  Widget build(BuildContext context) {
    final ble = widget.ble;
    final cs = Theme.of(context).colorScheme;
    final busy = _rendering || ble.isBusy;

    return Scaffold(
      appBar: AppBar(
        title: const Text('墨兜', style: TextStyle(fontWeight: FontWeight.w600)),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: ActionChip(
              avatar: Icon(
                ble.isBound ? Icons.circle : Icons.add_link,
                size: ble.isBound ? 10 : 16,
                color: ble.isConnected
                    ? Colors.greenAccent
                    : (ble.isBound ? cs.outline : cs.primary),
              ),
              label: Text(
                ble.isConnected
                    ? '${ble.deviceName} · ${ble.status?.soc ?? 0}%'
                    : (!ble.isBound
                        ? '绑定相框'
                        : (ble.isConnecting ? '连接中…' : '重连相框')),
                style: const TextStyle(fontSize: 12),
              ),
              onPressed: !ble.isBound
                  ? () => showBindDeviceSheet(context, ble)
                  : (ble.isConnected
                      ? () => ble.disconnect()
                      : () => ble.scanAndConnect()),
            ),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
        children: [
          // Realistic white E-Ink photo frame preview
          Center(
            child: GestureDetector(
              onTap: _rendered != null
                  ? () => setState(() => _showOriginal = !_showOriginal)
                  : _pickPhoto,
              child: Container(
                constraints: const BoxConstraints(maxWidth: 320, maxHeight: 440),
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: const Color(0xFFF3F2EE),
                  borderRadius: BorderRadius.circular(22),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.35),
                      blurRadius: 22,
                      offset: const Offset(0, 10),
                    ),
                  ],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: AspectRatio(
                    aspectRatio: 2 / 3,
                    child: _sourceBytes == null
                        ? Container(
                            color: const Color(0xFFE5E4DF),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(Icons.add_photo_alternate_outlined,
                                    size: 48, color: Colors.grey.shade600),
                                const SizedBox(height: 10),
                                Text('点击选择照片',
                                    style: TextStyle(
                                        color: Colors.grey.shade700,
                                        fontWeight: FontWeight.w500)),
                              ],
                            ),
                          )
                        : Stack(
                            fit: StackFit.expand,
                            children: [
                              if (_showOriginal || _rendered == null)
                                Image.memory(_sourceBytes!, fit: BoxFit.contain)
                              else
                                Image.memory(_rendered!.previewPng, fit: BoxFit.contain),
                              if (_rendering)
                                Container(
                                  color: Colors.black38,
                                  child: const Center(child: CircularProgressIndicator()),
                                ),
                              if (_rendered != null)
                                Positioned(
                                  right: 8,
                                  bottom: 8,
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                    decoration: BoxDecoration(
                                      color: Colors.black54,
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                    child: Text(
                                      _showOriginal ? '原图' : '墨水屏效果 (轻触对比)',
                                      style: const TextStyle(color: Colors.white, fontSize: 11),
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
          const SizedBox(height: 18),

          // Minimal 3-button photo toolbar
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              FilledButton.tonalIcon(
                onPressed: busy ? null : _pickPhoto,
                icon: const Icon(Icons.photo_library_outlined, size: 18),
                label: const Text('选图'),
              ),
              const SizedBox(width: 10),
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
              const SizedBox(width: 10),
              OutlinedButton.icon(
                onPressed: (_sourceBytes == null || busy)
                    ? null
                    : () {
                        setState(() => _coverFit = !_coverFit);
                        _reRender();
                      },
                icon: Icon(_coverFit ? Icons.crop : Icons.fit_screen, size: 18),
                label: Text(_coverFit ? '无白边裁切' : '完整留白'),
              ),
            ],
          ),
          const SizedBox(height: 18),

          // Friendly unified transfer status card (single source of truth from BLE state)
          if (ble.isBusy) ...[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              decoration: BoxDecoration(
                color: cs.primaryContainer.withValues(alpha: 0.45),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Column(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: ble.uploadProgress > 0 ? ble.uploadProgress.clamp(0.0, 1.0) : null,
                      minHeight: 6,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    ble.transferDetail.isNotEmpty ? ble.transferDetail : '正在发送到相框…',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: cs.onSurface),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
          ] else if (ble.transferPhase == BleTransferPhase.done && ble.transferDetail.isNotEmpty) ...[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: Colors.green.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Icon(Icons.check_circle_rounded, color: Colors.green, size: 18),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      ble.transferDetail,
                      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: Colors.green),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
          ] else if (ble.transferPhase == BleTransferPhase.failed && ble.transferDetail.isNotEmpty) ...[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: cs.errorContainer.withValues(alpha: 0.55),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.error_outline_rounded, color: cs.error, size: 18),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      ble.transferDetail,
                      style: TextStyle(fontSize: 13, color: cs.error),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
          ] else if (_localError != null) ...[
            Text(_localError!,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: cs.error)),
            const SizedBox(height: 12),
          ],

          // Single clean consumer CTA (auto-caches up to 20 recent photos on device)
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: (_rendered != null && !busy) ? _sendNow : null,
              icon: const Icon(Icons.send_rounded, size: 20),
              label: const Padding(
                padding: EdgeInsets.symmetric(vertical: 15),
                child: Text('发送到相框',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            '每次发送会自动缓存在相框中（保留最近 20 张）',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
          ),
        ],
      ),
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

  /// Automatically resolve the device Wi-Fi OTA host without requiring user IP input:
  /// 1) Existing LAN IP / SoftAP / mDNS if already reachable;
  /// 2) Otherwise enable SoftAP via BLE and pop the system hotspot join confirmation.
  Future<String?> _prepareWifiOtaHost(InkFrameStatus? st) async {
    final candidates = <String>[
      if (st != null && st.ip.isNotEmpty) st.ip,
      '192.168.4.1',
      'inkframe.local',
    ];
    for (final h in candidates) {
      if (await InkFrameAlbumHttp(h).isReachable()) {
        return h;
      }
    }
    final ble = widget.ble;
    if (!ble.isConnected) {
      _toast('请先连接相框蓝牙，再发起高速 Wi-Fi 升级');
      return null;
    }
    try {
      await ble.enterAPMode().timeout(const Duration(seconds: 4));
    } catch (_) {}
    if (!mounted) return null;
    final res = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => const _ApAutoConnectDialog(
        reason: '高速 Wi-Fi 升级固件需要临时连接设备热点',
        allowBleFallback: false,
      ),
    );
    if (res != 'wifi') {
      ble.disableWiFi();
      return null;
    }
    return '192.168.4.1';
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
          _sectionTitle('相框绑定与连接'),
          Card(
            elevation: 0,
            child: Column(
              children: [
                ListTile(
                  title: const Text('已绑定相框'),
                  trailing: Text(
                    ble.isBound ? (ble.boundName ?? 'InkFrame') : '未绑定',
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: ble.isBound ? Theme.of(context).colorScheme.primary : null,
                    ),
                  ),
                ),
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
                  title: const Text('打开 App 时自动连接'),
                  subtitle: const Text('仅自动连接已绑定的相框，未绑定时不主动连接'),
                  value: ble.autoConnect,
                  onChanged: ble.setAutoConnect,
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: Row(
                    children: [
                      if (!ble.isBound)
                        Expanded(
                          child: FilledButton.icon(
                            onPressed: () => showBindDeviceSheet(context, ble),
                            icon: const Icon(Icons.add_link, size: 18),
                            label: const Text('搜索并绑定附近相框'),
                          ),
                        )
                      else ...[
                        Expanded(
                          child: ble.isConnected
                              ? OutlinedButton(
                                  onPressed: ble.disconnect,
                                  child: const Text('断开连接'),
                                )
                              : FilledButton(
                                  onPressed: ble.isConnecting ? null : ble.scanAndConnect,
                                  child: Text(ble.isConnecting ? '连接中…' : '连接相框'),
                                ),
                        ),
                        const SizedBox(width: 10),
                        OutlinedButton(
                          onPressed: () async {
                            final ok = await showDialog<bool>(
                              context: context,
                              builder: (ctx) => AlertDialog(
                                title: const Text('解除绑定'),
                                content: Text('确定要解除与「${ble.boundName ?? "InkFrame"}」的绑定吗？解除后下次需要按相框按键重新确认绑定。'),
                                actions: [
                                  TextButton(
                                    onPressed: () => Navigator.pop(ctx, false),
                                    child: const Text('取消'),
                                  ),
                                  FilledButton(
                                    onPressed: () => Navigator.pop(ctx, true),
                                    child: const Text('解除绑定'),
                                  ),
                                ],
                              ),
                            );
                            if (ok == true) {
                              await ble.unbindDevice();
                              _toast('已解除绑定');
                            }
                          },
                          style: OutlinedButton.styleFrom(foregroundColor: Colors.red),
                          child: const Text('解绑'),
                        ),
                      ],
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
                          : () async {
                              final host = await _prepareWifiOtaHost(st);
                              if (host == null || !mounted) return;
                              await ble.downloadAndFlashRelease(
                                fw,
                                viaWifi: true,
                                host: host,
                              );
                            },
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
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: ble.isBusy
                        ? null
                        : () async {
                            final bin = await _pickFirmwareBin();
                            if (bin == null) return;
                            final host = await _prepareWifiOtaHost(st);
                            if (host == null || !mounted) return;
                            await ble.sendOtaViaWifi(bin, host: host);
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
                        '墨兜 v$kInkFrameAppVersion',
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


// MARK: - Tab 2: Device Photo Album Manager (Batch Upload + Auto Wi-Fi/BLE + BOOT Quick-Switch)

class AlbumTab extends StatefulWidget {
  const AlbumTab({super.key, required this.ble});
  final InkFrameBleClient ble;

  @override
  State<AlbumTab> createState() => _AlbumTabState();
}

class _AlbumTabState extends State<AlbumTab> {
  AlbumSnapshot? _snap;
  bool _loading = false;
  double? _batchProgress;
  String? _statusMsg;
  bool _statusOk = false;
  bool _wasBleReady = false;
  BleTransferPhase _lastPhase = BleTransferPhase.idle;

  InkFrameAlbumHttp get _api => InkFrameAlbumHttp('192.168.4.1');

  Future<String> _ensureApReadyChannel(String reason, {bool allowBleFallback = false}) async {
    if (await _api.isReachable()) return 'wifi';
    final ble = widget.ble;
    if (!ble.isConnected) {
      if (mounted) {
        setState(() {
          _statusOk = false;
          _statusMsg = '请先连接相框后再管理相册';
        });
      }
      return 'cancel';
    }
    if (mounted) {
      setState(() {
        _statusOk = false;
        _statusMsg = '正在准备 Wi-Fi 高速通道…';
      });
    }
    try {
      await ble.enterAPMode().timeout(const Duration(seconds: 4));
    } catch (_) {}
    if (!mounted) return 'cancel';
    final res = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => _ApAutoConnectDialog(reason: reason, allowBleFallback: allowBleFallback),
    );
    if (res != 'wifi') {
      ble.disableWiFi();
      return (res == 'ble' && allowBleFallback) ? 'ble' : 'cancel';
    }
    return 'wifi';
  }

  Future<bool> _ensureApReady(String reason) async =>
      (await _ensureApReadyChannel(reason)) == 'wifi';

  bool get _useBleAlbum => widget.ble.isConnected && widget.ble.status?.bleAlbum == true;

  void _onBleChanged() {
    if (!mounted) return;
    final readyNow = _useBleAlbum;
    final phase = widget.ble.transferPhase;
    if (readyNow != _wasBleReady) {
      setState(() {});
    }
    // Auto-refresh album list when BLE connects or right after a photo auto-caches on Tab 1
    if (readyNow && !_loading && !widget.ble.isBusy) {
      if (!_wasBleReady || (_lastPhase != BleTransferPhase.done && phase == BleTransferPhase.done)) {
        Future<void>.delayed(const Duration(milliseconds: 250), () {
          if (mounted && _useBleAlbum && !_loading && !widget.ble.isBusy) {
            _refresh(silent: true);
          }
        });
      }
    }
    _wasBleReady = readyNow;
    _lastPhase = phase;
  }

  @override
  void initState() {
    super.initState();
    _wasBleReady = _useBleAlbum;
    _lastPhase = widget.ble.transferPhase;
    widget.ble.addListener(_onBleChanged);
    if (_useBleAlbum) {
      Future<void>.microtask(() => _refresh(silent: true));
    }
  }

  @override
  void dispose() {
    widget.ble.removeListener(_onBleChanged);
    super.dispose();
  }

  Future<void> _refresh({bool silent = false}) async {
    if (_useBleAlbum) {
      setState(() {
        _loading = true;
        _batchProgress = null;
        if (!silent) {
          _statusMsg = null;
          _statusOk = false;
        }
      });
      try {
        final snap = await widget.ble.albumListBle();
        if (mounted) setState(() => _snap = snap);
      } catch (e) {
        if (mounted && !silent) {
          setState(() {
            _statusOk = false;
            _statusMsg = '读取相册未成功，请点击右上角重试';
          });
        }
      } finally {
        if (mounted) setState(() => _loading = false);
      }
      return;
    }
    if (!await _ensureApReady('读取设备相册需要临时连接设备热点')) return;
    setState(() {
      _loading = true;
      _batchProgress = null;
      _statusMsg = null;
      _statusOk = false;
    });
    try {
      final snap = await _api.list();
      if (mounted) setState(() => _snap = snap);
    } catch (_) {
      if (mounted) {
        setState(() {
          _statusOk = false;
          _statusMsg = '未能连接到相框，请确认连接后重试';
        });
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _batchAddPhotos() async {
    if (!widget.ble.isBound) {
      final ok = await showBindDeviceSheet(context, widget.ble);
      if (ok != true || !mounted) return;
    }
    if (!widget.ble.isConnected) {
      setState(() {
        _statusOk = false;
        _statusMsg = '相框未连接，请先在「传图」页点击右上角重连相框';
      });
      return;
    }
    final picker = ImagePicker();
    final picked = await picker.pickMultiImage();
    if (picked.isEmpty) return;

    // 5s threshold rule: 2+ photos over BLE takes ~15s+ (>5s), so prefer Wi-Fi SoftAP (~1s/photo)
    // with seamless fallback to pure-BLE if user chooses "仅用蓝牙".
    bool useWifi = !_useBleAlbum;
    if (picked.length >= 2 || !_useBleAlbum) {
      final ch = await _ensureApReadyChannel(
        '批量导入 ${picked.length} 张照片预计超过 5 秒，优先启用 Wi-Fi 高速通道',
        allowBleFallback: _useBleAlbum,
      );
      if (ch == 'cancel') return;
      useWifi = (ch == 'wifi');
    }

    if (!useWifi && _useBleAlbum) {
      setState(() {
        _loading = true;
        _statusOk = false;
        _batchProgress = 0.02;
        _statusMsg = '准备导入 ${picked.length} 张照片…';
      });
      try {
        for (var idx = 0; idx < picked.length; idx++) {
          final x = picked[idx];
          if (mounted) {
            setState(() {
              _batchProgress = idx / picked.length;
              _statusMsg = '正在处理第 ${idx + 1} / ${picked.length} 张…';
            });
          }
          final bytes = await x.readAsBytes();
          final res = await InkFramePipeline.renderAsync(
            bytes,
            const InkFrameRenderOptions(
              colorMode: InkFrameColorMode.lut30,
              fitMode: InkFrameFitMode.cover,
            ),
          );
          await widget.ble.albumSaveBle(
            name: x.name.split('.').first,
            passes: res.passes,
            speed: 1,
            onProgress: (_, sub) {
              if (mounted) {
                setState(() {
                  _batchProgress = ((idx + sub) / picked.length).clamp(0.02, 0.99);
                  _statusMsg = '正在导入第 ${idx + 1} / ${picked.length} 张…';
                });
              }
            },
          );
          await Future<void>.delayed(const Duration(milliseconds: 120));
        }
        final snap = await widget.ble.albumListBle();
        if (mounted) {
          setState(() {
            _snap = snap;
            _batchProgress = null;
            _statusOk = true;
            _statusMsg = '已导入 ${picked.length} 张照片，短按相框按键即可随时翻看';
          });
        }
      } catch (e) {
        if (mounted) {
          setState(() {
            _batchProgress = null;
            _statusOk = false;
            _statusMsg = '导入中途中断，请保持手机靠近相框后重试';
          });
        }
      } finally {
        if (mounted) setState(() => _loading = false);
      }
      return;
    }

    setState(() {
      _loading = true;
      _statusOk = false;
      _batchProgress = 0.02;
      _statusMsg = '正在通过 Wi-Fi 高速导入 ${picked.length} 张照片…';
    });
    try {
      for (var idx = 0; idx < picked.length; idx++) {
        final x = picked[idx];
        if (mounted) {
          setState(() {
            _batchProgress = idx / picked.length;
            _statusMsg = '正在高速导入第 ${idx + 1} / ${picked.length} 张…';
          });
        }
        final bytes = await x.readAsBytes();
        final res = await InkFramePipeline.renderAsync(
          bytes,
          const InkFrameRenderOptions(
            colorMode: InkFrameColorMode.lut30,
            fitMode: InkFrameFitMode.cover,
          ),
        );
        await _api.saveSilent(
          name: x.name.split('.').first,
          passes: res.passes,
          speed: 1,
          onProgress: (m) {
            if (mounted) setState(() => _statusMsg = '第 ${idx + 1}/${picked.length} 张：$m');
          },
        );
      }
      await _api.turnOffWifi();
      if (widget.ble.isConnected) widget.ble.disableWiFi();
      await HotspotBridge.leaveHotspot('InkFrame-E6');
      final snap = _useBleAlbum ? await widget.ble.albumListBle() : await _api.list();
      if (mounted) {
        setState(() {
          _snap = snap;
          _batchProgress = null;
          _statusOk = true;
          _statusMsg = '已高速导入 ${picked.length} 张照片，短按相框按键即可随时翻看';
        });
      }
    } catch (e) {
      await HotspotBridge.leaveHotspot('InkFrame-E6');
      if (widget.ble.isConnected) widget.ble.disableWiFi();
      if (mounted) {
        setState(() {
          _batchProgress = null;
          _statusOk = false;
          _statusMsg = 'Wi-Fi 导入中断，请重试或选择仅用蓝牙';
        });
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _show(AlbumItem it, {bool preview = false}) async {
    setState(() {
      _loading = true;
      _batchProgress = null;
      _statusOk = false;
      _statusMsg = preview ? '正在快速预览「${it.name}」…' : '正在切换到「${it.name}」，请稍候…';
    });
    try {
      if (_useBleAlbum) {
        await widget.ble.albumShowBle(it.id, preview: preview);
      } else {
        await _api.show(it.id, preview: preview);
      }
      if (mounted) {
        setState(() {
          _statusOk = true;
          _statusMsg = preview ? '已显示快速预览' : '已切换到「${it.name}」';
        });
      }
      await _refresh(silent: true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _statusOk = false;
          _statusMsg = '切换未成功，请重试';
        });
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _delete(AlbumItem it) async {
    setState(() {
      _loading = true;
      _batchProgress = null;
    });
    try {
      if (_useBleAlbum) {
        await widget.ble.albumDeleteBle(it.id);
      } else {
        await _api.delete(it.id);
      }
      await _refresh(silent: true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _statusOk = false;
          _statusMsg = '删除未成功，请重试';
        });
      }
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
        title: const Text('相框相册', style: TextStyle(fontWeight: FontWeight.w600)),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: _loading ? null : () => _refresh(),
          ),
          FilledButton.icon(
            onPressed: _loading ? null : _batchAddPhotos,
            icon: const Icon(Icons.add_photo_alternate_outlined, size: 18),
            label: const Text('批量导入'),
          ),
          const SizedBox(width: 12),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (snap != null)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          '最近缓存 ${snap.items.length} / ${snap.maxSlots} 张',
                          style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
                        ),
                        Text(
                          '${snap.storage == 'sd' ? 'SD 卡' : '机身'} · ${AlbumSnapshot.formatKb(snap.totalKb)}',
                          style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(
                        value: snap.maxSlots > 0
                            ? (snap.items.length / snap.maxSlots).clamp(0.0, 1.0)
                            : 0,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '每次发送照片自动缓存，超出 ${snap.maxSlots} 张自动替换最早的照片；短按机身按键可随时翻看',
                      style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
            ),
          if (_statusMsg != null) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: _statusOk
                    ? Colors.green.withValues(alpha: 0.14)
                    : cs.primaryContainer.withValues(alpha: 0.45),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Column(
                children: [
                  if (_loading) ...[
                    ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(value: _batchProgress, minHeight: 6),
                    ),
                    const SizedBox(height: 8),
                  ],
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      if (_statusOk && !_loading) ...[
                        const Icon(Icons.check_circle_rounded, color: Colors.green, size: 18),
                        const SizedBox(width: 6),
                      ],
                      Flexible(
                        child: Text(
                          _statusMsg!,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: _statusOk ? Colors.green : cs.onSurface,
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 12),
          if (snap == null && !_loading)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 48),
              child: Center(
                child: Column(
                  children: [
                    Text(
                      widget.ble.isConnected ? '正在同步相框相册…' : '连接相框后即可查看最近缓存的照片',
                      style: TextStyle(color: cs.onSurfaceVariant),
                    ),
                    const SizedBox(height: 12),
                    if (widget.ble.isConnected)
                      FilledButton.tonal(
                        onPressed: () => _refresh(),
                        child: const Text('刷新相册'),
                      ),
                  ],
                ),
              ),
            ),
          if (snap != null && snap.items.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 48),
              child: Center(child: Text('暂无缓存照片，去「传图」发送或点右上角「批量导入」')),
            ),
          if (snap != null)
            for (final it in snap.items)
              Card(
                margin: const EdgeInsets.only(bottom: 10),
                child: ListTile(
                  leading: Icon(
                    it.id == snap.activeId ? Icons.check_circle : Icons.image_outlined,
                    color: it.id == snap.activeId ? cs.primary : null,
                  ),
                  title: Text(it.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Text('${it.sizeKb} KB'),
                  trailing: Wrap(
                    spacing: 4,
                    children: [
                      TextButton(
                        onPressed: _loading ? null : () => _show(it, preview: true),
                        child: const Text('预览'),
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


// Auto-connecting dialog for DJI / Insta360 style on-demand SoftAP Wi-Fi transfer:
// 1) Immediately invokes native OS hotspot confirmation popup (Android WifiNetworkSpecifier / iOS NEHotspotConfiguration)
// 2) On free Apple ID sideload (no HotspotConfiguration entitlement), automatically shows manual Wi-Fi card + Settings shortcut
// 3) Polls 192.168.4.1 every 1s and auto-proceeds the instant connection succeeds
class _ApAutoConnectDialog extends StatefulWidget {
  const _ApAutoConnectDialog({
    required this.reason,
    required this.allowBleFallback,
  });

  final String reason;
  final bool allowBleFallback;

  @override
  State<_ApAutoConnectDialog> createState() => _ApAutoConnectDialogState();
}

class _ApAutoConnectDialogState extends State<_ApAutoConnectDialog> {
  static const String _apSsid = 'InkFrame-E6';
  bool _disposed = false;
  bool _nativePending = true;
  bool _needsManual = false;
  String _hint = '正在拉起系统热点确认弹窗…';

  @override
  void initState() {
    super.initState();
    _startFlow();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  Future<void> _startFlow() async {
    // Give ESP32 SoftAP ~800ms to start beaconing before triggering OS join popup
    await Future<void>.delayed(const Duration(milliseconds: 800));
    if (_disposed || !mounted) return;

    // Start background reachability polling in parallel
    _poll();

    final res = await HotspotBridge.joinHotspot(_apSsid);
    if (_disposed || !mounted) return;

    if (res.status == HotspotJoinStatus.connected) {
      setState(() {
        _nativePending = false;
        _hint = '已连接 $_apSsid，正在握手…';
      });
    } else if (res.status == HotspotJoinStatus.cancelled) {
      Navigator.pop(context, 'cancel');
    } else {
      // Free Apple ID sideload (unsupported) or older OS: show guided Settings fallback
      setState(() {
        _nativePending = false;
        _needsManual = true;
        _hint = '请点下方「去设置连接」选择 $_apSsid，切回 App 自动开始传输';
      });
    }
  }

  Future<void> _poll() async {
    final http = InkFrameAlbumHttp('192.168.4.1');
    int tries = 0;
    while (!_disposed && mounted) {
      if (await http.isReachable()) {
        if (mounted && !_disposed) Navigator.pop(context, 'wifi');
        return;
      }
      tries++;
      if (tries >= 5 && mounted && !_disposed && !_nativePending) {
        final err = http.lastProbeError;
        setState(() {
          _needsManual = true;
          _hint = err.isNotEmpty
              ? '握手未通（$err）。请确认 iOS「设置 → 墨兜 → 本地网络」已开启'
              : '握手超时，请确认已连上 $_apSsid 且开启了本地网络权限';
        });
      }
      await Future<void>.delayed(const Duration(milliseconds: 900));
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(_needsManual ? '请连接设备热点 Wi-Fi' : '正在连接设备热点'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(widget.reason, style: const TextStyle(fontSize: 13)),
          const SizedBox(height: 12),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(10),
            ),
            child: const Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('热点名称：$_apSsid',
                    style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
                SizedBox(height: 4),
                Text('密码：无密码（直接点击连接）', style: TextStyle(fontSize: 13)),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
              const SizedBox(width: 10),
              Expanded(
                child: Text(_hint, style: const TextStyle(fontSize: 12)),
              ),
            ],
          ),
        ],
      ),
      actions: [
        if (_needsManual && !_nativePending)
          FilledButton.tonal(
            onPressed: () => HotspotBridge.openWifiSettings(),
            child: const Text('去设置连接'),
          ),
        if (widget.allowBleFallback)
          TextButton(
            onPressed: () => Navigator.pop(context, 'ble'),
            child: const Text('改用蓝牙传'),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context, 'cancel'),
          child: const Text('取消'),
        ),
      ],
    );
  }
}

/// Interactive consumer pairing sheet:
/// 1) Scans nearby unconnected InkFrame devices (never auto-connects)
/// 2) User picks a frame -> prompts "请在相框上按一下按键确认绑定" with 30s countdown
/// 3) Persists binding on physical button confirmation so future launches auto-connect directly
Future<bool?> showBindDeviceSheet(BuildContext context, InkFrameBleClient ble) {
  return showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    isDismissible: false,
    enableDrag: false,
    showDragHandle: true,
    builder: (ctx) => _BindDeviceSheet(ble: ble),
  );
}

class _BindDeviceSheet extends StatefulWidget {
  const _BindDeviceSheet({required this.ble});
  final InkFrameBleClient ble;

  @override
  State<_BindDeviceSheet> createState() => _BindDeviceSheetState();
}

enum _BindStep { scanning, connecting, waitButton, success }

class _BindDeviceSheetState extends State<_BindDeviceSheet> {
  _BindStep _step = _BindStep.scanning;
  List<NearbyFrame> _devices = const [];
  String? _selectedName;
  String? _errorMsg;
  int _countdown = 30;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _startScan();
  }

  @override
  void dispose() {
    _timer?.cancel();
    widget.ble.stopDiscoverNearby();
    super.dispose();
  }

  Future<void> _startScan() async {
    setState(() {
      _step = _BindStep.scanning;
      _devices = const [];
      _errorMsg = null;
    });
    await widget.ble.startDiscoverNearby((list) {
      if (mounted && _step == _BindStep.scanning) {
        setState(() => _devices = list);
      }
    });
  }

  Future<void> _selectAndBind(NearbyFrame target) async {
    setState(() {
      _step = _BindStep.connecting;
      _selectedName = target.name;
      _errorMsg = null;
    });

    final ok = await widget.ble.bindNearbyDevice(
      target,
      onWaitButton: (timeoutSec) {
        if (!mounted) return;
        _timer?.cancel();
        setState(() {
          _step = _BindStep.waitButton;
          _countdown = timeoutSec;
        });
        _timer = Timer.periodic(const Duration(seconds: 1), (t) {
          if (!mounted) {
            t.cancel();
            return;
          }
          if (_countdown > 1) {
            setState(() => _countdown--);
          } else {
            t.cancel();
          }
        });
      },
      onError: (msg) {
        if (!mounted) return;
        _timer?.cancel();
        setState(() {
          _step = _BindStep.scanning;
          _errorMsg = msg;
        });
        _startScan();
      },
    );

    if (ok && mounted) {
      _timer?.cancel();
      setState(() => _step = _BindStep.success);
      await Future<void>.delayed(const Duration(milliseconds: 1100));
      if (mounted) Navigator.pop(context, true);
    }
  }

  Future<void> _cancel() async {
    _timer?.cancel();
    if (_step == _BindStep.waitButton || _step == _BindStep.connecting) {
      await widget.ble.cancelPendingBind();
    } else {
      await widget.ble.stopDiscoverNearby();
    }
    if (mounted) Navigator.pop(context, false);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  switch (_step) {
                    _BindStep.scanning => '发现附近的相框',
                    _BindStep.connecting => '正在连接相框…',
                    _BindStep.waitButton => '请在相框上确认绑定',
                    _BindStep.success => '绑定成功',
                  },
                  style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
                ),
                if (_step != _BindStep.success)
                  TextButton(onPressed: _cancel, child: const Text('取消')),
              ],
            ),
            const SizedBox(height: 8),
            if (_errorMsg != null) ...[
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: cs.errorContainer.withValues(alpha: 0.5),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(_errorMsg!, style: TextStyle(color: cs.error, fontSize: 13)),
              ),
              const SizedBox(height: 10),
            ],
            if (_step == _BindStep.scanning) ...[
              Text(
                '正在搜索附近未连接的 InkFrame 相框，点击下方设备开始绑定：',
                style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant),
              ),
              const SizedBox(height: 12),
              if (_devices.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 28),
                  child: Column(
                    children: [
                      const CircularProgressIndicator(strokeWidth: 2.5),
                      const SizedBox(height: 14),
                      Text('正在搜索附近的相框…', style: TextStyle(color: cs.onSurfaceVariant)),
                    ],
                  ),
                )
              else
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 260),
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: _devices.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 8),
                    itemBuilder: (_, i) {
                      final d = _devices[i];
                      return Card(
                        margin: EdgeInsets.zero,
                        child: ListTile(
                          leading: Icon(Icons.photo_size_select_actual_outlined, color: cs.primary),
                          title: Text(d.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                          subtitle: Text('信号 ${d.rssi} dBm'),
                          trailing: FilledButton.tonal(
                            onPressed: () => _selectAndBind(d),
                            child: const Text('绑定'),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: _startScan,
                icon: const Icon(Icons.refresh, size: 18),
                label: const Text('重新搜索'),
              ),
            ] else if (_step == _BindStep.connecting) ...[
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 32),
                child: Column(
                  children: [
                    const CircularProgressIndicator(),
                    const SizedBox(height: 16),
                    Text('正在连接 ${_selectedName ?? "相框"}…'),
                  ],
                ),
              ),
            ] else if (_step == _BindStep.waitButton) ...[
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 20),
                child: Column(
                  children: [
                    Container(
                      width: 76,
                      height: 76,
                      decoration: BoxDecoration(
                        color: cs.primaryContainer,
                        shape: BoxShape.circle,
                      ),
                      child: Icon(Icons.touch_app_rounded, size: 40, color: cs.primary),
                    ),
                    const SizedBox(height: 16),
                    const Text(
                      '请短按一下相框上的任意按键',
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '确认绑定「${_selectedName ?? "InkFrame"}」后，以后打开 App 将自动直连（剩余 ${_countdown}s）',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
            ] else ...[
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 28),
                child: Column(
                  children: [
                    const Icon(Icons.check_circle_rounded, color: Colors.green, size: 56),
                    const SizedBox(height: 12),
                    Text(
                      '已绑定 ${_selectedName ?? "InkFrame"}',
                      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '以后打开 App 会自动连接，无需再次按键确认',
                      style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
