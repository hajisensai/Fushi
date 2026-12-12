// tests-for-changes: fushi/lib/**

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import '../helpers/scan_scale.dart';
import '../helpers/source_corpus.dart';

/// Anti-recurrence guard. A Google OAuth client secret (`GOCSPX-...`) was once
/// hardcoded in `google_drive_auth.dart` and leaked to a public mirror, where
/// GitGuardian flagged it. Google treats the desktop client secret as
/// non-confidential (it ships in the binary), but committing the value lets
/// scanners re-flag it on every push and keeps a rotated value public.
///
/// The real value lives in the untracked, gitignored
/// `lib/src/sync/google_oauth_secret.dart` (generated from its tracked, empty
/// `.example.dart` template; see fushi/tool/baked_secrets.dart), so it is
/// excluded from this scan by basename. This guard fails if a `GOCSPX-` secret
/// reappears in any OTHER Dart source under lib/. That the file itself is never
/// tracked is tool/git_hooks/secret_guard.sh's job (pre-commit + CI).
void main() {
  test('no hardcoded GOCSPX- Google OAuth secret in committed lib/ sources', () {
    final Directory dir = Directory('lib');
    expect(
      dir.existsSync(),
      isTrue,
      reason: 'run from the fushi/ package root',
    );

    // The gitignored file legitimately holds the real secret and is never
    // committed, so it is excluded from the committed-surface scan.
    const String ignoredBasename = 'google_oauth_secret.dart';
    final RegExp googleSecret = RegExp(r'GOCSPX-[\w-]+');
    final List<String> offenders = <String>[];

    int scanned = 0;
    // 生成文件也扫：密钥泄漏守卫要管所有入库源码，生成物里出现密钥一样算泄漏。
    for (final SourceFile entity in dartSourcesUnder(
      'lib',
      generated: GeneratedSources.include,
    )) {
      if (entity.path.split('/').last == ignoredBasename) continue;
      scanned++;
      final String content = entity.text;
      for (final RegExpMatch m in googleSecret.allMatches(content)) {
        final int line =
            '\n'.allMatches(content.substring(0, m.start)).length + 1;
        offenders.add('${entity.path}:$line');
      }
    }

    expectScanScale(
      scanned,
      what: 'lib/ 下入库的 .dart',
      atLeast: 750,
      measured: 938,
    );

    expect(
      offenders,
      isEmpty,
      reason:
          'A Google OAuth client secret (GOCSPX-...) is hardcoded in '
          'committed source. Move the value to the gitignored '
          'lib/src/sync/google_oauth_secret.dart (copy from its .example.dart) '
          'and reference kGoogleOAuthClientSecret instead. Offenders:\n'
          '${offenders.join('\n')}',
    );
  });
}
