import 'dart:io';

import 'package:test/test.dart';

/// 随包代码与资源里不许出现内容站的地址（2026-12-30，腾讯天御以「色情内容」拒掉
/// v3.4.2 的申诉）：用户要用哪个站由用户自己添加，安装包里不带预置源、站点规则，也不为
/// 旧版升级留地址。DLsite 只用来查作品信息，不在此列。
///
/// 扫源码而不是成品包：资源是明文原样进包，Dart 字符串常量原样进 `libapp.so`。
const List<String> _kAdultSites = <String>[
  'erogame.space',
  'shinnku',
  'sukebei',
  'hitomi',
  'e-hentai',
  'exhentai',
  'nhentai',
  'hanime.tv',
  'hanime1',
];

/// 下载 / 目录 / 扩展仓库站的地址。只列完整地址：`nyaa` 这类解析格式名和
/// `engineSignature: 'mokuro.moe'` 这个冻结的持久化签名不是来源。
const List<String> _kContentSites = <String>[
  'coreaudio.netlify.app',
  'nyaa.si',
  'apibay.org',
  'knaben.org',
  'knaben.eu',
  'https://mokuro.moe',
  'lnreader/lnreader-plugins/plugins',
];

/// 注释不进包，且要能解释来由，所以整行注释不算。
bool _isComment(String path, String line) =>
    path.endsWith('.dart') && line.trimLeft().startsWith('//');

void main() {
  test('随包代码与资源不带内容站地址', () {
    final List<Directory> roots = <Directory>[
      Directory('lib'),
      Directory('assets'),
      Directory('i18n_src'),
      for (final FileSystemEntity package in Directory(
        '../packages',
      ).listSync())
        if (package is Directory &&
            Directory('${package.path}/lib').existsSync())
          Directory('${package.path}/lib'),
    ];
    final List<String> hits = <String>[];
    int scanned = 0;
    for (final Directory root in roots) {
      for (final FileSystemEntity file in root.listSync(recursive: true)) {
        if (file is! File ||
            !RegExp(r'\.(dart|json|js|html|css|txt)$').hasMatch(file.path)) {
          continue;
        }
        scanned++;
        final List<String> lines = file.readAsLinesSync();
        for (int i = 0; i < lines.length; i++) {
          if (_isComment(file.path, lines[i])) continue;
          final String lower = lines[i].toLowerCase();
          for (final String site in <String>[
            ..._kAdultSites,
            ..._kContentSites,
          ]) {
            if (lower.contains(site)) hits.add('${file.path}:${i + 1} $site');
          }
        }
      }
    }
    expect(scanned, greaterThan(1000), reason: '没扫到源码，空集假绿');
    expect(hits, isEmpty, reason: '内容站只能由用户自己添加，不随包：\n${hits.join('\n')}');
  });
}
