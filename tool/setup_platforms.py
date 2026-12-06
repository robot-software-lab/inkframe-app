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
import android.nfc.NfcAdapter
import android.nfc.Tag
import android.nfc.tech.IsoDep
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.atomic.AtomicBoolean

class MainActivity : FlutterActivity() {{
    private val channelName = "com.robotsoftwarelab.inkframe/hotspot"
    private val nfcChannelName = "com.robotsoftwarelab.inkframe/nfc_case"
    private var hotspotCallback: ConnectivityManager.NetworkCallback? = null
    private val mainHandler = Handler(Looper.getMainLooper())
    private var pendingNfcResult: MethodChannel.Result? = null
    private val nfcReplied = AtomicBoolean(false)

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

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, nfcChannelName)
            .setMethodCallHandler {{ call, result ->
                when (call.method) {{
                    "probeCase" -> startNfcSession("probe", null, null, 0, true, result)
                    "writeCase" -> {{
                        val bytes = call.argument<ByteArray>("bytes")
                        val rawBlocks = call.argument<List<Any>>("lzoBlocks")
                        val lzoBlocks = rawBlocks?.mapNotNull {{ it as? ByteArray }}
                        val section = call.argument<Int>("section") ?: 0
                        val refreshAlt = call.argument<Boolean>("refreshAlt") ?: true
                        if ((lzoBlocks == null || lzoBlocks.isEmpty()) && (bytes == null || bytes.isEmpty())) {{
                            result.success(mapOf("ok" to false, "message" to "图片数据为空", "log" to ""))
                        }} else {{
                            startNfcSession("write", bytes, lzoBlocks, section, refreshAlt, result)
                        }}
                    }}
                    "refreshOnly" -> {{
                        val refreshAlt = call.argument<Boolean>("refreshAlt") ?: true
                        startNfcSession("refresh", null, null, 0, refreshAlt, result)
                    }}
                    "cancelNfc" -> {{
                        stopNfcReader()
                        result.success(null)
                    }}
                    else -> result.notImplemented()
                }}
            }}
    }}

    private fun bytesToHex(b: ByteArray?): String {{
        if (b == null || b.isEmpty()) return ""
        return b.joinToString("") {{ "%02X".format(it) }}
    }}

    private fun hexToBytes(hex: String): ByteArray {{
        val out = ByteArray(hex.length / 2)
        for (i in out.indices) {{
            out[i] = hex.substring(i * 2, i * 2 + 2).toInt(16).toByte()
        }}
        return out
    }}

    private fun stopNfcReader() {{
        try {{
            NfcAdapter.getDefaultAdapter(this)?.disableReaderMode(this)
        }} catch (_: Exception) {{
        }}
    }}

    private fun finishNfc(payload: Map<String, Any>) {{
        stopNfcReader()
        if (nfcReplied.compareAndSet(false, true)) {{
            val res = pendingNfcResult
            pendingNfcResult = null
            mainHandler.post {{ res?.success(payload) }}
        }}
    }}

    private fun startNfcSession(
        mode: String,
        imageBytes: ByteArray?,
        lzoBlocks: List<ByteArray>?,
        section: Int,
        refreshAlt: Boolean,
        result: MethodChannel.Result
    ) {{
        val adapter = NfcAdapter.getDefaultAdapter(this)
        if (adapter == null) {{
            result.success(mapOf("ok" to false, "message" to "当前设备不支持 NFC", "log" to ""))
            return
        }}
        if (!adapter.isEnabled) {{
            result.success(mapOf("ok" to false, "message" to "请先在系统设置中开启 NFC", "log" to ""))
            return
        }}
        stopNfcReader()
        pendingNfcResult = result
        nfcReplied.set(false)

        val flags = NfcAdapter.FLAG_READER_NFC_A or NfcAdapter.FLAG_READER_SKIP_NDEF_CHECK
        adapter.enableReaderMode(this, {{ tag: Tag ->
            handleNfcTag(tag, mode, imageBytes, lzoBlocks, section, refreshAlt)
        }}, flags, null)
    }}

    private fun handleNfcTag(
        tag: Tag,
        mode: String,
        imageBytes: ByteArray?,
        lzoBlocks: List<ByteArray>?,
        section: Int,
        refreshAlt: Boolean
    ) {{
        val sb = StringBuilder()
        val iso = IsoDep.get(tag)
        if (iso == null) {{
            finishNfc(mapOf("ok" to false, "message" to "未检测到 ISO 7816 (IsoDep) 墨水屏标签", "log" to ""))
            return
        }}
        try {{
            iso.connect()
            iso.timeout = 20000
            val uid = bytesToHex(tag.id)
            val hist = bytesToHex(iso.historicalBytes)
            sb.appendLine("UID=$uid HIST=$hist")

            fun tx(apdu: ByteArray, label: String): ByteArray {{
                val r = iso.transceive(apdu)
                sb.appendLine("$label -> ${{bytesToHex(r)}}")
                return r
            }}

            // Try standard NDEF Type 4 AID select (non-fatal if chip responds directly)
            try {{
                tx(hexToBytes("00A4040007D2760000850101"), "SEL_NDEF")
            }} catch (e: Exception) {{
                sb.appendLine("SEL_NDEF err: ${{e.message}}")
            }}

            if (mode == "probe") {{
                val rD1 = try {{ tx(hexToBytes("00D1000000"), "00D1") }} catch (e: Exception) {{ sb.appendLine("00D1 err: ${{e.message}}"); ByteArray(0) }}
                val rD8 = try {{ tx(hexToBytes("F0D8000005000000000E"), "F0D8") }} catch (e: Exception) {{ sb.appendLine("F0D8 err: ${{e.message}}"); ByteArray(0) }}
                val rEB = try {{ tx(hexToBytes("00EB000002"), "00EB") }} catch (e: Exception) {{ sb.appendLine("00EB err: ${{e.message}}"); ByteArray(0) }}
                try {{ tx(hexToBytes("00D5000000"), "00D5") }} catch (e: Exception) {{ sb.appendLine("00D5 err: ${{e.message}}") }}
                finishNfc(mapOf(
                    "ok" to true,
                    "uid" to uid,
                    "historicalBytes" to hist,
                    "initialAid" to "D2760000850101",
                    "respD1" to bytesToHex(rD1),
                    "respD8" to bytesToHex(rD8),
                    "respEB" to bytesToHex(rEB),
                    "log" to sb.toString()
                ))
            }} else if (mode == "write" && (!lzoBlocks.isNullOrEmpty() || imageBytes != null)) {{
                val chunkSize = 250
                if (!lzoBlocks.isNullOrEmpty()) {{
                    var totalSub = 0
                    for (bIdx in lzoBlocks.indices) {{
                        val blk = lzoBlocks[bIdx]
                        var off = 0
                        var subIdx = 0
                        while (off < blk.size) {{
                            val end = minOf(off + chunkSize, blk.size)
                            val len = end - off
                            val isLast = if (end == blk.size) 1 else 0
                            val apdu = ByteArray(7 + len)
                            apdu[0] = 0xF0.toByte()
                            apdu[1] = 0xD3.toByte()
                            apdu[2] = (section and 0x7F).toByte()
                            apdu[3] = isLast.toByte()
                            apdu[4] = (len + 2).toByte()
                            apdu[5] = (bIdx and 0xFF).toByte()
                            apdu[6] = (subIdx and 0xFF).toByte()
                            System.arraycopy(blk, off, apdu, 7, len)
                            val resp = iso.transceive(apdu)
                            if (resp.size < 2 || resp[resp.size - 2] != 0x90.toByte() || resp[resp.size - 1] != 0x00.toByte()) {{
                                sb.appendLine("F0D3 blk=$bIdx sub=$subIdx FAILED -> ${{bytesToHex(resp)}}")
                                finishNfc(mapOf("ok" to false, "message" to "写入第 $bIdx 块失败 (${{bytesToHex(resp)}})", "log" to sb.toString()))
                                return
                            }}
                            off = end
                            subIdx++
                            totalSub++
                        }}
                    }}
                    sb.appendLine("F0D3 OK (${{lzoBlocks.size}} blocks, $totalSub subchunks)")
                }} else if (imageBytes != null) {{
                    var offset = 0
                    var seq = 0
                    while (offset < imageBytes.size) {{
                        val end = minOf(offset + chunkSize, imageBytes.size)
                        val len = end - offset
                        val apdu = ByteArray(5 + len)
                        apdu[0] = 0xF0.toByte()
                        apdu[1] = 0xD2.toByte()
                        apdu[2] = (section and 0x7F).toByte()
                        apdu[3] = (seq and 0xFF).toByte()
                        apdu[4] = len.toByte()
                        System.arraycopy(imageBytes, offset, apdu, 5, len)
                        val resp = iso.transceive(apdu)
                        if (resp.size < 2 || resp[resp.size - 2] != 0x90.toByte() || resp[resp.size - 1] != 0x00.toByte()) {{
                            sb.appendLine("F0D2 seq=$seq FAILED -> ${{bytesToHex(resp)}}")
                            finishNfc(mapOf("ok" to false, "message" to "写入第 $seq 包失败 (${{bytesToHex(resp)}})", "log" to sb.toString()))
                            return
                        }}
                        offset = end
                        seq++
                    }}
                    sb.appendLine("F0D2 OK ($seq chunks, ${{imageBytes.size}} bytes)")
                }}
                val refCmd = if (refreshAlt) "F0D4850000" else "F0D4050000"
                val refResp = tx(hexToBytes(refCmd), "REFRESH")
                // Poll F0DE until idle or timeout
                val deadline = System.currentTimeMillis() + 20000
                while (System.currentTimeMillis() < deadline) {{
                    try {{
                        Thread.sleep(500)
                        val poll = iso.transceive(hexToBytes("F0DE000001"))
                        if (poll.size >= 3 && poll[0].toInt() == 0) {{
                            sb.appendLine("POLL DONE -> ${{bytesToHex(poll)}}")
                            break
                        }}
                    }} catch (_: Exception) {{
                        break
                    }}
                }}
                val okRef = refResp.size >= 2 && refResp[refResp.size - 2] == 0x90.toByte()
                finishNfc(mapOf(
                    "ok" to okRef,
                    "message" to if (okRef) "写入并刷新成功！" else "刷新指令返回 ${{bytesToHex(refResp)}}",
                    "log" to sb.toString()
                ))
            }} else {{
                val refCmd = if (refreshAlt) "F0D4850000" else "F0D4050000"
                val refResp = tx(hexToBytes(refCmd), "REFRESH")
                finishNfc(mapOf("ok" to true, "message" to "刷新指令已发送 (${{bytesToHex(refResp)}})", "log" to sb.toString()))
            }}
        }} catch (e: Exception) {{
            sb.appendLine("ERR: ${{e.message}}")
            finishNfc(mapOf("ok" to false, "message" to "NFC 通信中断：${{e.message ?: "请贴紧手机壳重试"}}", "log" to sb.toString()))
        }} finally {{
            try {{ iso.close() }} catch (_: Exception) {{}}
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
        stopNfcReader()
        leaveHotspotInternal()
        super.onDestroy()
    }}
}}
"""


IOS_APP_DELEGATE_SWIFT = """import Flutter
import UIKit
import NetworkExtension
import CoreNFC

private extension Data {
  var hexString: String {
    map { String(format: "%02X", $0) }.joined()
  }

  init?(hexString: String) {
    let clean = hexString.filter { $0.isHexDigit }
    guard clean.count % 2 == 0 else { return nil }
    var out = Data(capacity: clean.count / 2)
    var idx = clean.startIndex
    while idx < clean.endIndex {
      let next = clean.index(idx, offsetBy: 2)
      guard let byte = UInt8(clean[idx..<next], radix: 16) else { return nil }
      out.append(byte)
      idx = next
    }
    self = out
  }
}

final class NfcCaseManager: NSObject, NFCTagReaderSessionDelegate {
  private var session: NFCTagReaderSession?
  private var pendingResult: FlutterResult?
  private var mode: String = "probe"
  private var imageBytes: Data = Data()
  private var lzoBlocks: [Data] = []
  private var section: Int = 0
  private var refreshAlt: Bool = true
  private var refreshSent: Bool = false
  private var finished = false

  func start(
    mode: String,
    bytes: Data?,
    lzoBlocks: [Data]?,
    section: Int,
    refreshAlt: Bool,
    result: @escaping FlutterResult
  ) {
    guard NFCTagReaderSession.readingAvailable else {
      result(["ok": false, "message": "当前设备不支持 NFC 读取", "log": ""])
      return
    }
    session?.invalidate()
    self.mode = mode
    self.imageBytes = bytes ?? Data()
    self.lzoBlocks = lzoBlocks ?? []
    self.section = section
    self.refreshAlt = refreshAlt
    self.refreshSent = false
    self.pendingResult = result
    self.finished = false

    let s = NFCTagReaderSession(pollingOption: [.iso14443], delegate: self, queue: nil)
    s?.alertMessage = mode == "probe"
      ? "请将 iPhone 顶部贴近 NFC 墨水屏手机壳"
      : "请将 iPhone 顶部紧贴 NFC 墨水屏手机壳，写入期间勿移开"
    self.session = s
    s?.begin()
  }

  func cancel() {
    session?.invalidate()
    session = nil
  }

  private func complete(_ payload: [String: Any]) {
    DispatchQueue.main.async { [weak self] in
      guard let self = self, !self.finished else { return }
      self.finished = true
      let cb = self.pendingResult
      self.pendingResult = nil
      self.session = nil
      cb?(payload)
    }
  }

  private func transceive(_ tag: NFCISO7816Tag, _ raw: Data) throws -> (Data, UInt8, UInt8) {
    guard let apdu = NFCISO7816APDU(data: raw) else {
      throw NSError(domain: "NfcCase", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid APDU"])
    }
    let sem = DispatchSemaphore(value: 0)
    var respData = Data()
    var outSw1: UInt8 = 0
    var outSw2: UInt8 = 0
    var outErr: Error?
    tag.sendCommand(apdu: apdu) { data, sw1, sw2, err in
      respData = data
      outSw1 = sw1
      outSw2 = sw2
      outErr = err
      sem.signal()
    }
    sem.wait()
    if let err = outErr { throw err }
    return (respData, outSw1, outSw2)
  }

  func tagReaderSessionDidBecomeActive(_ session: NFCTagReaderSession) {}

  func tagReaderSession(_ session: NFCTagReaderSession, didInvalidateWithError error: Error) {
    let nsErr = error as NSError
    if self.refreshSent {
      complete(["ok": true, "message": "写入并刷新完成！", "log": "Session closed after refresh"])
      return
    }
    if nsErr.code == NFCReaderError.readerSessionInvalidationErrorUserCanceled.rawValue {
      complete(["ok": false, "message": "已取消 NFC 扫描", "log": ""])
    } else {
      complete(["ok": false, "message": error.localizedDescription, "log": ""])
    }
  }

  func tagReaderSession(_ session: NFCTagReaderSession, didDetect tags: [NFCTag]) {
    guard let first = tags.first else { return }
    guard case let .iso7816(tag) = first else {
      session.invalidate(errorMessage: "未检测到 ISO 7816 墨水屏标签")
      complete(["ok": false, "message": "标签不是 ISO 7816 类型", "log": ""])
      return
    }

    session.connect(to: first) { [weak self] err in
      guard let self = self else { return }
      if let err = err {
        session.invalidate(errorMessage: "连接失败，请贴紧重试")
        self.complete(["ok": false, "message": err.localizedDescription, "log": ""])
        return
      }

      DispatchQueue.global(qos: .userInitiated).async {
        var logs: [String] = []
        let uid = tag.identifier.hexString
        let hist = tag.historicalBytes?.hexString ?? ""
        let aid = tag.initialSelectedAID
        logs.append("UID=\\(uid) HIST=\\(hist) AID=\\(aid)")

        func txHex(_ hex: String, _ label: String) -> String {
          guard let raw = Data(hexString: hex) else { return "" }
          do {
            let (d, sw1, sw2) = try self.transceive(tag, raw)
            var full = d
            full.append(sw1)
            full.append(sw2)
            let hs = full.hexString
            logs.append("\\(label) -> \\(hs)")
            return hs
          } catch {
            logs.append("\\(label) err: \\(error.localizedDescription)")
            return ""
          }
        }

        if self.mode == "probe" {
          let rD1 = txHex("00D1000000", "00D1")
          let rD8 = txHex("F0D8000005000000000E", "F0D8")
          let rEB = txHex("00EB000002", "00EB")
          _ = txHex("00D5000000", "00D5")
          session.alertMessage = "识别完成！"
          session.invalidate()
          self.complete([
            "ok": true,
            "uid": uid,
            "historicalBytes": hist,
            "initialAid": aid,
            "respD1": rD1,
            "respD8": rD8,
            "respEB": rEB,
            "log": logs.joined(separator: "\\n")
          ])
        } else if self.mode == "write" {
          let chunkSize = 250
          do {
            if !self.lzoBlocks.isEmpty {
              let nBlocks = self.lzoBlocks.count
              var totalSub = 0
              for (bIdx, blk) in self.lzoBlocks.enumerated() {
                var off = 0
                var subIdx = 0
                while off < blk.count {
                  let end = min(off + chunkSize, blk.count)
                  let sub = blk.subdata(in: off..<end)
                  let isLast: UInt8 = (end == blk.count) ? 1 : 0
                  var apdu = Data([
                    0xF0, 0xD3,
                    UInt8(self.section & 0x7F),
                    isLast,
                    UInt8(sub.count + 2),
                    UInt8(bIdx & 0xFF),
                    UInt8(subIdx & 0xFF),
                  ])
                  apdu.append(sub)
                  let (_, sw1, sw2) = try self.transceive(tag, apdu)
                  if sw1 != 0x90 || sw2 != 0x00 {
                    let swHex = String(format: "%02X%02X", sw1, sw2)
                    logs.append("F0D3 blk=\\(bIdx) sub=\\(subIdx) FAILED SW=\\(swHex)")
                    session.invalidate(errorMessage: "写入第 \\(bIdx) 块失败 (\\(swHex))")
                    self.complete(["ok": false, "message": "写入第 \\(bIdx) 块失败 (\\(swHex))", "log": logs.joined(separator: "\\n")])
                    return
                  }
                  off = end
                  subIdx += 1
                  totalSub += 1
                }
                let pct = Int(Double(bIdx + 1) * 100.0 / Double(max(1, nBlocks)))
                session.alertMessage = "正在写入手机壳 \\(pct)%… 请勿移开"
              }
              logs.append("F0D3 OK (\\(nBlocks) blocks, \\(totalSub) subchunks)")
            } else {
              let total = self.imageBytes.count
              var offset = 0
              var seq = 0
              while offset < total {
                let end = min(offset + chunkSize, total)
                let chunk = self.imageBytes.subdata(in: offset..<end)
                var apdu = Data([0xF0, 0xD2, UInt8(self.section & 0x7F), UInt8(seq & 0xFF), UInt8(chunk.count)])
                apdu.append(chunk)
                let (_, sw1, sw2) = try self.transceive(tag, apdu)
                if sw1 != 0x90 || sw2 != 0x00 {
                  let swHex = String(format: "%02X%02X", sw1, sw2)
                  logs.append("F0D2 seq=\\(seq) FAILED SW=\\(swHex)")
                  session.invalidate(errorMessage: "写入第 \\(seq) 包失败 (\\(swHex))")
                  self.complete(["ok": false, "message": "写入第 \\(seq) 包失败 (\\(swHex))", "log": logs.joined(separator: "\\n")])
                  return
                }
                offset = end
                seq += 1
                if seq % 8 == 0 || offset == total {
                  let pct = Int(Double(offset) * 100.0 / Double(max(1, total)))
                  session.alertMessage = "正在写入手机壳 \\(pct)%… 请勿移开"
                }
              }
              logs.append("F0D2 OK (\\(seq) chunks, \\(total) bytes)")
            }
            session.alertMessage = "传输完成，正在刷新墨水屏（约 12 秒）… 请保持贴合"
            self.refreshSent = true
            let refHex = self.refreshAlt ? "F0D4850000" : "F0D4050000"
            let refResp = txHex(refHex, "REFRESH")

            // F0D485 normally blocks until refresh completes; only poll F0DE briefly
            // and exit immediately on idle, unsupported SW, or tag disconnect to avoid
            // hitting iOS's 60s NFCTagReaderSession hard limit.
            if refResp.hasSuffix("9000"), let pollRaw = Data(hexString: "F0DE000001") {
              let deadline = Date().addingTimeInterval(6.0)
              while Date() < deadline {
                Thread.sleep(forTimeInterval: 0.4)
                guard let (pd, sw1, sw2) = try? self.transceive(tag, pollRaw) else {
                  break
                }
                if sw1 != 0x90 || sw2 != 0x00 {
                  logs.append("POLL STOP SW=\\(String(format: "%02X%02X", sw1, sw2))")
                  break
                }
                if pd.isEmpty || pd.first == 0 {
                  logs.append("POLL DONE -> \\(pd.hexString)")
                  break
                }
              }
            }
            let okRef = refResp.hasSuffix("9000") || refResp.isEmpty
            if okRef {
              session.alertMessage = "写入并刷新成功！"
              session.invalidate()
            } else {
              session.invalidate(errorMessage: "刷新指令返回 \\(refResp)")
            }
            self.complete([
              "ok": okRef,
              "message": okRef ? "写入并刷新成功！" : "刷新指令返回 \\(refResp)",
              "log": logs.joined(separator: "\\n")
            ])
          } catch {
            logs.append("ERR: \\(error.localizedDescription)")
            if self.refreshSent {
              session.alertMessage = "写入并刷新完成！"
              session.invalidate()
              self.complete(["ok": true, "message": "写入并刷新完成！", "log": logs.joined(separator: "\\n")])
            } else {
              session.invalidate(errorMessage: "NFC 中断，请贴紧重试")
              self.complete(["ok": false, "message": "NFC 通信中断：\\(error.localizedDescription)", "log": logs.joined(separator: "\\n")])
            }
          }
        } else {
          let refHex = self.refreshAlt ? "F0D4850000" : "F0D4050000"
          let refResp = txHex(refHex, "REFRESH")
          session.alertMessage = "刷新指令已发送"
          session.invalidate()
          self.complete(["ok": true, "message": "刷新指令已发送 (\\(refResp))", "log": logs.joined(separator: "\\n")])
        }
      }
    }
  }
}

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let hotspotChannelName = "com.robotsoftwarelab.inkframe/hotspot"
  private let nfcChannelName = "com.robotsoftwarelab.inkframe/nfc_case"
  private var channelsRegistered = false
  private let nfcManager = NfcCaseManager()
  private lazy var wifiOnlySession: URLSession = {
    let cfg = URLSessionConfiguration.ephemeral
    cfg.allowsCellularAccess = false
    cfg.allowsConstrainedNetworkAccess = true
    cfg.allowsExpensiveNetworkAccess = true
    cfg.waitsForConnectivity = false
    cfg.timeoutIntervalForRequest = 15
    cfg.timeoutIntervalForResource = 60
    return URLSession(configuration: cfg)
  }()

  private func registerChannels(messenger: FlutterBinaryMessenger) {
    guard !channelsRegistered else { return }
    channelsRegistered = true

    let hotspotChannel = FlutterMethodChannel(
      name: hotspotChannelName,
      binaryMessenger: messenger
    )
    hotspotChannel.setMethodCallHandler { [weak self] call, result in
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
      case "wifiHttp":
        let args = call.arguments as? [String: Any]
        self?.performWifiHttp(args: args, result: result)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    let nfcChannel = FlutterMethodChannel(
      name: nfcChannelName,
      binaryMessenger: messenger
    )
    nfcChannel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { return }
      switch call.method {
      case "probeCase":
        self.nfcManager.start(mode: "probe", bytes: nil, lzoBlocks: nil, section: 0, refreshAlt: true, result: result)
      case "writeCase":
        let args = call.arguments as? [String: Any]
        let typed = args?["bytes"] as? FlutterStandardTypedData
        let rawBlocks = args?["lzoBlocks"] as? [FlutterStandardTypedData]
        let blocks = rawBlocks?.map { $0.data }
        let section = args?["section"] as? Int ?? 0
        let refreshAlt = args?["refreshAlt"] as? Bool ?? true
        let hasBlocks = (blocks?.isEmpty == false)
        let hasBytes = (typed?.data.isEmpty == false)
        guard hasBlocks || hasBytes else {
          result(["ok": false, "message": "图片数据为空", "log": ""])
          return
        }
        self.nfcManager.start(mode: "write", bytes: typed?.data, lzoBlocks: blocks, section: section, refreshAlt: refreshAlt, result: result)
      case "refreshOnly":
        let args = call.arguments as? [String: Any]
        let refreshAlt = args?["refreshAlt"] as? Bool ?? true
        self.nfcManager.start(mode: "refresh", bytes: nil, lzoBlocks: nil, section: 0, refreshAlt: refreshAlt, result: result)
      case "cancelNfc":
        self.nfcManager.cancel()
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
    registerChannels(messenger: engineBridge.applicationRegistrar.messenger())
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

  private func performWifiHttp(args: [String: Any]?, result: @escaping FlutterResult) {
    guard let urlStr = args?["url"] as? String, let url = URL(string: urlStr) else {
      result(["ok": false, "status": 0, "error": "invalid url", "body": ""])
      return
    }
    var req = URLRequest(url: url)
    req.httpMethod = (args?["method"] as? String) ?? "GET"
    let timeoutMs = (args?["timeoutMs"] as? Int) ?? 8000
    req.timeoutInterval = Double(timeoutMs) / 1000.0
    req.allowsCellularAccess = false
    if let headers = args?["headers"] as? [String: String] {
      for (k, v) in headers {
        req.setValue(v, forHTTPHeaderField: k)
      }
    }
    if let bodyTyped = args?["body"] as? FlutterStandardTypedData {
      req.httpBody = bodyTyped.data
    }
    let task = wifiOnlySession.dataTask(with: req) { data, response, error in
      DispatchQueue.main.async {
        if let err = error as NSError? {
          result([
            "ok": false,
            "status": 0,
            "code": err.code,
            "error": err.localizedDescription,
            "body": "",
          ])
          return
        }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        let bodyStr = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        result([
          "ok": code >= 200 && code < 300,
          "status": code,
          "error": "",
          "body": bodyStr,
        ])
      }
    }
    task.resume()
  }
}
"""


IOS_HOTSPOT_ENTITLEMENTS = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
\t<key>com.apple.developer.networking.HotspotConfiguration</key>
\t<true/>
\t<key>com.apple.developer.nfc.readersession.formats</key>
\t<array>
\t\t<string>TAG</string>
\t</array>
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
    <uses-permission android:name="android.permission.NFC" />
    <uses-feature android:name="android.hardware.bluetooth_le" android:required="true" />
    <uses-feature android:name="android.hardware.nfc" android:required="false" />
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
\t<key>NFCReaderUsageDescription</key>
\t<string>用于通过 NFC 读取并写入你的墨水屏手机壳画面</string>
\t<key>com.apple.developer.nfc.readersession.iso7816.select-identifiers</key>
\t<array>
\t\t<string>D2760000850101</string>
\t\t<string>D2760000850100</string>
\t\t<string>A000000003000000</string>
\t\t<string>F0010203040506</string>
\t</array>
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
