import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// BUG-6271: the Linux Flatpak built mpv from the v0.41.0 tag while Windows,
/// Android, macOS and iOS shipped a later upstream commit. v0.41.0 cannot
/// screenshot hardware-decoded frames (mpv #17185), so with VA-API "Frame at
/// lookup" came back empty on the Flatpak only. Nothing tied the Flatpak's mpv
/// to the others, so an upstream fix the other platforms already had stayed
/// missing there. Every bundled libmpv now comes from one mpv commit: the
/// `mpv_commit` of the platform provenance files, which the Flatpak BaseApp's
/// `mpv` module must pin as a git commit.
void main() {
  const Map<String, String> provenanceFiles = <String, String>{
    'windows':
        '../third_party/media_kit_libs_windows_video/native-source-provenance.json',
    'android':
        '../third_party/media_kit_libs_android_video/android/native/bluray-menu-v1/provenance.json',
    'macos': '../third_party/media_kit_libs_macos_video/native/provenance.json',
    'ios': '../third_party/media_kit_libs_ios_video/native/provenance.json',
  };
  const String flatpakBaseApp =
      '../tool/linux/flatpak/baseapp/app.fushi.reader.BaseApp.yml';

  String provenanceCommit(String path) {
    final Map<String, dynamic> json =
        jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>;
    final Object? commit = json['mpv_commit'];
    expect(commit, isA<String>(), reason: '$path has no mpv_commit');
    return commit! as String;
  }

  /// The text of the top-level `- name: <module>` entry of the BaseApp's
  /// module list, up to the next module.
  String baseAppModule(String yaml, String name) {
    final RegExpMatch? start = RegExp(
      '^  - name: ${RegExp.escape(name)}\$',
      multiLine: true,
    ).firstMatch(yaml);
    expect(start, isNotNull, reason: 'no `$name` module in $flatpakBaseApp');
    final String rest = yaml.substring(start!.end);
    final RegExpMatch? next = RegExp(
      r'^  - name: ',
      multiLine: true,
    ).firstMatch(rest);
    return next == null ? rest : rest.substring(0, next.start);
  }

  test('every platform libmpv comes from the same mpv commit', () {
    final Map<String, String> commits = <String, String>{
      for (final MapEntry<String, String> e in provenanceFiles.entries)
        e.key: provenanceCommit(e.value),
    };
    for (final String commit in commits.values) {
      expect(commit, matches(RegExp(r'^[0-9a-f]{40}$')));
    }
    expect(
      commits.values.toSet(),
      hasLength(1),
      reason: 'platform libmpv builds disagree on the mpv commit: $commits',
    );

    final String mpv = baseAppModule(
      File(flatpakBaseApp).readAsStringSync(),
      'mpv',
    );
    expect(
      mpv,
      isNot(matches(RegExp(r'type:\s*archive|refs/tags/'))),
      reason:
          'the Flatpak mpv module must pin the shared commit as a git source, '
          'not a release tag or tarball',
    );
    final RegExpMatch? pinned = RegExp(
      r'^\s+commit:\s*([0-9a-f]{40})\s*$',
      multiLine: true,
    ).firstMatch(mpv);
    expect(pinned, isNotNull, reason: 'Flatpak mpv module pins no commit');
    expect(
      pinned!.group(1),
      commits.values.toSet().single,
      reason:
          'the Flatpak BaseApp mpv commit differs from the other platforms; '
          'update $flatpakBaseApp together with the platform libmpv builds',
    );
  });
}
