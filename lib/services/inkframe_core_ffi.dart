import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:typed_data';
import 'package:ffi/ffi.dart';

typedef _RenderFrameNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Uint8> rgbaIn,
  ffi.Int32 width,
  ffi.Int32 height,
  ffi.Int32 photoX0,
  ffi.Int32 photoY0,
  ffi.Int32 photoX1,
  ffi.Int32 photoY1,
  ffi.Int32 colorMode,
  ffi.Int32 preset,
  ffi.Int32 kernel,
  ffi.Int32 denoise,
  ffi.Int32 lightProfile,
  ffi.Int32 grayscale,
  ffi.Int32 antiSpeckle,
  ffi.Int32 rotation,
  ffi.Float exposure,
  ffi.Float contrast,
  ffi.Float saturation,
  ffi.Float sharpness,
  ffi.Float warmth,
  ffi.Float dotGain,
  ffi.Float shadows,
  ffi.Float localContrast,
  ffi.Pointer<ffi.Uint8> outPreviewRgba,
  ffi.Pointer<ffi.Uint8> outPasses,
  ffi.Pointer<ffi.Int32> outPassCount,
);

typedef _RenderFrameDart = int Function(
  ffi.Pointer<ffi.Uint8> rgbaIn,
  int width,
  int height,
  int photoX0,
  int photoY0,
  int photoX1,
  int photoY1,
  int colorMode,
  int preset,
  int kernel,
  int denoise,
  int lightProfile,
  int grayscale,
  int antiSpeckle,
  int rotation,
  double exposure,
  double contrast,
  double saturation,
  double sharpness,
  double warmth,
  double dotGain,
  double shadows,
  double localContrast,
  ffi.Pointer<ffi.Uint8> outPreviewRgba,
  ffi.Pointer<ffi.Uint8> outPasses,
  ffi.Pointer<ffi.Int32> outPassCount,
);

typedef _BleVerifyAuthNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Uint8> noncePtr,
  ffi.Int32 nonceLen,
  ffi.Pointer<ffi.Uint8> macPtr,
  ffi.Int32 macLen,
  ffi.Pointer<ffi.Uint8> sigPtr,
  ffi.Int32 sigLen,
);

typedef _BleVerifyAuthDart = int Function(
  ffi.Pointer<ffi.Uint8> noncePtr,
  int nonceLen,
  ffi.Pointer<ffi.Uint8> macPtr,
  int macLen,
  ffi.Pointer<ffi.Uint8> sigPtr,
  int sigLen,
);

typedef _BleCryptPassNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Uint8> noncePtr,
  ffi.Int32 nonceLen,
  ffi.Pointer<ffi.Uint8> macPtr,
  ffi.Int32 macLen,
  ffi.Int32 passIdx,
  ffi.Pointer<ffi.Uint8> dataPtr,
  ffi.Int32 dataLen,
);

typedef _BleCryptPassDart = int Function(
  ffi.Pointer<ffi.Uint8> noncePtr,
  int nonceLen,
  ffi.Pointer<ffi.Uint8> macPtr,
  int macLen,
  int passIdx,
  ffi.Pointer<ffi.Uint8> dataPtr,
  int dataLen,
);

/// Native FFI bindings to the private Rust `inkframe_color_core` library.
/// All proprietary Spectra 6 color tables, pulse-coherent MRF solvers, and
/// BLE hardware authentication secrets live strictly inside stripped native code.
class InkFrameCoreFfi {
  InkFrameCoreFfi._();

  static const int frameByteCount = 172800;

  static ffi.DynamicLibrary? _cachedLib;
  static _RenderFrameDart? _renderFrameFn;
  static _BleVerifyAuthDart? _verifyAuthFn;
  static _BleCryptPassDart? _cryptPassFn;

  static ffi.DynamicLibrary _openLib() {
    if (_cachedLib != null) return _cachedLib!;
    if (Platform.isIOS || Platform.isMacOS) {
      _cachedLib = ffi.DynamicLibrary.process();
    } else if (Platform.isAndroid || Platform.isLinux) {
      _cachedLib = ffi.DynamicLibrary.open('libinkframe_color_core.so');
    } else if (Platform.isWindows) {
      _cachedLib = ffi.DynamicLibrary.open('inkframe_color_core.dll');
    } else {
      throw UnsupportedError('Unsupported platform for inkframe_color_core');
    }
    return _cachedLib!;
  }

  static _RenderFrameDart get _renderFrame => _renderFrameFn ??= _openLib()
      .lookup<ffi.NativeFunction<_RenderFrameNative>>('inkframe_render_frame')
      .asFunction<_RenderFrameDart>();

  static _BleVerifyAuthDart get _verifyAuth => _verifyAuthFn ??= _openLib()
      .lookup<ffi.NativeFunction<_BleVerifyAuthNative>>(
          'inkframe_ble_verify_auth')
      .asFunction<_BleVerifyAuthDart>();

  static _BleCryptPassDart get _cryptPass => _cryptPassFn ??= _openLib()
      .lookup<ffi.NativeFunction<_BleCryptPassNative>>(
          'inkframe_ble_crypt_pass')
      .asFunction<_BleCryptPassDart>();

  /// Render RGBA canvas into native preview RGBA + 1..4 packed E-Ink pass planes.
  static ({Uint8List previewRgba, List<Uint8List> passes}) renderFrame({
    required Uint8List rgbaIn,
    required int width,
    required int height,
    required int photoX0,
    required int photoY0,
    required int photoX1,
    required int photoY1,
    required int colorMode,
    required int preset,
    required int kernel,
    required int denoise,
    required int lightProfile,
    required bool grayscale,
    required bool antiSpeckle,
    required int rotation,
    required double exposure,
    required double contrast,
    required double saturation,
    required double sharpness,
    required double warmth,
    required double dotGain,
    required double shadows,
    required double localContrast,
  }) {
    final maxPasses = colorMode + 1;
    final rgbaLen = width * height * 4;
    if (rgbaIn.length < rgbaLen) {
      throw ArgumentError('RGBA input buffer too small');
    }

    final inPtr = calloc<ffi.Uint8>(rgbaLen);
    final prevPtr = calloc<ffi.Uint8>(rgbaLen);
    final passPtr = calloc<ffi.Uint8>(maxPasses * frameByteCount);
    final countPtr = calloc<ffi.Int32>(1);

    try {
      inPtr.asTypedList(rgbaLen).setAll(0, rgbaIn.sublist(0, rgbaLen));
      final rc = _renderFrame(
        inPtr,
        width,
        height,
        photoX0,
        photoY0,
        photoX1,
        photoY1,
        colorMode,
        preset,
        kernel,
        denoise,
        lightProfile,
        grayscale ? 1 : 0,
        antiSpeckle ? 1 : 0,
        rotation,
        exposure,
        contrast,
        saturation,
        sharpness,
        warmth,
        dotGain,
        shadows,
        localContrast,
        prevPtr,
        passPtr,
        countPtr,
      );
      if (rc != 0) {
        throw StateError('原生色算引擎渲染失败 (code=$rc)');
      }
      final passCount = countPtr.value;
      final previewRgba = Uint8List.fromList(prevPtr.asTypedList(rgbaLen));
      final allPasses = passPtr.asTypedList(passCount * frameByteCount);
      final passes = List<Uint8List>.generate(
        passCount,
        (i) => Uint8List.fromList(
          allPasses.sublist(i * frameByteCount, (i + 1) * frameByteCount),
        ),
      );
      return (previewRgba: previewRgba, passes: passes);
    } finally {
      calloc.free(inPtr);
      calloc.free(prevPtr);
      calloc.free(passPtr);
      calloc.free(countPtr);
    }
  }

  /// Verify ESP32-C5 BLE challenge-response HMAC-SHA256 hardware signature.
  static bool verifyBleAuth({
    required Uint8List nonce,
    required Uint8List macAscii,
    required Uint8List sig,
  }) {
    if (nonce.isEmpty || macAscii.isEmpty || sig.length != 32) return false;
    final noncePtr = calloc<ffi.Uint8>(nonce.length);
    final macPtr = calloc<ffi.Uint8>(macAscii.length);
    final sigPtr = calloc<ffi.Uint8>(32);
    try {
      noncePtr.asTypedList(nonce.length).setAll(0, nonce);
      macPtr.asTypedList(macAscii.length).setAll(0, macAscii);
      sigPtr.asTypedList(32).setAll(0, sig);
      return _verifyAuth(
            noncePtr,
            nonce.length,
            macPtr,
            macAscii.length,
            sigPtr,
            32,
          ) ==
          1;
    } finally {
      calloc.free(noncePtr);
      calloc.free(macPtr);
      calloc.free(sigPtr);
    }
  }

  /// Encrypt or decrypt a BLE Pass 1..3 stream payload using session SHA256-CTR.
  static Uint8List cryptBlePass({
    required Uint8List nonce,
    required Uint8List macAscii,
    required int passIdx,
    required Uint8List payload,
  }) {
    if (payload.isEmpty) return Uint8List(0);
    final noncePtr = calloc<ffi.Uint8>(nonce.length);
    final macPtr = calloc<ffi.Uint8>(macAscii.length);
    final dataPtr = calloc<ffi.Uint8>(payload.length);
    try {
      noncePtr.asTypedList(nonce.length).setAll(0, nonce);
      macPtr.asTypedList(macAscii.length).setAll(0, macAscii);
      dataPtr.asTypedList(payload.length).setAll(0, payload);
      final rc = _cryptPass(
        noncePtr,
        nonce.length,
        macPtr,
        macAscii.length,
        passIdx,
        dataPtr,
        payload.length,
      );
      if (rc != 0) {
        throw StateError('BLE 通道加密失败 (code=$rc)');
      }
      return Uint8List.fromList(dataPtr.asTypedList(payload.length));
    } finally {
      calloc.free(noncePtr);
      calloc.free(macPtr);
      calloc.free(dataPtr);
    }
  }
}
