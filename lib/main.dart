import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:url_launcher/url_launcher.dart';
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
  bool _coverFit = false;
  int _rotation = 0;
  bool _wifiSending = false;
  String? _statusMsg;

  Future<void> _pickPhoto() async {
    final picked = await _picker.pickImage(source: ImageSource.gallery);
    if (picked == null) return;
    final bytes = await picked.readAsBytes();
    setState(() {
      _sourceBytes = bytes;
      _photoName = picked.name.split('.').first;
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
          _statusMsg = '渲染失败：$e';
        });
      }
    }
  }

  Future<void> _sendNow({bool saveToAlbum = false}) async {
    final r = _rendered;
    if (r == null) return;
    final ble = widget.ble;

    // Default single-photo display uses direct Bluetooth 5.0 (zero hotspot switching, Wi-Fi stays OFF)
    if (!saveToAlbum) {
      if (!ble.isConnected) {
        if (mounted) setState(() => _statusMsg = '请先点右上角连接设备蓝牙');
        return;
      }
      if (mounted) {
        setState(() => _statusMsg = '蓝牙传输中...');
      }
      ble.sendPasses(r.passes, speed: 1);
      return;
    }

    // Saving to device SD album:
    // On fw-v0.10.7+ (bleAlbum == true), save 100% over Bluetooth (zero Wi-Fi switching!), then display.
    if (ble.isConnected && ble.status?.bleAlbum == true) {
      setState(() {
        _wifiSending = true;
        _statusMsg = '正在通过蓝牙存入设备 SD 卡相册...';
      });
      try {
        final newId = await ble.albumSaveBle(
          name: _photoName,
          passes: r.passes,
          speed: 1,
          onProgress: (m) {
            if (mounted) setState(() => _statusMsg = m);
          },
        );
        if (mounted) setState(() => _statusMsg = '已存入 SD 卡相册，正在刷新上屏...');
        await ble.albumShowBle(newId, preview: false);
        if (mounted) setState(() => _statusMsg = '已存入设备相册并完成刷新');
      } catch (e) {
        if (mounted) setState(() => _statusMsg = '蓝牙存入相册失败：$e');
      } finally {
        if (mounted) setState(() => _wifiSending = false);
      }
      return;
    }

    // Legacy firmware (< fw-v0.10.7) fallback: wake device SoftAP via BLE.
    final http = InkFrameAlbumHttp('192.168.4.1');
    if (!await http.isReachable()) {
      if (!ble.isConnected) {
        if (mounted) setState(() => _statusMsg = '请先点右上角连接设备蓝牙');
        return;
      }
      if (mounted) setState(() => _statusMsg = '正在通过蓝牙唤醒设备 Wi-Fi 热点...');
      await ble.enterAPMode();
      if (!mounted) return;
      final res = await showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => const _ApAutoConnectDialog(
          reason: '存入设备相册需要临时连接设备高速热点',
          allowBleFallback: false,
        ),
      );
      if (res != 'wifi') {
        ble.disableWiFi();
        await HotspotBridge.leaveHotspot('InkFrame-E6');
        if (mounted) setState(() => _statusMsg = '已取消，设备 Wi-Fi 已关闭');
        return;
      }
    }

    setState(() => _wifiSending = true);
    try {
      await http.saveAndDisplay(
        name: _photoName,
        passes: r.passes,
        speed: 1,
        onProgress: (m) {
          if (mounted) setState(() => _statusMsg = m);
        },
      );
      // Auto turn OFF device Wi-Fi & leave temporary hotspot immediately for max battery life
      await http.turnOffWifi();
      if (ble.isConnected) ble.disableWiFi();
      await HotspotBridge.leaveHotspot('InkFrame-E6');
      if (mounted) {
        setState(() => _statusMsg = '已存入设备相册（已自动关闭设备 Wi-Fi 省电）');
      }
    } catch (e) {
      await HotspotBridge.leaveHotspot('InkFrame-E6');
      if (mounted) setState(() => _statusMsg = 'Wi-Fi 传输失败：$e');
    } finally {
      if (mounted) setState(() => _wifiSending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ble = widget.ble;
    final cs = Theme.of(context).colorScheme;
    final busy = _rendering || _wifiSending || ble.isBusy;

    return Scaffold(
      appBar: AppBar(
        title: const Text('InkFrame', style: TextStyle(fontWeight: FontWeight.w600)),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: ActionChip(
              avatar: Icon(
                Icons.circle,
                size: 10,
                color: ble.isConnected ? Colors.greenAccent : cs.outline,
              ),
              label: Text(
                ble.isConnected
                    ? '${ble.deviceName} · ${ble.status?.soc ?? 0}%'
                    : (ble.connPhase == BleConnPhase.scanning ? '搜索中...' : '连接设备'),
                style: const TextStyle(fontSize: 12),
              ),
              onPressed: ble.isConnected
                  ? () => ble.disconnect()
                  : () => ble.scanAndConnect(),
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
                icon: Icon(_coverFit ? Icons.fit_screen : Icons.crop_free, size: 18),
                label: Text(_coverFit ? '铺满' : '留白'),
              ),
            ],
          ),
          const SizedBox(height: 18),

          // Status / BLE progress feedback
          if (ble.isBusy) ...[
            LinearProgressIndicator(value: ble.uploadProgress > 0 ? ble.uploadProgress : null),
            const SizedBox(height: 6),
            Text(ble.transferDetail,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: cs.primary)),
            const SizedBox(height: 12),
          ] else if (_statusMsg != null) ...[
            if (_wifiSending) const LinearProgressIndicator(),
            if (_wifiSending) const SizedBox(height: 6),
            Text(_statusMsg!,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: cs.primary)),
            const SizedBox(height: 12),
          ],

          // Primary consumer actions
          Row(
            children: [
              Expanded(
                flex: 3,
                child: FilledButton.icon(
                  onPressed: (_rendered != null && !busy)
                      ? () => _sendNow(saveToAlbum: false)
                      : null,
                  icon: const Icon(Icons.bolt),
                  label: const Padding(
                    padding: EdgeInsets.symmetric(vertical: 14),
                    child: Text('立刻上屏',
                        style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                flex: 2,
                child: FilledButton.tonalIcon(
                  onPressed: (_rendered != null && !busy)
                      ? () => _sendNow(saveToAlbum: true)
                      : null,
                  icon: const Icon(Icons.collections_bookmark_outlined, size: 18),
                  label: const Padding(
                    padding: EdgeInsets.symmetric(vertical: 14),
                    child: Text('存入相册',
                        style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                  ),
                ),
              ),
            ],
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


// MARK: - Tab 2: Device Photo Album Manager (Batch Upload + Auto Wi-Fi/BLE + BOOT Quick-Switch)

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

  InkFrameAlbumHttp get _api => InkFrameAlbumHttp('192.168.4.1');

  Future<bool> _ensureApReady(String reason) async {
    if (await _api.isReachable()) return true;
    final ble = widget.ble;
    if (!ble.isConnected) {
      if (mounted) setState(() => _statusMsg = '请先在「传图」页连接设备蓝牙，再管理相册');
      return false;
    }
    if (mounted) setState(() => _statusMsg = '正在通过蓝牙唤醒设备热点 InkFrame-E6...');
    await ble.enterAPMode();
    if (!mounted) return false;
    final res = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => _ApAutoConnectDialog(reason: reason, allowBleFallback: false),
    );
    if (res != 'wifi') {
      ble.disableWiFi();
      return false;
    }
    return true;
  }

  bool get _useBleAlbum => widget.ble.isConnected && widget.ble.status?.bleAlbum == true;

  @override
  void initState() {
    super.initState();
    if (_useBleAlbum) {
      Future<void>.microtask(_refresh);
    }
  }

  @override
  void dispose() {
    _hostCtrl.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    if (_useBleAlbum) {
      setState(() {
        _loading = true;
        _statusMsg = null;
      });
      try {
        final snap = await widget.ble.albumListBle();
        if (mounted) setState(() => _snap = snap);
      } catch (e) {
        if (mounted) setState(() => _statusMsg = '蓝牙读取相册失败：$e');
      } finally {
        if (mounted) setState(() => _loading = false);
      }
      return;
    }
    if (!await _ensureApReady('读取设备相册需要临时连接设备热点 Wi-Fi')) return;
    setState(() {
      _loading = true;
      _statusMsg = null;
    });
    try {
      final snap = await _api.list();
      if (mounted) setState(() => _snap = snap);
    } catch (_) {
      if (mounted) setState(() => _statusMsg = '连接设备热点失败，请确认已连上 InkFrame-E6');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _batchAddPhotos() async {
    final picker = ImagePicker();
    final picked = await picker.pickMultiImage();
    if (picked.isEmpty) return;

    if (_useBleAlbum) {
      setState(() {
        _loading = true;
        _statusMsg = '已选 ${picked.length} 张照片，正在通过蓝牙批量存入 SD 卡（全程无需连 Wi-Fi）...';
      });
      try {
        for (var idx = 0; idx < picked.length; idx++) {
          final x = picked[idx];
          if (mounted) {
            setState(() => _statusMsg = '正在处理第 ${idx + 1}/${picked.length} 张...');
          }
          final bytes = await x.readAsBytes();
          final res = await InkFramePipeline.renderAsync(
            bytes,
            const InkFrameRenderOptions(colorMode: InkFrameColorMode.lut30),
          );
          await widget.ble.albumSaveBle(
            name: x.name.split('.').first,
            passes: res.passes,
            speed: 1,
            onProgress: (m) {
              if (mounted) setState(() => _statusMsg = '[${idx + 1}/${picked.length}] $m');
            },
          );
        }
        final snap = await widget.ble.albumListBle();
        if (mounted) {
          setState(() {
            _snap = snap;
            _statusMsg = '全部 ${picked.length} 张已通过蓝牙存入 SD 卡！短按机身 BOOT 键即可切图';
          });
        }
      } catch (e) {
        if (mounted) setState(() => _statusMsg = '蓝牙批量存入中断：$e');
      } finally {
        if (mounted) setState(() => _loading = false);
      }
      return;
    }

    if (!await _ensureApReady('批量存入 ${picked.length} 张照片，自动使用高速 Wi-Fi 传输')) return;

    setState(() {
      _loading = true;
      _statusMsg = '已选 ${picked.length} 张照片，正在通过 Wi-Fi 批量存入...';
    });
    try {
      for (var idx = 0; idx < picked.length; idx++) {
        final x = picked[idx];
        if (mounted) {
          setState(() => _statusMsg = '正在处理第 ${idx + 1}/${picked.length} 张...');
        }
        final bytes = await x.readAsBytes();
        final res = await InkFramePipeline.renderAsync(
          bytes,
          const InkFrameRenderOptions(colorMode: InkFrameColorMode.lut30),
        );
        await _api.saveAndDisplay(
          name: x.name.split('.').first,
          passes: res.passes,
          speed: 1,
          onProgress: (m) {
            if (mounted) setState(() => _statusMsg = '[${idx + 1}/${picked.length}] $m');
          },
        );
      }
      final snap = await _api.list();
      await _api.turnOffWifi();
      if (widget.ble.isConnected) widget.ble.disableWiFi();
      await HotspotBridge.leaveHotspot('InkFrame-E6');
      if (mounted) {
        setState(() {
          _snap = snap;
          _statusMsg = '全部存入完成（已自动关闭设备 Wi-Fi 省电）';
        });
      }
    } catch (e) {
      await HotspotBridge.leaveHotspot('InkFrame-E6');
      if (mounted) setState(() => _statusMsg = '写入中断：$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _show(AlbumItem it, {bool preview = false}) async {
    setState(() {
      _loading = true;
      _statusMsg = preview ? '正在 1.5s 黑白预览「${it.name}」...' : '正在全彩刷新「${it.name}」...';
    });
    try {
      if (_useBleAlbum) {
        await widget.ble.albumShowBle(it.id, preview: preview);
      } else {
        await _api.show(it.id, preview: preview);
      }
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
      if (_useBleAlbum) {
        await widget.ble.albumDeleteBle(it.id);
      } else {
        await _api.delete(it.id);
      }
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
        title: const Text('设备相册', style: TextStyle(fontWeight: FontWeight.w600)),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: _loading ? null : _refresh,
          ),
          FilledButton.icon(
            onPressed: _loading ? null : _batchAddPhotos,
            icon: const Icon(Icons.add_photo_alternate_outlined, size: 18),
            label: const Text('批量存入'),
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
                          '${snap.storage == 'sd' ? 'SD 卡' : '机身存储'} · 已存 ${snap.items.length}/${snap.maxSlots} 张',
                          style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
                        ),
                        Text(
                          '${AlbumSnapshot.formatKb(snap.usedKb)} / ${AlbumSnapshot.formatKb(snap.totalKb)}',
                          style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    LinearProgressIndicator(
                      value: snap.totalKb > 0 ? (snap.usedKb / snap.totalKb).clamp(0.0, 1.0) : 0,
                      borderRadius: BorderRadius.circular(4),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '短按机身 BOOT 键可 1.5s 黑白预览切图，停手 3 秒自动全彩刷新',
                      style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
            ),
          if (_statusMsg != null) ...[
            const SizedBox(height: 10),
            if (_loading) const LinearProgressIndicator(),
            if (_loading) const SizedBox(height: 6),
            Text(_statusMsg!,
                textAlign: TextAlign.center,
                style: TextStyle(color: cs.primary, fontSize: 13)),
          ],
          const SizedBox(height: 12),
          if (snap != null && snap.items.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 48),
              child: Center(child: Text('设备相册为空，点右上角「批量存入」添加照片')),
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
    while (!_disposed && mounted) {
      if (await http.isReachable()) {
        if (mounted && !_disposed) Navigator.pop(context, 'wifi');
        return;
      }
      await Future<void>.delayed(const Duration(seconds: 1));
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
