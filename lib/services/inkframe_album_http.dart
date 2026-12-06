import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'hotspot_bridge.dart';

class AlbumItem {
  AlbumItem({
    required this.id,
    required this.name,
    required this.passes,
    required this.speed,
    required this.sizeKb,
  });

  final int id;
  final String name;
  final int passes;
  final int speed;
  final int sizeKb;

  factory AlbumItem.fromJson(Map<String, dynamic> j) => AlbumItem(
        id: (j['id'] as num?)?.toInt() ?? 0,
        name: (j['name'] as String?) ?? 'Photo',
        passes: (j['passes'] as num?)?.toInt() ?? 1,
        speed: (j['speed'] as num?)?.toInt() ?? 1,
        sizeKb: (j['size_kb'] as num?)?.toInt() ?? 0,
      );
}

class AlbumSnapshot {
  AlbumSnapshot({
    required this.activeId,
    required this.usedKb,
    required this.totalKb,
    required this.items,
    this.storage = 'flash',
    this.maxSlots = 16,
  });

  final int activeId;
  final int usedKb;
  final int totalKb;
  final List<AlbumItem> items;
  final String storage; // 'sd' or 'flash'
  final int maxSlots;

  static String formatKb(int kb) {
    if (kb >= 1024 * 1024) {
      return '${(kb / (1024 * 1024)).toStringAsFixed(1)} GB';
    }
    if (kb >= 1024) {
      return '${(kb / 1024).toStringAsFixed(1)} MB';
    }
    return '$kb KB';
  }
}

class InkFrameAlbumHttp {
  InkFrameAlbumHttp(this.host);
  String host;

  /// Measured BLE sustained throughput (~35 KB/s). If estimated BLE transfer > 5s (> 175 KB),
  /// prefer Wi-Fi HTTP automatically when reachable.
  static const double bleBytesPerSec = 35.0 * 1024.0;
  static const double wifiThresholdSec = 5.0;

  static double estimateBleSeconds(int totalBytes) => totalBytes / bleBytesPerSec;
  static bool shouldPreferWifi(int totalBytes) => estimateBleSeconds(totalBytes) > wifiThresholdSec;

  Uri _uri(String path, [Map<String, String>? q]) => Uri.http(host, path, q);

  String lastProbeError = '';

  Future<WifiHttpResponse> _http(
    String method,
    Uri uri, {
    Map<String, String>? headers,
    Uint8List? body,
    int timeoutMs = 8000,
  }) async {
    if (Platform.isIOS) {
      return HotspotBridge.wifiHttp(
        method: method,
        uri: uri,
        headers: headers,
        body: body,
        timeoutMs: timeoutMs,
      );
    }
    final c = HttpClient()..connectionTimeout = Duration(milliseconds: timeoutMs);
    try {
      final req = method == 'POST' ? await c.postUrl(uri) : await c.getUrl(uri);
      headers?.forEach((k, v) => req.headers.set(k, v));
      if (body != null && body.isNotEmpty) {
        req.contentLength = body.length;
        req.add(body);
      }
      final resp = await req.close().timeout(Duration(milliseconds: timeoutMs));
      final respBody = await resp.transform(utf8.decoder).join();
      return WifiHttpResponse(
        ok: resp.statusCode >= 200 && resp.statusCode < 300,
        status: resp.statusCode,
        body: respBody,
      );
    } catch (e) {
      return WifiHttpResponse(ok: false, status: 0, body: '', error: '$e');
    } finally {
      c.close();
    }
  }

  Future<bool> isReachable() async {
    if (host.trim().isEmpty) return false;
    final res = await _http('GET', _uri('/api/status'), timeoutMs: 2000);
    lastProbeError = res.ok ? '' : (res.error.isNotEmpty ? res.error : 'HTTP ${res.status}');
    return res.ok && res.status == 200;
  }

  Future<Map<String, dynamic>> _getJson(String path) async {
    final res = await _http('GET', _uri(path), timeoutMs: 6000);
    if (!res.ok) {
      throw Exception(res.error.isNotEmpty ? res.error : 'HTTP ${res.status}: ${res.body}');
    }
    return jsonDecode(res.body) as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> _postEmpty(String path, [Map<String, String>? q]) async {
    final res = await _http('POST', _uri(path, q), timeoutMs: 8000);
    if (!res.ok) {
      throw Exception(res.error.isNotEmpty ? res.error : 'HTTP ${res.status}: ${res.body}');
    }
    return jsonDecode(res.body) as Map<String, dynamic>;
  }

  static int _fnv1a32(Uint8List data) {
    var h = 2166136261;
    for (final b in data) {
      h ^= b;
      h = (h * 16777619) & 0xFFFFFFFF;
    }
    return h;
  }

  static int _wirePass(int idx, int totalPasses) =>
      (totalPasses == 2 && idx == 1) ? 5 : idx;

  Future<AlbumSnapshot> list() async {
    final j = await _getJson('/api/album');
    final raw = (j['items'] as List<dynamic>? ?? const []);
    return AlbumSnapshot(
      activeId: (j['active_id'] as num?)?.toInt() ?? 0,
      usedKb: (j['used_kb'] as num?)?.toInt() ?? 0,
      totalKb: (j['total_kb'] as num?)?.toInt() ?? 0,
      storage: (j['storage'] as String?) ?? 'flash',
      maxSlots: (j['max_slots'] as num?)?.toInt() ?? 16,
      items: raw.map((e) => AlbumItem.fromJson(e as Map<String, dynamic>)).toList(),
    );
  }

  Future<bool> show(int id, {bool preview = false}) async {
    final j = await _postEmpty('/api/album/show', {
      'id': '$id',
      'preview': preview ? '1' : '0',
    });
    return j['ok'] == true;
  }

  Future<bool> delete(int id) async {
    final j = await _postEmpty('/api/album/delete', {'id': '$id'});
    return j['ok'] == true;
  }

  Future<void> turnOffWifi() async {
    try {
      await _postEmpty('/api/wifi/off');
    } catch (_) {}
  }

  Future<void> _sendFrameHttp(
    Uint8List frame,
    int wirePass,
    int speed,
    String epoch,
  ) async {
    final res = await _http(
      'POST',
      _uri('/api/frame'),
      headers: {
        'Content-Type': 'application/octet-stream',
        'X-Eink-Format': 'otp6-v1',
        'X-Eink-Pass': '$wirePass',
        'X-Eink-Quality': 'best',
        'X-Eink-Checksum': _fnv1a32(frame).toRadixString(16).padLeft(8, '0'),
        'X-Eink-Rotation-Epoch': epoch,
        'X-Eink-Speed': '$speed',
      },
      body: frame,
      timeoutMs: 15000,
    );
    if (!res.ok) {
      throw Exception(res.error.isNotEmpty ? res.error : 'HTTP ${res.status}: ${res.body}');
    }
    for (var w = 0; w < 180; w++) {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      final s = await _getJson('/api/status');
      if (s['job'] == 'idle') break;
    }
  }

  Future<void> displayNow({
    required List<Uint8List> passes,
    int speed = 1,
    void Function(String status)? onProgress,
  }) async {
    final st = await _getJson('/api/status');
    final epoch = '${st['rotation_epoch'] ?? 1}';
    for (var i = 0; i < passes.length; i++) {
      onProgress?.call('Wi-Fi 极速传输中 (${i + 1}/${passes.length})...');
      await _sendFrameHttp(passes[i], _wirePass(i, passes.length), speed, epoch);
    }
    onProgress?.call('已刷新到墨水屏');
  }

  Future<void> saveAndDisplay({
    required String name,
    required List<Uint8List> passes,
    int speed = 1,
    void Function(String status)? onProgress,
  }) async {
    final safeName = name.replaceAll(RegExp(r'[^a-zA-Z0-9_\-\u4e00-\u9fa5]'), '_');
    final st = await _getJson('/api/status');
    final epoch = '${st['rotation_epoch'] ?? 1}';

    onProgress?.call('准备写入设备相册...');
    final beg = await _postEmpty('/api/album/save_begin', {
      'name': safeName.isEmpty ? 'Photo' : safeName.substring(0, safeName.length.clamp(0, 24)),
      'passes': '${passes.length}',
      'speed': '$speed',
    });
    if (beg['ok'] != true) {
      throw Exception('设备相册空间不足，请先删除旧照片');
    }

    for (var i = 0; i < passes.length; i++) {
      onProgress?.call('Wi-Fi 传输并存入 (${i + 1}/${passes.length})...');
      await _sendFrameHttp(passes[i], _wirePass(i, passes.length), speed, epoch);
      await _postEmpty('/api/album/save_commit', {'pass_end': '$i'});
    }
    await _postEmpty('/api/album/save_commit');
    onProgress?.call('已存入设备相册');
  }

  /// Silent high-speed Wi-Fi album import without flashing the E-Ink screen
  /// (uses /api/album/save_pass on fw-v0.10.14+, ~1s per 2-pass photo).
  Future<void> saveSilent({
    required String name,
    required List<Uint8List> passes,
    int speed = 1,
    void Function(String status)? onProgress,
  }) async {
    final safeName = name.replaceAll(RegExp(r'[^a-zA-Z0-9_\-\u4e00-\u9fa5]'), '_');
    final finalName = safeName.isEmpty
        ? 'Photo'
        : safeName.substring(0, safeName.length.clamp(0, 24));

    onProgress?.call('Wi-Fi 极速写入相册…');
    final beg = await _postEmpty('/api/album/save_begin', {
      'name': finalName,
      'passes': '${passes.length}',
      'speed': '$speed',
      'direct': '1',
    });
    if (beg['ok'] != true) {
      throw Exception('设备相册写入失败，请检查存储空间');
    }

    for (var i = 0; i < passes.length; i++) {
      onProgress?.call('Wi-Fi 极速传输 (${i + 1}/${passes.length})…');
      final passData = passes[i];
      final wirePass = _wirePass(i, passes.length);
      final res = await _http(
        'POST',
        _uri('/api/album/save_pass', {'pass': '$wirePass'}),
        headers: {'Content-Type': 'application/octet-stream'},
        body: passData,
        timeoutMs: 15000,
      );
      if (!res.ok) {
        throw Exception(res.error.isNotEmpty ? res.error : 'HTTP ${res.status}: ${res.body}');
      }
      final j = jsonDecode(res.body) as Map<String, dynamic>;
      if (j['ok'] != true) {
        throw Exception('写入 Pass $wirePass 失败');
      }
    }
    final fin = await _postEmpty('/api/album/save_commit');
    if (fin['ok'] != true) {
      throw Exception('提交相册条目失败');
    }
    onProgress?.call('已存入设备相册');
  }
}
