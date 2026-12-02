import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'inkframe_album_http.dart';
import 'inkframe_core_ffi.dart';
import 'inkframe_pipeline.dart';
import 'release_service.dart';

class InkFrameStatus {
  const InkFrameStatus({
    required this.fw,
    required this.ver,
    required this.slot,
    required this.ota,
    required this.otaMax,
    required this.lut54,
    required this.lut102,
    required this.speed,
    required this.fmCapable,
    required this.fastMono,
    required this.authV,
    required this.encOta,
    required this.bleAlbum,
    required this.bindV,
    required this.bound,
    required this.connBound,
    required this.mac,
    required this.w,
    required this.h,
    required this.frame,
    required this.rot,
    required this.mtu,
    required this.rle,
    required this.busy,
    required this.soc,
    required this.vbat,
    required this.vbus,
    required this.chg,
    required this.rtc,
    required this.tf,
    required this.wifi,
    required this.ip,
    required this.ssid,
  });

  factory InkFrameStatus.fromJson(Map<String, dynamic> j) => InkFrameStatus(
        fw: (j['fw'] ?? '').toString(),
        ver: (j['ver'] ?? '').toString(),
        slot: (j['slot'] ?? '').toString(),
        ota: j['ota'] == true,
        otaMax: (j['ota_max'] as num?)?.toInt() ?? 1900544,
        lut54: j['lut54'] == true,
        lut102: j['lut102'] == true,
        speed: j['speed'] == true,
        fmCapable: j['fmv'] == true,
        fastMono: j['fm'] == true,
        authV: (j['auth_v'] as num?)?.toInt() ?? 0,
        encOta: j['enc_ota'] == true,
        bleAlbum: j['ble_album'] == true,
        bindV: (j['bind_v'] as num?)?.toInt() ?? 0,
        bound: j['bound'] == true,
        connBound: j['conn_bound'] == true,
        mac: (j['mac'] ?? '').toString(),
        w: (j['w'] as num?)?.toInt() ?? 480,
        h: (j['h'] as num?)?.toInt() ?? 720,
        frame: (j['frame'] as num?)?.toInt() ?? 172800,
        rot: (j['rot'] as num?)?.toInt() ?? 0,
        mtu: (j['mtu'] as num?)?.toInt() ?? 23,
        rle: j['rle'] == true,
        busy: j['busy'] == true,
        soc: (j['soc'] as num?)?.toInt() ?? 0,
        vbat: (j['vbat'] as num?)?.toInt() ?? 0,
        vbus: j['vbus'] == true,
        chg: (j['chg'] ?? '').toString(),
        rtc: (j['rtc'] ?? '').toString(),
        tf: j['tf'] == true,
        wifi: (j['wifi'] ?? '').toString(),
        ip: (j['ip'] ?? '').toString(),
        ssid: (j['ssid'] ?? '').toString(),
      );

  final String fw, ver, slot, chg, rtc, wifi, ip, ssid, mac;
  final int otaMax, authV, bindV, w, h, frame, rot, mtu, soc, vbat;
  /// fmCapable: firmware has the fast B/W waveform; fastMono: glass currently holds a pure B/W image (safe to use it).
  final bool ota, lut54, lut102, speed, fmCapable, fastMono, encOta, bleAlbum, bound, connBound, rle, busy, vbus, tf;
}

class NearbyFrame {
  const NearbyFrame({
    required this.device,
    required this.name,
    required this.rssi,
  });

  final BluetoothDevice device;
  final String name;
  final int rssi;
}

enum BleConnPhase { idle, scanning, connecting, ready, disconnected }

enum BleTransferPhase { idle, requestingReady, uploading, refreshing, done, failed }

class InkFrameBleClient extends ChangeNotifier {
  static final Guid serviceUuid = Guid('4855454c-0001-4c45-4146-4f535054454b');
  static final Guid ctrlUuid = Guid('4855454c-0002-4c45-4146-4f535054454b');
  static final Guid dataUuid = Guid('4855454c-0003-4c45-4146-4f535054454b');
  static final Guid infoUuid = Guid('4855454c-0004-4c45-4146-4f535054454b');

  static const String _prefAutoConnect = 'inkframe_auto_connect_ble';
  static const String _prefBoundId = 'inkframe_bound_remote_id';
  static const String _prefBoundMac = 'inkframe_bound_mac';
  static const String _prefBoundName = 'inkframe_bound_name';
  static const String _prefBoundToken = 'inkframe_bound_token';

  BleConnPhase connPhase = BleConnPhase.idle;
  String connDetail = '未绑定相框';
  BleTransferPhase transferPhase = BleTransferPhase.idle;
  String transferDetail = '';
  double uploadProgress = 0.0;
  double speedKBps = 0.0;
  bool autoConnect = true;
  bool _initialized = false;

  String? boundRemoteId;
  String? boundMac;
  String? boundName;
  String? boundToken;
  bool get isBound =>
      boundToken != null &&
      boundToken!.isNotEmpty &&
      boundRemoteId != null &&
      boundRemoteId!.isNotEmpty;

  InkFrameStatus? status;
  String deviceName = 'InkFrame';
  int? rssi;
  final List<String> logs = [];

  BluetoothDevice? _device;
  BluetoothCharacteristic? _ctrlChar;
  BluetoothCharacteristic? _dataChar;
  BluetoothCharacteristic? _infoChar;

  StreamSubscription<List<ScanResult>>? _scanSub;
  StreamSubscription<BluetoothConnectionState>? _connSub;
  StreamSubscription<List<int>>? _notifySub;

  int _ackedBytes = 0;
  Completer<void>? _ackWaiter;
  final List<Map<String, dynamic>> _evtQueue = [];
  Completer<Map<String, dynamic>>? _evtWaiter;
  bool _abortRequested = false;

  bool hardwareVerified = false;
  Uint8List? _authNonce;
  Uint8List? _authMacAscii;

  bool get isConnected => connPhase == BleConnPhase.ready;
  bool get isConnecting =>
      connPhase == BleConnPhase.scanning || connPhase == BleConnPhase.connecting;
  bool get isBusy =>
      transferPhase == BleTransferPhase.requestingReady ||
      transferPhase == BleTransferPhase.uploading ||
      transferPhase == BleTransferPhase.refreshing;

  /// Loads persisted binding & settings. Auto-connects ONLY if already bound to a frame!
  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      autoConnect = prefs.getBool(_prefAutoConnect) ?? true;
      boundRemoteId = prefs.getString(_prefBoundId);
      boundMac = prefs.getString(_prefBoundMac);
      boundName = prefs.getString(_prefBoundName);
      boundToken = prefs.getString(_prefBoundToken);
      if (boundName != null && boundName!.isNotEmpty) {
        deviceName = boundName!;
      }
      connDetail = isBound ? '准备连接 $deviceName…' : '未绑定相框';
    } catch (_) {
      autoConnect = true;
    }
    notifyListeners();
    if (isBound && autoConnect) {
      unawaited(scanAndConnect(silentIfUnavailable: true));
    }
  }

  Future<void> _saveBinding({
    required String remoteId,
    required String mac,
    required String name,
    required String token,
  }) async {
    boundRemoteId = remoteId;
    boundMac = mac;
    boundName = name;
    boundToken = token;
    deviceName = name;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefBoundId, remoteId);
      await prefs.setString(_prefBoundMac, mac);
      await prefs.setString(_prefBoundName, name);
      await prefs.setString(_prefBoundToken, token);
    } catch (_) {}
    notifyListeners();
  }

  Future<void> _clearLocalBinding() async {
    boundRemoteId = null;
    boundMac = null;
    boundName = null;
    boundToken = null;
    deviceName = 'InkFrame';
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_prefBoundId);
      await prefs.remove(_prefBoundMac);
      await prefs.remove(_prefBoundName);
      await prefs.remove(_prefBoundToken);
    } catch (_) {}
    notifyListeners();
  }

  static String _randomHex(int bytes) {
    final rng = math.Random.secure();
    final sb = StringBuffer();
    for (int i = 0; i < bytes; i++) {
      sb.write(rng.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return sb.toString();
  }

  Future<void> setAutoConnect(bool enabled) async {
    autoConnect = enabled;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_prefAutoConnect, enabled);
    } catch (_) {}
  }

  void _log(String msg) {
    final now = DateTime.now();
    final ts =
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}:${now.second.toString().padLeft(2, '0')}';
    logs.add('[$ts] $msg');
    if (logs.length > 80) logs.removeRange(0, logs.length - 80);
    notifyListeners();
  }

  Future<bool> _ensurePermissions() async {
    if (Platform.isAndroid) {
      final statuses = await [
        Permission.bluetoothScan,
        Permission.bluetoothConnect,
        Permission.locationWhenInUse,
      ].request();
      final scanOk = statuses[Permission.bluetoothScan]?.isGranted ?? true;
      final connOk = statuses[Permission.bluetoothConnect]?.isGranted ?? true;
      if (!scanOk || !connOk) {
        connPhase = BleConnPhase.disconnected;
        connDetail = '请在系统设置中授予蓝牙扫描与连接权限';
        _log(connDetail);
        notifyListeners();
        return false;
      }
    }
    return true;
  }

  /// Waits for iOS CoreBluetooth / Android BLE adapter to finish cold boot (unknown -> on).
  /// Without this, the very first scan right after app launch fails on iOS.
  Future<bool> _ensureAdapterOn({bool silent = false}) async {
    final cur = FlutterBluePlus.adapterStateNow;
    if (cur == BluetoothAdapterState.on) return true;
    if (cur == BluetoothAdapterState.off ||
        cur == BluetoothAdapterState.unauthorized) {
      if (!silent) {
        connPhase = BleConnPhase.disconnected;
        connDetail = cur == BluetoothAdapterState.unauthorized
            ? '请在系统设置中允许 InkFrame 使用蓝牙'
            : '请先开启手机蓝牙';
        _log(connDetail);
        notifyListeners();
      }
      return false;
    }

    connPhase = BleConnPhase.scanning;
    connDetail = '正在初始化蓝牙…';
    notifyListeners();
    try {
      final st = await FlutterBluePlus.adapterState
          .where((s) =>
              s != BluetoothAdapterState.unknown &&
              s != BluetoothAdapterState.turningOn)
          .first
          .timeout(const Duration(seconds: 5));
      if (st == BluetoothAdapterState.on) {
        // Give iOS CBCentralManager a tiny settle tick after turning on.
        if (Platform.isIOS) {
          await Future.delayed(const Duration(milliseconds: 150));
        }
        return true;
      }
      if (!silent) {
        connPhase = BleConnPhase.disconnected;
        connDetail = st == BluetoothAdapterState.unauthorized
            ? '请在系统设置中允许 InkFrame 使用蓝牙'
            : '请先开启手机蓝牙';
        _log(connDetail);
        notifyListeners();
      } else {
        connPhase = BleConnPhase.idle;
        connDetail = '未连接';
        notifyListeners();
      }
      return false;
    } catch (_) {
      final ok = FlutterBluePlus.adapterStateNow == BluetoothAdapterState.on;
      if (!ok && !silent) {
        connPhase = BleConnPhase.disconnected;
        connDetail = '蓝牙初始化超时，请重试';
        _log(connDetail);
        notifyListeners();
      }
      return ok;
    }
  }

  /// Reconnects ONLY to the already-bound frame. Never connects to unbound frames automatically.
  Future<void> scanAndConnect({bool silentIfUnavailable = false}) async {
    if (!isBound) {
      connPhase = BleConnPhase.idle;
      connDetail = '请先绑定相框';
      notifyListeners();
      return;
    }
    if (isConnected || isConnecting) return;
    if (!await _ensurePermissions()) return;
    if (!await _ensureAdapterOn(silent: silentIfUnavailable)) return;

    await _scanSub?.cancel();
    connPhase = BleConnPhase.scanning;
    connDetail = '正在寻找已绑定的 ${boundName ?? "InkFrame"}…';
    _log(connDetail);
    notifyListeners();

    try {
      bool matchesBound(BluetoothDevice d, String advName) {
        if (d.remoteId.str == boundRemoteId) return true;
        final n = advName.isNotEmpty ? advName : d.platformName;
        if (boundName != null && boundName!.isNotEmpty && n == boundName) return true;
        return false;
      }

      // Reuse already-connected iOS/Android system peripheral ONLY if it is our bound device.
      try {
        final sysDevs = await FlutterBluePlus.systemDevices([serviceUuid]);
        for (final d in sysDevs) {
          if (matchesBound(d, d.platformName)) {
            deviceName = d.platformName.isNotEmpty ? d.platformName : (boundName ?? 'InkFrame');
            await _connectDevice(d, verifyBinding: true);
            return;
          }
        }
      } catch (_) {}

      final foundCompleter = Completer<BluetoothDevice?>();

      _scanSub = FlutterBluePlus.scanResults.listen((results) {
        for (final r in results) {
          final advName = r.advertisementData.advName;
          final platName = r.device.platformName;
          final name = advName.isNotEmpty ? advName : platName;
          if (matchesBound(r.device, name)) {
            deviceName = name.isNotEmpty ? name : (boundName ?? 'InkFrame');
            rssi = r.rssi;
            if (!foundCompleter.isCompleted) {
              foundCompleter.complete(r.device);
            }
            break;
          }
        }
      });

      await FlutterBluePlus.startScan(
        withServices: [serviceUuid],
        timeout: const Duration(seconds: 8),
      );

      final target = await foundCompleter.future
          .timeout(const Duration(seconds: 9), onTimeout: () => null);
      await FlutterBluePlus.stopScan();
      await _scanSub?.cancel();

      if (target == null) {
        connPhase = silentIfUnavailable ? BleConnPhase.idle : BleConnPhase.disconnected;
        connDetail = silentIfUnavailable ? '未发现已绑定的相框' : '未找到已绑定的相框，请确认已开机';
        _log(connDetail);
        notifyListeners();
        return;
      }

      await Future.delayed(const Duration(milliseconds: 220));
      await _connectDevice(target, verifyBinding: true);
    } catch (e) {
      connPhase = BleConnPhase.disconnected;
      connDetail = '连接失败：$e';
      _log(connDetail);
      notifyListeners();
    }
  }

  /// Scan for all currently advertising (unconnected) InkFrame devices without auto-connecting.
  Future<void> startDiscoverNearby(void Function(List<NearbyFrame> devices) onUpdate) async {
    if (!await _ensurePermissions()) return;
    if (!await _ensureAdapterOn(silent: false)) return;
    await _scanSub?.cancel();
    final found = <String, NearbyFrame>{};

    _scanSub = FlutterBluePlus.scanResults.listen((results) {
      bool changed = false;
      for (final r in results) {
        final advName = r.advertisementData.advName;
        final platName = r.device.platformName;
        final name = advName.isNotEmpty ? advName : platName;
        final hasSvc = r.advertisementData.serviceUuids.contains(serviceUuid);
        if (hasSvc || name.startsWith('InkFrame') || name.startsWith('HueLeaf')) {
          final id = r.device.remoteId.str;
          found[id] = NearbyFrame(
            device: r.device,
            name: name.isNotEmpty ? name : 'InkFrame',
            rssi: r.rssi,
          );
          changed = true;
        }
      }
      if (changed) {
        final list = found.values.toList()..sort((a, b) => b.rssi.compareTo(a.rssi));
        onUpdate(list);
      }
    });

    await FlutterBluePlus.startScan(
      withServices: [serviceUuid],
      timeout: const Duration(seconds: 15),
    );
  }

  Future<void> stopDiscoverNearby() async {
    await FlutterBluePlus.stopScan();
    await _scanSub?.cancel();
    _scanSub = null;
  }

  /// Interactive binding flow: connects to selected nearby frame, requests physical button confirmation,
  /// saves owner binding locally on `bind_ok`, and unlocks the session immediately.
  Future<bool> bindNearbyDevice(
    NearbyFrame target, {
    required void Function(int timeoutSec) onWaitButton,
    required void Function(String message) onError,
  }) async {
    await stopDiscoverNearby();
    if (isConnected) {
      await disconnect();
    }
    deviceName = target.name;
    rssi = target.rssi;

    final connected = await _connectDevice(target.device, verifyBinding: false);
    if (!connected) {
      onError('未能连接到 ${target.name}，请重试');
      return false;
    }

    final token = _randomHex(16);
    try {
      _evtQueue.clear();
      await sendCtrl({'cmd': 'bind_req', 'token': token});
      final waitEvt = await _waitForEvent({'bind_wait_btn'}, const Duration(seconds: 8));
      if (waitEvt['evt'] != 'bind_wait_btn') {
        throw StateError(waitEvt['msg']?.toString() ?? '设备不支持绑定');
      }
      final timeoutSec = (waitEvt['timeout'] as num?)?.toInt() ?? 30;
      onWaitButton(timeoutSec);

      final res = await _waitForEvent(
        {'bind_ok', 'bind_timeout', 'bind_cancelled'},
        Duration(seconds: timeoutSec + 5),
      );
      final kind = res['evt']?.toString() ?? '';
      if (kind == 'bind_ok') {
        final mac = (res['mac'] ?? status?.mac ?? '').toString();
        final confirmedName = (res['name'] ?? target.name).toString();
        await _saveBinding(
          remoteId: target.device.remoteId.str,
          mac: mac,
          name: confirmedName.isNotEmpty ? confirmedName : target.name,
          token: token,
        );
        connPhase = BleConnPhase.ready;
        connDetail = '已连接';
        await refreshStatus();
        if ((status?.authV ?? 0) >= 1) {
          await _performHardwareAuth();
        }
        notifyListeners();
        return true;
      } else if (kind == 'bind_timeout') {
        onError('等待按键确认超时，请重试');
      } else if (kind == 'bind_cancelled') {
        onError('已取消绑定');
      } else {
        onError(res['msg']?.toString() ?? '绑定失败');
      }
    } catch (e) {
      _log('绑定流程异常：$e');
      onError('绑定未完成，请重试');
    }

    await disconnect();
    return false;
  }

  Future<void> cancelPendingBind() async {
    try {
      if (_ctrlChar != null) {
        await sendCtrl({'cmd': 'bind_cancel'});
      }
    } catch (_) {}
    await disconnect();
  }

  Future<void> unbindDevice() async {
    try {
      if (isConnected && boundToken != null) {
        _evtQueue.clear();
        await sendCtrl({'cmd': 'unbind', 'token': boundToken});
        await _waitForEvent({'unbind_ok'}, const Duration(seconds: 5)).catchError((_) => <String, dynamic>{});
      }
    } catch (_) {}
    await _clearLocalBinding();
    await disconnect();
    connPhase = BleConnPhase.idle;
    connDetail = '未绑定相框';
    notifyListeners();
  }

  Future<bool> _connectDevice(BluetoothDevice device, {required bool verifyBinding}) async {
    _device = device;
    connPhase = BleConnPhase.connecting;
    connDetail = '正在连接 $deviceName…';
    _log('发现 $deviceName (RSSI ${rssi ?? 0} dBm)，正在连接…');
    notifyListeners();

    Object? lastErr;
    for (int attempt = 1; attempt <= 2; attempt++) {
      try {
        await _connSub?.cancel();
        await _notifySub?.cancel();

        await device.connect(
          timeout: const Duration(seconds: 12),
          autoConnect: false,
        );

        await Future.delayed(Duration(milliseconds: Platform.isIOS ? 280 : 120));

        if (Platform.isAndroid) {
          try {
            await device.requestMtu(512);
            await device.requestConnectionPriority(
              connectionPriorityRequest: ConnectionPriority.high,
            );
          } catch (e) {
            _log('Android MTU/优先级协商提示：$e');
          }
        }

        final services = await device.discoverServices();
        BluetoothService? targetSvc;
        for (final s in services) {
          if (s.uuid == serviceUuid) {
            targetSvc = s;
            break;
          }
        }
        if (targetSvc == null) {
          throw StateError('未找到 InkFrame BLE 服务');
        }

        BluetoothCharacteristic? ctrl, data, info;
        for (final c in targetSvc.characteristics) {
          if (c.uuid == ctrlUuid) ctrl = c;
          if (c.uuid == dataUuid) data = c;
          if (c.uuid == infoUuid) info = c;
        }
        if (ctrl == null || data == null || info == null) {
          throw StateError('缺少必要 GATT 特征');
        }
        _ctrlChar = ctrl;
        _dataChar = data;
        _infoChar = info;

        await _ctrlChar!.setNotifyValue(true);
        _notifySub = _ctrlChar!.onValueReceived.listen(_onCtrlNotify);

        _connSub = device.connectionState.listen((state) {
          if (state == BluetoothConnectionState.disconnected &&
              connPhase == BleConnPhase.ready) {
            _handleDisconnect('相框连接已断开');
          }
        });

        await refreshStatus();

        if (verifyBinding) {
          if ((status?.bindV ?? 0) >= 1) {
            _evtQueue.clear();
            await sendCtrl({'cmd': 'bind_check', 'token': boundToken ?? ''});
            final chk = await _waitForEvent({'bind_ok', 'bind_mismatch'}, const Duration(seconds: 8));
            if (chk['evt'] != 'bind_ok') {
              _log('绑定凭证不匹配，已自动清除本地旧绑定');
              await _clearLocalBinding();
              await disconnect();
              connPhase = BleConnPhase.idle;
              connDetail = '相框已重置或绑定其他手机，请重新绑定';
              notifyListeners();
              return false;
            }
          }
          connPhase = BleConnPhase.ready;
          connDetail = '已连接';
          _log('已连接并验证绑定！MTU=${device.mtuNow}B (attempt $attempt)');
          if ((status?.authV ?? 0) >= 1) {
            await _performHardwareAuth();
          }
          notifyListeners();
        }
        return true;
      } catch (e) {
        lastErr = e;
        _log('连接尝试 $attempt 失败：$e${attempt == 1 ? '，自动重试…' : ''}');
        try {
          await device.disconnect();
        } catch (_) {}
        if (attempt == 1) {
          await Future.delayed(const Duration(milliseconds: 450));
        }
      }
    }

    _handleDisconnect('连接失败：$lastErr');
    return false;
  }

  void _handleDisconnect(String reason) {
    _ctrlChar = null;
    _dataChar = null;
    _infoChar = null;
    hardwareVerified = false;
    _authNonce = null;
    _authMacAscii = null;
    _abortRequested = true;
    if (_ackWaiter != null && !_ackWaiter!.isCompleted) {
      _ackWaiter!.completeError(StateError(reason));
    }
    if (_evtWaiter != null && !_evtWaiter!.isCompleted) {
      _evtWaiter!.completeError(StateError(reason));
    }
    connPhase = BleConnPhase.disconnected;
    connDetail = reason;
    if (isBusy) {
      transferPhase = BleTransferPhase.failed;
      transferDetail = reason;
    }
    _log(reason);
    notifyListeners();
  }

  Future<void> disconnect() async {
    await FlutterBluePlus.stopScan();
    await _notifySub?.cancel();
    await _connSub?.cancel();
    if (_device != null) {
      try {
        await _device!.disconnect();
      } catch (_) {}
    }
    _device = null;
    _ctrlChar = null;
    _dataChar = null;
    _infoChar = null;
    hardwareVerified = false;
    _authNonce = null;
    _authMacAscii = null;
    connPhase = BleConnPhase.idle;
    connDetail = '未连接';
    _log('已断开连接');
    notifyListeners();
  }

  Future<void> refreshStatus() async {
    if (_infoChar == null) return;
    try {
      final raw = await _infoChar!.read();
      final text = utf8.decode(raw, allowMalformed: true);
      final map = jsonDecode(text) as Map<String, dynamic>;
      status = InkFrameStatus.fromJson(map);
      notifyListeners();
    } catch (e) {
      _log('读取状态失败：$e');
    }
  }

  void _onCtrlNotify(List<int> raw) {
    final text = utf8.decode(raw, allowMalformed: true);
    Map<String, dynamic> obj;
    try {
      obj = jsonDecode(text) as Map<String, dynamic>;
    } catch (_) {
      return;
    }
    final evt = obj['evt']?.toString() ?? '';
    if (evt == 'ack') {
      final b = (obj['bytes'] as num?)?.toInt() ?? 0;
      if (b > _ackedBytes) _ackedBytes = b;
      if (_ackWaiter != null && !_ackWaiter!.isCompleted) {
        _ackWaiter!.complete();
      }
      return;
    }

    _log('← $text');
    if (evt == 'status') {
      status = InkFrameStatus.fromJson(obj);
      notifyListeners();
    }
    if (_evtWaiter != null && !_evtWaiter!.isCompleted) {
      final w = _evtWaiter!;
      _evtWaiter = null;
      w.complete(obj);
    } else {
      _evtQueue.add(obj);
    }
  }

  Future<Map<String, dynamic>> _waitEvent(Duration timeout) async {
    if (_evtQueue.isNotEmpty) return _evtQueue.removeAt(0);
    final c = Completer<Map<String, dynamic>>();
    _evtWaiter = c;
    return c.future.timeout(timeout, onTimeout: () {
      if (_evtWaiter == c) _evtWaiter = null;
      throw TimeoutException('等待设备事件超时');
    });
  }

  Future<void> _waitAck(Duration timeout) async {
    final c = Completer<void>();
    _ackWaiter = c;
    return c.future.timeout(timeout, onTimeout: () {
      if (_ackWaiter == c) _ackWaiter = null;
      throw TimeoutException('等待流控 ACK 超时');
    });
  }

  Future<void> sendCtrl(Map<String, dynamic> cmd) async {
    if (_ctrlChar == null) return;
    final str = jsonEncode(cmd);
    _log('→ $str');
    await _ctrlChar!.write(utf8.encode(str), withoutResponse: false);
  }

  Future<void> syncTime() async {
    await sendCtrl({
      'cmd': 'time',
      'epoch': DateTime.now().millisecondsSinceEpoch ~/ 1000,
    });
    await Future.delayed(const Duration(milliseconds: 500));
    await refreshStatus();
  }

  Future<void> configureWiFi(String ssid, String pass) =>
      sendCtrl({'cmd': 'wifi', 'ssid': ssid, 'pass': pass});

  Future<void> addBackupWiFi(String ssid, String pass) =>
      sendCtrl({'cmd': 'wifi_add', 'ssid': ssid, 'pass': pass});

  Future<void> enterAPMode() async {
    await sendCtrl({'cmd': 'ap'});
    await Future.delayed(const Duration(milliseconds: 800));
    await refreshStatus();
  }

  Future<void> disableWiFi() async {
    await sendCtrl({'cmd': 'wifi_off'});
    await Future.delayed(const Duration(milliseconds: 300));
    await refreshStatus();
  }

  Future<void> clearScreen() => sendCtrl({'cmd': 'clear'});
  Future<void> showQR() => sendCtrl({'cmd': 'qr'});
  Future<void> reboot() => sendCtrl({'cmd': 'reboot'});

  static Uint8List? _hexToBytes(String hex) {
    if (hex.length.isOdd) return null;
    final out = Uint8List(hex.length ~/ 2);
    for (int i = 0; i < out.length; i++) {
      final v = int.tryParse(hex.substring(i * 2, i * 2 + 2), radix: 16);
      if (v == null) return null;
      out[i] = v;
    }
    return out;
  }

  Future<bool> _performHardwareAuth() async {
    if (_ctrlChar == null) return false;
    hardwareVerified = false;
    _authNonce = null;
    _authMacAscii = null;
    try {
      final rng = math.Random.secure();
      final nonce = Uint8List.fromList(List<int>.generate(16, (_) => rng.nextInt(256)));
      final nonceHex = nonce.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
      _evtQueue.clear();
      await sendCtrl({'cmd': 'auth', 'nonce': nonceHex});
      final resp = await _waitEvent(const Duration(seconds: 4));
      if (resp['evt'] != 'auth_ok') {
        _log('⚠️ 硬件鉴权被拒绝：$resp');
        return false;
      }
      final mac = (resp['mac'] ?? '').toString();
      final sigHex = (resp['sig'] ?? '').toString();
      final sig = _hexToBytes(sigHex);
      if (mac.isEmpty || sig == null || sig.length != 32) {
        _log('⚠️ 硬件鉴权响应格式异常');
        return false;
      }
      final macAscii = Uint8List.fromList(utf8.encode(mac));
      final ok = InkFrameCoreFfi.verifyBleAuth(
        nonce: nonce,
        macAscii: macAscii,
        sig: sig,
      );
      if (ok) {
        hardwareVerified = true;
        _authNonce = nonce;
        _authMacAscii = macAscii;
        _log('🔒 正版硬件鉴权通过 ($mac)');
      } else {
        _log('⚠️ 硬件鉴权签名不匹配，禁止发送私有色表通道');
      }
      notifyListeners();
      return ok;
    } catch (e) {
      _log('⚠️ 硬件鉴权异常：$e');
      return false;
    }
  }

  Future<void> abortTransfer() async {
    _abortRequested = true;
    try {
      await sendCtrl({'cmd': 'abort'});
    } catch (_) {}
    transferPhase = BleTransferPhase.idle;
    transferDetail = '已中止发送';
    notifyListeners();
  }

  Future<void> sendFrame(Uint8List frameBytes) => sendPasses([frameBytes]);

  /// Clear stale completion/error banner when user selects a new photo.
  void resetTransferUi() {
    if (isBusy) return;
    transferPhase = BleTransferPhase.idle;
    transferDetail = '';
    uploadProgress = 0.0;
    notifyListeners();
  }

  /// Wait for a specific CTRL JSON event type, skipping unrelated stray events (like `status`/`ack`).
  Future<Map<String, dynamic>> _waitForEvent(
    Set<String> expected,
    Duration timeout,
  ) async {
    final deadline = DateTime.now().add(timeout);
    while (true) {
      final rem = deadline.difference(DateTime.now());
      if (rem <= Duration.zero) {
        throw TimeoutException('等待设备响应超时 (${expected.join("/")})');
      }
      final evt = await _waitEvent(rem);
      final kind = evt['evt']?.toString() ?? '';
      if (expected.contains(kind) || kind == 'err') {
        return evt;
      }
    }
  }

  /// Sends 1 pass (6-color OTP6), 2 passes (30-color), 3 passes (54-color), or 4 passes (102-color).
  /// Automatically caches the displayed photo in the device's rolling 20-photo SD cache.
  Future<void> sendPasses(
    List<Uint8List> passes, {
    int speed = 1,
    bool fastMono = false,
    String photoName = 'Photo',
  }) async {
    if (!isConnected || _ctrlChar == null || _dataChar == null) {
      transferPhase = BleTransferPhase.failed;
      transferDetail = '请先点击右上角连接相框';
      notifyListeners();
      return;
    }
    if (passes.isEmpty) return;
    for (final p in passes) {
      if (p.length != InkFramePipeline.frameByteCount) {
        transferPhase = BleTransferPhase.failed;
        transferDetail = '照片数据处理异常，请重新选图';
        _log('帧长度错误：${p.length}');
        notifyListeners();
        return;
      }
    }
    if (isBusy) return;

    final int maxPasses = status?.lut102 == true
        ? 4
        : (status?.lut54 == true ? 3 : 1);
    final effectivePasses = passes.length > maxPasses
        ? passes.sublist(0, maxPasses)
        : passes;

    final bool supportsAuth = (status?.authV ?? 0) >= 1;
    if (effectivePasses.length > 1 && supportsAuth && !hardwareVerified) {
      final ok = await _performHardwareAuth();
      if (!ok) {
        transferPhase = BleTransferPhase.failed;
        transferDetail = '设备验证未通过，请重新连接相框';
        notifyListeners();
        return;
      }
    }

    final safeName = photoName.replaceAll(RegExp(r'[^a-zA-Z0-9_\-\u4e00-\u9fa5]'), '_');
    final finalName = safeName.isEmpty
        ? 'Photo'
        : safeName.substring(0, safeName.length.clamp(0, 24));

    _abortRequested = false;
    final totalSw = Stopwatch()..start();
    int totalRefreshMs = 0;

    try {
      final int nPasses = effectivePasses.length;
      for (int passIdx = 0; passIdx < nPasses; passIdx++) {
        if (_abortRequested) return;
        final frameBytes = effectivePasses[passIdx];
        final passTag = nPasses > 1 ? '[Pass ${passIdx + 1}/$nPasses] ' : '';

        _evtQueue.clear();
        _ackedBytes = 0;
        speedKBps = 0.0;
        transferPhase = BleTransferPhase.requestingReady;
        if (passIdx == 0) {
          uploadProgress = 0.04;
          transferDetail = '正在准备发送到相框…';
        } else {
          uploadProgress = 0.68;
          transferDetail = '正在优化色彩与细节…';
        }
        notifyListeners();

        final fnv = InkFramePipeline.fnv1aHex(frameBytes);
        Uint8List wireBytes = frameBytes;
        final int wirePass = fastMono
            ? 4
            : (nPasses == 2 && passIdx == 1 ? 5 : passIdx);
        final beginCmd = <String, dynamic>{
          'cmd': 'begin',
          'pass': wirePass,
          'bytes': frameBytes.length,
          'fnv': fnv,
          if (!fastMono) 'auto_save': true,
          if (!fastMono && passIdx == 0) 'passes': nPasses,
          if (!fastMono && passIdx == 0) 'name': finalName,
        };
        if (!fastMono && passIdx == 0 && status?.speed == true) {
          beginCmd['speed'] = speed.clamp(0, 2);
        }
        if (status?.rle == true) {
          final comp = InkFramePipeline.rleEncode(frameBytes);
          if (comp.length < frameBytes.length - 2048) {
            wireBytes = comp;
            beginCmd['enc'] = 'rle';
            beginCmd['cbytes'] = comp.length;
            _log('${passTag}RLE 压缩：${frameBytes.length}B → ${comp.length}B (${(100.0 * comp.length / frameBytes.length).toStringAsFixed(1)}%)');
          }
        }
        if (!fastMono &&
            passIdx >= 1 &&
            supportsAuth &&
            hardwareVerified &&
            _authNonce != null &&
            _authMacAscii != null) {
          wireBytes = InkFrameCoreFfi.cryptBlePass(
            nonce: _authNonce!,
            macAscii: _authMacAscii!,
            passIdx: wirePass,
            payload: wireBytes,
          );
          beginCmd['enc_s'] = true;
        }

        await sendCtrl(beginCmd);
        final ready = await _waitForEvent({'ready'}, const Duration(seconds: 10));
        if (ready['evt'] != 'ready') {
          throw StateError('${passTag}设备拒绝接收：$ready');
        }

        final devChunk = (ready['chunk'] as num?)?.toInt() ?? 240;
        final windowLimit = (ready['window'] as num?)?.toInt() ?? 10240;
        final localMtu = (_device?.mtuNow ?? 512) - 3;
        final maxChunk = Platform.isIOS
            ? math.min(devChunk, 495)
            : math.min(math.min(devChunk, localMtu), 495);
        final chunkSize = math.max(20, maxChunk);

        _log('${passTag}BLE 推送 ${wireBytes.length}B (chunk=${chunkSize}B, win=$windowLimit)');
        transferPhase = BleTransferPhase.uploading;
        notifyListeners();

        final sw = Stopwatch()..start();
        int sent = 0;
        int lastUiMs = 0;

        while (sent < wireBytes.length) {
          if (_abortRequested) return;
          while (sent - _ackedBytes >= windowLimit) {
            if (_abortRequested) return;
            if (_evtQueue.isNotEmpty && _evtQueue.first['evt'] == 'err') {
              throw StateError('${passTag}设备中止：${_evtQueue.removeAt(0)['msg']}');
            }
            await _waitAck(const Duration(seconds: 10));
          }

          final batch = <Future<void>>[];
          while (sent < wireBytes.length &&
              batch.length < 4 &&
              (sent - _ackedBytes) + chunkSize <= windowLimit) {
            final end = math.min(sent + chunkSize, wireBytes.length);
            final slice = Uint8List.sublistView(wireBytes, sent, end);
            batch.add(_dataChar!.write(slice, withoutResponse: true, allowLongWrite: false));
            sent = end;
          }
          if (batch.isEmpty) {
            final end = math.min(sent + chunkSize, wireBytes.length);
            final slice = Uint8List.sublistView(wireBytes, sent, end);
            batch.add(_dataChar!.write(slice, withoutResponse: true, allowLongWrite: false));
            sent = end;
          }
          await Future.wait(batch);

          final nowMs = sw.elapsedMilliseconds;
          if (nowMs - lastUiMs >= 90 || sent == wireBytes.length) {
            lastUiMs = nowMs;
            final sec = math.max(0.05, nowMs / 1000.0);
            final p = sent / wireBytes.length;
            speedKBps = (sent / 1024.0) / sec;
            if (nPasses == 1) {
              uploadProgress = 0.05 + p * 0.45;
              transferDetail = '正在发送照片到相框… ${(p * 100).round()}%';
            } else if (passIdx == 0) {
              uploadProgress = 0.05 + p * 0.25;
              transferDetail = '正在发送照片到相框… ${(p * 100).round()}%';
            } else {
              uploadProgress = 0.68 + p * 0.17;
              transferDetail = '正在优化色彩与细节…';
            }
            notifyListeners();
          }
        }

        while (!_abortRequested) {
          final evt = await _waitForEvent({'refresh', 'done'}, const Duration(seconds: 60));
          final kind = evt['evt']?.toString();
          if (kind == 'refresh') {
            final sec = sw.elapsedMilliseconds / 1000.0;
            final wireKBps = sec > 0 ? (wireBytes.length / 1024.0) / sec : 0.0;
            final effKBps = sec > 0 ? (frameBytes.length / 1024.0) / sec : 0.0;
            speedKBps = effKBps;
            _log('${passTag}传输完成 (${sec.toStringAsFixed(2)}s, ${wireKBps.toStringAsFixed(1)} KB/s)，开始刷新');
            transferPhase = BleTransferPhase.refreshing;
            if (passIdx == 0) {
              uploadProgress = nPasses == 1 ? 0.72 : 0.48;
              transferDetail = '相框正在绘制画面，请稍候…';
            } else {
              uploadProgress = 0.92;
              transferDetail = '即将呈现最终画面…';
            }
            notifyListeners();
          } else if (kind == 'done') {
            totalRefreshMs += (evt['refresh_ms'] as num?)?.toInt() ?? 0;
            break;
          } else if (kind == 'err') {
            throw StateError(evt['msg']?.toString() ?? '传输错误');
          }
        }
        if (passIdx + 1 < nPasses) {
          await Future<void>.delayed(const Duration(milliseconds: 60));
        }
      }

      if (!_abortRequested) {
        final totalSec = totalSw.elapsedMilliseconds / 1000.0;
        _log('刷新完成：总耗时 ${totalSec.toStringAsFixed(1)}s（屏幕 ${(totalRefreshMs / 1000.0).toStringAsFixed(1)}s）');
        uploadProgress = 1.0;
        transferPhase = BleTransferPhase.done;
        transferDetail = '已换上新照片（已自动缓存至相册）';
        notifyListeners();
        await refreshStatus();
      }
    } catch (e) {
      if (!_abortRequested) {
        _log('发送失败：$e');
        transferPhase = BleTransferPhase.failed;
        transferDetail = '发送未完成，请保持手机靠近相框后重试';
        notifyListeners();
      }
    }
  }

  Future<void> _streamPassLocked({
    required Uint8List frameBytes,
    required int wirePass,
    required int passIdx,
    required int totalPasses,
    required bool fastMono,
    required int speed,
    required bool albumOnly,
    required bool supportsAuth,
    void Function(String detail, double progress)? onUpdate,
  }) async {
    final passTag = totalPasses > 1 ? '[Pass ${passIdx + 1}/$totalPasses] ' : '';
    _evtQueue.clear();
    _ackedBytes = 0;
    uploadProgress = 0.0;
    speedKBps = 0.0;
    transferPhase = BleTransferPhase.requestingReady;
    transferDetail = '${passTag}等待设备就绪…';
    notifyListeners();

    final fnv = InkFramePipeline.fnv1aHex(frameBytes);
    Uint8List wireBytes = frameBytes;
    final beginCmd = <String, dynamic>{
      'cmd': 'begin',
      'pass': wirePass,
      'bytes': frameBytes.length,
      'fnv': fnv,
      if (albumOnly) 'album_only': true,
    };
    if (!albumOnly && !fastMono && passIdx == 0 && status?.speed == true) {
      beginCmd['speed'] = speed.clamp(0, 2);
    }
    if (status?.rle == true) {
      final comp = InkFramePipeline.rleEncode(frameBytes);
      if (comp.length < frameBytes.length - 2048) {
        wireBytes = comp;
        beginCmd['enc'] = 'rle';
        beginCmd['cbytes'] = comp.length;
      }
    }
    if (!fastMono &&
        passIdx >= 1 &&
        supportsAuth &&
        hardwareVerified &&
        _authNonce != null &&
        _authMacAscii != null) {
      wireBytes = InkFrameCoreFfi.cryptBlePass(
        nonce: _authNonce!,
        macAscii: _authMacAscii!,
        passIdx: wirePass,
        payload: wireBytes,
      );
      beginCmd['enc_s'] = true;
    }

    await sendCtrl(beginCmd);
    final ready = await _waitForEvent({'ready'}, const Duration(seconds: 10));
    if (ready['evt'] != 'ready') {
      throw StateError('${passTag}设备拒绝接收：$ready');
    }

    final devChunk = (ready['chunk'] as num?)?.toInt() ?? 240;
    final windowLimit = (ready['window'] as num?)?.toInt() ?? 10240;
    final localMtu = (_device?.mtuNow ?? 512) - 3;
    final maxChunk = Platform.isIOS
        ? math.min(devChunk, 495)
        : math.min(math.min(devChunk, localMtu), 495);
    final chunkSize = math.max(20, maxChunk);

    transferPhase = BleTransferPhase.uploading;
    notifyListeners();

    final sw = Stopwatch()..start();
    int sent = 0;
    int lastUiMs = 0;

    while (sent < wireBytes.length) {
      if (_abortRequested) return;
      while (sent - _ackedBytes >= windowLimit) {
        if (_abortRequested) return;
        if (_evtQueue.isNotEmpty && _evtQueue.first['evt'] == 'err') {
          throw StateError('${passTag}设备中止：${_evtQueue.removeAt(0)['msg']}');
        }
        await _waitAck(const Duration(seconds: 10));
      }

      final batch = <Future<void>>[];
      while (sent < wireBytes.length &&
          batch.length < 4 &&
          (sent - _ackedBytes) + chunkSize <= windowLimit) {
        final end = math.min(sent + chunkSize, wireBytes.length);
        final slice = Uint8List.sublistView(wireBytes, sent, end);
        batch.add(_dataChar!.write(slice, withoutResponse: true, allowLongWrite: false));
        sent = end;
      }
      if (batch.isEmpty) {
        final end = math.min(sent + chunkSize, wireBytes.length);
        final slice = Uint8List.sublistView(wireBytes, sent, end);
        batch.add(_dataChar!.write(slice, withoutResponse: true, allowLongWrite: false));
        sent = end;
      }
      await Future.wait(batch);

      final nowMs = sw.elapsedMilliseconds;
      if (nowMs - lastUiMs >= 90 || sent == wireBytes.length) {
        lastUiMs = nowMs;
        final sec = math.max(0.05, nowMs / 1000.0);
        final p = sent / wireBytes.length;
        uploadProgress = (passIdx + p) / totalPasses;
        speedKBps = (sent / 1024.0) / sec;
        onUpdate?.call('正在写入相框…', uploadProgress);
        notifyListeners();
      }
    }

    while (!_abortRequested) {
      final evt = await _waitForEvent({'done'}, const Duration(seconds: 60));
      final kind = evt['evt']?.toString();
      if (kind == 'done') {
        break;
      } else if (kind == 'err') {
        throw StateError(evt['msg']?.toString() ?? '传输错误');
      }
    }
  }

  /// Pure-BLE device SD/Flash album list (zero Wi-Fi required).
  Future<AlbumSnapshot> albumListBle() async {
    if (!isConnected || _ctrlChar == null) {
      throw StateError('请先连接相框');
    }
    _evtQueue.clear();
    await sendCtrl({'cmd': 'album_list'});

    String storage = 'flash';
    int maxSlots = 20;
    int activeId = 0;
    int usedKb = 0;
    int totalKb = 0;
    final items = <AlbumItem>[];

    while (true) {
      final evt = await _waitForEvent(
        {'album_meta', 'album_items', 'album_done'},
        const Duration(seconds: 10),
      );
      final kind = evt['evt']?.toString();
      if (kind == 'album_meta') {
        storage = (evt['storage'] as String?) ?? 'flash';
        maxSlots = (evt['max_slots'] as num?)?.toInt() ?? 20;
        activeId = (evt['active_id'] as num?)?.toInt() ?? 0;
        usedKb = (evt['used_kb'] as num?)?.toInt() ?? 0;
        totalKb = (evt['total_kb'] as num?)?.toInt() ?? 0;
      } else if (kind == 'album_items') {
        final raw = (evt['items'] as List<dynamic>? ?? const []);
        for (final e in raw) {
          items.add(AlbumItem.fromJson(e as Map<String, dynamic>));
        }
      } else if (kind == 'album_done') {
        break;
      } else if (kind == 'err') {
        throw StateError(evt['msg']?.toString() ?? '读取相册失败');
      }
    }
    return AlbumSnapshot(
      activeId: activeId,
      usedKb: usedKb,
      totalKb: totalKb,
      storage: storage,
      maxSlots: maxSlots,
      items: items,
    );
  }

  /// Pure-BLE save a rendered photo directly into SD/Flash album without screen flashing.
  Future<int> albumSaveBle({
    required String name,
    required List<Uint8List> passes,
    int speed = 1,
    void Function(String status, double progress)? onProgress,
  }) async {
    if (!isConnected || _ctrlChar == null || _dataChar == null) {
      throw StateError('请先连接相框');
    }
    final bool supportsAuth = (status?.authV ?? 0) >= 1;
    if (passes.length > 1 && supportsAuth && !hardwareVerified) {
      final ok = await _performHardwareAuth();
      if (!ok) throw StateError('设备验证未通过');
    }

    final safeName = name.replaceAll(RegExp(r'[^a-zA-Z0-9_\-\u4e00-\u9fa5]'), '_');
    final finalName = safeName.isEmpty
        ? 'Photo'
        : safeName.substring(0, safeName.length.clamp(0, 24));

    _abortRequested = false;
    _evtQueue.clear();
    onProgress?.call('准备写入…', 0.02);
    await sendCtrl({
      'cmd': 'album_save_begin',
      'name': finalName,
      'passes': passes.length,
      'speed': speed,
    });
    final beg = await _waitForEvent({'album_ok'}, const Duration(seconds: 10));
    if (beg['evt'] != 'album_ok') {
      throw StateError(beg['msg']?.toString() ?? '创建相册条目失败');
    }
    final newId = (beg['id'] as num?)?.toInt() ?? 0;

    try {
      for (int i = 0; i < passes.length; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 80));
        final wirePass = (passes.length == 2 && i == 1) ? 5 : i;
        await _streamPassLocked(
          frameBytes: passes[i],
          wirePass: wirePass,
          passIdx: i,
          totalPasses: passes.length,
          fastMono: false,
          speed: speed,
          albumOnly: true,
          supportsAuth: supportsAuth,
          onUpdate: (msg, p) => onProgress?.call(msg, p),
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 80));
      _evtQueue.clear();
      await sendCtrl({'cmd': 'album_save_commit'});
      final fin = await _waitForEvent({'album_ok'}, const Duration(seconds: 10));
      if (fin['evt'] != 'album_ok') {
        throw StateError(fin['msg']?.toString() ?? '保存失败');
      }
      transferPhase = BleTransferPhase.idle;
      transferDetail = '';
      uploadProgress = 0.0;
      notifyListeners();
      return newId;
    } catch (e) {
      _log('蓝牙存入相册失败：$e');
      transferPhase = BleTransferPhase.failed;
      transferDetail = '存入未完成，请重试';
      notifyListeners();
      rethrow;
    }
  }

  /// Pure-BLE display a stored album photo on the E-Ink screen.
  Future<void> albumShowBle(int id, {bool preview = false}) async {
    if (!isConnected || _ctrlChar == null) throw StateError('请先连接相框');
    _evtQueue.clear();
    await sendCtrl({'cmd': 'album_show', 'id': id, 'preview': preview});
    final evt = await _waitForEvent({'album_ok'}, const Duration(seconds: 60));
    if (evt['evt'] != 'album_ok') {
      throw StateError(evt['msg']?.toString() ?? '切换画面失败');
    }
  }

  /// Pure-BLE delete a stored album photo.
  Future<void> albumDeleteBle(int id) async {
    if (!isConnected || _ctrlChar == null) throw StateError('请先连接相框');
    _evtQueue.clear();
    await sendCtrl({'cmd': 'album_delete', 'id': id});
    final evt = await _waitForEvent({'album_ok'}, const Duration(seconds: 10));
    if (evt['evt'] != 'album_ok') {
      throw StateError(evt['msg']?.toString() ?? '删除失败');
    }
  }

  static bool _isValidFirmwareBytes(Uint8List b) {
    if (b.length < 65536) return false;
    if (b[0] == 0xE9) return true;
    return b[0] == 0x49 && b[1] == 0x4B && b[2] == 0x46 && b[3] == 0x45;
  }

  /// High-speed BLE 5.0 wireless OTA upgrade (no Wi-Fi required, SHA-256 verified + auto-rollback).
  Future<void> sendOtaViaBle(Uint8List fwBytes) async {
    if (!isConnected || _ctrlChar == null || _dataChar == null) {
      transferPhase = BleTransferPhase.failed;
      transferDetail = '请先连接蓝牙设备';
      notifyListeners();
      return;
    }
    if (!_isValidFirmwareBytes(fwBytes)) {
      transferPhase = BleTransferPhase.failed;
      transferDetail = '无效的 InkFrame 固件文件（请选 .ebin 或 .bin）';
      notifyListeners();
      return;
    }
    if (isBusy) return;

    _abortRequested = false;
    _evtQueue.clear();
    _ackedBytes = 0;
    uploadProgress = 0.0;
    speedKBps = 0.0;
    transferPhase = BleTransferPhase.requestingReady;
    transferDetail = '正在计算 SHA-256 并请求设备进入 BLE OTA…';
    notifyListeners();

    try {
      final digest = sha256.convert(fwBytes).toString();
      await sendCtrl({
        'cmd': 'ota_begin',
        'bytes': fwBytes.length,
        'sha256': digest,
      });

      final ready = await _waitEvent(const Duration(seconds: 10));
      if (ready['evt'] != 'ota_ready') {
        throw StateError('设备拒绝 OTA：$ready');
      }

      final targetSlot = (ready['slot'] ?? '').toString();
      final devChunk = (ready['chunk'] as num?)?.toInt() ?? 240;
      final windowLimit = (ready['window'] as num?)?.toInt() ?? 10240;
      final localMtu = (_device?.mtuNow ?? 512) - 3;
      final maxChunk = Platform.isIOS
          ? math.min(devChunk, 495)
          : math.min(math.min(devChunk, localMtu), 495);
      final chunkSize = math.max(20, maxChunk);

      _log('BLE OTA → $targetSlot (${(fwBytes.length / 1024).toStringAsFixed(0)} KB, chunk=${chunkSize}B, win=$windowLimit)');
      transferPhase = BleTransferPhase.uploading;
      notifyListeners();

      final sw = Stopwatch()..start();
      int sent = 0;
      int lastUiMs = 0;

      while (sent < fwBytes.length) {
        if (_abortRequested) return;
        while (sent - _ackedBytes >= windowLimit) {
          if (_abortRequested) return;
          if (_evtQueue.isNotEmpty && _evtQueue.first['evt'] == 'err') {
            throw StateError('设备中止 OTA：${_evtQueue.removeAt(0)['msg']}');
          }
          await _waitAck(const Duration(seconds: 15));
        }

        final batch = <Future<void>>[];
        while (sent < fwBytes.length &&
            batch.length < 4 &&
            (sent - _ackedBytes) + chunkSize <= windowLimit) {
          final end = math.min(sent + chunkSize, fwBytes.length);
          final slice = Uint8List.sublistView(fwBytes, sent, end);
          batch.add(_dataChar!.write(slice, withoutResponse: true, allowLongWrite: false));
          sent = end;
        }
        if (batch.isEmpty) {
          final end = math.min(sent + chunkSize, fwBytes.length);
          final slice = Uint8List.sublistView(fwBytes, sent, end);
          batch.add(_dataChar!.write(slice, withoutResponse: true, allowLongWrite: false));
          sent = end;
        }
        await Future.wait(batch);

        final nowMs = sw.elapsedMilliseconds;
        if (nowMs - lastUiMs >= 120 || sent == fwBytes.length) {
          lastUiMs = nowMs;
          final sec = math.max(0.05, nowMs / 1000.0);
          uploadProgress = sent / fwBytes.length;
          speedKBps = (sent / 1024.0) / sec;
          transferDetail =
              'BLE OTA 写入 $targetSlot：${(uploadProgress * 100).toStringAsFixed(1)}% (${speedKBps.toStringAsFixed(1)} KB/s)';
          notifyListeners();
        }
      }

      transferPhase = BleTransferPhase.refreshing;
      transferDetail = '固件传输完成，正在校验 SHA-256 并切换分区…';
      notifyListeners();

      while (!_abortRequested) {
        final evt = await _waitEvent(const Duration(seconds: 25));
        final kind = evt['evt']?.toString();
        if (kind == 'ota_done') {
          final sec = sw.elapsedMilliseconds / 1000.0;
          uploadProgress = 1.0;
          transferPhase = BleTransferPhase.done;
          transferDetail =
              '蓝牙 OTA 升级成功！已写入 $targetSlot (${sec.toStringAsFixed(1)}s, ${(fwBytes.length / 1024.0 / math.max(0.1, sec)).toStringAsFixed(1)} KB/s)，设备正在重启…';
          _log(transferDetail);
          notifyListeners();
          break;
        } else if (kind == 'err') {
          throw StateError(evt['msg']?.toString() ?? 'BLE OTA 校验失败');
        }
      }
    } catch (e) {
      if (!_abortRequested) {
        transferPhase = BleTransferPhase.failed;
        transferDetail = 'BLE OTA 失败：$e';
        _log(transferDetail);
        notifyListeners();
      }
    }
  }

  /// Fast Wi-Fi HTTP OTA upgrade (POST /api/ota with SHA-256 header + streaming progress).
  Future<void> sendOtaViaWifi(Uint8List fwBytes, {String? host}) async {
    if (!_isValidFirmwareBytes(fwBytes)) {
      transferPhase = BleTransferPhase.failed;
      transferDetail = '无效的 InkFrame 固件文件（请选 .ebin 或 .bin）';
      notifyListeners();
      return;
    }
    if (isBusy) return;

    final targetHost = (host != null && host.trim().isNotEmpty)
        ? host.trim()
        : ((status?.ip.isNotEmpty == true) ? status!.ip : 'inkframe.local');

    _abortRequested = false;
    uploadProgress = 0.0;
    speedKBps = 0.0;
    transferPhase = BleTransferPhase.uploading;
    transferDetail = '正在通过 Wi-Fi 连接 http://$targetHost/api/ota …';
    _log('Wi-Fi OTA → http://$targetHost/api/ota (${(fwBytes.length / 1024).toStringAsFixed(0)} KB)');
    notifyListeners();

    HttpClient? client;
    try {
      final digest = sha256.convert(fwBytes).toString();
      client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
      final req = await client.postUrl(Uri.parse('http://$targetHost/api/ota'));
      req.headers.set('Content-Type', 'application/octet-stream');
      req.headers.set('X-OTA-SHA256', digest);
      req.contentLength = fwBytes.length;

      final sw = Stopwatch()..start();
      int sent = 0;
      int lastUiMs = 0;
      const chunk = 16384;

      while (sent < fwBytes.length) {
        if (_abortRequested) {
          client.close(force: true);
          return;
        }
        final end = math.min(sent + chunk, fwBytes.length);
        req.add(Uint8List.sublistView(fwBytes, sent, end));
        await req.flush();
        sent = end;

        final nowMs = sw.elapsedMilliseconds;
        if (nowMs - lastUiMs >= 100 || sent == fwBytes.length) {
          lastUiMs = nowMs;
          final sec = math.max(0.05, nowMs / 1000.0);
          uploadProgress = sent / fwBytes.length;
          speedKBps = (sent / 1024.0) / sec;
          transferDetail =
              'Wi-Fi OTA 写入中：${(uploadProgress * 100).toStringAsFixed(1)}% (${speedKBps.toStringAsFixed(1)} KB/s)';
          notifyListeners();
        }
      }

      transferPhase = BleTransferPhase.refreshing;
      transferDetail = '等待设备校验 SHA-256 并重启…';
      notifyListeners();

      final resp = await req.close().timeout(const Duration(seconds: 30));
      final body = await resp.transform(utf8.decoder).join();
      client.close();
      client = null;

      if (resp.statusCode != 200) {
        throw StateError('HTTP ${resp.statusCode}: $body');
      }
      final res = jsonDecode(body) as Map<String, dynamic>;
      final sec = sw.elapsedMilliseconds / 1000.0;
      final slot = (res['slot'] ?? '').toString();
      uploadProgress = 1.0;
      transferPhase = BleTransferPhase.done;
      transferDetail =
          'Wi-Fi OTA 升级成功！已写入 $slot (${sec.toStringAsFixed(1)}s, ${(fwBytes.length / 1024.0 / math.max(0.1, sec)).toStringAsFixed(1)} KB/s)，设备正在重启…';
      _log(transferDetail);
      notifyListeners();
    } catch (e) {
      client?.close(force: true);
      if (!_abortRequested) {
        transferPhase = BleTransferPhase.failed;
        transferDetail = 'Wi-Fi OTA 失败：$e';
        _log(transferDetail);
        notifyListeners();
      }
    }
  }

  /// Downloads a firmware release directly from GitHub Releases, verifies SHA-256,
  /// and pushes it over Wi-Fi HTTP or BLE 5.0.
  Future<void> downloadAndFlashRelease(
    GitHubReleaseInfo fw, {
    required bool viaWifi,
    String? host,
  }) async {
    if (isBusy) return;
    if (!viaWifi && !isConnected) {
      transferPhase = BleTransferPhase.failed;
      transferDetail = '请先连接蓝牙设备';
      notifyListeners();
      return;
    }

    _abortRequested = false;
    uploadProgress = 0.0;
    speedKBps = 0.0;
    transferPhase = BleTransferPhase.uploading;
    transferDetail = '正在从 GitHub 下载固件 ${fw.tag}…';
    _log('下载固件 ${fw.tag}: ${fw.assetUrl}');
    notifyListeners();

    try {
      final bytes = await ReleaseService.downloadFirmware(
        fw,
        onProgress: (p, rec, total) {
          uploadProgress = p;
          transferDetail =
              '正在下载 ${fw.tag}：${(rec / 1024).toStringAsFixed(0)}/${(total / 1024).toStringAsFixed(0)} KB (${(p * 100).toStringAsFixed(0)}%)';
          notifyListeners();
        },
      );
      transferPhase = BleTransferPhase.idle;
      if (viaWifi) {
        await sendOtaViaWifi(bytes, host: host);
      } else {
        await sendOtaViaBle(bytes);
      }
    } catch (e) {
      transferPhase = BleTransferPhase.failed;
      transferDetail = '下载固件失败：$e';
      _log(transferDetail);
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _scanSub?.cancel();
    _connSub?.cancel();
    _notifySub?.cancel();
    super.dispose();
  }
}
