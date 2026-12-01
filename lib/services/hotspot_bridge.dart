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
}
