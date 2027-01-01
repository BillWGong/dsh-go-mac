// The version the app shows, the version the update checker compares and the
// version written into the bundle all come from `pubspec.yaml`. A release
// bump that misses one of them ships an app that cannot update itself.

import 'dart:io';

import 'package:dsh_app/state/app_info.dart';
import 'package:dsh_app/update/version.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('AppInfo.version matches pubspec.yaml', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final match = RegExp(r'^version:\s*(\S+)\s*$', multiLine: true).firstMatch(pubspec);
    expect(match, isNotNull, reason: 'pubspec.yaml has no version:');
    expect(AppInfo.version, match!.group(1));
  });

  test('telemetryVersion is the version name with -mac', () {
    final name = AppVersion.tryParse(AppInfo.version)!.name;
    expect(AppInfo.telemetryVersion, '$name-mac');
  });

  test('the bundle versions a Mac build writes keep the ordering intact', () {
    final version = AppVersion.tryParse(AppInfo.version)!;
    // tooling/build-macos.sh writes these three Info.plist values.
    final user = version.name;
    final short = '${version.major}.${version.minor}.${version.patch}';
    final build = version.build;
    expect(build, isNotNull, reason: 'pubspec version needs a +build number');
    expect(AppVersion.tryParse(user), version.withBuild(null));
    expect(AppVersion.tryParse(short)!.isPreRelease, isFalse);
    if (version.isPreRelease) {
      expect(AppVersion.tryParse(user)!.isNewerThan(AppVersion.tryParse(short)!), isFalse);
      expect(AppVersion.tryParse(short)!.isNewerThan(AppVersion.tryParse(user)!), isTrue);
    }
  });
}
