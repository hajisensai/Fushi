// tests-for-changes: native/**
// tests-for-changes: tool/ios_sign_archive.py
// tests-for-changes: tool/ios_sign_archive_test.py
// iOS 出包体积的两道闸（BUG-4655 / BUG-4656）：
//   * iOS 只编一次、两个 IPA 出自同一份归档；那条命令带 `--split-debug-info`（不混淆），拆出来的 Dart 符号按序号存 artifact，
//     与 dSYM 同保留期——没有它诊断里的 Dart 栈还原不了；
//   * 打包 / 签名前对归档里每个 Mach-O `strip -x`，strip 后导出符号不变、再核一遍 Runner 的 C ABI。
// slang flat map（BUG-4640）见 slang_flat_map_disabled_guard_test.dart。
import 'dart:io';

import 'package:test/test.dart';

import '../helpers/workflow_yaml.dart';

import '../helpers/native_registry.dart';

import '../../tool/test_flow/ci_workflows.dart';

void main() {
  final List<YamlMap> steps = workflowSteps('release-desktop.yml', 'ios');
  String step(String name) => steps.stepRun(name);
  int at(String name) => steps.stepIndex(name);

  group('BUG-4655 Dart 调试信息拆分', () {
    const String build = 'Build iOS release archive (no codesign)';

    test('整个 release 只编一次 iOS，带 --split-debug-info，且不混淆', () {
      // 未签名包与签名包各编一遍会让发版多等 14～22 分钟；两者的编译输入没有差别。
      final List<String> builds = <String>[
        for (final YamlMap s in steps)
          if (RegExp(
            r'flutter build (ios|ipa) --release',
          ).hasMatch('${s['run']}'))
            '${s['name']}',
      ];
      expect(builds, <String>[build]);
      expect(
        step(build),
        contains('flutter build ipa --release --no-codesign'),
      );
      expect(
        step(build),
        contains('--split-debug-info=build/ios/dart-symbols'),
      );
      // runtimeType.toString() 判断在混淆后会坏，混淆只多省 0.7 MB。
      expect(step(build), isNot(contains('--obfuscate')));
    });

    test('Dart 符号按序号存 artifact，与 dSYM 同保留期，不混进 Release 资产', () {
      final YamlMap s = steps.namedStep('Upload iOS release Dart symbols');
      expect(s['uses'], startsWith('actions/upload-artifact@'));
      expect(
        s['with']['name'],
        r'ios-dart-symbols-${{ steps.channel.outputs.release_sequence }}',
      );
      expect(s['with']['path'], 'fushi/build/ios/dart-symbols');
      expect(s['continue-on-error'], isTrue);
      final Object? retention = steps.namedStep(
        'Upload iOS release dSYMs',
      )['with']['retention-days'];
      expect(retention, isA<int>());
      expect(s['with']['retention-days'], retention);
      expect(at('Upload iOS release Dart symbols'), greaterThan(at(build)));
    });
  });

  group('BUG-4656 iOS 包 strip -x', () {
    const String stripName = 'Strip local symbols from the iOS archive';
    String stripScript() => File(
      '../tool/ios_strip_local_symbols.sh',
    ).readAsStringSync().replaceAll('\r\n', '\n');

    test('归档只 strip 一次，再核 Runner 的 C ABI，打包与签名都在它之后', () {
      final String s = step(stripName);
      final int strip = s.indexOf('tool/ios_strip_local_symbols.sh "\$app"');
      expect(strip, isNonNegative);
      expect(s, contains('Runner.xcarchive/Products/Applications/Runner.app'));
      // Release Runner 符号核对那一步的每个 verify_abi，strip 后在发出去的 Runner 上再跑一遍。
      final String verify = step(
        'Verify fushi_p2p + fushi_fsrs + fushi_compute + fushi_web_core + '
        'fushi_rwkv + fushi_music + fushi_corpus symbols are linked into '
        'Runner (iOS release)',
      );
      expect(verify, contains('Runner.xcarchive/Products/Applications/Runner'));
      final List<String> checks = RegExp(
        r'bash native/fushi_\w+/verify_abi\.sh [^\n]+',
      ).allMatches(verify).map((RegExpMatch m) => m[0]!).toList();
      expect(checks.length, greaterThanOrEqualTo(7));
      for (final String check in checks) {
        expect(check, endsWith('"\$runner" nm'));
        expect(s.indexOf(check), greaterThan(strip), reason: check);
      }
      for (final String user in <String>[
        'Prepare unsigned iOS IPA release asset',
        'Sign the iOS archive and export the App Store IPA',
      ]) {
        expect(at(user), greaterThan(at(stripName)), reason: user);
        expect(
          ciConditionConjuncts(steps.namedStep(user)['if'] as String),
          contains("steps.ios_strip.outcome == 'success'"),
          reason: user,
        );
      }
    });

    test('侧载包先从未签名的归档打好，归档之后才签名、导出、核对、上传', () {
      final String prepare = step('Prepare unsigned iOS IPA release asset');
      expect(
        prepare,
        contains(
          'app_dir="build/ios/archive/Runner.xcarchive/Products/Applications/Runner.app"',
        ),
      );
      expect(
        prepare.indexOf('zip -qry'),
        greaterThan(prepare.indexOf('ditto')),
      );
      const String name = 'Sign the iOS archive and export the App Store IPA';
      expect(
        at(name),
        greaterThan(at('Prepare unsigned iOS IPA release asset')),
      );
      expect(at(name), lessThan(at('Upload signed TestFlight IPA artifact')));
      final String s = step(name);
      // 归档没签过就导出，entitlement 会悄悄丢掉；导出后还要读回来核对。
      final int sign = s.indexOf('tool/ios_sign_archive.py sign ');
      final int export = s.indexOf('xcodebuild -exportArchive');
      final int check = s.indexOf('tool/ios_sign_archive.py check-ipa ');
      expect(sign, isNonNegative);
      expect(export, greaterThan(sign));
      expect(check, greaterThan(export));
      expect(
        s,
        contains('-exportOptionsPlist "\$RUNNER_TEMP/ExportOptions.plist"'),
      );
    });

    test('tool/ios_sign_archive_test.py 通过', () {
      final ProcessResult r = runPython('..', <String>[
        'tool/ios_sign_archive_test.py',
      ]);
      expect(r.exitCode, 0, reason: '${r.stdout}\n${r.stderr}');
      expect('${r.stderr}', contains('OK'));
    });

    test('只去本地符号，导出集合与 FFI 前缀计数前后不变', () {
      final String script = stripScript();
      expect(script, contains('"\${STRIP[@]}" -x "\$bin"'));
      expect(script, contains('STRIP=(xcrun strip)'));
      // 不许退化成全量 strip（会去掉 dlsym / DynamicLibrary.process() 要的导出）。
      expect(script, isNot(matches(RegExp(r'strip[^\n]*\s-(S|u|r)\b'))));
      expect(script, contains('-gUj'));
      expect(script, contains('cmp -s "\$work/before.txt" "\$work/after.txt"'));
      // FFI 前缀覆盖每个 verify_abi 校验的前缀：各 verify_abi.sh（经 `abi-verify`）的期望集只在
      // tool/native_crates.py 派生、由 `abi-expected <crate>` 输出，前缀从它的每个符号取（含链入的 fcp_*）。
      final String prefixRe = RegExp(
        r"FFI_PREFIX_RE='\^_\(([a-z0-9|]+)\)_'",
      ).firstMatch(script)!.group(1)!;
      final Set<String> covered = prefixRe.split('|').toSet();
      final String repo = Directory('..').absolute.path;
      int checked = 0;
      for (final FileSystemEntity e in Directory('../native').listSync()) {
        if (!File('${e.path}/verify_abi.sh').existsSync()) continue;
        final String crate = e.uri.pathSegments.lastWhere(
          (String s) => s.isNotEmpty,
        );
        for (final String symbol in nativeCrates(repo, <String>[
          'abi-expected',
          crate,
        ])) {
          final String prefix = symbol.substring(0, symbol.indexOf('_'));
          expect(covered, contains(prefix), reason: '$crate 的 $symbol');
          checked++;
        }
      }
      expect(checked, greaterThan(0), reason: '一个 verify_abi 期望符号都没取到');
    });
  });
}
