# InkFrame App (Flutter · iOS & Android)

Cross-platform **Flutter** companion app for the **InkFrame** 3.7″ 6-color E-Ink display (480×720).

- Prebuilt Releases (App + Encrypted OTA Firmware): `robot-software-lab/inkframe-releases`
- Native Color & Crypto Core: `robot-software-lab/inkframe-color-core` (private)
- Companion Firmware: `robot-software-lab/inkframe-firmware` (private)

## Features

- **BLE 5.0 Direct Transfer**: Uses `flutter_blue_plus` with MTU 512 negotiation, RLE compression, sliding-window ACK flow control, hardware challenge-response authentication, and encrypted multi-pass streaming.
- **Native Rust FFI Rendering (`Isolate.run`)**: Delegates color grading and multi-pass E-Ink dithering to the compiled native `inkframe_color_core` library.
- **Offline Device Control & Encrypted OTA**: Live battery / RTC / Wi-Fi / TF telemetry, offline clock sync, BLE Wi-Fi provisioning, and dual-channel (Wi-Fi / BLE) AES-256-GCM encrypted OTA updates.
