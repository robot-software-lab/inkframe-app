import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:shared_preferences/shared_preferences.dart';

/// Standard ISO-7816 / FMSC passive NFC E-Ink display protocol
/// (auto-adapts to any 2-color / 3-color / 4-color screen resolution & scan order).
class NfcCaseConfig {
  const NfcCaseConfig({
    required this.uid,
    required this.historicalBytes,
    required this.initialAid,
    required this.manufacturerName,
    required this.width,
    required this.height,
    required this.colorCount,
    required this.hasRed,
    required this.hasYellow,
    required this.refreshScan,
    required this.isCompress,
    required this.flipVertical,
    required this.pictureCapacity,
    required this.pinRequired,
    required this.isFourColorOverride,
    required this.recognizedFmsc,
    required this.rawLog,
  });

  final String uid;
  final String historicalBytes;
  final String initialAid;
  final String manufacturerName;
  final int width;
  final int height;
  final int colorCount;
  final bool hasRed;
  final bool hasYellow;
  /// A1[0]: 0 = vertical (column-major), 1 = horizontal (row-major)
  final int refreshScan;
  /// D1[0]: 1 = supports F0D3 LZO1x-1 block upload (required for >64KB panels like 528x768)
  final bool isCompress;
  final bool flipVertical;
  final int pictureCapacity;
  final bool pinRequired;
  final bool isFourColorOverride;
  final bool recognizedFmsc;
  final String rawLog;

  bool get isColumnMajor => refreshScan == 0;

  String get colorLabel {
    if (colorCount >= 4 || (hasRed && hasYellow)) return '4 色（黑/白/红/黄）';
    if (colorCount == 3 && hasRed) return '3 色（黑/白/红）';
    if (colorCount == 3 && hasYellow) return '3 色（黑/白/黄）';
    return '2 色（黑/白）';
  }

  static const Map<int, String> _manufacturers = {
    0x00: 'Jiaxian',
    0x10: 'Yuantai',
    0x20: 'Aoyi',
    0x30: 'Weifeng',
    0x40: 'Pdi',
    0x60: 'Jdf',
    0x70: 'Dke',
    0x80: 'Weixinnuo',
    0xF0: '标准 NFC 墨水屏',
  };

  Map<String, dynamic> toJson() => {
        'uid': uid,
        'historicalBytes': historicalBytes,
        'initialAid': initialAid,
        'manufacturerName': manufacturerName,
        'width': width,
        'height': height,
        'colorCount': colorCount,
        'hasRed': hasRed,
        'hasYellow': hasYellow,
        'refreshScan': refreshScan,
        'isCompress': isCompress,
        'flipVertical': flipVertical,
        'pictureCapacity': pictureCapacity,
        'pinRequired': pinRequired,
        'isFourColorOverride': isFourColorOverride,
        'recognizedFmsc': recognizedFmsc,
      };

  factory NfcCaseConfig.fromJson(Map<String, dynamic> j) => NfcCaseConfig(
        uid: (j['uid'] ?? '').toString(),
        historicalBytes: (j['historicalBytes'] ?? '').toString(),
        initialAid: (j['initialAid'] ?? '').toString(),
        manufacturerName: (j['manufacturerName'] ?? '标准 NFC 墨水屏').toString(),
        width: (j['width'] as num?)?.toInt() ?? 528,
        height: (j['height'] as num?)?.toInt() ?? 768,
        colorCount: (j['colorCount'] as num?)?.toInt() ?? 4,
        hasRed: j['hasRed'] != false,
        hasYellow: j['hasYellow'] != false,
        refreshScan: (j['refreshScan'] as num?)?.toInt() ?? 0,
        isCompress: j['isCompress'] != false,
        flipVertical: j['flipVertical'] == true,
        pictureCapacity: (j['pictureCapacity'] as num?)?.toInt() ?? 1,
        pinRequired: j['pinRequired'] == true,
        isFourColorOverride: j['isFourColorOverride'] == true,
        recognizedFmsc: j['recognizedFmsc'] == true,
        rawLog: '',
      );

  static Uint8List _hexToBytes(String hex) {
    final clean = hex.replaceAll(RegExp(r'[^0-9A-Fa-f]'), '');
    if (clean.length < 2) return Uint8List(0);
    final out = Uint8List(clean.length ~/ 2);
    for (int i = 0; i < out.length; i++) {
      out[i] = int.parse(clean.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return out;
  }

  /// Parse native probe result containing `respD1`, `respD8`, `respEB`.
  factory NfcCaseConfig.fromProbeMap(Map<Object?, Object?> map) {
    final uid = (map['uid'] ?? '').toString();
    final hist = (map['historicalBytes'] ?? '').toString();
    final aid = (map['initialAid'] ?? '').toString();
    final respD1 = _hexToBytes((map['respD1'] ?? '').toString());
    final respD8 = _hexToBytes((map['respD8'] ?? '').toString());
    final respEB = _hexToBytes((map['respEB'] ?? '').toString());
    final rawLog = (map['log'] ?? '').toString();

    String mfg = '未知厂商';
    int width = 528;
    int height = 768;
    int colorCount = 4;
    bool hasRed = true;
    bool hasYellow = true;
    int refreshScan = 0;
    bool isCompress = true;
    int pictureCapacity = 1;
    bool recognized = false;

    if (respD1.length >= 4 && respD1[0] == 0xA0) {
      recognized = true;
      int pos = 0;
      // Walk TLV tags: A0, A1, B1, B2, B3, C0, C1, D1
      while (pos + 2 <= respD1.length - 2) {
        final tag = respD1[pos];
        final len = respD1[pos + 1];
        if (pos + 2 + len > respD1.length) break;
        final val = respD1.sublist(pos + 2, pos + 2 + len);
        pos += 2 + len;

        if (tag == 0xA0) {
          if (val.isNotEmpty) {
            mfg = _manufacturers[val[0]] ?? '0x${val[0].toRadixString(16).toUpperCase()}';
          }
          if (val.length >= 3) {
            if (val[2] == 0x20) {
              colorCount = 2;
              hasRed = false;
              hasYellow = false;
            } else if (val[2] == 0x30) {
              colorCount = 3;
              hasRed = true;
              hasYellow = false;
            } else if (val[2] == 0x31) {
              colorCount = 3;
              hasRed = false;
              hasYellow = true;
            }
          }
          if (val.length >= 7) {
            height = (val[3] << 8) | val[4];
            width = (val[5] << 8) | val[6];
          }
        } else if (tag == 0xA1 && val.length >= 2) {
          refreshScan = val[0];
          final cc = val[1] & 0x0F;
          if (cc >= 2 && cc <= 4) colorCount = cc;
        } else if (tag == 0xB1 && val.isNotEmpty) {
          pictureCapacity = val[0];
        } else if (tag == 0xD1 && val.isNotEmpty) {
          isCompress = val[0] != 0;
        }
      }
    }

    // Check 4-color marker & PIN status in respD8 (`F0D8000005000000000E`)
    bool pinRequired = false;
    bool isFourColorOverride = false;
    if (respD8.length >= 2) {
      final sw1 = respD8[respD8.length - 2];
      final sw2 = respD8[respD8.length - 1];
      if (sw1 == 0x69 && sw2 == 0x85) {
        pinRequired = true;
      } else if (sw1 == 0x90 && sw2 == 0x00 && respD8.length >= 16) {
        final markerBytes = respD8.sublist(respD8.length - 16, respD8.length - 2);
        final marker = String.fromCharCodes(markerBytes);
        if (marker == '4_color Screen') {
          isFourColorOverride = true;
          colorCount = 4;
          hasRed = true;
          hasYellow = true;
          if (height >= 400) {
            height = height ~/ 2;
          }
        }
      }
    }

    bool flipVertical = false;
    if (respEB.length >= 4 &&
        respEB[respEB.length - 2] == 0x90 &&
        respEB[respEB.length - 1] == 0x00) {
      flipVertical = respEB[0] == 0x01;
    }

    if (width < 64 || width > 1600) width = 528;
    if (height < 64 || height > 1600) height = 768;

    return NfcCaseConfig(
      uid: uid,
      historicalBytes: hist,
      initialAid: aid,
      manufacturerName: mfg,
      width: width,
      height: height,
      colorCount: colorCount,
      hasRed: hasRed,
      hasYellow: hasYellow,
      refreshScan: refreshScan,
      isCompress: isCompress,
      flipVertical: flipVertical,
      pictureCapacity: pictureCapacity,
      pinRequired: pinRequired,
      isFourColorOverride: isFourColorOverride,
      recognizedFmsc: recognized,
      rawLog: rawLog,
    );
  }
}

class NfcCaseRenderOptions {
  const NfcCaseRenderOptions({
    required this.width,
    required this.height,
    this.colorCount = 4,
    this.hasRed = true,
    this.hasYellow = true,
    this.coverFit = true,
    this.rotation = 0,
    this.columnMajor = true,
    this.flipHorizontal = false,
    this.flipVertical = false,
  });

  final int width;
  final int height;
  final int colorCount;
  final bool hasRed;
  final bool hasYellow;
  final bool coverFit;
  final int rotation;
  final bool columnMajor;
  final bool flipHorizontal;
  final bool flipVertical;
}

class NfcCaseRendered {
  const NfcCaseRendered({
    required this.previewPng,
    required this.wireBytes,
    required this.width,
    required this.height,
  });

  final Uint8List previewPng;
  final Uint8List wireBytes;
  final int width;
  final int height;
}

class _RenderReq {
  const _RenderReq(this.src, this.opts);
  final Uint8List src;
  final NfcCaseRenderOptions opts;
}

/// Top-level isolate worker: resize, Floyd-Steinberg serpentine dither to
/// 4-color (B/W/Y/R) or 3-color or B/W, and pack FMSC 2bpp wire bytes.
NfcCaseRendered _renderNfcCaseWorker(_RenderReq req) {
  final opts = req.opts;
  img.Image? decoded = img.decodeImage(req.src);
  if (decoded == null) {
    throw Exception('无法解码图片');
  }
  decoded = img.bakeOrientation(decoded);
  if (opts.rotation % 360 != 0) {
    decoded = img.copyRotate(decoded, angle: opts.rotation % 360);
  }

  final w = opts.width;
  final h = opts.height;
  final canvas = img.Image(width: w, height: h);
  img.fill(canvas, color: img.ColorRgb8(255, 255, 255));

  // Strict uniform aspect-ratio scaling (NEVER stretch X/Y independently):
  // - coverFit=true: scale uniformly to cover target, then center-crop with copyCrop (zero border)
  // - coverFit=false: scale uniformly to fit inside target, centered with white margin
  final scale = opts.coverFit
      ? math.max(w / decoded.width, h / decoded.height)
      : math.min(w / decoded.width, h / decoded.height);
  final nw = math.max(1, (decoded.width * scale).round());
  final nh = math.max(1, (decoded.height * scale).round());
  final interp = (nw < decoded.width || nh < decoded.height)
      ? img.Interpolation.average
      : img.Interpolation.cubic;
  final resized = img.copyResize(
    decoded,
    width: nw,
    height: nh,
    interpolation: interp,
  );
  if (opts.coverFit) {
    final cropX = ((nw - w) / 2).round().clamp(0, math.max(0, nw - w)).toInt();
    final cropY = ((nh - h) / 2).round().clamp(0, math.max(0, nh - h)).toInt();
    final cropped = img.copyCrop(
      resized,
      x: cropX,
      y: cropY,
      width: math.min(w, resized.width - cropX),
      height: math.min(h, resized.height - cropY),
    );
    img.compositeImage(canvas, cropped, dstX: 0, dstY: 0);
  } else {
    final ox = ((w - nw) / 2).round();
    final oy = ((h - nh) / 2).round();
    img.compositeImage(canvas, resized, dstX: ox, dstY: oy, dstW: nw, dstH: nh);
  }

  // Palette indices matching FMSC 4-color wire encoding:
  // 0b00=Black, 0b01=White, 0b10=Yellow, 0b11=Red
  const paletteRgb = <List<int>>[
    [18, 18, 22],    // 0: Black
    [245, 245, 240], // 1: White
    [235, 205, 35],  // 2: Yellow
    [195, 35, 30],   // 3: Red
  ];
  final allowed = <int>[0, 1];
  if (opts.colorCount >= 4) {
    allowed.addAll([2, 3]);
  } else {
    if (opts.hasYellow) allowed.add(2);
    if (opts.hasRed) allowed.add(3);
  }

  final n = w * h;
  final bufR = Float32List(n);
  final bufG = Float32List(n);
  final bufB = Float32List(n);
  for (int y = 0; y < h; y++) {
    for (int x = 0; x < w; x++) {
      final p = canvas.getPixel(x, y);
      final idx = y * w + x;
      bufR[idx] = p.r.toDouble();
      bufG[idx] = p.g.toDouble();
      bufB[idx] = p.b.toDouble();
    }
  }

  final quant = Uint8List(n);
  final preview = img.Image(width: w, height: h);

  // Serpentine Floyd-Steinberg error diffusion (weighted perceptual RGB distance)
  for (int y = 0; y < h; y++) {
    final ltr = (y & 1) == 0;
    for (int step = 0; step < w; step++) {
      final x = ltr ? step : (w - 1 - step);
      final i = y * w + x;
      final r = bufR[i].clamp(0.0, 255.0);
      final g = bufG[i].clamp(0.0, 255.0);
      final b = bufB[i].clamp(0.0, 255.0);

      int best = 0;
      double bestD = double.infinity;
      for (final cid in allowed) {
        final pr = paletteRgb[cid][0];
        final pg = paletteRgb[cid][1];
        final pb = paletteRgb[cid][2];
        final dr = r - pr;
        final dg = g - pg;
        final db = b - pb;
        final d = 0.299 * dr * dr + 0.587 * dg * dg + 0.114 * db * db;
        if (d < bestD) {
          bestD = d;
          best = cid;
        }
      }
      quant[i] = best;
      final q = paletteRgb[best];
      preview.setPixelRgb(x, y, q[0], q[1], q[2]);

      final er = (r - q[0]) * 0.88;
      final eg = (g - q[1]) * 0.88;
      final eb = (b - q[2]) * 0.88;
      final dir = ltr ? 1 : -1;

      void diffuse(int nx, int ny, double factor) {
        if (nx >= 0 && nx < w && ny >= 0 && ny < h) {
          final ni = ny * w + nx;
          bufR[ni] += er * factor;
          bufG[ni] += eg * factor;
          bufB[ni] += eb * factor;
        }
      }

      diffuse(x + dir, y, 7.0 / 16.0);
      diffuse(x - dir, y + 1, 3.0 / 16.0);
      diffuse(x, y + 1, 5.0 / 16.0);
      diffuse(x + dir, y + 1, 1.0 / 16.0);
    }
  }

  // Pack wire bytes:
  // - 2-color B/W (colorCount <= 2): 1bpp, 8 pixels/byte, MSB first (0=Black, 1=White)
  // - 3-color / 4-color: 2bpp, 4 pixels/byte, MSB first (00=B, 01=W, 10=Y, 11=R)
  // columnMajor=true (A1 refresh_scan==0): outer x=0..w-1, inner y=0..h-1
  // columnMajor=false (A1 refresh_scan==1): outer y=0..h-1, inner x=0..w-1
  final is1bpp = opts.colorCount <= 2;
  final packedLen = is1bpp ? ((n + 7) ~/ 8) : ((n + 3) ~/ 4);
  final wire = Uint8List(packedLen);
  int pIdx = 0;

  void emitPixel(int rawCode) {
    if (is1bpp) {
      final bit = (rawCode == 1) ? 1 : 0;
      wire[pIdx >> 3] |= (bit << (7 - (pIdx & 7)));
    } else {
      final code = rawCode & 0x03;
      wire[pIdx >> 2] |= (code << (6 - ((pIdx & 3) << 1)));
    }
    pIdx++;
  }

  if (opts.columnMajor) {
    for (int x = 0; x < w; x++) {
      final sx = opts.flipHorizontal ? (w - 1 - x) : x;
      for (int y = 0; y < h; y++) {
        final sy = opts.flipVertical ? (h - 1 - y) : y;
        emitPixel(quant[sy * w + sx]);
      }
    }
  } else {
    for (int y = 0; y < h; y++) {
      final sy = opts.flipVertical ? (h - 1 - y) : y;
      for (int x = 0; x < w; x++) {
        final sx = opts.flipHorizontal ? (w - 1 - x) : x;
        emitPixel(quant[sy * w + sx]);
      }
    }
  }

  final previewPng = Uint8List.fromList(img.encodePng(preview));
  return NfcCaseRendered(
    previewPng: previewPng,
    wireBytes: wire,
    width: w,
    height: h,
  );
}

class NfcCaseWriteResult {
  const NfcCaseWriteResult({
    required this.ok,
    required this.message,
    required this.log,
  });

  final bool ok;
  final String message;
  final String log;
}

class NfcCaseService {
  static const MethodChannel _ch = MethodChannel('com.robotsoftwarelab.inkframe/nfc_case');
  static const String _prefKey = 'inkpocket_nfc_screen_cfg_v1';

  static Future<NfcCaseConfig?> loadSavedConfig() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final raw = sp.getString(_prefKey);
      if (raw == null || raw.isEmpty) return null;
      final map = jsonDecode(raw);
      if (map is Map<String, dynamic>) {
        return NfcCaseConfig.fromJson(map);
      }
    } catch (_) {}
    return null;
  }

  static Future<void> saveConfig(NfcCaseConfig cfg) async {
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(_prefKey, jsonEncode(cfg.toJson()));
    } catch (_) {}
  }

  /// Encodes one block (<=2000 bytes) into a bit-exact valid LZO1x-1 stream
  /// (verified against liblzo2 `lzo1x_decompress_safe`).
  static Uint8List encodeLzo1xLiteralBlock(Uint8List block) {
    final n = block.length;
    if (n == 0) return Uint8List.fromList([0x11, 0x00, 0x00]);
    final header = <int>[];
    if (n <= 238) {
      header.add(n + 17);
    } else {
      header.add(0x00);
      int rem = n - 18;
      while (rem > 255) {
        header.add(0x00);
        rem -= 255;
      }
      header.add(rem);
    }
    final out = Uint8List(header.length + n + 3);
    out.setRange(0, header.length, header);
    out.setRange(header.length, header.length + n, block);
    out[header.length + n] = 0x11;
    out[header.length + n + 1] = 0x00;
    out[header.length + n + 2] = 0x00;
    return out;
  }

  /// Splits raw framebuffer bytes into 2000-byte F0D3 LZO1x-1 blocks.
  static List<Uint8List> encodeLzo1xBlocks(Uint8List wireBytes) {
    const blockSize = 2000;
    final blocks = <Uint8List>[];
    for (int off = 0; off < wireBytes.length; off += blockSize) {
      final end = (off + blockSize < wireBytes.length) ? off + blockSize : wireBytes.length;
      blocks.add(encodeLzo1xLiteralBlock(wireBytes.sublist(off, end)));
    }
    return blocks;
  }

  static Future<NfcCaseRendered> renderAsync(
    Uint8List src,
    NfcCaseRenderOptions opts,
  ) {
    return compute(_renderNfcCaseWorker, _RenderReq(src, opts));
  }

  static Future<NfcCaseConfig> probeCase() async {
    final raw = await _ch.invokeMethod<Map<Object?, Object?>>('probeCase');
    if (raw == null) {
      throw Exception('未收到 NFC 响应');
    }
    if (raw['ok'] != true) {
      throw Exception((raw['message'] ?? 'NFC 识别失败').toString());
    }
    return NfcCaseConfig.fromProbeMap(raw);
  }

  static Future<NfcCaseWriteResult> writeCase({
    required Uint8List wireBytes,
    int section = 0,
    bool refreshAlt = true,
    bool useLzo = true,
  }) async {
    final useD3 = useLzo || wireBytes.length > 63750;
    final Map<String, dynamic> args = {
      'section': section,
      'refreshAlt': refreshAlt,
      'useLzo': useD3,
    };
    if (useD3) {
      args['lzoBlocks'] = encodeLzo1xBlocks(wireBytes);
    } else {
      args['bytes'] = wireBytes;
    }

    final raw = await _ch.invokeMethod<Map<Object?, Object?>>('writeCase', args);
    if (raw == null) {
      return const NfcCaseWriteResult(ok: false, message: '未收到 NFC 响应', log: '');
    }
    return NfcCaseWriteResult(
      ok: raw['ok'] == true,
      message: (raw['message'] ?? (raw['ok'] == true ? '写入成功' : '写入失败')).toString(),
      log: (raw['log'] ?? '').toString(),
    );
  }

  static Future<NfcCaseWriteResult> refreshOnly({bool refreshAlt = true}) async {
    final raw = await _ch.invokeMethod<Map<Object?, Object?>>('refreshOnly', {
      'refreshAlt': refreshAlt,
    });
    if (raw == null) {
      return const NfcCaseWriteResult(ok: false, message: '未收到 NFC 响应', log: '');
    }
    return NfcCaseWriteResult(
      ok: raw['ok'] == true,
      message: (raw['message'] ?? (raw['ok'] == true ? '刷新指令已发送' : '刷新失败')).toString(),
      log: (raw['log'] ?? '').toString(),
    );
  }

  static Future<void> cancelSession() async {
    try {
      await _ch.invokeMethod('cancelNfc');
    } catch (_) {}
  }
}
