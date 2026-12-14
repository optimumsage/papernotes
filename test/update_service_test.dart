import 'dart:ffi' show Abi;

import 'package:flutter_test/flutter_test.dart';
import 'package:papernote/data/update_service.dart';

Map<String, dynamic> _a(String name) =>
    {'name': name, 'browser_download_url': 'https://example.com/$name'};

String? _pick(List<Map<String, dynamic>> assets, UpdatePlatform p,
        {Abi? abi}) =>
    pickAsset(assets, platform: p, abi: abi)?['name'] as String?;

void main() {
  // Mirrors the order GitHub lists assets in (alphabetical) for a release
  // built by .github/workflows/release.yml.
  final fullRelease = [
    _a('SHA256SUMS.txt'),
    _a('papernotes-1.2.3-android.apk'),
    _a('papernotes-1.2.3-android_arm64-v8a.apk'),
    _a('papernotes-1.2.3-android_armeabi-v7a.apk'),
    _a('papernotes-1.2.3-android_x86_64.apk'),
    _a('papernotes-1.2.3-linux.tar.gz'),
    _a('papernotes-1.2.3-macos.zip'),
    _a('papernotes-1.2.3-windows.zip'),
  ];

  group('android', () {
    test('picks the split matching the running ABI', () {
      expect(_pick(fullRelease, UpdatePlatform.android, abi: Abi.androidArm64),
          'papernotes-1.2.3-android_arm64-v8a.apk');
      expect(_pick(fullRelease, UpdatePlatform.android, abi: Abi.androidArm),
          'papernotes-1.2.3-android_armeabi-v7a.apk');
      expect(_pick(fullRelease, UpdatePlatform.android, abi: Abi.androidX64),
          'papernotes-1.2.3-android_x86_64.apk');
    });

    test('split order in the asset list does not matter', () {
      final reversed = fullRelease.reversed.toList();
      expect(_pick(reversed, UpdatePlatform.android, abi: Abi.androidArm64),
          'papernotes-1.2.3-android_arm64-v8a.apk');
      expect(_pick(reversed, UpdatePlatform.android, abi: Abi.androidIA32),
          'papernotes-1.2.3-android.apk');
    });

    test('falls back to the universal APK when the split is missing', () {
      final noArm64 = fullRelease
          .where((a) => !(a['name'] as String).contains('arm64'))
          .toList();
      expect(_pick(noArm64, UpdatePlatform.android, abi: Abi.androidArm64),
          'papernotes-1.2.3-android.apk');
    });

    test('unknown / unsplit ABI or no ABI uses the universal APK', () {
      expect(_pick(fullRelease, UpdatePlatform.android, abi: Abi.androidIA32),
          'papernotes-1.2.3-android.apk');
      expect(_pick(fullRelease, UpdatePlatform.android),
          'papernotes-1.2.3-android.apk');
    });

    test('old-style release with a single APK', () {
      final old = [
        _a('papernotes-0.12.1-android.apk'),
        _a('papernotes-0.12.1-macos.zip'),
      ];
      expect(_pick(old, UpdatePlatform.android, abi: Abi.androidArm64),
          'papernotes-0.12.1-android.apk');
    });

    test('any .apk is the last resort', () {
      final odd = [_a('notes.zip'), _a('Something-Else.APK')];
      expect(_pick(odd, UpdatePlatform.android, abi: Abi.androidArm64),
          'Something-Else.APK');
    });

    test('no APK at all returns null', () {
      expect(
          _pick([_a('papernotes-1.2.3-macos.zip')], UpdatePlatform.android,
              abi: Abi.androidArm64),
          isNull);
    });

    test('legacy "first .apk" picker sees the universal first', () {
      // Already-installed old builds take the first asset ending in .apk;
      // GitHub sorts assets by name and '.' < '_' keeps the universal first.
      final names = fullRelease.map((a) => a['name'] as String).toList()
        ..sort();
      expect(names.firstWhere((n) => n.endsWith('.apk')),
          'papernotes-1.2.3-android.apk');
    });
  });

  group('desktop (unchanged)', () {
    test('macOS / Windows / Linux pick their archive', () {
      expect(_pick(fullRelease, UpdatePlatform.macos, abi: Abi.macosArm64),
          'papernotes-1.2.3-macos.zip');
      expect(_pick(fullRelease, UpdatePlatform.windows, abi: Abi.windowsX64),
          'papernotes-1.2.3-windows.zip');
      expect(_pick(fullRelease, UpdatePlatform.linux, abi: Abi.linuxX64),
          'papernotes-1.2.3-linux.tar.gz');
    });

    test('desktop ignores APKs and returns null when its asset is missing',
        () {
      final androidOnly = [
        _a('papernotes-1.2.3-android.apk'),
        _a('papernotes-1.2.3-android_arm64-v8a.apk'),
      ];
      expect(_pick(androidOnly, UpdatePlatform.macos), isNull);
      expect(_pick(androidOnly, UpdatePlatform.windows), isNull);
      expect(_pick(androidOnly, UpdatePlatform.linux), isNull);
    });
  });
}
