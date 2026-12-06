import 'package:flutter/services.dart';

enum HotspotJoinStatus {
  connected,
  unsupported,
  cancelled,
  failed,
}

class HotspotJoinResult {
  const HotspotJoinResult(this.status, [this.message = '']);
  final HotspotJoinStatus status;
  final String message;
}

/// Native OS Wi-Fi hotspot join bridge:
/// - Android 10+ (API 29+): WifiNetworkSpecifier + ConnectivityManager.requestNetwork
///   (pops native OS "Connect to InkFrame-E6?" dialog and binds process sockets to AP)
/// - iOS 11+: NEHotspotConfigurationManager.shared.apply
///   (pops native OS '"InkFrame" Wants to Join Wi-Fi Network "InkFrame-E6"?' dialog
///    when signed with paid Apple Developer HotspotConfiguration entitlement;
///    gracefully returns `unsupported` on free Apple ID sideload builds)
class WifiHttpResponse {
  const WifiHttpResponse({
    required this.ok,
    required this.status,
    required this.body,
    this.error = '',
    this.code = 0,
  });

  final bool ok;
  final int status;
  final String body;
  final String error;
  final int code;
}

class HotspotBridge {
  static const MethodChannel _ch = MethodChannel('com.robotsoftwarelab.inkframe/hotspot');

  static Future<HotspotJoinResult> joinHotspot(String ssid, {String? password}) async {
    try {
      final res = await _ch.invokeMapMethod<String, dynamic>('joinHotspot', {
        'ssid': ssid,
        if (password != null && password.isNotEmpty) 'password': password,
      });
      final st = res?['status'] as String? ?? 'failed';
      final msg = res?['message'] as String? ?? '';
      switch (st) {
        case 'connected':
          return HotspotJoinResult(HotspotJoinStatus.connected, msg);
        case 'unsupported':
          return HotspotJoinResult(HotspotJoinStatus.unsupported, msg);
        case 'cancelled':
          return HotspotJoinResult(HotspotJoinStatus.cancelled, msg);
        default:
          return HotspotJoinResult(HotspotJoinStatus.failed, msg);
      }
    } on MissingPluginException {
      return const HotspotJoinResult(HotspotJoinStatus.unsupported, 'native bridge unavailable');
    } catch (e) {
      return HotspotJoinResult(HotspotJoinStatus.failed, '$e');
    }
  }

  static Future<void> leaveHotspot(String ssid) async {
    try {
      await _ch.invokeMethod<void>('leaveHotspot', {'ssid': ssid});
    } catch (_) {}
  }

  static Future<void> openWifiSettings() async {
    try {
      await _ch.invokeMethod<void>('openWifiSettings');
    } catch (_) {}
  }

  /// iOS-only Wi-Fi-bound HTTP request (`URLSession` with `allowsCellularAccess = false`)
  /// so requests to internet-less SoftAP `192.168.4.1` are never hijacked by 5G cellular.
  static Future<WifiHttpResponse> wifiHttp({
    required String method,
    required Uri uri,
    Map<String, String>? headers,
    Uint8List? body,
    int timeoutMs = 8000,
  }) async {
    try {
      final res = await _ch.invokeMapMethod<String, dynamic>('wifiHttp', {
        'method': method,
        'url': uri.toString(),
        'timeoutMs': timeoutMs,
        if (headers != null && headers.isNotEmpty) 'headers': headers,
        if (body != null && body.isNotEmpty) 'body': body,
      });
      return WifiHttpResponse(
        ok: res?['ok'] == true,
        status: (res?['status'] as num?)?.toInt() ?? 0,
        body: (res?['body'] as String?) ?? '',
        error: (res?['error'] as String?) ?? '',
        code: (res?['code'] as num?)?.toInt() ?? 0,
      );
    } catch (e) {
      return WifiHttpResponse(ok: false, status: 0, body: '', error: '$e');
    }
  }
}
