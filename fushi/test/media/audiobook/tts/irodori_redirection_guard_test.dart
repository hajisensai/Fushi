import 'dart:io';

import 'package:test/test.dart';
import 'package:fushi_engine/tts/local/irodori_local_package.dart';
import 'package:path/path.dart' as p;

import '../../../helpers/redirection_guard.dart';

/// BUG-6286：旧版装的 Irodori 环境经 uv 的次版本 junction 找解释器。能不能用由「本进程
/// 穿不穿得过这条 junction」决定——在真开了 RedirectionGuard 的进程里判不可用，正常进程
/// 里照常可用（不逼所有现有 Windows 安装重建）。
void main() {
  test(
    '同一条 junction：正常进程打得开解释器，开了 RedirectionGuard 的进程打不开',
    () async {
      final Directory tmp = Directory.systemTemp.createTempSync('irodori_rg_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final Directory release = Directory(
        p.join(tmp.path, 'cpython-3.12.14-windows-x86_64-none'),
      )..createSync();
      File(p.join(release.path, 'python.exe')).writeAsStringSync('');
      final String minor = p.join(tmp.path, 'cpython-3.12-windows-x86_64-none');
      Link(minor).createSync(release.path);
      expect(irodoriInterpreterReachable(minor), isTrue);

      final String? sdk = Platform.environment['FLUTTER_ROOT'];
      if (sdk == null) {
        markTestSkipped('FLUTTER_ROOT is not set');
        return;
      }
      final String dart = '$sdk/bin/cache/dart-sdk/bin/dart.exe';
      final File child = File(p.join(tmp.path, 'probe.dart'))
        ..writeAsStringSync('''
import 'package:fushi_engine/tts/local/irodori_local_package.dart';
void main(List<String> a) {
  for (final String home in a) {
    print(irodoriInterpreterReachable(home));
  }
}
''');
      final ProcessResult r = await redirectionGuarded(dart, <String>[
        'run',
        dart,
        '--packages=${File('../.dart_tool/package_config.json').absolute.path}',
        child.path,
        minor,
        release.path,
      ]);
      if (r.exitCode == kRedirectionGuardUnavailable) {
        markTestSkipped('this Windows has no RedirectionGuard');
        return;
      }
      expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');
      final List<String> answers = '${r.stdout}'.trim().split(RegExp(r'\s+'));
      if (answers.first == 'true') {
        // An elevated token makes trusted junctions: nothing to refuse.
        markTestSkipped('junctions made by this (admin) token are trusted');
        return;
      }
      expect(answers, <String>['false', 'true']);
    },
    skip: Platform.isWindows ? false : 'RedirectionGuard is Windows-only',
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
