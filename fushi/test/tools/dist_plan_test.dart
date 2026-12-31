// tests-for-changes: fushi/test/**
// tests-for-changes: packages/*/test/**
// tests-for-changes: packages/*/*
// Contract of the dist_test batch planner: every suite runs exactly once per
// required placement, platform gates and capability tags pin suites, and only
// safe paths go on the wire. See docs/specs/2026-10-24-distributed-unit-tests.md §3.

import 'dart:io';

import 'package:test/test.dart';

import '../../tool/sched/sched_model.dart' show SchedJobKind, SchedUnit;
import '../../tool/sched/sched_work.dart';
import '../../tool/test_flow/dist_plan.dart';

/// The sample sources are assembled from pieces so that this file's own text
/// carries no platform gate or tag the scanner (or
/// test/build/golden_tests_location_guard_test.dart) would act on.
const String _platform = 'Platform.';
const String _testOn =
    '@Test'
    'On';
const String _tags =
    '@Ta'
    'gs';
const String _tagsArg =
    'ta'
    'gs:';
const String _goldenTag =
    'gold'
    'en';
const String _chrome =
    'chr'
    'ome';
const String _realdata =
    'real'
    'data';
const String _ffmpeg =
    'ff'
    'mpeg';

void main() {
  group('host executables', () {
    // Assembled: this file's code must not start a program by name itself.
    const String node = "'no' 'de'";
    const String launch =
        'Process.'
        'start';

    Set<String> caps(String src) => scanSuiteRequirement(src).capabilities;

    test('a program name in a file that starts processes', () {
      expect(caps('void main() { $launch($node, []); }'), <String>{'node'});
      // Picked into a variable first.
      expect(
        caps(
          'final List<String> c = <String>[$node]; '
          'void main() { for (final n in c) $launch(n, []); }',
        ),
        <String>{'node'},
      );
      expect(
        caps("void main() { $launch(exe, x ? ['a'] : [$node]); }"),
        <String>{'node'},
      );
    });

    // The suites that compile the app's Java sources lost their Windows pin
    // on 2026-12-25; a node without a JDK would answer them red.
    test('a suite that compiles Java needs a JDK, one that only names the '
        'compiler does not', () {
      const String compiler = "'java' 'c'";
      expect(caps('void main() { $launch(jdkTool($compiler), []); }'), <String>{
        'jdk',
      });
      expect(
        caps('void main() { expect(text, contains($compiler)); }'),
        isEmpty,
      );
    });

    test(
      'expected data names no executable, actual expressions and computed values still do',
      () {
        const String start = "$launch('git', []);";
        for (final String expected in <String>[
          "containsAll(<String>[$node, 'chrome'])",
          "const <String>{$node, 'python'}",
          'equals($node)',
          node,
        ]) {
          expect(
            caps('void main() { $start expect(caps, $expected); }'),
            isEmpty,
            reason: expected,
          );
        }
        for (final String expr in <String>[
          'expect(start($node), isTrue)',
          'expect(result, equals(start($node)))',
          'expect(result, <String>[run($node)])',
          'expectLater(start($node), contains($node))',
          'expect(result, $launch($node, []))',
        ]) {
          expect(
            caps('void main() { $start $expr; }'),
            contains('node'),
            reason: expr,
          );
        }
      },
    );

    test('a helper library import or an indirect marker', () {
      expect(
        caps("import '../helpers/node_runtime.dart'; void main() {}"),
        <String>{'node'},
      );
      expect(
        caps("import '../helpers/unified_ffmpeg.dart'; void main() {}"),
        <String>{'ffmpeg'},
      );
      expect(
        caps("void main() { final e = env['CHROME_' 'EXECUTABLE']; }"),
        <String>{'chrome'},
      );
      expect(
        caps(
          'void main() { probe(needs'
          'Chrome: true); }',
        ),
        <String>{'chrome'},
      );
      expect(
        caps(
          'void main() { probe(needs'
          'Chrome: false); }',
        ),
        isEmpty,
      );
    });

    test('not without a launch, not as a key, not in a comment or a longer '
        'string', () {
      for (final String src in <String>[
        'void main() { print($node); }',
        "void main() { $launch('git', []); final m = {$node: 1}; }",
        "void main() { $launch('git', []); print(row[$node]); }",
        "void main() { $launch('git', []); switch (x) { case $node: } }",
        "void main() { $launch('git', []); } // $node",
        "void main() { $launch('git', ['run node here']); }",
      ]) {
        expect(caps(src), isEmpty, reason: src);
      }
    });

    // BUG-6861: the suite writes none of the words, what it calls does.
    test('what a suite reaches by its imports, by the names it uses', () {
      final Map<String, String> files = <String, String>{
        'fushi/tool/a.dart':
            'Future<void> makes(String l) async { await Li'
            'nk(l).create(x); }\n'
            'void outer() => _inner<int>();\n'
            "void _inner<T>() { makes('l'); }\n"
            'void drops(String l) => Li'
            'nk(l).deleteSync();\n'
            'String plain() => 1;',
        'fushi/lib/all.dart': "export 'src/vault.dart';",
        'fushi/lib/src/vault.dart':
            'class Vault { void f() { MusicPluginNativeAsync'
            '.vault(r, op); } }',
        // Of the app only what a file does itself: not on to the next.
        'fushi/lib/page.dart':
            "import 'all.dart';\nclass Page { final v = Vault(); }",
        'fushi/test/helpers/h.dart':
            "import 'package:fushi/all.dart';\nimport 'back.dart';\n"
            'final Vault shared = Vault();\nint other() => 1;',
        'fushi/test/helpers/back.dart':
            "import 'h.dart';\nvoid viaBack() => use(shared);",
      };
      Set<String> needs(String imports, String body) {
        final String src = '$imports\nvoid main() { $body }';
        return scanSuiteRequirement(
          src,
          entries: DistEntryScan(
            (String p) => files[p],
          ).reachedFrom('fushi/test/x/a_test.dart', src),
        ).capabilities;
      }

      const String tool = "import '../../tool/a.dart';";
      expect(needs(tool, 'makes(l);'), <String>{'dir-links'});
      expect(needs(tool, 'outer();'), <String>{'dir-links'});
      expect(needs(tool, "drops(l); plain(); print('makes');"), isEmpty);
      expect(needs('', 'makes(l);'), isEmpty);
      const String app = "import 'package:fushi/";
      expect(needs("${app}all.dart';", 'Vault();'), <String>{'dpapi'});
      expect(needs("${app}page.dart';", 'Page();'), isEmpty);
      const String help = "import '../helpers/";
      expect(needs("${help}h.dart';", 'print(shared);'), <String>{'dpapi'});
      expect(needs("${help}h.dart';", 'other();'), isEmpty);
      expect(needs("${help}back.dart';", 'viaBack();'), <String>{'dpapi'});
    });

    // BUG-6497: what the system must let the worker's session do.
    test('directory links, DPAPI and WMI, by the code that uses them', () {
      expect(
        caps(
          'void main() { Li'
          'nk(a).createSync(b); }',
        ),
        <String>{'dir-links'},
      );
      expect(
        caps(
          "void main() { $launch('cmd', ['/c', 'mk"
          "link', '/J']); }",
        ),
        <String>{'dir-links'},
      );
      expect(
        caps(
          "void main() { $launch('sh', ['-c', 'cmd /c mk"
          "link /J a b']); }",
        ),
        <String>{'dir-links'},
      );
      expect(
        caps(
          "void main() { print('mk"
          "link /J a b'); }",
        ),
        isEmpty,
        reason: 'text of a file that starts nothing',
      );
      expect(
        caps(
          'void main() { const WindowsSecureStorage'
          'File().encode(x); }',
        ),
        <String>{'dpapi'},
      );
      // The plugin engine's vault: by the plugin's JavaScript, directly, or
      // through an engine that runs real ones (BUG-6861).
      final String set = <String>['fushi', 'credentials', 'set('].join('.');
      for (final String src in <String>[
        "const js = '''async login() { await $set'c', '1'); }''';",
        'void f() { MusicPluginNativeAsync'
            ".vault(root, {'op': 'set'}); }",
        'void f() { SharedTracking'
            'PluginEngine(); }',
      ]) {
        expect(caps(src), <String>{'dpapi'}, reason: src);
      }
      expect(caps("// $set\nconst js = 'fushi.credentials.get(1)';"), isEmpty);
      expect(
        caps(
          'void main() { process'
          'Table(); }',
        ),
        <String>{'wmi'},
      );
      expect(
        caps(
          '// Li'
          "nk(a)\nvoid main() { print('Li"
          "nk(a)'); }",
        ),
        isEmpty,
      );
    });

    test('what a shell script it runs cannot do without', () {
      final Map<String, Set<String>> scripts =
          distScriptCapabilities(<String, String>{
            'tool/publish.sh': 'set -e\nid="\$(python3 - <<PY\nPY\n)"\n',
            'tool/outer.sh': 'bash "\$here/publish.sh" # node\n',
            'tool/asks.sh':
                'if command -v node >/dev/null; then node x; fi\n'
                'ffmpeg -version > /dev/null 2>&1 || exit 0\n',
            'a/build.sh': 'node x\n',
            'b/build.sh': 'node x\n',
          });
      expect(scripts['tool/publish.sh'], <String>{'python', 'python3'});
      expect(scripts['tool/outer.sh'], scripts['tool/publish.sh']);
      expect(scripts['tool/asks.sh'], isEmpty);
      Set<String> of(String src) =>
          scanSuiteRequirement(src, scripts: scripts).capabilities;
      expect(
        of("void main() { $launch(bash, ['../tool/publish.sh']); }"),
        <String>{'python', 'python3'},
      );
      expect(
        of("void main() { $launch('git', []); print('tool/publish.sh'); }"),
        isEmpty,
        reason: 'it starts no shell: it reads the script',
      );
      expect(
        of("void main() { $launch(bash, ['build.sh']); }"),
        isEmpty,
        reason: 'which one is not known',
      );
      expect(of("void main() { $launch(bash, ['a/build.sh']); }"), <String>{
        'node',
      });
    });

    test('programs started by a literal name, last path segment', () {
      expect(
        distProgramsStartedByName(
          "void main() { $launch('git', []); Process.runSync("
          r"'C:\x\ffmpeg.exe'"
          ', []); Process.run(exe, []); }',
        ),
        <String>{'git', 'ffmpeg.exe'},
      );
    });
  });
  group('suites --exclude-tags leaves nothing of', () {
    test('the library tags are the leading @Tags strings, every one', () {
      expect(
        distSuiteLibraryTags(
          "$_tags(<String>['$_goldenTag', 'slow'])\nlibrary;\nvoid main() {}\n",
        ),
        <String>{_goldenTag, 'slow'},
      );
      // A test's own `tags:` and text in a string are no library tag.
      expect(
        distSuiteLibraryTags(
          "// $_tags(['$_goldenTag'])\nvoid main() { test('x', () {}, $_tagsArg '$_goldenTag'); }\n",
        ),
        isEmpty,
      );
    });

    test(
      '--exclude-tags / -x / =: a plain list; a selector excludes no tag',
      () {
        expect(
          distExcludedTags(<String>['--exclude-tags', _goldenTag]),
          <String>{_goldenTag},
        );
        expect(distExcludedTags(<String>['-x', 'a,b']), <String>{'a', 'b'});
        expect(distExcludedTags(<String>['--exclude-tags=golden']), <String>{
          _goldenTag,
        });
        expect(distExcludedTags(<String>['--exclude-tags', 'a && b']), isEmpty);
        expect(distExcludedTags(<String>['--tags', _goldenTag]), isEmpty);
        expect(distExcludedTags(const <String>[]), isEmpty);
      },
    );

    test('a suite is excluded whole only by a tag of its library', () {
      const String golden =
          "$_tags(<String>['$_goldenTag'])\nlibrary;\nvoid main() {}\n";
      expect(distSuiteExcludedWhole(golden, <String>{_goldenTag}), isTrue);
      expect(distSuiteExcludedWhole(golden, <String>{}), isFalse);
      expect(distSuiteExcludedWhole(golden, <String>{'slow'}), isFalse);
      // One test tagged: the rest of the suite still runs.
      expect(
        distSuiteExcludedWhole(
          "void main() { test('x', () {}, $_tagsArg '$_goldenTag'); }\n",
          <String>{_goldenTag},
        ),
        isFalse,
      );
    });
  });

  group('scanSuiteRequirement', () {
    test('no gate: anywhere', () {
      final SuiteRequirement r = scanSuiteRequirement('void main() {}');
      expect(r.platforms, isEmpty);
      expect(r.capabilities, isEmpty);
    });

    test('a suite tagged mem-heavy carries its memory weight, not a '
        'capability: any node runs it, batches count it (BUG-5993)', () {
      final SuiteRequirement r = scanSuiteRequirement(
        "@Tags(<String>['$kDistMemHeavyTag'])\nlibrary;\nvoid main() {}",
      );
      expect(r.memHeavy, isTrue);
      expect(r.capabilities, isEmpty);
      expect(r.platforms, isEmpty);
      expect(scanSuiteRequirement('void main() {}').memHeavy, isFalse);
      // In a string it is text, not a tag.
      expect(
        scanSuiteRequirement(
          "const String s = '@Tags([\\'mem-heavy\\'])';",
        ).memHeavy,
        isFalse,
      );
      // A manual pin keeps it; units carry it.
      expect(
        applyDistPin(r, <DistPlatform>{DistPlatform.macos}).memHeavy,
        isTrue,
      );
      expect(
        distUnits(
          weights: const <String, int>{'test/a_test.dart': 1000},
          requirements: <String, SuiteRequirement>{'test/a_test.dart': r},
        ).single.memHeavy,
        isTrue,
      );
      // The tag is declared, so flutter test knows it.
      expect(
        File('dart_test.yaml').readAsStringSync(),
        contains('\n  $kDistMemHeavyTag:\n'),
      );
    });

    test('Restart Manager is separate from ordinary Windows queries', () {
      SuiteRequirement scan(String name) => scanSuiteRequirement(
        File('test/platform/windows_${name}_test.dart').readAsStringSync(),
      );
      final SuiteRequirement rm = scan('restart_manager');
      expect(rm.platforms, <DistPlatform>{DistPlatform.windows});
      expect(rm.capabilities, <String>{kDistRestartManager});
      expect(
        scan('process_query').capabilities,
        isNot(contains(kDistRestartManager)),
      );
      expect(
        File('dart_test.yaml').readAsStringSync(),
        contains('\n  $kDistRestartManager:\n'),
      );
    });

    test('platform checks pin to those platforms', () {
      expect(
        scanSuiteRequirement('if (${_platform}isWindows) {}').platforms,
        <DistPlatform>{DistPlatform.windows},
      );
      expect(
        scanSuiteRequirement(
          'skip: !${_platform}isMacOS; x = ${_platform}isWindows;',
        ).platforms,
        <DistPlatform>{DistPlatform.windows, DistPlatform.macos},
      );
      expect(scanSuiteRequirement('${_platform}isLinux').platforms, isEmpty);
    });

    // BUG-5917: onnx_desktop_ffi_backend_guard_test's
    // `isWindows || isLinux || isMacOS` pinned it to macOS, though the value
    // is the same on every worker -- with no Mac free, the local gate stalled.
    test(
      'a check with the same value on every worker platform pins nowhere',
      () {
        Set<DistPlatform> pins(String src) =>
            scanSuiteRequirement(src).platforms;
        expect(
          pins(
            'final bool desktop = ${_platform}isWindows || '
            '${_platform}isLinux || ${_platform}isMacOS;',
          ),
          isEmpty,
        );
        // Mobile names in the chain do not change that.
        expect(
          pins(
            'x = ${_platform}isAndroid || ${_platform}isMacOS || '
            '${_platform}isWindows || ${_platform}isLinux;',
          ),
          isEmpty,
        );
        // The negation: false on every worker.
        expect(
          pins(
            'x = !${_platform}isWindows && !${_platform}isLinux && '
            '!${_platform}isMacOS;',
          ),
          isEmpty,
        );
        // A chain that leaves a worker platform out still tells them apart.
        expect(
          pins('x = ${_platform}isWindows || ${_platform}isLinux;'),
          <DistPlatform>{DistPlatform.windows},
        );
        expect(
          pins('x = ${_platform}isMacOS || ${_platform}isLinux;'),
          <DistPlatform>{DistPlatform.macos},
        );
        // Mixed operators are not an invariant chain.
        expect(
          pins(
            'x = ${_platform}isWindows && ${_platform}isLinux || '
            '${_platform}isMacOS;',
          ),
          <DistPlatform>{DistPlatform.windows, DistPlatform.macos},
        );
        // `&&` / `!` against an end takes part of the chain's term.
        expect(
          pins(
            'x = a && ${_platform}isWindows || ${_platform}isLinux || '
            '${_platform}isMacOS;',
          ),
          <DistPlatform>{DistPlatform.windows, DistPlatform.macos},
        );
        expect(
          pins(
            'x = !${_platform}isWindows || ${_platform}isLinux || '
            '${_platform}isMacOS;',
          ),
          <DistPlatform>{DistPlatform.windows, DistPlatform.macos},
        );
        // An invariant chain elsewhere does not hide a real check.
        expect(
          pins(
            'a = ${_platform}isWindows || ${_platform}isLinux || '
            '${_platform}isMacOS; if (${_platform}isMacOS) {}',
          ),
          <DistPlatform>{DistPlatform.macos},
        );
      },
    );

    test('test-on selectors', () {
      expect(
        scanSuiteRequirement("$_testOn('windows')").platforms,
        <DistPlatform>{DistPlatform.windows},
      );
      expect(
        scanSuiteRequirement("$_testOn('!windows')").platforms,
        <DistPlatform>{DistPlatform.macos, DistPlatform.linux},
      );
      expect(
        scanSuiteRequirement("$_testOn('mac-os')").platforms,
        <DistPlatform>{DistPlatform.macos},
      );
      expect(scanSuiteRequirement("$_testOn('vm')").platforms, isEmpty);
    });

    // 2026-12-25: some 120 suites that run a node script were tied to Windows
    // by the spelling of a program's file name alone, and a merge gate waited
    // for the one machine that runs those.
    group('a check that only spells the host\'s way', () {
      Set<DistPlatform> pins(String body) =>
          scanSuiteRequirement('void main() { $body }').platforms;
      const Set<DistPlatform> win = <DistPlatform>{DistPlatform.windows};
      const String w = '${_platform}isWindows';

      test('pins to nothing: runInShell, the .exe of one program, the '
          'separator of a PATH', () {
        for (final String body in <String>[
          "f('x', runInShell: $w);",
          "final String a = $w ? 'tool.exe' : 'tool';",
          "final String a = !$w ? 'tool' : 'tool.exe';",
          "for (final n in $w ? <String>['tool.exe', 'tool'] : <String>['tool']) {}",
          "final String a = $w ? r'C:\\x\\tool.exe' : '/usr/bin/tool';",
          "final String a = '\$sdk/bin/tool\${$w ? '.exe' : ''}';",
          "final String a = $w ? 'tool.exe' : ${_platform}isMacOS ? 'tool' : 'tool';",
          "final String a = $w ? ';' : ':';",
        ]) {
          expect(pins(body), isEmpty, reason: body);
        }
      });

      test('pins as before: what differs is what is tested', () {
        for (final String body in <String>[
          // Two programs, two paths, two codes.
          "final String a = $w ? 'cmd.exe' : 'sh';",
          "final String a = $w ? 'ping' : 'sleep';",
          "final String a = $w ? r'C:\\Media' : '/Media';",
          'final int a = $w ? 112 : 28;',
          "final List<String> a = $w ? <String>['tool.exe', '-x'] : <String>['tool'];",
          "final List<String> a = $w ? <String>['tool.exe', arg] : <String>['tool'];",
          // More than the name hangs on it.
          "final String a = b && $w ? 'tool.exe' : 'tool';",
          "final String a = $w ? 'tool.exe' + b : 'tool';",
          "final String a = $w ? 'tool.exe' : 'tool' + b;",
          'f(runInShell: $w && b);',
          'f(windows: $w);',
          // What the code under test answers on this host.
          "expect(name(), $w ? 'tool.exe' : 'tool');",
          "expect(name(), equals($w ? 'tool.exe' : 'tool'));",
          "expect(separator(), $w ? ';' : ':');",
        ]) {
          expect(pins(body), win, reason: body);
        }
      });

      test('one spelling does not free another check of the file', () {
        expect(
          pins(
            "final String a = $w ? 'tool.exe' : 'tool'; "
            'if ($w) { expect(1, 1); }',
          ),
          win,
        );
      });
    });

    group('a check its own platform does nothing under', () {
      Set<DistPlatform> pins(String body) =>
          scanSuiteRequirement('void main() { $body }').platforms;
      const Set<DistPlatform> win = <DistPlatform>{DistPlatform.windows};
      const String w = '${_platform}isWindows';

      test('pins to nothing', () {
        for (final String body in <String>[
          'if (!$w) { chmod(); }',
          'if (!$w) chmod();',
          'if (!$w) expect(mode, 384); expect(1, 1);',
          'f(<Object>[if (!$w) x, y]);',
          'if ($w) return; expect(1, 1);',
          'if ($w) { return; } expect(1, 1);',
        ]) {
          expect(pins(body), isEmpty, reason: body);
        }
      });

      test('pins as before: the platform has a side of its own', () {
        for (final String body in <String>[
          'if ($w) { expect(1, 1); }',
          'if ($w) expect(1, 1);',
          'if (!$w) { a(); } else { b(); }',
          'if (!$w) a(); else b();',
          'if (!$w) return; expect(1, 1);',
          'if (!$w) { a(); return; } expect(1, 1);',
          "if (!$w) markTestSkipped('x');",
          "if (!$w) { throw StateError('x'); }",
          'if ($w) { a(); return; } expect(1, 1);',
          'if ($w) return f(); expect(1, 1);',
          'if ($w) return; else a();',
          'f(<Object>[if (!$w) x else y]);',
          'f(<Object>[if ($w) x, y]);',
          'if (!$w && b) a();',
          'final bool a = !$w;',
        ]) {
          expect(pins(body), win, reason: body);
        }
      });
    });

    // 2026-12-02: dist_worker_watch_test's `skip: <isWindows> ? '...' : null`
    // (runs off Windows) pinned the file to Windows, where exactly those
    // tests skip -- the Linux / macOS memory sampler ran nowhere but CI.
    test('a test\'s skip gate pins where the test runs, not the platform it '
        'names', () {
      Set<DistPlatform> pins(String src) => scanSuiteRequirement(src).platforms;
      const DistPlatform w = DistPlatform.windows;
      const DistPlatform m = DistPlatform.macos;
      // Runs off Windows: macOS (Linux is left to CI / any worker).
      expect(
        pins("test('a', () {}, skip: ${_platform}isWindows ? 'x' : null);"),
        <DistPlatform>{m},
      );
      // Runs on Windows only.
      expect(
        pins("test('a', () {}, skip: !${_platform}isWindows);"),
        <DistPlatform>{w},
      );
      expect(
        pins("test('a', () {}, skip: ${_platform}isWindows ? null : 'x');"),
        <DistPlatform>{w},
      );
      // Skipped on macOS: Windows, never the macOS where it skips.
      expect(
        pins("test('a', () {}, skip: ${_platform}isMacOS);"),
        <DistPlatform>{w},
      );
      expect(
        pins(
          "test('a', () {}, "
          'skip: !(${_platform}isWindows || ${_platform}isMacOS));',
        ),
        <DistPlatform>{w, m},
      );
      // Only on mobile / never on a host: runs everywhere here.
      expect(
        pins(
          "test('a', () {}, "
          'skip: ${_platform}isAndroid || ${_platform}isIOS);',
        ),
        isEmpty,
      );
      // Linux only: no pin (CI and any Linux worker run it).
      expect(pins("test('a', () {}, skip: !${_platform}isLinux);"), isEmpty);
      // What is not a platform check may be either: it runs where some
      // value lets it.
      expect(
        pins(
          "test('a', () {}, skip: ${_platform}isMacOS && real ? false : 'x');",
        ),
        <DistPlatform>{m},
      );
      // A file-level check outside the gate still pins, with the gates.
      expect(
        pins(
          'String b() => ${_platform}isWindows ? "a" : "b";\n'
          "test('a', () {}, skip: ${_platform}isWindows ? 'x' : null);\n"
          "test('b', () {}, skip: ${_platform}isWindows ? null : 'x');",
        ),
        <DistPlatform>{w, m},
      );
      // A gate kept in a variable is read where it is set, `??` included.
      expect(
        pins(
          "final String? off = ${_platform}isWindows ? 'x' : null;\n"
          "test('a', () {}, skip: off);",
        ),
        <DistPlatform>{m},
      );
      expect(
        pins(
          "test('a', () {}, skip: other ?? (!${_platform}isWindows ? 'x' : "
          'null));',
        ),
        <DistPlatform>{w},
      );
      // A skip that does not depend on the host runs everywhere alike.
      expect(
        distTestGates(
          "test('a', () {}, skip: ${_platform}environment['X'] != '1');",
        ).single.admits,
        DistPlatform.values.toSet(),
      );
    });

    // 2026-12-02, review of #4821: only a value with a Platform.isX right in
    // it used to be a gate; one name away it was none, and the guard never
    // saw it.
    test('every skip: / testOn: is reported; a condition one name away is '
        'read to the end or is unreadable, never no gate', () {
      const DistPlatform m = DistPlatform.macos;
      const DistPlatform l = DistPlatform.linux;
      // A function wrapping the check: unreadable.
      const String wrapped =
          'bool _onWindows() => ${_platform}isWindows;\n'
          "test('a', () {}, skip: _onWindows() ? 'no' : null);";
      expect(distTestGates(wrapped).single.admits, isNull);
      // A getter, and a function with a block body.
      expect(
        distTestGates(
          'bool get _win => ${_platform}isWindows;\n'
          "String? _why() { return ${_platform}isMacOS ? 'no' : null; }\n"
          "test('a', () {}, skip: _win);\n"
          "test('b', () {}, skip: _why());\n"
          "test('c', () {}, skip: _why() ?? 'x');",
        ).map((DistTestGate g) => g.admits),
        <Set<DistPlatform>?>[null, null, null],
      );
      // Variables set from variables: read through, to the end.
      const String nested =
          'final bool onWindows = ${_platform}isWindows;\n'
          "final String? why = onWindows ? 'no' : null;\n"
          "test('a', () {}, skip: why);";
      expect(distTestGates(nested).single.admits, <DistPlatform>{m, l});
      expect(scanSuiteRequirement(nested).platforms, <DistPlatform>{m});
      // A name given two values, one of them by the host: unreadable.
      expect(
        distTestGates(
          'String? why = null;\n'
          "void f() { why = ${_platform}isWindows ? 'no' : null; }\n"
          "test('a', () {}, skip: why);",
        ).single.admits,
        isNull,
      );
      // One that names itself.
      expect(
        distTestGates(
          'final bool a = b && ${_platform}isLinux;\n'
          'final bool b = a;\n'
          "test('a', () {}, skip: a);",
        ).single.admits,
        isNull,
      );
      // A testOn: through a variable.
      expect(
        distTestGates(
          "const String _posix = 'mac-os || linux';\n"
          "test('a', () {}, testOn: _posix);",
        ).single.admits,
        <DistPlatform>{m, l},
      );
      // A field / static field of a class read through `c.w` / `C.w`: which
      // declaration `w` is cannot be told from the tokens (second review of
      // #4821: this pinned the file to Windows and no guard went red).
      const String field =
          'class C { final bool w = ${_platform}isWindows; }\n'
          'final C c = C();\n'
          "test('a', () {}, skip: c.w ? 'no' : null);";
      expect(distTestGates(field).single.admits, isNull);
      expect(
        distTestGates(
          'class C { static final bool w = ${_platform}isWindows; }\n'
          "test('a', () {}, skip: C.w ? 'no' : null);\n"
          "test('b', () {}, skip: c?.w);",
        ).map((DistTestGate g) => g.admits),
        <Set<DistPlatform>?>[null, null],
      );
      // `Platform.operatingSystem` compared with a name is a platform check,
      // either way round; any other use of it cannot be read.
      const String os =
          "test('a', () {}, skip: ${_platform}operatingSystem == 'windows' "
          "? 'no' : null);";
      expect(distTestGates(os).single.admits, <DistPlatform>{m, l});
      expect(scanSuiteRequirement(os).platforms, <DistPlatform>{m});
      expect(
        distTestGates(
          "test('a', () {}, skip: 'macos' != ${_platform}operatingSystem);\n"
          "test('b', () {}, skip: ${_platform}operatingSystem.startsWith('w'));",
        ).map((DistTestGate g) => g.admits),
        <Set<DistPlatform>?>[
          <DistPlatform>{m},
          null,
        ],
      );
      // Outside a gate it pins like `Platform.isMacOS`, and `!=` like
      // `!Platform.isMacOS`: to the platform compared with.
      expect(
        scanSuiteRequirement(
          "void main() { if (${_platform}operatingSystem == 'macos') {} }",
        ).platforms,
        <DistPlatform>{m},
      );
      expect(
        scanSuiteRequirement(
          "void main() { if (${_platform}operatingSystem != 'windows') f(); else g(); }",
        ).platforms,
        scanSuiteRequirement(
          'void main() { if (!${_platform}isWindows) f(); else g(); }',
        ).platforms,
      );
      expect(
        scanSuiteRequirement(
          "void main() { if ('macos' != ${_platform}operatingSystem) {} }",
        ).platforms,
        <DistPlatform>{m},
      );
    });

    test('a gate this cannot read is reported as such', () {
      expect(
        distTestGates(
          "test('a', () {}, testOn: _posix ? 'x' : 'y');\n"
          "test('b', () {}, skip: ${_platform}isWindows ? );",
        ).map((DistTestGate g) => g.admits),
        <Set<DistPlatform>?>[null, null],
      );
    });

    // The runner does not load a suite where its selector is false: a
    // placement there executes nothing (flatpak_launcher_x11_fallback_test
    // on the Windows / macOS workers, 2026-11-29).
    test('a selector pins to every platform it admits, Linux included', () {
      expect(
        scanSuiteRequirement("$_testOn('linux')").platforms,
        <DistPlatform>{DistPlatform.linux},
      );
      expect(
        scanSuiteRequirement("$_testOn('posix')").platforms,
        <DistPlatform>{DistPlatform.macos, DistPlatform.linux},
      );
      expect(
        scanSuiteRequirement("$_testOn('!mac-os')").platforms,
        <DistPlatform>{DistPlatform.windows, DistPlatform.linux},
      );
      expect(
        scanSuiteRequirement("$_testOn('vm && (linux || windows)')").platforms,
        <DistPlatform>{DistPlatform.windows, DistPlatform.linux},
      );
      expect(
        scanSuiteRequirement("$_testOn('windows ? vm : linux')").platforms,
        <DistPlatform>{DistPlatform.windows, DistPlatform.linux},
      );
    });

    test('only Windows skips it: one run on Linux or macOS (BUG-6901)', () {
      SuiteRequirement scan(String code) => scanSuiteRequirement(code);
      const String notWindows =
          "test('a', () {}, skip: ${_platform}isWindows ? 'x' : null);\n";
      List<DistUnit> units(String code) => distUnits(
        weights: const <String, int>{'test/a_test.dart': 1},
        requirements: <String, SuiteRequirement>{
          'test/a_test.dart': scan(code),
        },
      );
      final DistUnit one = units(notWindows).single;
      expect(one.label, 'posix');
      expect(one.eligibleFor(DistPlatform.linux, const <String>{}), isTrue);
      expect(one.eligibleFor(DistPlatform.macos, const <String>{}), isTrue);
      expect(one.eligibleFor(DistPlatform.windows, const <String>{}), isFalse);
      // No machine of either: GitHub runs it on Linux.
      expect(
        distNoWorker(
          <DistUnit>[one],
          anyEligible: (DistUnit _) => false,
          configPlatforms: const <DistPlatform>{DistPlatform.windows},
        ).single.leftToCi,
        isTrue,
      );
      expect(
        distNoWorker(
          <DistUnit>[one],
          anyEligible: (DistUnit _) => false,
          configPlatforms: const <DistPlatform>{DistPlatform.macos},
        ).single.leftToCi,
        isFalse,
      );
      // A branch of Windows' own beside it: Windows, and either of the two.
      expect(
        units(
          '${notWindows}void f() { if (${_platform}isWindows) g(); }',
        ).map((DistUnit u) => u.label),
        <String>['windows', 'posix'],
      );
      // What names macOS stays there.
      for (final String mac in <String>[
        '${notWindows}void f() { if (${_platform}isMacOS) g(); }',
        "${notWindows}test('b', () {}, skip: !${_platform}isMacOS);",
        "$_testOn('mac-os')\n$notWindows",
      ]) {
        expect(scan(mac).linuxForMac, isFalse, reason: mac);
        expect(units(mac).map((DistUnit u) => u.label), contains('macos'));
      }
      expect(
        applyDistPin(scan(notWindows), <DistPlatform>{
          DistPlatform.macos,
        }).linuxForMac,
        isFalse,
      );
    });

    test('as GitHub runs it: once, on Linux, wherever its tests belong', () {
      const SuiteRequirement own = SuiteRequirement(
        platforms: <DistPlatform>{DistPlatform.windows, DistPlatform.macos},
        capabilities: <String>{'node', 'realdata', kDistRestartManager},
        memHeavy: true,
      );
      final DistUnit unit = distUnits(
        weights: const <String, int>{'test/a_test.dart': 1000},
        requirements: <String, SuiteRequirement>{
          'test/a_test.dart': distAsHosted(own),
        },
      ).single;
      expect(unit.platforms, <DistPlatform>{DistPlatform.linux});
      expect(unit.capabilities, <String>{'node'});
      expect(unit.memHeavy, isTrue);
    });

    test('a platform check only narrows what the selector admits', () {
      expect(
        scanSuiteRequirement(
          "$_testOn('!windows')\nif (${_platform}isMacOS) {}",
        ).platforms,
        <DistPlatform>{DistPlatform.macos},
      );
      // The check names a platform the file never loads on.
      expect(
        scanSuiteRequirement(
          "$_testOn('linux')\nif (${_platform}isWindows) {}",
        ).platforms,
        <DistPlatform>{DistPlatform.linux},
      );
    });

    // 2026-11-30: sched_dist_job_test writes a fixture file whose text
    // holds a Linux test-on annotation, and the text scanner pinned the
    // whole suite to Linux. Only code counts: string and comment text never.
    test('gates and tags inside strings or comments do not count', () {
      for (final String src in <String>[
        "final String f = \"$_testOn('linux')\nlibrary;\";",
        "final String f = '''\n$_testOn('linux')\n''';",
        "final String f = r'$_testOn(\"linux\")';",
        "// $_testOn('linux')\nvoid main() {}",
        "/* $_testOn('linux') /* nested */ */ void main() {}",
        "void main() { print('${_platform}isWindows'); }",
        '/// ${_platform}isMacOS\nvoid main() {}',
        "final String f = \"$_tags(['$_goldenTag'])\";",
        "final String f = \"x($_tagsArg ['$_chrome'])\";",
        "void main() {} // $_tagsArg '$_ffmpeg'",
      ]) {
        final SuiteRequirement r = scanSuiteRequirement(src);
        expect(r.platforms, isEmpty, reason: src);
        expect(r.capabilities, isEmpty, reason: src);
      }
    });

    test('code inside an interpolation counts; a test-on that is not the '
        'leading (library) annotation does not', () {
      expect(
        scanSuiteRequirement(
          "void main() { print('on \${${_platform}isWindows}'); }",
        ).platforms,
        <DistPlatform>{DistPlatform.windows},
      );
      expect(
        scanSuiteRequirement(
          "$_testOn('vm')\nlibrary;\nvoid main() {}\n"
          "class A { $_testOn('linux') void f() {} }",
        ).platforms,
        isEmpty,
      );
      expect(
        scanSuiteRequirement(
          "// header\n$_testOn('linux')\nlibrary;\nvoid main() {}",
        ).platforms,
        <DistPlatform>{DistPlatform.linux},
      );
      expect(
        scanSuiteRequirement(
          "test('x', () {}, $_tagsArg const <String>['$_chrome']);",
        ).capabilities,
        <String>{_chrome},
      );
    });

    test("a test's own testOn gates like a platform check", () {
      expect(
        scanSuiteRequirement("test('x', () {}, testOn: 'windows');").platforms,
        <DistPlatform>{DistPlatform.windows},
      );
      expect(
        scanSuiteRequirement("test('x', () {}, testOn: '!windows');").platforms,
        <DistPlatform>{DistPlatform.macos},
      );
      expect(
        scanSuiteRequirement(
          "test('x', () {}, testOn: 'windows || linux || mac-os');",
        ).platforms,
        isEmpty,
      );
      expect(
        scanSuiteRequirement("// testOn: 'windows'\nvoid main() {}").platforms,
        isEmpty,
      );
    });

    test('the suite of the live-run regression is not pinned', () {
      // Its own leading annotation is a VM one; its fixtures write other
      // annotations into strings.
      final SuiteRequirement r = scanSuiteRequirement(
        File('test/tools/sched_dist_job_test.dart').readAsStringSync(),
      );
      expect(r.platforms, isEmpty);
      expect(r.capabilities, isEmpty);
    });

    test('a selector nobody can read, or no worker platform matches: '
        'left unpinned', () {
      expect(platformsAdmittedBy('windows &&'), DistPlatform.values.toSet());
      expect(platformsAdmittedBy('a b'), DistPlatform.values.toSet());
      expect(scanSuiteRequirement("$_testOn('browser')").platforms, isEmpty);
    });
  });

  group('placements no worker can run', () {
    const DistUnit linux = DistUnit(
      path: 'test/l_test.dart',
      weightMs: 1,
      platform: DistPlatform.linux,
    );
    const DistUnit mac = DistUnit(
      path: 'test/m_test.dart',
      weightMs: 1,
      platform: DistPlatform.macos,
    );
    const DistUnit any = DistUnit(path: 'test/a_test.dart', weightMs: 1);

    test('a Linux placement without a Linux worker is left to CI; a '
        'Windows / macOS one is stranded', () {
      final List<DistNoWorker> out = distNoWorker(
        <DistUnit>[linux, mac, any],
        anyEligible: (DistUnit u) => u.platform == null,
        configPlatforms: <DistPlatform>{DistPlatform.windows},
      );
      expect(out.map((DistNoWorker n) => n.unit), <DistUnit>[linux, mac]);
      expect(out.first.leftToCi, isTrue);
      expect(out.first.line, contains('no worker can run it'));
      expect(out.first.line, contains('test/l_test.dart needs linux'));
      expect(out.last.leftToCi, isFalse);
    });

    test('with a Linux worker in the config, a Linux placement nobody '
        'takes is stranded like any other', () {
      final List<DistNoWorker> out = distNoWorker(
        <DistUnit>[linux],
        anyEligible: (DistUnit u) => false,
        configPlatforms: <DistPlatform>{DistPlatform.linux},
      );
      expect(out.single.leftToCi, isFalse);
    });

    test('every selector-gated suite of the repo is only placed where its '
        'selector admits', () {
      final Directory repo = Directory.current.parent;
      final List<File> suites = <File>[
        for (final Directory root in <Directory>[
          Directory('${repo.path}/fushi/test'),
          ...Directory('${repo.path}/packages')
              .listSync()
              .whereType<Directory>()
              .map((Directory d) => Directory('${d.path}/test'))
              .where((Directory d) => d.existsSync()),
        ])
          ...root
              .listSync(recursive: true, followLinks: false)
              .whereType<File>()
              .where((File f) => f.path.endsWith('_test.dart')),
      ];
      int gated = 0;
      for (final File suite in suites) {
        final String source = suite.readAsStringSync();
        // The file's real selectors (its library annotations), not text.
        final List<String> selectors = distSuiteTestOn(source);
        if (selectors.isEmpty) continue;
        gated++;
        final Set<DistPlatform> placed = scanSuiteRequirement(source).platforms;
        for (final String sel in selectors) {
          final Set<DistPlatform> admitted = platformsAdmittedBy(sel);
          if (admitted.isEmpty) continue;
          expect(
            admitted.containsAll(placed.isEmpty ? DistPlatform.values : placed),
            isTrue,
            reason:
                '${suite.path}: placed on '
                '${placed.isEmpty ? 'any platform' : placed} but its '
                'selector "$sel" only admits $admitted',
          );
        }
      }
      // The scan found the gated suites at all (68 on 2026-11-29).
      expect(gated, greaterThan(30));
    });

    test('capability tags, file-level and per test, multi-line', () {
      expect(
        scanSuiteRequirement(
          "$_tags(<String>[\n  '$_chrome',\n  '$_realdata',\n])",
        ).capabilities,
        <String>{_chrome, _realdata},
      );
      expect(
        scanSuiteRequirement(
          "test('x', () {}, $_tagsArg <String>['$_goldenTag']);",
        ).capabilities,
        <String>{_goldenTag},
      );
      expect(
        scanSuiteRequirement(
          "test('x', () {}, $_tagsArg '$_ffmpeg');",
        ).capabilities,
        <String>{_ffmpeg},
      );
      expect(
        scanSuiteRequirement("$_tags(<String>['other'])").capabilities,
        isEmpty,
      );
    });

    test('this file itself is not pinned anywhere', () {
      final SuiteRequirement self = scanSuiteRequirement(
        File('test/tools/dist_plan_test.dart').readAsStringSync(),
      );
      expect(self.platforms, isEmpty);
      expect(self.capabilities, isEmpty);
    });
  });

  group('dist_affinity.json', () {
    test('every pin names an existing suite, platforms and a reason', () {
      final Map<String, Set<DistPlatform>> pins = readDistAffinity(
        File(kDistAffinityPath).readAsStringSync(),
      );
      // Empty is the goal: a host-dependent red gets its root fix instead.
      for (final MapEntry<String, Set<DistPlatform>> e in pins.entries) {
        expect(File(e.key).existsSync(), isTrue, reason: 'stale pin ${e.key}');
        expect(isSafeDistTestPath(e.key), isTrue, reason: e.key);
      }
    });

    test('a pin replaces the scanned platforms and keeps the tags', () {
      const SuiteRequirement scanned = SuiteRequirement(
        platforms: <DistPlatform>{DistPlatform.macos},
        capabilities: <String>{_chrome},
      );
      final SuiteRequirement pinned = applyDistPin(scanned, <DistPlatform>{
        DistPlatform.windows,
      });
      expect(pinned.platforms, <DistPlatform>{DistPlatform.windows});
      expect(pinned.capabilities, <String>{_chrome});
      expect(applyDistPin(scanned, null), same(scanned));
    });

    test('pins without a reason or with an unknown platform are rejected', () {
      for (final String bad in <String>[
        '{"pins": {"test/a_test.dart": {"platforms": ["windows"]}}}',
        '{"pins": {"test/a_test.dart": {"platforms": [], "reason": "x"}}}',
        '{"pins": {"test/a_test.dart": {"platforms": ["linux"], "reason": "x"}}}',
      ]) {
        expect(
          () => readDistAffinity(bad),
          throwsA(isA<FormatException>()),
          reason: bad,
        );
      }
    });
  });

  group('DistSuiteQueue', () {
    final Map<String, int> weights = <String, int>{
      for (int i = 0; i < 200; i++)
        'test/f${i.toString().padLeft(3, '0')}_test.dart': (i * 37) % 101 + 1,
    };
    bool any(DistUnit u) => u.eligibleFor(DistPlatform.macos, <String>{});

    test('one retry after an infrastructure failure, per suite', () {
      const DistUnit hangs = DistUnit(path: 'test/hang_test.dart', weightMs: 9);
      const DistUnit other = DistUnit(path: 'test/ok_test.dart', weightMs: 5);
      final DistSuiteQueue queue = DistSuiteQueue(<DistUnit>[hangs, other]);
      final DistBatch first = queue.take(eligible: any, budgetMs: 100)!;
      expect(queue.retryAfterInfra(first), isTrue);
      expect(queue.remaining, hasLength(2));
      // Given back and cut up again: the new batch is a different object,
      // the retry was spent all the same.
      final DistBatch second = queue.take(eligible: any, budgetMs: 9)!;
      expect(second.files, <String>['test/hang_test.dart']);
      expect(queue.retryAfterInfra(second), isFalse);
      expect(queue.remaining.map((DistUnit u) => u.path), <String>[
        'test/ok_test.dart',
      ]);
    });

    test('draining it hands out every placement exactly once', () {
      final DistSuiteQueue queue = DistSuiteQueue(
        distUnits(
          weights: weights,
          requirements: const <String, SuiteRequirement>{},
        ),
      );
      final List<String> taken = <String>[];
      final Set<int> ids = <int>{};
      for (
        DistBatch? b = queue.take(eligible: any, budgetMs: 9000);
        b != null;
        b = queue.take(eligible: any, budgetMs: 9000)
      ) {
        expect(ids.add(b.id), isTrue);
        expect(b.weightMs, lessThanOrEqualTo(9000));
        taken.addAll(b.files);
      }
      expect(taken.toSet(), weights.keys.toSet());
      expect(taken.length, weights.length);
      expect(queue.isEmpty, isTrue);
    });

    test('many small suites are as fast a batch as few large ones: what a '
        'suite costs besides its tests is in its weight (BUG-6949)', () {
      // Batches of the cloud machines, 2026-12-30 and 31, by how many suites
      // they held: how many suites in all, the seconds their tests take on CI
      // and those from the first test of a batch to its last.
      const List<(int suites, int ciS, int ranS)> batches = <(int, int, int)>[
        (207, 9927, 4042), // 53 of 3 to 5
        (455, 12240, 4589), // 54 of 6 to 11
        (854, 9343, 4204), // 50 of 12 to 24
        (1283, 4861, 3599), // 36 of 25 to 49
        (993, 704, 1552), // 16 of 50 to 89
        (819, 210, 955), // 7 of 90 and more
      ];
      final List<double> factors = <double>[
        for (final (int suites, int ciS, int ranS) in batches)
          ranS *
              1000 /
              distUnits(
                weights: <String, int>{
                  for (int i = 0; i < suites; i++)
                    'test/u${i}_test.dart': ciS * 1000 ~/ suites,
                },
                requirements: const <String, SuiteRequirement>{},
              ).fold<int>(0, (int ms, DistUnit u) => ms + u.weightMs),
      ]..sort();
      expect(factors.last / factors.first, lessThan(1.5), reason: '$factors');
    });

    test('a batch is at least one suite and fills up to the budget', () {
      final DistSuiteQueue queue = DistSuiteQueue(
        distUnits(
          weights: weights,
          requirements: const <String, SuiteRequirement>{},
        ),
      );
      final DistBatch tiny = queue.take(eligible: any, budgetMs: 1)!;
      expect(tiny.units, hasLength(1));
      // Heaviest first: the first suite out is the heaviest one.
      expect(
        tiny.units.single.weightMs,
        weights.values.reduce((int a, int b) => a > b ? a : b) +
            kDistSuiteOverheadMs,
      );
      final DistBatch big = queue.take(eligible: any, budgetMs: 20000)!;
      // Full but for less than the lightest suite, 100 ms on CI.
      expect(
        big.weightMs,
        inInclusiveRange(20000 - (kDistSuiteOverheadMs + 100), 20000),
      );
    });

    test('a suite pinned to two platforms is two units; pinned go first', () {
      const String both = 'test/f000_test.dart';
      const String win = 'test/f001_test.dart';
      final List<DistUnit> units = distUnits(
        weights: weights,
        requirements: <String, SuiteRequirement>{
          both: const SuiteRequirement(
            platforms: <DistPlatform>{DistPlatform.windows, DistPlatform.macos},
          ),
          win: const SuiteRequirement(
            platforms: <DistPlatform>{DistPlatform.windows},
            capabilities: <String>{_chrome},
          ),
        },
      );
      expect(
        units
            .where((DistUnit u) => u.path == both)
            .map((DistUnit u) => u.platform),
        unorderedEquals(<DistPlatform>[
          DistPlatform.windows,
          DistPlatform.macos,
        ]),
      );
      final DistSuiteQueue queue = DistSuiteQueue(units);
      final DistBatch mac = queue.take(eligible: any, budgetMs: 1)!;
      expect(mac.files, <String>[both], reason: 'pinned before free suites');
      expect(mac.units.single.platform, DistPlatform.macos);
      // The Windows-only chrome suite never goes to a Mac without chrome.
      for (
        DistBatch? b = queue.take(eligible: any, budgetMs: 100000);
        b != null;
        b = queue.take(eligible: any, budgetMs: 100000)
      ) {
        expect(b.files, isNot(contains(win)));
      }
      expect(
        queue.remaining.map((DistUnit u) => u.path),
        unorderedEquals(<String>[both, win]),
      );
    });

    test('giveBack returns the suites for anyone, heaviest first again', () {
      final DistSuiteQueue queue = DistSuiteQueue(
        distUnits(
          weights: weights,
          requirements: const <String, SuiteRequirement>{},
        ),
      );
      final DistBatch first = queue.take(eligible: any, budgetMs: 5000)!;
      queue.giveBack(first);
      expect(queue.remaining, hasLength(weights.length));
      final DistBatch again = queue.take(eligible: any, budgetMs: 5000)!;
      expect(again.files, first.files);
      expect(again.id, isNot(first.id));
    });
  });

  group('distChunkBudgetMs', () {
    DistSpeed measured(double factor) =>
        DistSpeed()..record(wallMs: (1000 * factor).round(), weightMs: 1000);

    test('remote startup is not a throughput sample for a tiny test', () {
      final DistSpeed speed = DistSpeed();
      void batch({required int wallMs, required int weightMs}) => speed.record(
        wallMs: wallMs,
        weightMs:
            schedSpeedSampleMs(
              SchedJobKind.test,
              const SchedTestWork(package: kDistAppPackage),
              <SchedUnit>[
                SchedUnit(id: 0, path: 'test/a_test.dart', weightMs: weightMs),
              ],
            ) ??
            0,
      );
      batch(wallMs: 67337, weightMs: 1600);
      expect(speed.measured, isFalse);
      batch(wallMs: 97000, weightMs: 119000);
      final double before = speed.factor;
      expect(before, closeTo(97000 / 119000, 1e-9));
      for (final int wall in <int>[68071, 67160, 67337]) {
        batch(wallMs: wall, weightMs: 1600);
      }
      expect(speed.factor, before);
      batch(wallMs: 60000, weightMs: 20000);
      expect(speed.factor, greaterThan(before));
    });

    test('a speed that no batch confirms goes back to that of its like: a '
        'slow machine gets batches too short to be measured by', () {
      final int half = kDistSpeedHalfLife.inMilliseconds;
      final DistSpeed speed = DistSpeed()
        ..record(wallMs: 9000, weightMs: 1000, atMs: 1000);
      expect(speed.factorAt(1000), 9);
      expect(speed.factorAt(1000 + half), closeTo(5, 1e-9));
      expect(speed.factorAt(1000 + half, toward: 3), closeTo(6, 1e-9));
      expect(speed.factorAt(1000 + 10 * half), closeTo(1, 0.01));
      speed.record(wallMs: 2000, weightMs: 1000, atMs: 1000 + half);
      expect(speed.factor, closeTo(kDistSpeedAlpha * 2 + 0.4 * 5, 1e-9));
      expect(DistSpeed().factorAt(0, toward: 3), 3);
    });

    test('speed follows recent batches (moving average, not a mean)', () {
      final DistSpeed speed = DistSpeed()
        ..record(wallMs: 260, weightMs: 1000)
        ..record(wallMs: 670, weightMs: 1000);
      expect(
        speed.factor,
        closeTo(kDistSpeedAlpha * 0.67 + (1 - kDistSpeedAlpha) * 0.26, 1e-9),
      );
      // A cumulative mean would sit at 0.465 here.
      expect(speed.factor, greaterThan(0.5));
    });

    test('an unmeasured worker takes a probe batch of about a minute', () {
      expect(
        distChunkBudgetMs(
          remainingEligibleMs: 100000000,
          speed: DistSpeed(),
          liveSpeedSum: 1,
        ),
        60000,
      );
    });

    test('a faster worker gets a proportionally bigger share', () {
      final DistSpeed fast = measured(0.5);
      final DistSpeed slow = measured(2.0);
      const double sum = 1 / 0.5 + 1 / 2.0;
      const int remaining = 600000;
      final int f = distChunkBudgetMs(
        remainingEligibleMs: remaining,
        speed: fast,
        liveSpeedSum: sum,
      );
      final int s = distChunkBudgetMs(
        remainingEligibleMs: remaining,
        speed: slow,
        liveSpeedSum: sum,
      );
      expect(f, (remaining * (2 / sum) / 2).round());
      expect(s, (remaining * (0.5 / sum) / 2).round());
      expect(f / s, closeTo(4, 1e-9));
    });

    test(
      'a batch lasts between 20 s and 4 min of that worker\'s wall time',
      () {
        final DistSpeed speed = measured(2.0);
        expect(
          distChunkBudgetMs(
            remainingEligibleMs: 1000000000,
            speed: speed,
            liveSpeedSum: 0.5,
          ),
          (240000 / 2.0).round(),
        );
        expect(
          distChunkBudgetMs(
            remainingEligibleMs: 10,
            speed: speed,
            liveSpeedSum: 0.5,
          ),
          (20000 / 2.0).round(),
        );
      },
    );

    test('with coverage a worker takes its whole share at once, uncapped', () {
      // Every coverage test process pays kDistCoverageProcessCost first, so
      // more batches only add more of it.
      final DistSpeed fast = measured(0.5);
      const double sum = 1 / 0.5 + 1 / 2.0;
      const int remaining = 1000000000;
      expect(
        distChunkBudgetMs(
          remainingEligibleMs: remaining,
          speed: fast,
          liveSpeedSum: sum,
          coverage: true,
        ),
        (remaining * (2 / sum)).round(),
      );
      expect(
        distChunkBudgetMs(
          remainingEligibleMs: 10,
          speed: fast,
          liveSpeedSum: sum,
          coverage: true,
        ),
        (20000 / 0.5).round(),
      );
    });
  });

  test('isSafeDistTestPath', () {
    expect(isSafeDistTestPath('test/a/b_test.dart'), isTrue);
    expect(isSafeDistTestPath('integration_test/app_smoke_test.dart'), isTrue);
    for (final String bad in <String>[
      'test/../x_test.dart',
      '/etc/x_test.dart',
      'test/a b_test.dart',
      r'test/$(rm)_test.dart',
      'test/a_test.dart; rm -rf ~',
      'lib/a_test.dart',
      'test/a.dart',
      'integration_test/../lib/x_test.dart',
      'integration_test/helpers/a.dart',
    ]) {
      expect(isSafeDistTestPath(bad), isFalse, reason: bad);
    }
  });

  group('integration tests', () {
    test('every manifest entry is an existing test with its platforms', () {
      final Map<String, Set<DistPlatform>> manifest = readDistItests(
        File(kDistItestManifestPath).readAsStringSync(),
      );
      expect(manifest, isNotEmpty);
      for (final MapEntry<String, Set<DistPlatform>> e in manifest.entries) {
        expect(File(e.key).existsSync(), isTrue, reason: e.key);
        expect(e.value, isNotEmpty, reason: e.key);
      }
    });

    test('manifest entries are checked', () {
      void rejects(String json) => expect(
        () => readDistItests(json),
        throwsFormatException,
        reason: json,
      );
      rejects('{"pins": {}}');
      rejects('{"itests": {"test/a_test.dart": {"platforms": ["macos"]}}}');
      rejects(
        '{"itests": {"integration_test/a_test.dart": {"platforms": []}}}',
      );
      rejects(
        '{"itests": {"integration_test/a_test.dart": {"platforms": ["android"]}}}',
      );
      rejects('{"itests": {"integration_test/a_test.dart": {}}}');
      expect(
        readDistItests(
          '{"itests": {"integration_test/a_test.dart": {"platforms": ["linux"]}}}',
        ).values.single,
        <DistPlatform>{DistPlatform.linux},
      );
    });

    test('one unit per platform, all needing the itest capability', () {
      final List<DistUnit> units = distItestUnits(<String, Set<DistPlatform>>{
        'integration_test/a_test.dart': <DistPlatform>{
          DistPlatform.macos,
          DistPlatform.windows,
        },
        'integration_test/b_test.dart': <DistPlatform>{DistPlatform.macos},
      });
      expect(units.map((DistUnit u) => '${u.path}|${u.label}'), <String>[
        'integration_test/a_test.dart|windows+itest',
        'integration_test/a_test.dart|macos+itest',
        'integration_test/b_test.dart|macos+itest',
      ]);
      expect(units.first.weightMs, kDistItestWeightMs);
      expect(
        units.first.eligibleFor(DistPlatform.windows, <String>{}),
        isFalse,
        reason: 'a worker that did not opt in never launches the app',
      );
      expect(
        units.first.eligibleFor(DistPlatform.windows, <String>{
          kDistItestCapability,
        }),
        isTrue,
      );
    });
  });

  test('splitByPathChars keeps order and the character cap', () {
    final List<String> files = <String>[
      for (int i = 0; i < 50; i++) 'test/${'x' * 20}${i}_test.dart',
    ];
    final List<List<String>> chunks = splitByPathChars(files, 200);
    expect(<String>[for (final List<String> c in chunks) ...c], files);
    for (final List<String> c in chunks) {
      expect(
        c.fold<int>(0, (int s, String f) => s + f.length + 1),
        lessThanOrEqualTo(200),
      );
    }
    expect(
      splitByPathChars(<String>['test/${'y' * 300}_test.dart'], 200),
      hasLength(1),
    );
  });

  test('a red suite is re-run on another machine that may run it', () {
    // (name, machine, platform)
    const List<(String, String, DistPlatform)> workers =
        <(String, String, DistPlatform)>[
          ('mac', 'u@mac', DistPlatform.macos),
          ('mac.2', 'u@mac', DistPlatform.macos),
          ('win', 'local', DistPlatform.windows),
          ('friend', 'f@win', DistPlatform.windows),
        ];
    String? pick(DistUnit unit, String redMachine) =>
        pickRerunTarget<(String, String, DistPlatform)>(
          unit,
          redMachine: redMachine,
          order: workers,
          machineOf: ((String, String, DistPlatform) w) => w.$2,
          eligible: ((String, String, DistPlatform) w, DistUnit u) =>
              u.eligibleFor(w.$3, const <String>{}),
        )?.$1;
    const DistUnit any = DistUnit(path: 'test/a_test.dart', weightMs: 1);
    const DistUnit mac = DistUnit(
      path: 'test/m_test.dart',
      weightMs: 1,
      platform: DistPlatform.macos,
    );
    const DistUnit win = DistUnit(
      path: 'test/w_test.dart',
      weightMs: 1,
      platform: DistPlatform.windows,
    );
    expect(pick(any, 'u@mac'), 'win', reason: 'never another slot of it');
    expect(pick(any, 'local'), 'mac');
    expect(pick(win, 'local'), 'friend');
    expect(pick(mac, 'u@mac'), isNull, reason: 'the only Mac');
  });

  group('analyze jobs', () {
    DistAnalyzeParse parse(
      String tool,
      String dir,
      List<String> args, {
      Set<String> present = const <String>{},
    }) => parseDistAnalyze(
      tool: tool,
      dir: dir,
      args: args,
      exists: present.contains,
    );

    test('paths land checkout-relative, the command stays as typed', () {
      final DistAnalyzeParse p = parse(
        'dart',
        'fushi',
        <String>[
          '--fatal-infos',
          r'.\lib\main.dart',
          '../packages/fushi_engine/lib/sync/',
          '.',
        ],
        present: <String>{
          'lib/main.dart',
          '../packages/fushi_engine/lib/sync',
          '.',
        },
      );
      final DistAnalyze a = (p as DistAnalyzeJob).analyze;
      expect(a.paths, <String>[
        'fushi/lib/main.dart',
        'packages/fushi_engine/lib/sync',
        'fushi',
      ]);
      expect(a.command, <String>[
        'dart',
        'analyze',
        '--fatal-infos',
        'lib/main.dart',
        '../packages/fushi_engine/lib/sync',
        '.',
      ]);
      expect(
        distAnalyzeRelative('packages/fushi_core', 'fushi/lib'),
        '../../fushi/lib',
      );
      expect(
        distAnalyzeRelative('packages/fushi_core', 'packages/fushi_core/lib'),
        'lib',
      );
    });

    test('flutter drops --no-pub, dart refuses it', () {
      final DistAnalyze f =
          (parse('flutter', 'packages/fushi_core', <String>['--no-pub'])
                  as DistAnalyzeJob)
              .analyze;
      expect(f.options, isEmpty);
      expect(f.paths, isEmpty);
      expect(
        parse('dart', 'fushi', <String>['--no-pub']),
        isA<DistAnalyzeRejected>(),
      );
    });

    test('refuses what a worker must not get, with a reason', () {
      for (final (String, String, List<String>) c
          in <(String, String, List<String>)>[
            ('dart', '', <String>[]),
            ('dart', 'fushi/android', <String>[]),
            ('dartdoc', 'fushi', <String>[]),
            ('flutter', 'fushi', <String>['--watch']),
            ('flutter', 'fushi', <String>['--format=json']),
            ('flutter', 'fushi', <String>['../tool']),
            ('flutter', 'fushi', <String>['../../etc']),
            ('flutter', 'fushi', <String>['/etc']),
            ('flutter', 'fushi', <String>[r'C:\x']),
            ('flutter', 'fushi', <String>['lib/a b.dart']),
            ('flutter', 'fushi', <String>[r'lib/$(touch x)']),
            ('flutter', 'fushi', <String>['lib;rm']),
            ('flutter', 'fushi', <String>['.dart_tool']),
            ('flutter', 'fushi', <String>['lib/-x']),
            ('flutter', 'fushi', <String>['lib/missing.dart']),
          ]) {
        final DistAnalyzeParse p = parse(
          c.$1,
          c.$2,
          c.$3,
          present: <String>{'lib/missing.dart.not', '../tool', '/etc'},
        );
        expect(p, isA<DistAnalyzeRejected>(), reason: '$c');
        expect((p as DistAnalyzeRejected).reason, isNotEmpty);
      }
    });

    test('the wire path pattern', () {
      for (final String ok in <String>[
        'fushi',
        'fushi/lib/main.dart',
        'packages/fushi_engine/lib/sync',
        'packages/a_b/test/x_test.dart',
      ]) {
        expect(isSafeDistAnalyzeRepoPath(ok), isTrue, reason: ok);
      }
      for (final String bad in <String>[
        '',
        'lib',
        'tool/x.dart',
        'fushi/../x',
        'fushi/./lib',
        'fushi/lib/',
        'packages',
        'packages/A/lib',
        'fushi/.git',
        'fushi/lib/a b',
        '/fushi/lib',
      ]) {
        expect(isSafeDistAnalyzeRepoPath(bad), isFalse, reason: bad);
      }
    });
  });

  group('packages', () {
    test('the app or packages/<name>, nothing else', () {
      expect(isDistPackageDir(kDistAppPackage), isTrue);
      expect(isDistPackageDir('packages/fushi_engine'), isTrue);
      for (final String bad in <String>[
        'packages',
        'packages/../fushi',
        'packages/a/b',
        'packages/Fushi',
        'tools/x',
        '/etc',
      ]) {
        expect(isDistPackageDir(bad), isFalse, reason: bad);
      }
    });

    test('pure Dart packages run under dart test, as on CI', () {
      for (final String dir in <String>[
        'packages/fushi_engine',
        'packages/fushi_server',
        'packages/fushi_compute',
      ]) {
        expect(
          distTestRunnerOf(File('../$dir/pubspec.yaml').readAsStringSync()),
          'dart',
          reason: dir,
        );
      }
      expect(
        distTestRunnerOf(
          File('../packages/fushi_dictionary/pubspec.yaml').readAsStringSync(),
        ),
        'flutter',
      );
      expect(
        distTestRunnerOf(File('pubspec.yaml').readAsStringSync()),
        'flutter',
      );
    });
  });

  group('distBuildOf', () {
    test('flutter build: target first, options normalized, pub dropped', () {
      final DistBuild? apk = distBuildOf(<String>[
        r'D:\sdk\bin\flutter.bat',
        'build',
        'apk',
        '--no-pub',
        '--split-per-abi',
        '--target-platform',
        'android-arm64,android-x64',
        '--debug',
      ]);
      expect(apk?.toolchain, DistToolchain.android);
      expect(apk!.request, <String>[
        'flutter',
        'apk',
        '--debug',
        '--split-per-abi',
        '--target-platform=android-arm64,android-x64',
      ]);
      expect(apk.runsOn(DistPlatform.macos), isTrue);
      expect(apk.runsOn(DistPlatform.linux), isTrue);
      final DistBuild? win = distBuildOf(<String>[
        'flutter',
        'build',
        'windows',
      ]);
      expect(win!.request, <String>['flutter', 'windows']);
      expect(win.runsOn(DistPlatform.windows), isTrue);
      expect(win.runsOn(DistPlatform.macos), isFalse);
      expect(win.runsOn(DistPlatform.linux), isFalse);
      expect(
        distBuildOf(<String>[
          'flutter',
          'build',
          'macos',
          '--debug',
        ])!.toolchain,
        DistToolchain.macos,
      );
    });

    test('gradlew tasks', () {
      expect(
        distBuildOf(<String>[
          r'.\gradlew.bat',
          ':app:assembleRelease',
          '-Ptarget-platform=android-arm64',
        ])!.request,
        <String>[
          'gradle',
          ':app:assembleRelease',
          '-Ptarget-platform=android-arm64',
        ],
      );
      expect(distBuildOf(<String>['./gradlew', 'bundleDebug']), isNotNull);
    });

    test('anything carrying values out, needing signing, or unknown stays', () {
      for (final List<String> c in <List<String>>[
        <String>['flutter', 'build', 'ios'],
        <String>['flutter', 'build', 'ipa'],
        <String>['flutter', 'build', 'macos'],
        <String>['flutter', 'build', 'macos', '--release'],
        <String>['flutter', 'build', 'web'],
        <String>['flutter', 'build', 'apk', '--dart-define=SECRET=x'],
        <String>['flutter', 'build', 'apk', '--obfuscate'],
        <String>['flutter', 'build', 'apk', '-t', 'lib/x.dart'],
        <String>['flutter', 'build', 'apk', '--target-platform=ios'],
        <String>['flutter', 'build', 'windows', '--split-per-abi'],
        <String>[
          'flutter',
          'build',
          'windows',
          '--target-platform=android-arm',
        ],
        <String>['flutter', 'build'],
        <String>['flutter', 'run'],
        <String>['gradlew'],
        <String>['gradlew', 'clean'],
        <String>['gradlew', ':app:assembleRelease', '--stacktrace'],
        <String>['gradlew', ':app:assembleRelease', '-Pk=v'],
        <String>['dart', 'build'],
      ]) {
        expect(distBuildOf(c), isNull, reason: c.join(' '));
      }
    });
  });
}
