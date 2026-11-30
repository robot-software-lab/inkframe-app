import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:image/image.dart' as img;
import 'inkframe_core_ffi.dart';

enum InkFrameTonePreset {
  r222('r222', '冷调明艳 (r222)'),
  auto('auto', '自动明暗拟合'),
  portrait('portrait', '人像肤色优化'),
  off('off', '原图直出');

  const InkFrameTonePreset(this.code, this.label);
  final String code;
  final String label;
}

enum InkFrameDitherKernel {
  floydSteinberg('fs', 'Floyd-Steinberg'),
  blueNoise('bn', '蓝噪声胶片'),
  atkinson('atkinson', 'Atkinson'),
  stucki('stucki', 'Stucki'),
  dbs('dbs', '极致画质 (DBS)');

  const InkFrameDitherKernel(this.code, this.label);
  final String code;
  final String label;
}

enum InkFrameLightProfile {
  daylight('daylight', '自然日光'),
  warmIndoor('warm', '室内暖光'),
  vividGallery('gallery', '高反差展陈');

  const InkFrameLightProfile(this.code, this.label);
  final String code;
  final String label;
}

enum InkFrameFitMode {
  cover('cover', '铺满裁切'),
  contain('contain', '完整留白');

  const InkFrameFitMode(this.code, this.label);
  final String code;
  final String label;
}

enum InkFrameBorderStyle {
  none('none', '无白边', 0, 0),
  thin('thin', '细白框', 16, 16),
  gallery('gallery', '美术馆卡纸', 32, 48);

  const InkFrameBorderStyle(this.code, this.label, this.padX, this.padBottom);
  final String code;
  final String label;
  final int padX;
  final int padBottom;
}

enum InkFrameColorMode {
  otp6('otp6', '6色', 1),
  lut30('lut30', '30色', 2),
  lut54('lut54', '54色', 3),
  lut102('lut102', '102色', 4);

  const InkFrameColorMode(this.code, this.label, this.passCount);
  final String code;
  final String label;
  final int passCount;
}

/// E-Ink refresh speed (base OTP pass). Measured on glass: standard 28.6 s, fast 19.3 s
/// (colours within camera noise of standard), turbo 14.6 s (slightly lighter greens/blues).
enum InkFrameSpeed {
  standard('standard', '标准 29s'),
  fast('fast', '快速 19s'),
  turbo('turbo', '极速 15s');

  const InkFrameSpeed(this.code, this.label);
  final String code;
  final String label;
}

enum InkFrameDenoiseLevel {
  off('off', '关闭'),
  balanced('balanced', '平衡'),
  strong('strong', '强力');

  const InkFrameDenoiseLevel(this.code, this.label);
  final String code;
  final String label;
}

class InkFrameRenderOptions {
  const InkFrameRenderOptions({
    this.colorMode = InkFrameColorMode.lut102,
    this.preset = InkFrameTonePreset.r222,
    this.kernel = InkFrameDitherKernel.floydSteinberg,
    this.fitMode = InkFrameFitMode.contain,
    this.denoise = InkFrameDenoiseLevel.balanced,
    this.grayscale = false,
    this.rotation = 0,
    this.exposure = 0.0,
    this.contrast = 0.0,
    this.saturation = 1.0,
    this.sharpness = 0.30,
    this.warmth = 0.0,
    this.dotGain = 0.30,
    this.shadows = 0.15,
    this.localContrast = 0.15,
    this.lightProfile = InkFrameLightProfile.daylight,
    this.border = InkFrameBorderStyle.none,
    this.antiSpeckle = true,
    this.speed = InkFrameSpeed.fast,
  });

  final InkFrameColorMode colorMode;
  final InkFrameTonePreset preset;
  final InkFrameDitherKernel kernel;
  final InkFrameFitMode fitMode;
  final InkFrameDenoiseLevel denoise;
  final bool grayscale;
  final int rotation;

  final double exposure;
  final double contrast;
  final double saturation;
  final double sharpness;
  final double warmth;
  final double dotGain;
  final double shadows;
  final double localContrast;
  final InkFrameLightProfile lightProfile;
  final InkFrameBorderStyle border;
  final bool antiSpeckle;
  final InkFrameSpeed speed;

  /// Turbo shifts the base inks slightly (calibrated for 6-colour only); the extended
  /// 30/54/102-colour tables were measured at standard/fast, so they fall back to fast.
  InkFrameSpeed get effectiveSpeed =>
      (speed == InkFrameSpeed.turbo && colorMode != InkFrameColorMode.otp6)
          ? InkFrameSpeed.fast
          : speed;

  bool get hasManualTweaks =>
      exposure.abs() > 0.01 ||
      contrast.abs() > 0.01 ||
      (saturation - 1.0).abs() > 0.01 ||
      (sharpness - 0.30).abs() > 0.01 ||
      warmth.abs() > 0.01 ||
      (dotGain - 0.30).abs() > 0.01 ||
      (shadows - 0.15).abs() > 0.01 ||
      (localContrast - 0.15).abs() > 0.01;

  InkFrameRenderOptions copyWith({
    InkFrameColorMode? colorMode,
    InkFrameTonePreset? preset,
    InkFrameDitherKernel? kernel,
    InkFrameFitMode? fitMode,
    InkFrameDenoiseLevel? denoise,
    bool? grayscale,
    int? rotation,
    double? exposure,
    double? contrast,
    double? saturation,
    double? sharpness,
    double? warmth,
    double? dotGain,
    double? shadows,
    double? localContrast,
    InkFrameLightProfile? lightProfile,
    InkFrameBorderStyle? border,
    bool? antiSpeckle,
    InkFrameSpeed? speed,
  }) {
    return InkFrameRenderOptions(
      colorMode: colorMode ?? this.colorMode,
      preset: preset ?? this.preset,
      kernel: kernel ?? this.kernel,
      fitMode: fitMode ?? this.fitMode,
      denoise: denoise ?? this.denoise,
      grayscale: grayscale ?? this.grayscale,
      rotation: rotation ?? this.rotation,
      exposure: exposure ?? this.exposure,
      contrast: contrast ?? this.contrast,
      saturation: saturation ?? this.saturation,
      sharpness: sharpness ?? this.sharpness,
      warmth: warmth ?? this.warmth,
      dotGain: dotGain ?? this.dotGain,
      shadows: shadows ?? this.shadows,
      localContrast: localContrast ?? this.localContrast,
      lightProfile: lightProfile ?? this.lightProfile,
      border: border ?? this.border,
      antiSpeckle: antiSpeckle ?? this.antiSpeckle,
      speed: speed ?? this.speed,
    );
  }
}

class InkFrameRenderedFrame {
  const InkFrameRenderedFrame({
    required this.previewPng,
    required this.passes,
    required this.fnvHex,
    required this.logicalWidth,
    required this.logicalHeight,
    required this.elapsedMs,
    required this.colorMode,
    this.speed = InkFrameSpeed.fast,
  });

  final Uint8List previewPng;
  final List<Uint8List> passes;
  Uint8List get frameBytes => passes.first;
  final String fnvHex;
  final int logicalWidth;
  final int logicalHeight;
  final int elapsedMs;
  final InkFrameColorMode colorMode;
  final InkFrameSpeed speed;
}

/// InkFrame Color Engine wrapper — delegates proprietary color calibration,
/// pulse-coherent MRF solving, and multi-pass dithering to native Rust FFI.
class InkFramePipeline {
  static const int physicalWidth = 480;
  static const int physicalHeight = 720;
  static const int frameByteCount = 172800;

  static String fnv1aHex(Uint8List bytes) {
    int hash = 0x811c9dc5;
    for (int i = 0; i < bytes.length; i++) {
      hash ^= bytes[i];
      hash = (hash * 0x01000193) & 0xFFFFFFFF;
    }
    return hash.toRadixString(16).padLeft(8, '0');
  }

  /// PackBits hybrid RLE encoder matching InkFrame firmware `ble_svc.c`.
  static Uint8List rleEncode(Uint8List data) {
    final out = BytesBuilder(copy: false);
    final n = data.length;
    int i = 0;
    while (i < n) {
      int run = 1;
      while (i + run < n && run < 129 && data[i + run] == data[i]) {
        run++;
      }
      if (run >= 3) {
        out.addByte(128 + (run - 2));
        out.addByte(data[i]);
        i += run;
      } else {
        final litStart = i;
        int litLen = 0;
        while (i < n && litLen < 128) {
          if (i + 2 < n && data[i] == data[i + 1] && data[i] == data[i + 2]) {
            break;
          }
          i++;
          litLen++;
        }
        out.addByte(litLen - 1);
        out.add(Uint8List.sublistView(data, litStart, litStart + litLen));
      }
    }
    return out.toBytes();
  }

  static Future<InkFrameRenderedFrame> renderAsync(
    Uint8List sourceFileBytes,
    InkFrameRenderOptions options,
  ) {
    return Isolate.run(() => renderSync(sourceFileBytes, options));
  }

  static InkFrameRenderedFrame renderSync(
    Uint8List sourceFileBytes,
    InkFrameRenderOptions options,
  ) {
    final sw = Stopwatch()..start();
    final decoded0 = img.decodeImage(sourceFileBytes);
    if (decoded0 == null) {
      throw StateError('无法解码所选图片格式');
    }
    final decoded = img.bakeOrientation(decoded0);

    final rot = options.rotation;
    final w = (rot == 90 || rot == 270) ? physicalHeight : physicalWidth;
    final h = (rot == 90 || rot == 270) ? physicalWidth : physicalHeight;

    final padX = options.border.padX;
    final padTop = padX;
    final padBottom = options.border.padBottom;
    final innerW = w - padX * 2;
    final innerH = h - padTop - padBottom;

    final isCover = options.fitMode == InkFrameFitMode.cover;
    final scale = isCover
        ? math.max(innerW / decoded.width, innerH / decoded.height)
        : math.min(innerW / decoded.width, innerH / decoded.height);
    final dw = math.max(1, (decoded.width * scale).round());
    final dh = math.max(1, (decoded.height * scale).round());

    // Area-averaging downsampling preserves fine fur/whiskers when shrinking 12MP photos
    final interp = (dw < decoded.width || dh < decoded.height)
        ? img.Interpolation.average
        : img.Interpolation.cubic;
    final resized = img.copyResize(
      decoded,
      width: dw,
      height: dh,
      interpolation: interp,
    );

    final innerCanvas = img.Image(width: innerW, height: innerH, numChannels: 4);
    img.fill(innerCanvas, color: img.ColorRgba8(0xed, 0xf4, 0xee, 255));

    int photoX0;
    int photoY0;
    int photoX1;
    int photoY1;
    if (isCover) {
      final cropX =
          ((dw - innerW) / 2).round().clamp(0, math.max(0, dw - innerW)).toInt();
      final cropY =
          ((dh - innerH) / 2).round().clamp(0, math.max(0, dh - innerH)).toInt();
      final cropped = img.copyCrop(
        resized,
        x: cropX,
        y: cropY,
        width: math.min(innerW, resized.width - cropX),
        height: math.min(innerH, resized.height - cropY),
      );
      img.compositeImage(innerCanvas, cropped, dstX: 0, dstY: 0);
      photoX0 = padX;
      photoY0 = padTop;
      photoX1 = padX + innerW;
      photoY1 = padTop + innerH;
    } else {
      final innerOffsetX = ((innerW - dw) / 2).round();
      final innerOffsetY = ((innerH - dh) / 2).round();
      img.compositeImage(
        innerCanvas,
        resized,
        dstX: innerOffsetX,
        dstY: innerOffsetY,
        dstW: dw,
        dstH: dh,
      );
      photoX0 = padX + innerOffsetX;
      photoY0 = padTop + innerOffsetY;
      photoX1 = photoX0 + dw;
      photoY1 = photoY0 + dh;
    }

    final canvas = img.Image(width: w, height: h, numChannels: 4);
    img.fill(canvas, color: img.ColorRgba8(0xed, 0xf4, 0xee, 255));
    img.compositeImage(canvas, innerCanvas, dstX: padX, dstY: padTop);

    final rgbaIn = canvas.getBytes(order: img.ChannelOrder.rgba);
    final nativeRes = InkFrameCoreFfi.renderFrame(
      rgbaIn: rgbaIn,
      width: w,
      height: h,
      photoX0: photoX0,
      photoY0: photoY0,
      photoX1: photoX1,
      photoY1: photoY1,
      colorMode: options.colorMode.index,
      preset: options.preset.index,
      kernel: options.kernel.index,
      denoise: options.denoise.index,
      lightProfile: options.lightProfile.index,
      grayscale: options.grayscale,
      antiSpeckle: options.antiSpeckle,
      rotation: rot,
      exposure: options.exposure,
      contrast: options.contrast,
      saturation: options.saturation,
      sharpness: options.sharpness,
      warmth: options.warmth,
      dotGain: options.dotGain,
      shadows: options.shadows,
      localContrast: options.localContrast,
    );

    final fnv = fnv1aHex(nativeRes.passes.first);
    final previewImg = img.Image.fromBytes(
      width: w,
      height: h,
      bytes: nativeRes.previewRgba.buffer,
      numChannels: 4,
    );
    final previewPng = Uint8List.fromList(img.encodePng(previewImg));

    return InkFrameRenderedFrame(
      previewPng: previewPng,
      passes: nativeRes.passes,
      fnvHex: fnv,
      logicalWidth: w,
      logicalHeight: h,
      elapsedMs: sw.elapsedMilliseconds,
      colorMode: options.colorMode,
      speed: options.effectiveSpeed,
    );
  }
}
