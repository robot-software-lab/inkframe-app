#!/usr/bin/env python3
"""
Bootstrap Flutter Android & iOS platform directories and configure:
- BLE 5.0 + Photo + Local Network permissions
- Native Wi-Fi hotspot join bridge:
    * Android 10+ (API 29+): WifiNetworkSpecifier + ConnectivityManager.bindProcessToNetwork
    * iOS 11+: NEHotspotConfigurationManager (auto-falls back cleanly when signed with free Apple ID;
      set env INKFRAME_IOS_HOTSPOT_ENTITLEMENT=1 when building with a paid Apple Developer account)
Safe to run locally or in GitHub Actions (idempotent).
"""
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


ANDROID_MAIN_ACTIVITY_TMPL = """package {package}

import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.wifi.WifiNetworkSpecifier
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {{
    private val channelName = "com.robotsoftwarelab.inkframe/hotspot"
    private var hotspotCallback: ConnectivityManager.NetworkCallback? = null
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {{
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler {{ call, result ->
                when (call.method) {{
                    "joinHotspot" -> {{
                        val ssid = call.argument<String>("ssid") ?: ""
                        val password = call.argument<String>("password")
                        joinHotspot(ssid, password, result)
                    }}
                    "leaveHotspot" -> {{
                        leaveHotspotInternal()
                        result.success(null)
                    }}
                    "openWifiSettings" -> {{
                        try {{
                            val intent = Intent(Settings.ACTION_WIFI_SETTINGS).apply {{
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }}
                            startActivity(intent)
                        }} catch (_: Exception) {{
                        }}
                        result.success(null)
                    }}
                    else -> result.notImplemented()
                }}
            }}
    }}

    private fun joinHotspot(ssid: String, password: String?, result: MethodChannel.Result) {{
        if (ssid.isEmpty()) {{
            result.success(mapOf("status" to "failed", "message" to "empty ssid"))
            return
        }}
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {{
            result.success(mapOf("status" to "unsupported", "message" to "Android 10+ required"))
            return
        }}
        val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        leaveHotspotInternal()

        val specBuilder = WifiNetworkSpecifier.Builder().setSsid(ssid)
        if (!password.isNullOrEmpty()) {{
            specBuilder.setWpa2Passphrase(password)
        }}
        val req = NetworkRequest.Builder()
            .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
            .removeCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            .setNetworkSpecifier(specBuilder.build())
            .build()

        var replied = false
        val cb = object : ConnectivityManager.NetworkCallback() {{
            override fun onAvailable(network: Network) {{
                cm.bindProcessToNetwork(network)
                mainHandler.post {{
                    if (!replied) {{
                        replied = true
                        result.success(mapOf("status" to "connected"))
                    }}
                }}
            }}

            override fun onUnavailable() {{
                mainHandler.post {{
                    if (!replied) {{
                        replied = true
                        result.success(mapOf("status" to "cancelled", "message" to "用户取消或热点不可用"))
                    }}
                }}
            }}

            override fun onLost(network: Network) {{
                cm.bindProcessToNetwork(null)
            }}
        }}
        hotspotCallback = cb
        try {{
            cm.requestNetwork(req, cb)
        }} catch (e: Exception) {{
            hotspotCallback = null
            if (!replied) {{
                replied = true
                result.success(mapOf("status" to "failed", "message" to (e.message ?: "requestNetwork failed")))
            }}
        }}
    }}

    private fun leaveHotspotInternal() {{
        val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return
        try {{
            cm.bindProcessToNetwork(null)
        }} catch (_: Exception) {{
        }}
        hotspotCallback?.let {{ cb ->
            try {{
                cm.unregisterNetworkCallback(cb)
            }} catch (_: Exception) {{
            }}
        }}
        hotspotCallback = null
    }}

    override fun onDestroy() {{
        leaveHotspotInternal()
        super.onDestroy()
    }}
}}
"""


IOS_APP_DELEGATE_SWIFT = """import Flutter
import UIKit
import NetworkExtension

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let hotspotChannelName = "com.robotsoftwarelab.inkframe/hotspot"
  private var hotspotRegistered = false

  private func registerHotspotChannel(messenger: FlutterBinaryMessenger) {
    guard !hotspotRegistered else { return }
    hotspotRegistered = true
    let channel = FlutterMethodChannel(
      name: hotspotChannelName,
      binaryMessenger: messenger
    )
    channel.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "joinHotspot":
        let args = call.arguments as? [String: Any]
        let ssid = args?["ssid"] as? String ?? ""
        let password = args?["password"] as? String
        self?.joinHotspot(ssid: ssid, password: password, result: result)
      case "leaveHotspot":
        let args = call.arguments as? [String: Any]
        let ssid = args?["ssid"] as? String ?? ""
        if !ssid.isEmpty {
          NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: ssid)
        }
        result(nil)
      case "openWifiSettings":
        DispatchQueue.main.async {
          if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
          }
        }
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    registerHotspotChannel(messenger: engineBridge.applicationRegistrar.messenger())
  }

  private func joinHotspot(ssid: String, password: String?, result: @escaping FlutterResult) {
    guard !ssid.isEmpty else {
      result(["status": "failed", "message": "empty ssid"])
      return
    }
    let config: NEHotspotConfiguration
    if let pw = password, !pw.isEmpty {
      config = NEHotspotConfiguration(ssid: ssid, passphrase: pw, isWEP: false)
    } else {
      config = NEHotspotConfiguration(ssid: ssid)
    }
    config.joinOnce = true

    NEHotspotConfigurationManager.shared.apply(config) { error in
      DispatchQueue.main.async {
        guard let err = error as NSError? else {
          result(["status": "connected"])
          return
        }
        if err.domain == NEHotspotConfigurationErrorDomain {
          switch err.code {
          case NEHotspotConfigurationError.alreadyAssociated.rawValue:
            result(["status": "connected"])
          case NEHotspotConfigurationError.userDenied.rawValue:
            result(["status": "cancelled", "message": "用户取消连接"])
          case NEHotspotConfigurationError.internal.rawValue,
               NEHotspotConfigurationError.invalid.rawValue,
               NEHotspotConfigurationError.unknown.rawValue:
            // Missing paid com.apple.developer.networking.HotspotConfiguration entitlement
            result(["status": "unsupported", "message": err.localizedDescription])
          default:
            result(["status": "failed", "message": err.localizedDescription])
          }
        } else {
          result(["status": "unsupported", "message": err.localizedDescription])
        }
      }
    }
  }
}
"""


IOS_HOTSPOT_ENTITLEMENTS = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
\t<key>com.apple.developer.networking.HotspotConfiguration</key>
\t<true/>
</dict>
</plist>
"""


# Product identity (independent of any GitHub organisation / company name).
APP_DISPLAY_NAME = "墨兜"                 # 桌面图标下显示的名字
IOS_BUNDLE_ID = "app.inkpocket.ios"       # Apple 注册后不可更改
ANDROID_APPLICATION_ID = "app.inkpocket"  # Android 包名（Play 上架后不可更改）


def run(cmd):
    print("+", " ".join(cmd))
    subprocess.check_call(cmd, cwd=ROOT)


def patch_android():
    manifest = ROOT / "android/app/src/main/AndroidManifest.xml"
    if manifest.exists():
        txt = manifest.read_text(encoding="utf-8")
        txt = re.sub(r'android:label="[^"]*"', f'android:label="{APP_DISPLAY_NAME}"', txt, count=1)

        perms = """
    <!-- InkFrame Network (Wi-Fi HTTP + Hotspot Specifier) & BLE 5.0 permissions -->
    <uses-permission android:name="android.permission.INTERNET" />
    <uses-permission android:name="android.permission.ACCESS_NETWORK_STATE" />
    <uses-permission android:name="android.permission.CHANGE_NETWORK_STATE" />
    <uses-permission android:name="android.permission.ACCESS_WIFI_STATE" />
    <uses-permission android:name="android.permission.CHANGE_WIFI_STATE" />
    <uses-permission android:name="android.permission.BLUETOOTH_SCAN" android:usesPermissionFlags="neverForLocation" />
    <uses-permission android:name="android.permission.BLUETOOTH_CONNECT" />
    <uses-permission android:name="android.permission.BLUETOOTH" android:maxSdkVersion="30" />
    <uses-permission android:name="android.permission.BLUETOOTH_ADMIN" android:maxSdkVersion="30" />
    <uses-permission android:name="android.permission.ACCESS_FINE_LOCATION" android:maxSdkVersion="30" />
    <uses-feature android:name="android.hardware.bluetooth_le" android:required="true" />
"""
        if "android.permission.BLUETOOTH_SCAN" not in txt:
            txt = txt.replace("<application", perms + "\n    <application", 1)
        elif "android.permission.CHANGE_NETWORK_STATE" not in txt:
            txt = txt.replace(
                '<uses-permission android:name="android.permission.INTERNET" />',
                '<uses-permission android:name="android.permission.INTERNET" />\n'
                '    <uses-permission android:name="android.permission.ACCESS_NETWORK_STATE" />\n'
                '    <uses-permission android:name="android.permission.CHANGE_NETWORK_STATE" />\n'
                '    <uses-permission android:name="android.permission.ACCESS_WIFI_STATE" />\n'
                '    <uses-permission android:name="android.permission.CHANGE_WIFI_STATE" />',
                1,
            )
        if 'usesCleartextTraffic' not in txt:
            txt = txt.replace("<application", '<application android:usesCleartextTraffic="true"', 1)
        manifest.write_text(txt, encoding="utf-8")
        print("Patched", manifest)

    for gradle_rel in ("android/app/build.gradle.kts", "android/app/build.gradle"):
        gp = ROOT / gradle_rel
        if gp.exists():
            g = gp.read_text(encoding="utf-8")
            g = re.sub(r"minSdk\s*=\s*flutter\.minSdkVersion", "minSdk = 23", g)
            g = re.sub(r"minSdkVersion\s+flutter\.minSdkVersion", "minSdkVersion 23", g)
            # applicationId is what stores/devices see; `namespace` (Kotlin package) stays internal.
            g = re.sub(r'applicationId\s*=\s*"[^"]*"', f'applicationId = "{ANDROID_APPLICATION_ID}"', g)
            g = re.sub(r'applicationId\s+"[^"]*"', f'applicationId "{ANDROID_APPLICATION_ID}"', g)
            gp.write_text(g, encoding="utf-8")
            print("Patched", gp)

    kt_root = ROOT / "android/app/src/main/kotlin"
    if kt_root.exists():
        matches = list(kt_root.rglob("MainActivity.kt"))
        for ma in matches:
            orig = ma.read_text(encoding="utf-8")
            m = re.search(r"^\s*package\s+([A-Za-z0-9_.]+)", orig, re.M)
            pkg = m.group(1) if m else "app.inkpocket.inkframe_app"
            ma.write_text(ANDROID_MAIN_ACTIVITY_TMPL.format(package=pkg), encoding="utf-8")
            print("Patched", ma)


def patch_ios():
    # CI-only: manual App Store signing (cert + profile are installed by the workflow).
    sign_team = os.environ.get("INKFRAME_IOS_TEAM_ID", "").strip()
    sign_profile = os.environ.get("INKFRAME_IOS_PROFILE_NAME", "").strip()
    enable_signing = bool(sign_team and sign_profile)

    plist = ROOT / "ios/Runner/Info.plist"
    if plist.exists():
        txt = plist.read_text(encoding="utf-8")
        txt = re.sub(
            r"(<key>CFBundleDisplayName</key>\s*<string>)[^<]*(</string>)",
            lambda m: m.group(1) + APP_DISPLAY_NAME + m.group(2),
            txt,
        )
        additions = """\t<key>NSBluetoothAlwaysUsageDescription</key>
\t<string>用于通过蓝牙连接你的墨兜相框，发送照片或无线升级固件</string>
\t<key>NSBluetoothPeripheralUsageDescription</key>
\t<string>用于通过蓝牙连接你的墨兜相框</string>
\t<key>NSPhotoLibraryUsageDescription</key>
\t<string>用于从相册选择照片并发送到你的墨兜相框</string>
\t<key>NSCameraUsageDescription</key>
\t<string>用于直接拍摄照片并发送到你的墨兜相框</string>
\t<key>NSLocationWhenInUseUsageDescription</key>
\t<string>用于在传输照片时获取当前连接的设备热点信息</string>
\t<key>NSLocalNetworkUsageDescription</key>
\t<string>用于通过局域网或设备热点高速传输图片与固件</string>
\t<key>ITSAppUsesNonExemptEncryption</key>
\t<false/>
\t<key>NSAppTransportSecurity</key>
\t<dict>
\t\t<key>NSAllowsLocalNetworking</key>
\t\t<true/>
\t</dict>
"""
        if "NSBluetoothAlwaysUsageDescription" not in txt:
            txt = txt.replace("</dict>\n</plist>", additions + "</dict>\n</plist>")
        plist.write_text(txt, encoding="utf-8")
        print("Patched", plist)

    pbxproj = ROOT / "ios/Runner.xcodeproj/project.pbxproj"
    if pbxproj.exists():
        px = pbxproj.read_text(encoding="utf-8")

        def _bundle(m):
            suffix = ".RunnerTests" if m.group(1).endswith(".RunnerTests") else ""
            return f"PRODUCT_BUNDLE_IDENTIFIER = {IOS_BUNDLE_ID}{suffix};"

        px = re.sub(r"PRODUCT_BUNDLE_IDENTIFIER = ([^;]+);", _bundle, px)
        if enable_signing:
            # Target-level settings beat xcconfig, so write manual signing straight into the project.
            px = re.sub(r"^[ \t]*(CODE_SIGN_STYLE|DEVELOPMENT_TEAM|PROVISIONING_PROFILE_SPECIFIER) = [^;]*;\n", "", px, flags=re.M)
            px = re.sub(
                rf"^([ \t]*)PRODUCT_BUNDLE_IDENTIFIER = {re.escape(IOS_BUNDLE_ID)};\n",
                lambda m: (
                    m.group(0)
                    + f"{m.group(1)}CODE_SIGN_STYLE = Manual;\n"
                    + f"{m.group(1)}DEVELOPMENT_TEAM = {sign_team};\n"
                    + f'{m.group(1)}"CODE_SIGN_IDENTITY[sdk=iphoneos*]" = "Apple Distribution";\n'
                    + f'{m.group(1)}PROVISIONING_PROFILE_SPECIFIER = "{sign_profile}";\n'
                ),
                px,
                flags=re.M,
            )
            print("Wrote manual signing into", pbxproj)
        pbxproj.write_text(px, encoding="utf-8")
        print("Patched", pbxproj, "->", IOS_BUNDLE_ID)

    podfile = ROOT / "ios/Podfile"
    if podfile.exists():
        pf = podfile.read_text(encoding="utf-8")
        pf = re.sub(r"#\s*platform\s*:ios,\s*'[^']+'", "platform :ios, '13.0'", pf)
        pf = re.sub(r"platform\s*:ios,\s*'1[012]\.\d+'", "platform :ios, '13.0'", pf)
        podfile.write_text(pf, encoding="utf-8")
        print("Patched", podfile)

    app_delegate = ROOT / "ios/Runner/AppDelegate.swift"
    if app_delegate.exists():
        app_delegate.write_text(IOS_APP_DELEGATE_SWIFT, encoding="utf-8")
        print("Patched", app_delegate)

    enable_entitlement = os.environ.get("INKFRAME_IOS_HOTSPOT_ENTITLEMENT", "").strip() == "1"
    # Release signing for TestFlight / App Store (set by CI together with a distribution cert + profile).
    sign_team = os.environ.get("INKFRAME_IOS_TEAM_ID", "").strip()
    sign_profile = os.environ.get("INKFRAME_IOS_PROFILE_NAME", "").strip()
    enable_signing = bool(sign_team and sign_profile)
    if enable_entitlement:
        ent = ROOT / "ios/Runner/Runner.entitlements"
        ent.write_text(IOS_HOTSPOT_ENTITLEMENTS, encoding="utf-8")
        print("Wrote paid HotspotConfiguration entitlement:", ent)

    for xcconfig_rel in ("ios/Flutter/Release.xcconfig", "ios/Flutter/Debug.xcconfig", "ios/Flutter/Profile.xcconfig"):
        xp = ROOT / xcconfig_rel
        if xp.exists():
            xt = xp.read_text(encoding="utf-8")
            if "libinkframe_color_core.a" not in xt:
                xt += (
                    "\n// InkFrame private native Rust color & BLE crypto core\n"
                    "OTHER_LDFLAGS = $(inherited) -force_load $(SRCROOT)/Runner/libinkframe_color_core.a "
                    "-Wl,-u,_inkframe_render_frame -Wl,-u,_inkframe_ble_verify_auth -Wl,-u,_inkframe_ble_crypt_pass\n"
                    "STRIP_STYLE = non-global\n"
                )
            if enable_entitlement and "CODE_SIGN_ENTITLEMENTS" not in xt:
                xt += "CODE_SIGN_ENTITLEMENTS = Runner/Runner.entitlements\n"
            if enable_signing and xcconfig_rel.endswith("Release.xcconfig") and "PROVISIONING_PROFILE_SPECIFIER" not in xt:
                xt += (
                    "\n// Manual App Store signing (CI only)\n"
                    "CODE_SIGN_STYLE = Manual\n"
                    f"DEVELOPMENT_TEAM = {sign_team}\n"
                    "CODE_SIGN_IDENTITY = Apple Distribution\n"
                    f"PROVISIONING_PROFILE_SPECIFIER = {sign_profile}\n"
                )
            xp.write_text(xt, encoding="utf-8")
            print("Patched", xp)


def _resize_png(src: Path, dst: Path, size: int):
    dst.parent.mkdir(parents=True, exist_ok=True)
    try:
        from PIL import Image
        im = Image.open(src).convert("RGB")
        im.resize((size, size), Image.Resampling.LANCZOS).save(dst, "PNG", optimize=True)
        return
    except Exception:
        pass
    if sys.platform == "darwin":
        subprocess.check_call(
            ["sips", "-z", str(size), str(size), "-s", "format", "png", str(src), "--out", str(dst)],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        return
    for cmd in (["magick", str(src), "-resize", f"{size}x{size}!", "-alpha", "off", str(dst)],
                ["convert", str(src), "-resize", f"{size}x{size}!", "-alpha", "off", str(dst)]):
        if shutil.which(cmd[0]):
            subprocess.check_call(cmd)
            return
    shutil.copy2(src, dst)


def patch_icons(platforms: str):
    icon_src = ROOT / "assets/app_icon.png"
    if not icon_src.exists():
        print("No custom icon at", icon_src)
        return
    if "android" in platforms:
        android_sizes = {
            "mipmap-mdpi": 48,
            "mipmap-hdpi": 72,
            "mipmap-xhdpi": 96,
            "mipmap-xxhdpi": 144,
            "mipmap-xxxhdpi": 192,
        }
        for folder, sz in android_sizes.items():
            dst = ROOT / "android/app/src/main/res" / folder / "ic_launcher.png"
            prebaked = ROOT / "assets/android_icons" / folder / "ic_launcher.png"
            if prebaked.exists():
                dst.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(prebaked, dst)
            else:
                _resize_png(icon_src, dst, sz)
        print("Applied custom Android launcher icons from", icon_src)
    if "ios" in platforms:
        import json as _json
        iconset = ROOT / "ios/Runner/Assets.xcassets/AppIcon.appiconset"
        contents = iconset / "Contents.json"
        if contents.exists():
            data = _json.loads(contents.read_text(encoding="utf-8"))
            count = 0
            for item in data.get("images", []):
                fname = item.get("filename")
                size_str = item.get("size", "")
                scale_str = item.get("scale", "1x")
                if not fname or "x" not in size_str:
                    continue
                base_px = float(size_str.split("x")[0])
                scale = float(scale_str.replace("x", ""))
                px = int(round(base_px * scale))
                _resize_png(icon_src, iconset / fname, px)
                count += 1
            print(f"Applied {count} custom iOS AppIcon sizes from {icon_src}")


def main():
    platforms = sys.argv[1] if len(sys.argv) > 1 else "android,ios"
    run([
        "flutter", "create",
        "--org", "app.inkpocket",
        "--project-name", "inkframe_app",
        "--platforms", platforms,
        ".",
    ])
    if "android" in platforms:
        patch_android()
    if "ios" in platforms:
        patch_ios()
    patch_icons(platforms)
    stale_test = ROOT / "test/widget_test.dart"
    if stale_test.exists():
        stale_test.unlink()
        print("Removed template", stale_test)


if __name__ == "__main__":
    main()
