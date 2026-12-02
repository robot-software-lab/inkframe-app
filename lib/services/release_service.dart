import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';

const String kInkFrameAppVersion = '0.10.10';
const String kGitHubReleaseRepo = 'robot-software-lab/inkframe-releases';

class GitHubReleaseInfo {
  const GitHubReleaseInfo({
    required this.tag,
    required this.version,
    required this.name,
    required this.notes,
    required this.publishedAt,
    required this.htmlUrl,
    required this.assetName,
    required this.assetUrl,
    required this.assetSize,
    this.sha256Url,
  });

  final String tag;
  final String version; // Normalized semver, e.g. "0.6.0"
  final String name;
  final String notes;
  final String publishedAt;
  final String htmlUrl;
  final String assetName;
  final String assetUrl;
  final int assetSize;
  final String? sha256Url;
}

class ReleaseCheckResult {
  const ReleaseCheckResult({
    this.latestFirmware,
    this.latestApp,
    this.error,
  });

  final GitHubReleaseInfo? latestFirmware;
  final GitHubReleaseInfo? latestApp;
  final String? error;
}

class ReleaseService {
  static String normalizeVersion(String raw) {
    final s = raw.trim();
    final m = RegExp(r'(\d+\.\d+\.\d+)').firstMatch(s);
    if (m != null) return m.group(1)!;
    return s.replaceFirst(RegExp(r'^(fw-)?v'), '');
  }

  /// Returns >0 if a > b, <0 if a < b, 0 if equal (or non-semver identical).
  static int compareSemver(String a, String b) {
    final pa = normalizeVersion(a).split('.');
    final pb = normalizeVersion(b).split('.');
    if (pa.length == 3 && pb.length == 3) {
      for (int i = 0; i < 3; i++) {
        final va = int.tryParse(pa[i]) ?? 0;
        final vb = int.tryParse(pb[i]) ?? 0;
        if (va != vb) return va.compareTo(vb);
      }
      return 0;
    }
    return a.trim().compareTo(b.trim());
  }

  static bool isFirmwareNewer(String latestTag, String? deviceVer) {
    if (deviceVer == null || deviceVer.trim().isEmpty) return true;
    final normDev = normalizeVersion(deviceVer);
    final isSemverDev = RegExp(r'^\d+\.\d+\.\d+$').hasMatch(normDev);
    if (!isSemverDev) return true; // Dev git-hash build -> release available
    return compareSemver(latestTag, normDev) > 0;
  }

  static bool isAppNewer(String latestTag) {
    return compareSemver(latestTag, kInkFrameAppVersion) > 0;
  }

  static String _unescapeHtml(String s) {
    return s
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&amp;', '&');
  }

  static String _stripHtml(String raw) {
    final unescaped = _unescapeHtml(raw);
    return unescaped
        .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
        .replaceAll(RegExp(r'</p\s*>', caseSensitive: false), '\n')
        .replaceAll(RegExp(r'<[^>]+>'), '')
        .replaceAll(RegExp(r'\n{3,}'), '\n\n')
        .trim();
  }

  /// Dynamically queries GitHub's official `releases.atom` feed — NO static manifest
  /// and NO `api.github.com` 60 req/hr IP rate limit!
  /// - Firmware releases: tag `fw-vX.Y.Z` -> `inkframe-esp32c5-app.bin` + `SHA256SUMS.txt`
  /// - App releases: tag `vX.Y.Z` -> `InkFrame-android.apk` / `InkFrame-ios-unsigned.ipa`
  static Future<ReleaseCheckResult> checkLatestReleases() async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 12);
    try {
      final uri = Uri.parse('https://github.com/$kGitHubReleaseRepo/releases.atom');
      final req = await client.getUrl(uri);
      req.headers.set('Accept', 'application/atom+xml, application/xml, text/xml');
      req.headers.set('User-Agent', 'InkFrame-App/$kInkFrameAppVersion');
      req.headers.set('Cache-Control', 'no-cache');

      final resp = await req.close().timeout(const Duration(seconds: 12));
      final xml = await resp.transform(utf8.decoder).join();
      if (resp.statusCode != 200) {
        return ReleaseCheckResult(error: 'GitHub Releases HTTP ${resp.statusCode}');
      }

      GitHubReleaseInfo? latestFw;
      GitHubReleaseInfo? latestApp;

      final entryRe = RegExp(r'<entry>([\s\S]*?)</entry>');
      final linkRe = RegExp(r'href="https://github\.com/[^"]+/releases/tag/([^"]+)"');
      final titleRe = RegExp(r'<title[^>]*>([\s\S]*?)</title>');
      final updatedRe = RegExp(r'<updated>([^<]+)</updated>');
      final contentRe = RegExp(r'<content[^>]*>([\s\S]*?)</content>');

      for (final m in entryRe.allMatches(xml)) {
        final block = m.group(1) ?? '';
        final tagMatch = linkRe.firstMatch(block);
        if (tagMatch == null) continue;
        final tag = Uri.decodeComponent(tagMatch.group(1)!.trim());
        final title = _unescapeHtml(titleRe.firstMatch(block)?.group(1)?.trim() ?? tag);
        final updatedRaw = updatedRe.firstMatch(block)?.group(1)?.trim() ?? '';
        final pubDate = updatedRaw.length >= 10 ? updatedRaw.substring(0, 10) : updatedRaw;
        final notes = _stripHtml(contentRe.firstMatch(block)?.group(1) ?? '');
        final htmlUrl = 'https://github.com/$kGitHubReleaseRepo/releases/tag/$tag';
        final dlBase = 'https://github.com/$kGitHubReleaseRepo/releases/download/$tag';

        if (latestFw == null && tag.startsWith('fw-v')) {
          latestFw = GitHubReleaseInfo(
            tag: tag,
            version: normalizeVersion(tag),
            name: title,
            notes: notes,
            publishedAt: pubDate,
            htmlUrl: htmlUrl,
            assetName: 'inkframe-esp32c5-app.ebin',
            assetUrl: '$dlBase/inkframe-esp32c5-app.ebin',
            assetSize: 0,
            sha256Url: '$dlBase/SHA256SUMS.txt',
          );
        } else if (latestApp == null &&
            tag.startsWith('v') &&
            !tag.startsWith('fw-')) {
          final assetName = Platform.isAndroid
              ? 'InkFrame-android.apk'
              : 'InkFrame-ios-unsigned.ipa';
          latestApp = GitHubReleaseInfo(
            tag: tag,
            version: normalizeVersion(tag),
            name: title,
            notes: notes,
            publishedAt: pubDate,
            htmlUrl: htmlUrl,
            assetName: assetName,
            assetUrl: '$dlBase/$assetName',
            assetSize: 0,
          );
        }

        if (latestFw != null && latestApp != null) break;
      }

      return ReleaseCheckResult(latestFirmware: latestFw, latestApp: latestApp);
    } catch (e) {
      return ReleaseCheckResult(error: '$e');
    } finally {
      client.close();
    }
  }

  /// Returns true if bytes start with encrypted IKFE magic ("IKFE") or raw ESP32 0xE9 magic.
  static bool isValidFirmwareBytes(Uint8List bytes) {
    if (bytes.length < 65536) return false;
    if (bytes[0] == 0xE9) return true;
    return bytes[0] == 0x49 &&
        bytes[1] == 0x4B &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x45;
  }

  /// Downloads firmware `.ebin` / `.bin` from GitHub Release with progress callback,
  /// and verifies SHA-256 against `SHA256SUMS.txt` when available.
  static Future<Uint8List> downloadFirmware(
    GitHubReleaseInfo fw, {
    void Function(double progress, int received, int total)? onProgress,
  }) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      String? expectedSha;
      if (fw.sha256Url != null && fw.sha256Url!.isNotEmpty) {
        try {
          final sReq = await client.getUrl(Uri.parse(fw.sha256Url!));
          sReq.headers.set('User-Agent', 'InkFrame-App/$kInkFrameAppVersion');
          final sResp = await sReq.close().timeout(const Duration(seconds: 10));
          if (sResp.statusCode == 200) {
            final txt = await sResp.transform(utf8.decoder).join();
            for (final line in txt.split('\n')) {
              if (line.contains(fw.assetName) || line.contains('app.bin')) {
                final m = RegExp(r'([0-9a-fA-F]{64})').firstMatch(line);
                if (m != null) {
                  expectedSha = m.group(1)!.toLowerCase();
                  break;
                }
              }
            }
          }
        } catch (_) {
          // Optional pre-check; device still verifies image header + SHA-256
        }
      }

      final req = await client.getUrl(Uri.parse(fw.assetUrl));
      req.headers.set('User-Agent', 'InkFrame-App/$kInkFrameAppVersion');
      final resp = await req.close().timeout(const Duration(seconds: 20));
      if (resp.statusCode != 200) {
        throw HttpException('下载固件失败：HTTP ${resp.statusCode}');
      }

      final total = resp.contentLength > 0 ? resp.contentLength : fw.assetSize;
      final builder = BytesBuilder(copy: false);
      int received = 0;
      await for (final chunk in resp.timeout(const Duration(seconds: 30))) {
        builder.add(chunk);
        received += chunk.length;
        if (onProgress != null && total > 0) {
          onProgress((received / total).clamp(0.0, 1.0), received, total);
        }
      }

      final bytes = builder.takeBytes();
      if (!isValidFirmwareBytes(bytes)) {
        throw const FormatException('下载的文件不是有效的 InkFrame 固件');
      }
      if (expectedSha != null) {
        final actualSha = sha256.convert(bytes).toString().toLowerCase();
        if (actualSha != expectedSha) {
          throw StateError('固件 SHA-256 校验失败，请重试下载');
        }
      }
      return bytes;
    } finally {
      client.close();
    }
  }
}
