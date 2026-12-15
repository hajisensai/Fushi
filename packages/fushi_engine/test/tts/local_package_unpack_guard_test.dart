import 'dart:io';

import 'package:test/test.dart';

/// 本机语音引擎（VOICEVOX / AivisSpeech / GPT-SoVITS / Irodori）的安装路径不调用外部解压命令。
///
/// 起因：这些安装器曾经各自去系统里找解压器——Windows / macOS 用系统 `tar`（老 Windows 的
/// tar 没编 lzma 就装不了 7z 包），Linux 依次试 `unzip` / `bsdtar` / `python3 -m zipfile` /
/// `7z` / `7za` / `7zz`，都没有就让用户自己去装 p7zip。现在统一走内置的原生解包库
/// （`local_package_unpack.dart` → `ArchiveUnpacker` → `fushi_compute`），有没有这些命令都能装。
///
/// 守两件事：
/// - `lib/tts/local/` 里不再出现任何解压命令（以后新加的本机引擎也一样）；
/// - 要解发行包的安装器必须经 `unpackLocalPackage`，自己不起子进程。
String _read(String path) =>
    File(path).readAsStringSync().replaceAll('\r\n', '\n');

/// 去掉整行注释（说明里会提到这些命令的名字）。
String _withoutCommentLines(String source) => source
    .split('\n')
    .map((String l) => l.trimLeft().startsWith('//') ? '' : l)
    .join('\n');

const String _localDir = 'lib/tts/local';

/// 解压命令在代码里的写法：作为可执行文件名的字符串字面量，或它们特有的参数。
final Map<String, RegExp> _externalUnpackCommands = <String, RegExp>{
  'tar': RegExp(
    r'''['"](?:[A-Za-z]:\\\\|/)?(?:[\w\\/. ]*[\\/])?(?:bsd)?tar(?:\.exe)?['"]''',
  ),
  'unzip': RegExp(r'''['"]unzip(?:\.exe)?['"]'''),
  '7-Zip': RegExp(r'''['"](?:[\w\\/. :]*[\\/])?7z[azr]?(?:\.exe)?['"]'''),
  'python -m zipfile / tarfile': RegExp(r'''['"](?:zipfile|tarfile)['"]'''),
  'ditto': RegExp(r'''['"](?:/usr/bin/)?ditto['"]'''),
  'Expand-Archive': RegExp('Expand-Archive'),
};

void main() {
  final List<File> sources =
      Directory(_localDir)
          .listSync(recursive: true)
          .whereType<File>()
          .where((File f) => f.path.endsWith('.dart'))
          .toList()
        ..sort((File a, File b) => a.path.compareTo(b.path));

  test('扫得到本机引擎的源码（目录搬走了这条守卫要跟着改）', () {
    final Set<String> names = <String>{
      for (final File f in sources) f.uri.pathSegments.last,
    };
    expect(
      names,
      containsAll(<String>[
        'voicevox_local_engine.dart',
        'gpt_sovits_local_package.dart',
        'irodori_local_package.dart',
        'local_package_unpack.dart',
      ]),
    );
  });

  test('lib/tts/local 里没有外部解压命令', () {
    final List<String> hits = <String>[];
    for (final File file in sources) {
      final List<String> lines = _withoutCommentLines(
        _read(file.path),
      ).split('\n');
      for (int i = 0; i < lines.length; i++) {
        for (final MapEntry<String, RegExp> command
            in _externalUnpackCommands.entries) {
          if (command.value.hasMatch(lines[i])) {
            hits.add(
              '${file.path}:${i + 1} ${command.key}: ${lines[i].trim()}',
            );
          }
        }
      }
    }
    expect(
      hits,
      isEmpty,
      reason:
          '解发行包一律经 local_package_unpack.dart 的 unpackLocalPackage（内置原生解包库），'
          '不要去调系统里的解压命令——用户机器上不一定有。',
    );
  });

  test('守卫认得出各种写法（正则没写坏）', () {
    bool flagged(String line) =>
        _externalUnpackCommands.values.any((RegExp r) => r.hasMatch(line));
    for (final String line in <String>[
      "await Process.run('tar', <String>['-xf', archive]);",
      r"return p.join(root, 'System32', 'tar.exe');",
      "VoicevoxExtractCommand('/usr/bin/tar', args)",
      "VoicevoxExtractCommand('bsdtar', args)",
      "VoicevoxExtractCommand('unzip', <String>['-q', archive])",
      "for (final String exe in const <String>['7z', '7za', '7zz'])",
      "<String>['-m', 'zipfile', '-e', archive, dest]",
      r"Process.run(r'C:\Program Files\7-Zip\7z.exe', args)",
    ]) {
      expect(flagged(line), isTrue, reason: line);
    }
    for (final String line in <String>[
      "name: 'uv-x86_64-unknown-linux-gnu.tar.gz',",
      "VoicevoxPackagePart('AivisSpeech-Engine-Linux-x64-1.2.0.7z.001', 1, 'x')",
      r"final RegExp _packageName = RegExp(r'^GPT-SoVITS-[^/]*?(\d{8})([^/]*)\.7z$');",
      "await unpackLocalPackage(unpacker: _unpacker, archive: archive)",
    ]) {
      expect(flagged(line), isFalse, reason: line);
    }
  });

  test('解发行包的安装器经 unpackLocalPackage，自己不起子进程', () {
    for (final String name in <String>[
      'voicevox_local_engine.dart',
      'gpt_sovits_local_package.dart',
    ]) {
      final String source = _withoutCommentLines(_read('$_localDir/$name'));
      expect(source, contains('unpackLocalPackage('), reason: name);
      expect(
        RegExp(
          r'\bProcess\.(?:run|start|runSync)\b|HelperProcessRegistry',
        ).hasMatch(source),
        isFalse,
        reason: '$name 不该直接起进程（引擎进程由 LocalServiceProcess 管）',
      );
    }
    final String unpack = _withoutCommentLines(
      _read('$_localDir/local_package_unpack.dart'),
    );
    expect(unpack, contains('softwarePackage: true'));
    expect(unpack, contains('maxTotalBytes: limits.maxTotalBytes'));
    expect(unpack, contains('maxEntries: limits.maxEntries'));
  });
}
