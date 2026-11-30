# InkFrame-E6 BLE 5.0 GATT 协议规范

适用于 `inkframe-firmware` 固件（ESP32-C5 NimBLE 5.0 + Wi-Fi 共存）。无需与设备处于同一局域网、无需配网，iOS App 可直接通过 `CoreBluetooth` 完成发图、读电量/状态、离线校时与 Wi-Fi 配网。

实测传输性能（BLE 5.0 2M PHY + MTU 512 + DLE 251 + `WriteWithoutResponse` 流式写入）：
- **单帧 172,800 字节传输耗时**：**~3.2 秒（~52 KB/s）**（含实时写入 Flash 断电/旋转缓存 + 10 MHz SPI 推送至墨水屏）
- **墨水屏硬件刷新耗时**：~28.8 秒（面板 OTP 6 色波形固定时长）

---

## 1. 广播与 GATT 服务结构

- **广播名称**：`InkFrame-E6`
- **Primary Service UUID**：`4855454C-0001-4C45-4146-4F535054454B`（ASCII `"HUEL"` + `0001` + `"LEAFOSPTEK"`）

| 特征名 | UUID | 属性 | 用途 |
|---|---|---|---|
| **CTRL** | `4855454C-0002-4C45-4146-4F535054454B` | Write, WriteWithoutResponse, Notify | JSON 控制指令（手机→设备）与状态/流控事件推送（设备→手机） |
| **DATA** | `4855454C-0003-4C45-4146-4F535054454B` | WriteWithoutResponse, Write | 原始二进制 `otp6-v1` 图像流（精确 172,800 字节） |
| **INFO** | `4855454C-0004-4C45-4146-4F535054454B` | Read | 设备状态 JSON 快照（电量、电压、RTC、TF 卡、Wi-Fi、MTU、屏幕旋转） |

连接建立后，固件会自动请求：
- **2M PHY**（2 Mbps 物理层）
- **DLE 251**（251 字节链路层数据长度扩展）
- **连接间隔 15–30 ms**（兼容 Apple Accessory Design Guidelines）
- **首选 ATT MTU = 512**（iOS `CoreBluetooth` 连接时会自动协商至 512）

---

## 2. INFO 特征（Read）JSON 格式

读取 `INFO` 返回 UTF-8 JSON（同时也可向 `CTRL` 发送 `{"cmd":"status"}` 通过 Notify 获取相同结构）：

```json
{
  "evt": "status",
  "fw": "inkframe",
  "w": 480,
  "h": 720,
  "frame": 172800,
  "rot": 0,
  "mtu": 512,
  "busy": false,
  "soc": 100,
  "vbat": 4172,
  "vbus": true,
  "chg": "done",
  "rtc": "2026-11-30 03:02:02",
  "tf": true,
  "wifi": "sta",
  "ip": "192.168.1.100",
  "ssid": "MyWiFi"
}
```

字段说明：
- `w` / `h` / `frame`：面板物理分辨率 480×720，固定帧长 172,800 字节。
- `rot`：当前 IMU 屏幕旋转角度（`0` / `90` / `180` / `270`）。手机端应按 `rot` 决定目标宽高（`90`/`270` 为 720×480）及像素旋转后再打包为物理 480×720。
- `busy`：墨水屏是否正在刷新或传输中。
- `soc` / `vbat` / `vbus` / `chg`：电量百分比、电池电压 (mV)、是否插 USB、充电状态。

---

## 3. CTRL 特征指令与事件

使用前请先对 `CTRL` 开启 Notify（`setNotifyValue(true, for: ctrlChar)`）。

### 3.1 手机 → 设备（Write JSON）

| 指令 | JSON 示例 | 说明 |
|---|---|---|
| 查询状态 | `{"cmd":"status"}` | 通过 `CTRL` Notify 返回完整状态 JSON |
| 开始发图 | `{"cmd":"begin","bytes":172800,"fnv":"03c816d9"}` | 请求开始接收一帧；`fnv` 为可选的 8 位小写十六进制 FNV-1a 32-bit 校验值 |
| 中止发图 | `{"cmd":"abort"}` | 中止当前正在进行的接收 |
| 清屏 | `{"cmd":"clear"}` | 将墨水屏刷新为纯白 |
| 离线校时 | `{"cmd":"time","epoch":1795978922}` | 设置系统时间与板载 PCF8563 RTC（Unix 秒级时间戳，按东八区 CST-8 写入） |
| Wi-Fi 配网并连接 | `{"cmd":"wifi","ssid":"MyWiFi","pass":"12345678"}` | 保存到多 Wi-Fi 列表首位并立即连接（支持 2.4G/5G WPA2/WPA3） |
| 添加备用 Wi-Fi | `{"cmd":"wifi_add","ssid":"iPhone","pass":"88888888"}` | 保存到多 Wi-Fi 列表（最多 4 组），不断开当前网络（适合提前录入手机个人热点） |
| 切换自建热点 | `{"cmd":"ap"}` | 立即切换为设备热点 `InkFrame-E6`（`192.168.4.1` / `http://inkframe.local`） |
| 显示配网二维码 | `{"cmd":"qr"}` | 在墨水屏上刷新配网/访问二维码 |
| 重启设备 | `{"cmd":"reboot"}` | 延迟 150ms 后软重启 |

### 3.2 设备 → 手机（Notify JSON）

| 事件 | JSON 示例 | 说明 |
|---|---|---|
| `ready` | `{"evt":"ready","window":8192,"ack_step":2048,"mtu":512,"chunk":509}` | 设备已分配接收缓冲并打开 SPI 通道，手机可以开始往 `DATA` 连续写包 |
| `ack` | `{"evt":"ack","bytes":16384}` | **消费级背压确认**：设备已将前 `bytes` 字节真正送出至 SPI 并写入 Flash 缓存，滑动窗口向前推进 |
| `refresh` | `{"evt":"refresh"}` | 172,800 字节全部接收且校验通过，墨水屏开始 ~28.8 秒硬件刷新 |
| `done` | `{"evt":"done","total_ms":32210,"refresh_ms":28860,"fnv":"03c816d9","gen":12345}` | 刷新完成 |
| `err` | `{"evt":"err","msg":"busy"}` | 错误提示（如 `busy`、`bad_bytes`、`ESP_ERR_INVALID_CRC`、`ESP_ERR_TIMEOUT` 等） |

---

## 4. DATA 流式发图与滑动窗口流控

为避免 ESP32-C5 内部 10 KiB 环形缓冲在 Flash 擦写瞬间溢出，采用**消费端 ACK 滑动窗口**流控：

1. 手机发送 `{"cmd":"begin","bytes":172800,"fnv":"<8-hex>"}`，等待设备 Notify 返回 `{"evt":"ready","window":8192,"chunk":509,...}`。
2. 计算单包分片大小：
   ```swift
   let chunkSize = min(peripheral.maximumWriteValueLength(for: .withoutResponse), readyChunk, 495)
   ```
3. 维护 `sent`（已发送字节）与 `acked`（最近一次 `{"evt":"ack","bytes":N}` 中的 `N`）：
   - 只要 `sent - acked < window`（默认 `8192` 字节）且 `peripheral.canSendWriteWithoutResponse == true`，就连续调用 `writeValue(slice, for: dataChar, type: .withoutResponse)`。
   - 当 `sent - acked >= window` 时暂停发送，收到新 `ack` 后立即继续；当 `canSendWriteWithoutResponse == false` 时暂停，等 iOS 回调 `peripheralIsReady(toSendWriteWithoutResponse:)` 后继续。
4. 全部 172,800 字节发完后，等待 `{"evt":"refresh"}`（表示传输完成、进入刷新）和 `{"evt":"done",...}`。

---

## 5. `otp6-v1` 图像帧格式（172,800 字节）

面板物理分辨率为 **宽 480 × 高 720**（列优先，4-bit 每像素，每字节存 2 个水平相邻像素）：

- **总字节数**：`480 / 2 * 720 = 172,800` 字节。
- **有效 4-bit 墨水色码**（其它值会被固件拒绝并返回 `ESP_ERR_INVALID_ARG`）：

| 色码 | 颜色 |
|---|---|
| `0x0` | 黑（Black） |
| `0x1` | 白（White） |
| `0x2` | 黄（Yellow） |
| `0x3` | 红（Red） |
| `0x5` | 蓝（Blue） |
| `0x6` | 绿（Green） |

- **扫描顺序与打包**（与 `main/web_server/www/eink_pipeline.js` 完全一致，列优先，每字节存同列 2 个竖向相邻像素）：
  - 设物理宽 `W = 480`、物理高 `H = 720`。
  - 逻辑画布尺寸：当 `rot` 为 `0` 或 `180` 时为 `480×720`；当 `rot` 为 `90` 或 `270` 时为 `720×480`。
  - 逻辑坐标索引 `sourceIndex(x, y)`：
    - `rot == 0`: `y * 480 + x`
    - `rot == 90`: `(479 - x) * 720 + y`
    - `rot == 180`: `(719 - y) * 480 + (479 - x)`
    - `rot == 270`: `x * 720 + (719 - y)`
  - 字节打包顺序：
    - 外层遍历 `x = 479` 递减到 `0`
    - 内层遍历 `y = 0, 2, 4, ..., 718`（步长 2）
    - 字节值：`byte = (ids[sourceIndex(x, y)] << 4) | ids[sourceIndex(x, y + 1)]`
    - 依次写入 `out[0 ..< 172800]`
- **FNV-1a 32-bit 校验**：
  - 初始值 `hash = 0x811c9dc5`（`2166136261`）
  - 对 172,800 个字节依次执行：`hash = (hash ^ UInt32(byte)) &* 0x01000193`（`16777619`）
  - 格式化为 8 位小写十六进制字符串传入 `begin.fnv`。

---

## 6. 参考客户端实现

- **iOS SwiftUI / CoreBluetooth 客户端**：`robot-software-lab/inkframe-ios`
- **PC Python 测试与测速脚本**：`tools/ble_push.py`
  ```bash
  uv run --with bleak --with pillow tools/ble_push.py --status
  uv run --with bleak --with pillow tools/ble_push.py test_images/03_neuschwanstein.jpg --preset r222 --kernel fs
  ```
