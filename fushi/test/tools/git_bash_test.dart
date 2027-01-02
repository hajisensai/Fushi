// tests-for-changes: fushi/tool/test_flow/git_bash.dart fushi/tool/sched/sched_proc.dart
//
// Guards Windows Git Bash resolution in tool/test_flow/git_bash.dart so tool
// scripts and tests never fall back to a bare `bash` (which Windows resolves
// to WSL's System32\bash.exe) or an unrelated MSYS2 / Cygwin shell.
@TestOn('vm')
library;

import 'package:test/test.dart';

import '../../tool/test_flow/git_bash.dart';

/// Case-insensitive Windows file existence predicate over [paths].
bool Function(String path) _winFiles(Iterable<String> paths) {
  final Set<String> normalized = <String>{
    for (final String p in paths) p.replaceAll('/', r'\').toLowerCase(),
  };
  return (String candidate) =>
      normalized.contains(candidate.replaceAll('/', r'\').toLowerCase());
}

void main() {
  group('findGitBash (Windows)', () {
    test(
      'selects Git Bash when WSL System32\\bash.exe comes first on PATH',
      () {
        final String? resolved = findGitBash(
          isWindows: true,
          environment: const <String, String>{
            'SystemRoot': r'C:\Windows',
            'PATH': r'C:\Windows\System32;C:\Program Files\Git\bin',
          },
          fileExists: _winFiles(const <String>[
            r'C:\Windows\System32\bash.exe',
            r'C:\Program Files\Git\bin\bash.exe',
          ]),
        );
        expect(resolved, r'C:\Program Files\Git\bin\bash.exe');
      },
    );

    test('skips SysWOW64, Sysnative, WindowsApps, MSYS2 and Cygwin bash.exe '
        'in favor of Git Bash', () {
      final String? resolved = findGitBash(
        isWindows: true,
        environment: const <String, String>{
          'SystemRoot': r'C:\Windows',
          'LOCALAPPDATA': r'C:\Users\dev\AppData\Local',
          'Path':
              r'C:\Windows\System32;'
              r'C:\Windows\SysWOW64;'
              r'C:\Windows\Sysnative;'
              r'C:\Users\dev\AppData\Local\Microsoft\WindowsApps;'
              r'C:\msys64\usr\bin;'
              r'C:\cygwin64\bin;'
              r'D:\PortableGit\usr\bin',
        },
        fileExists: _winFiles(const <String>[
          r'C:\Windows\System32\bash.exe',
          r'C:\Windows\SysWOW64\bash.exe',
          r'C:\Windows\Sysnative\bash.exe',
          r'C:\Users\dev\AppData\Local\Microsoft\WindowsApps\bash.exe',
          r'C:\msys64\usr\bin\bash.exe',
          r'C:\cygwin64\bin\bash.exe',
          r'D:\PortableGit\usr\bin\bash.exe',
        ]),
      );
      expect(resolved, r'D:\PortableGit\usr\bin\bash.exe');
    });

    test('prefers <Git>\\bin\\bash.exe over <Git>\\usr\\bin\\bash.exe '
        'even when usr\\bin is on PATH', () {
      final String? resolved = findGitBash(
        isWindows: true,
        environment: const <String, String>{
          'SystemRoot': r'C:\Windows',
          'PATH': r'C:\Windows\System32;C:\Program Files\Git\usr\bin',
        },
        fileExists: _winFiles(const <String>[
          r'C:\Windows\System32\bash.exe',
          r'C:\Program Files\Git\bin\bash.exe',
          r'C:\Program Files\Git\usr\bin\bash.exe',
        ]),
      );
      expect(resolved, r'C:\Program Files\Git\bin\bash.exe');
    });

    test('resolves through git --exec-path when where git returns a shim '
        '(Scoop / Chocolatey)', () {
      final String? resolved = findGitBash(
        isWindows: true,
        environment: const <String, String>{
          'SystemRoot': r'C:\Windows',
          'PATH': r'C:\Windows\System32;C:\Users\dev\scoop\shims',
        },
        gitExecPath: () =>
            'C:/Users/dev/scoop/apps/git/current/mingw64/libexec/git-core',
        whereGit: () => const <String>[r'C:\Users\dev\scoop\shims\git.exe'],
        fileExists: _winFiles(const <String>[
          r'C:\Windows\System32\bash.exe',
          r'C:\Users\dev\scoop\shims\git.exe',
          r'C:\Users\dev\scoop\apps\git\current\bin\bash.exe',
        ]),
      );
      expect(resolved, r'C:\Users\dev\scoop\apps\git\current\bin\bash.exe');
    });

    test('resolves from where git / PATH git.exe when git --exec-path is '
        'unavailable', () {
      final String? resolved = findGitBash(
        isWindows: true,
        environment: const <String, String>{
          'SystemRoot': r'C:\Windows',
          'PATH': r'C:\Windows\System32;D:\Tools\MyGit\cmd',
        },
        fileExists: _winFiles(const <String>[
          r'C:\Windows\System32\bash.exe',
          r'D:\Tools\MyGit\cmd\git.exe',
          r'D:\Tools\MyGit\bin\bash.exe',
        ]),
      );
      expect(resolved, r'D:\Tools\MyGit\bin\bash.exe');
    });

    test('falls back to standard Git for Windows install directories when '
        'PATH only has System32', () {
      final String? resolved = findGitBash(
        isWindows: true,
        environment: const <String, String>{
          'SystemRoot': r'C:\Windows',
          'PATH': r'C:\Windows\System32',
          'LOCALAPPDATA': r'C:\Users\dev\AppData\Local',
        },
        fileExists: _winFiles(const <String>[
          r'C:\Windows\System32\bash.exe',
          r'C:\Users\dev\AppData\Local\Programs\Git\usr\bin\bash.exe',
        ]),
      );
      expect(
        resolved,
        r'C:\Users\dev\AppData\Local\Programs\Git\usr\bin\bash.exe',
      );
    });

    test('ignores standalone MSYS2 git --exec-path and returns null when no '
        'Git for Windows is installed', () {
      final String? resolved = findGitBash(
        isWindows: true,
        environment: const <String, String>{
          'SystemRoot': r'C:\Windows',
          'PATH': r'C:\Windows\System32;C:\msys64\usr\bin;C:\cygwin64\bin',
          'ProgramFiles': r'C:\Program Files',
        },
        gitExecPath: () => 'C:/msys64/usr/lib/git-core',
        whereGit: () => const <String>[r'C:\msys64\usr\bin\git.exe'],
        fileExists: _winFiles(const <String>[
          r'C:\Windows\System32\bash.exe',
          r'C:\msys64\usr\bin\git.exe',
          r'C:\msys64\usr\bin\bash.exe',
          r'C:\cygwin64\bin\bash.exe',
        ]),
      );
      expect(resolved, isNull);
    });

    test('returns null and triggers skip with clear reason when no Git Bash '
        'exists (never falls back to bare bash)', () {
      const Map<String, String> env = <String, String>{
        'SystemRoot': r'C:\Windows',
        'PATH': r'C:\Windows\System32',
        'ProgramFiles': r'C:\Program Files',
      };
      final bool Function(String) files = _winFiles(const <String>[
        r'C:\Windows\System32\bash.exe',
      ]);

      expect(
        findGitBash(isWindows: true, environment: env, fileExists: files),
        isNull,
      );
      expect(
        () => resolveBash(isWindows: true, environment: env, fileExists: files),
        throwsA(
          isA<StateError>().having(
            (StateError e) => e.message,
            'message',
            allOf(contains('Git for Windows'), contains('WSL')),
          ),
        ),
      );

      final List<String> skipped = <String>[];
      final String? bash = resolveGitBashOrSkip(
        skipped.add,
        isWindows: true,
        environment: env,
        fileExists: files,
      );
      expect(bash, isNull);
      expect(skipped, <String>[kGitBashUnavailableReason]);
      expect(skipped.single, allOf(contains('Git Bash'), contains('WSL')));
    });

    test('resolves sh.exe with the same Git for Windows rules', () {
      final String? resolved = findGitShell(
        'sh',
        isWindows: true,
        environment: const <String, String>{
          'SystemRoot': r'C:\Windows',
          'PATH': r'C:\Windows\System32;"C:\Program Files\Git\bin"',
        },
        fileExists: _winFiles(const <String>[
          r'C:\Windows\System32\sh.exe',
          r'C:\Program Files\Git\bin\sh.exe',
        ]),
      );
      expect(resolved, r'C:\Program Files\Git\bin\sh.exe');
    });
  });

  group('findGitBash (POSIX)', () {
    test('returns bare shell names on non-Windows hosts', () {
      expect(findGitBash(isWindows: false), 'bash');
      expect(findGitShell('sh', isWindows: false), 'sh');
      final List<String> skipped = <String>[];
      expect(resolveGitBashOrSkip(skipped.add, isWindows: false), 'bash');
      expect(skipped, isEmpty);
    });
  });
}
