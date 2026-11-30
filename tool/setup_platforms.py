#!/usr/bin/env python3
"""
Bootstrap Flutter Android & iOS platform directories and configure BLE 5.0 + Photo permissions.
Safe to run locally or in GitHub Actions (idempotent).
"""
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def run(cmd):
    print("+", " ".join(cmd))
    subprocess.check_call(cmd, cwd=ROOT)


def patch_android():
    manifest = ROOT / "android/app/src/main/AndroidManifest.xml"
    if manifest.exists():
        txt = manifest.read_text(encoding="utf-8")
        # Set app display label
        txt = re.sub(r'android:label="[^"]*"', 'android:label="InkFrame"', txt, count=1)

        perms = """
    <!-- InkFrame Network (Wi-Fi HTTP OTA) & BLE 5.0 permissions (Android 12+ and legacy <= 11) -->
    <uses-permission android:name="android.permission.INTERNET" />
    <uses-permission android:name="android.permission.BLUETOOTH_SCAN" android:usesPermissionFlags="neverForLocation" />
    <uses-permission android:name="android.permission.BLUETOOTH_CONNECT" />
    <uses-permission android:name="android.permission.BLUETOOTH" android:maxSdkVersion="30" />
    <uses-permission android:name="android.permission.BLUETOOTH_ADMIN" android:maxSdkVersion="30" />
    <uses-permission android:name="android.permission.ACCESS_FINE_LOCATION" android:maxSdkVersion="30" />
    <uses-feature android:name="android.hardware.bluetooth_le" android:required="true" />
"""
        if "android.permission.BLUETOOTH_SCAN" not in txt:
            txt = txt.replace("<application", perms + "\n    <application", 1)
        if 'usesCleartextTraffic' not in txt:
            txt = txt.replace("<application", '<application android:usesCleartextTraffic="true"', 1)
        manifest.write_text(txt, encoding="utf-8")
        print("Patched", manifest)

    # Ensure minSdk >= 23 for flutter_blue_plus & modern Android BLE
    for gradle_rel in ("android/app/build.gradle.kts", "android/app/build.gradle"):
        gp = ROOT / gradle_rel
        if gp.exists():
            g = gp.read_text(encoding="utf-8")
            g = re.sub(r"minSdk\s*=\s*flutter\.minSdkVersion", "minSdk = 23", g)
            g = re.sub(r"minSdkVersion\s+flutter\.minSdkVersion", "minSdkVersion 23", g)
            gp.write_text(g, encoding="utf-8")
            print("Patched", gp)


def patch_ios():
    plist = ROOT / "ios/Runner/Info.plist"
    if plist.exists():
        txt = plist.read_text(encoding="utf-8")
        txt = re.sub(
            r"(<key>CFBundleDisplayName</key>\s*<string>)[^<]*(</string>)",
            r"\1InkFrame\2",
            txt,
        )
        additions = """\t<key>NSBluetoothAlwaysUsageDescription</key>
\t<string>用于通过蓝牙 5.0 连接 InkFrame 六色墨水屏并发送图片或无线升级固件</string>
\t<key>NSBluetoothPeripheralUsageDescription</key>
\t<string>用于通过蓝牙 5.0 连接 InkFrame 六色墨水屏</string>
\t<key>NSPhotoLibraryUsageDescription</key>
\t<string>用于从相册选择照片并发送到 InkFrame 墨水屏</string>
\t<key>NSLocalNetworkUsageDescription</key>
\t<string>用于通过局域网 Wi-Fi 高速无线升级 InkFrame 固件</string>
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

    podfile = ROOT / "ios/Podfile"
    if podfile.exists():
        pf = podfile.read_text(encoding="utf-8")
        pf = re.sub(r"#\s*platform\s*:ios,\s*'[^']+'", "platform :ios, '13.0'", pf)
        pf = re.sub(r"platform\s*:ios,\s*'1[012]\.\d+'", "platform :ios, '13.0'", pf)
        podfile.write_text(pf, encoding="utf-8")
        print("Patched", podfile)

    # Link private Rust static library libinkframe_color_core.a into Runner and
    # preserve ONLY the 3 C ABI FFI entry points for DynamicLibrary.process().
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
                xp.write_text(xt, encoding="utf-8")
                print("Patched", xp)


def main():
    platforms = sys.argv[1] if len(sys.argv) > 1 else "android,ios"
    run([
        "flutter", "create",
        "--org", "com.robotsoftwarelab",
        "--project-name", "inkframe_app",
        "--platforms", platforms,
        ".",
    ])
    if "android" in platforms:
        patch_android()
    if "ios" in platforms:
        patch_ios()
    # Remove default template widget_test.dart referencing MyApp
    stale_test = ROOT / "test/widget_test.dart"
    if stale_test.exists():
        stale_test.unlink()
        print("Removed template", stale_test)


if __name__ == "__main__":
    main()
