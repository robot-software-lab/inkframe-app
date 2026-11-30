import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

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
  });

  final int activeId;
  final int usedKb;
  final int totalKb;
  final List<AlbumItem> items;
}

class InkFrameAlbumHttp {
  InkFrameAlbumHttp(this.host);
  String host;

  Uri _uri(String path, [Map<String, String>? q]) =>
      Uri.http(host, path, q);

  Future<Map<String, dynamic>> _getJson(String path) async {
    final c = HttpClient()..connectionTimeout = const Duration(seconds: 4);
    try {
      final req = await c.getUrl(_uri(path));
      final resp = await req.close();
      final body = await resp.transform(utf8.decoder).join();
      return jsonDecode(body) as Map<String, dynamic>;
    } finally {
      c.close();
    }
  }

  Future<Map<String, dynamic>> _postEmpty(String path, [Map<String, String>? q]) async {
    final c = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    try {
      final req = await c.postUrl(_uri(path, q));
      final resp = await req.close();
      final body = await resp.transform(utf8.decoder).join();
      return jsonDecode(body) as Map<String, dynamic>;
    } finally {
      c.close();
    }
  }

  static int _fnv1a32(Uint8List data) {
    var h = 2166136261;
    for (final b in data) {
      h ^= b;
      h = (h * 16777619) & 0xFFFFFFFF;
    }
    return h;
  }

  Future<AlbumSnapshot> list() async {
    final j = await _getJson('/api/album');
    final raw = (j['items'] as List<dynamic>? ?? const []);
    return AlbumSnapshot(
      activeId: (j['active_id'] as num?)?.toInt() ?? 0,
      usedKb: (j['used_kb'] as num?)?.toInt() ?? 0,
      totalKb: (j['total_kb'] as num?)?.toInt() ?? 0,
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

  Future<void> saveAndDisplay({
    required String name,
    required List<Uint8List> passes,
    required int speed,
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
      onProgress?.call('正在传输并写入 Pass ${i + 1}/${passes.length}...');
      final c = HttpClient()..connectionTimeout = const Duration(seconds: 10);
      try {
        final req = await c.postUrl(_uri('/api/frame'));
        req.headers.set('Content-Type', 'application/octet-stream');
        req.headers.set('X-Eink-Format', 'otp6-v1');
        req.headers.set('X-Eink-Pass', '$i');
        req.headers.set('X-Eink-Quality', 'best');
        req.headers.set('X-Eink-Checksum', _fnv1a32(passes[i]).toRadixString(16).padLeft(8, '0'));
        req.headers.set('X-Eink-Rotation-Epoch', epoch);
        req.headers.set('X-Eink-Speed', '$speed');
        req.add(passes[i]);
        final resp = await req.close();
        await resp.drain<void>();
      } finally {
        c.close();
      }
      // Wait for device idle
      for (var w = 0; w < 180; w++) {
        await Future<void>.delayed(const Duration(milliseconds: 300));
        final s = await _getJson('/api/status');
        if (s['job'] == 'idle') break;
      }
      await _postEmpty('/api/album/save_commit', {'pass_end': '$i'});
    }
    await _postEmpty('/api/album/save_commit');
    onProgress?.call('已存入设备相册！');
  }
}
