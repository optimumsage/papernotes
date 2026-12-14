import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:open_filex/open_filex.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/constants.dart';

/// The result of an update check against the GitHub Releases API.
class UpdateInfo {
  final bool updateAvailable;
  final String currentVersion;
  final String latestVersion;
  final String? notes;
  final String? assetUrl; // platform-matched downloadable asset
  final String? assetName;
  final String htmlUrl; // release page (used for manual desktop updates)

  const UpdateInfo({
    required this.updateAvailable,
    required this.currentVersion,
    required this.latestVersion,
    required this.htmlUrl,
    this.notes,
    this.assetUrl,
    this.assetName,
  });
}

class UpdateException implements Exception {
  final String message;
  UpdateException(this.message);
  @override
  String toString() => message;
}

/// Checks GitHub Releases for a newer build and, on Android, downloads and
/// launches the signed APK so the app can update itself. On desktop the
/// download asset can't safely replace a running binary, so we open the
/// release page in the browser instead.
class UpdateService {
  Uri get _latestReleaseUri => Uri.parse(
      'https://api.github.com/repos/${AppConfig.githubOwner}/${AppConfig.githubRepo}/releases/latest');

  Future<String> currentVersion() async =>
      (await PackageInfo.fromPlatform()).version;

  Future<UpdateInfo> check() async {
    final current = await currentVersion();
    final res = await http.get(_latestReleaseUri,
        headers: {'Accept': 'application/vnd.github+json'});

    if (res.statusCode == 404) {
      throw UpdateException('No releases published yet.');
    }
    if (res.statusCode != 200) {
      throw UpdateException('Update check failed (${res.statusCode}).');
    }

    final json = jsonDecode(res.body) as Map<String, dynamic>;
    final latest = (json['tag_name'] as String? ?? '').replaceFirst('v', '');
    final assets = ((json['assets'] as List?) ?? const [])
        .cast<Map<String, dynamic>>();
    final asset = _assetForPlatform(assets);

    return UpdateInfo(
      updateAvailable: _isNewer(latest, current),
      currentVersion: current,
      latestVersion: latest,
      notes: json['body'] as String?,
      htmlUrl: json['html_url'] as String? ??
          'https://github.com/${AppConfig.githubOwner}/${AppConfig.githubRepo}/releases',
      assetUrl: asset?['browser_download_url'] as String?,
      assetName: asset?['name'] as String?,
    );
  }

  /// Applies the update. Android installs the APK directly (requires the
  /// "install unknown apps" permission); other platforms open the release page.
  Future<void> applyUpdate(UpdateInfo info,
      {void Function(double progress)? onProgress}) async {
    if (Platform.isAndroid && info.assetUrl != null) {
      final file = await _download(info.assetUrl!, info.assetName ?? 'update.apk',
          onProgress: onProgress);
      final result = await OpenFilex.open(file.path,
          type: 'application/vnd.android.package-archive');
      if (result.type != ResultType.done) {
        throw UpdateException('Could not start the installer: ${result.message}');
      }
    } else {
      final uri = Uri.parse(info.assetUrl ?? info.htmlUrl);
      if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
        throw UpdateException('Could not open the download page.');
      }
    }
  }

  // ---- internals ----

  Future<File> _download(String url, String name,
      {void Function(double)? onProgress}) async {
    final dir = await getTemporaryDirectory();
    final file = File('${dir.path}/$name');
    final req = http.Request('GET', Uri.parse(url));
    final client = http.Client();
    try {
      final res = await client.send(req);
      if (res.statusCode != 200) {
        throw UpdateException('Download failed (${res.statusCode}).');
      }

      final total = res.contentLength ?? 0;
      var received = 0;
      final sink = file.openWrite();
      try {
        await for (final chunk in res.stream) {
          sink.add(chunk);
          received += chunk.length;
          if (total > 0) onProgress?.call(received / total);
        }
      } finally {
        // Always release the handle — a mid-download network error must not
        // keep the file locked (Windows) for the retry.
        await sink.close();
      }
      return file;
    } finally {
      client.close();
    }
  }

  Map<String, dynamic>? _assetForPlatform(List<Map<String, dynamic>> assets) {
    final platform = Platform.isAndroid
        ? UpdatePlatform.android
        : Platform.isMacOS
            ? UpdatePlatform.macos
            : Platform.isWindows
                ? UpdatePlatform.windows
                : Platform.isLinux
                    ? UpdatePlatform.linux
                    : null;
    if (platform == null) return null;
    return pickAsset(assets, platform: platform, abi: Abi.current());
  }

  /// Semantic-version "greater than" comparison of dotted numeric versions.
  bool _isNewer(String latest, String current) {
    List<int> parts(String v) => v
        .split('+')
        .first
        .split('.')
        .map((p) => int.tryParse(p.trim()) ?? 0)
        .toList();
    final a = parts(latest), b = parts(current);
    for (var i = 0; i < a.length || i < b.length; i++) {
      final x = i < a.length ? a[i] : 0;
      final y = i < b.length ? b[i] : 0;
      if (x != y) return x > y;
    }
    return false;
  }
}

/// Platforms the updater knows how to find a release asset for.
enum UpdatePlatform { android, macos, windows, linux }

/// The release-asset suffix of the per-ABI Android split APK for [abi]
/// (e.g. `papernotes-1.2.3-android_arm64-v8a.apk`), or null when no split is
/// published for that ABI.
String? androidAbiSuffix(Abi abi) {
  if (abi == Abi.androidArm64) return 'arm64-v8a';
  if (abi == Abi.androidArm) return 'armeabi-v7a';
  if (abi == Abi.androidX64) return 'x86_64';
  return null;
}

/// Picks the release asset to download for [platform] from a GitHub release's
/// `assets` list. Pure, so it can be unit-tested without a device.
///
/// Android preference order:
///   1. the split APK matching the running [abi] (`-android_<abi>.apk`),
///   2. the universal APK (`-android.apk`),
///   3. any `.apk` (releases published before split APKs existed).
/// Desktop platforms match on platform token + archive extension.
Map<String, dynamic>? pickAsset(
  List<Map<String, dynamic>> assets, {
  required UpdatePlatform platform,
  Abi? abi,
}) {
  String nameOf(Map<String, dynamic> a) =>
      (a['name'] as String? ?? '').toLowerCase();
  Map<String, dynamic>? firstWhere(bool Function(String name) test) {
    for (final a in assets) {
      if (test(nameOf(a))) return a;
    }
    return null;
  }

  bool match(String name, String token, String ext) =>
      name.contains(token) && name.endsWith(ext);

  switch (platform) {
    case UpdatePlatform.android:
      final suffix = abi == null ? null : androidAbiSuffix(abi);
      return (suffix == null
              ? null
              : firstWhere((n) => n.endsWith('-android_$suffix.apk'))) ??
          firstWhere((n) => n.endsWith('-android.apk')) ??
          firstWhere((n) => n.endsWith('.apk'));
    case UpdatePlatform.macos:
      return firstWhere((n) => match(n, 'macos', '.zip'));
    case UpdatePlatform.windows:
      return firstWhere((n) => match(n, 'windows', '.zip'));
    case UpdatePlatform.linux:
      return firstWhere((n) => match(n, 'linux', '.tar.gz'));
  }
}
