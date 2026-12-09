// tests-for-changes: fushi/i18n_src/** fushi/test/** fushi/tool/** tool/** tools/**

import 'dart:io';

import 'package:test/test.dart';

import '../../tool/i18n_source.dart';

/// 界面文案真相源 `fushi/i18n_src/<域>/<语言>.json` 的布局守卫（拍板
/// design-arch-i18n-split，2026-11-28）。
///
/// 为什么拆：17 份各 1.6 万 key 的整体 json 是全仓最热的冲突点，靠本地按 key
/// 合并驱动（GitHub 网页合并不认）兜着。按 key 前缀拆成域文件后，改不同域的分支
/// 落在不同文件，合并驱动整类删除。这里钉住让拆分成立的不变量：
///  1. 每个域都有全部 17 种语言、每份文件是有序的扁平字符串表、字节就是
///     `encodeI18nJson` 的写法（只经 `i18n_sync.dart` 写）；
///  2. 每个 key 都在它按最长前缀该去的那个域里（`i18nDomainOfKey`），同一 key
///     不会出现在两个域——路由只由目录名决定，没有另一张表要同步；
///  3. 旧的整体 json 不再入库、合并驱动的属性行不再出现、slang 读的是
///     gen_i18n 合成的整体表；
///  4. 测试与工具只经 `tool/i18n_source.dart` 读文案，不再直接摸生成出来的
///     整体 json（它只在 gen_i18n 之后存在，且不是真相源）。
void main() {
  final I18nSource source = I18nSource('.');
  final List<String> domains = source.domains();
  final List<String> locales = source.locales();

  test('17 种语言，每个域都齐', () {
    expect(locales, hasLength(17));
    expect(locales, contains(kI18nBaseLocale));
    expect(locales, contains(kI18nZhCnLocale));
    expect(domains, contains(kI18nMiscDomain));
    expect(domains.length, greaterThan(20), reason: '扫描面失效成空壳');
    for (final String domain in domains) {
      expect(
        source.localesOfDomain(domain),
        locales,
        reason: '$domain 缺语言文件（缺 key 由 i18n_completeness_test 报）',
      );
    }
  });

  test('i18n_src 下只有 <域>/<语言>.json，域名是 key 前缀的样子', () {
    final RegExp domainName = RegExp(r'^[a-z][a-z0-9]*(_[a-z0-9]+)*$');
    final List<String> stray = <String>[
      for (final FileSystemEntity e in Directory(source.rootPath).listSync())
        if (e is! Directory) e.path,
      for (final String d in domains)
        if (d != kI18nMiscDomain && !domainName.hasMatch(d)) d,
      for (final String d in domains)
        for (final FileSystemEntity e in Directory(
          '${source.rootPath}/$d',
        ).listSync())
          if (e is! File || !e.path.endsWith('.json')) e.path,
    ];
    expect(stray, isEmpty);
  });

  for (final String domain in domains) {
    test('$domain：有序、规范写法、key 都归本域', () {
      final List<String> problems = <String>[];
      for (final String locale in locales) {
        final String rel = source.domainFilePath(domain, locale);
        final Map<String, String> table = source.readDomain(domain, locale);
        final String text = File(
          '${source.appDir}/$rel',
        ).readAsStringSync().replaceAll('\r\n', '\n');
        if (text != encodeI18nJson(sortedI18nTable(table))) {
          problems.add(
            '$rel 不是有序的 i18n_sync 写法（跑 dart fushi/tool/i18n_sync.dart --sort）',
          );
        }
        for (final String key in table.keys) {
          final String want = i18nDomainOfKey(key, domains);
          if (want != domain) problems.add('$rel: "$key" 应在 $want/');
        }
      }
      expect(problems, isEmpty, reason: problems.take(10).join('\n'));
    });
  }

  test('旧整体 json 不入库，合并驱动整类删除，slang 读合成表', () {
    final ProcessResult ls = Process.runSync('git', <String>[
      'ls-files',
      '--',
      'lib/i18n',
    ]);
    expect(ls.exitCode, 0, reason: '${ls.stderr}');
    expect(
      (ls.stdout as String)
          .split('\n')
          .where((String l) => l.endsWith('.i18n.json')),
      isEmpty,
      reason: '整体 json 是 gen_i18n 的生成物，真相源在 fushi/i18n_src/',
    );
    expect(
      File('../.gitattributes').readAsStringSync(),
      isNot(contains('fushi-i18n-json')),
    );
    expect(
      File('../tool/git_hooks/install.sh').readAsStringSync(),
      isNot(contains('merge.fushi-i18n-json.driver')),
    );
    expect(
      File('slang.yaml').readAsStringSync(),
      contains('input_directory: $kI18nAssembledDir\n'),
    );
  });

  /// 允许出现生成整体表文件名（`.i18n.json`）的受跟踪文件，各带理由。
  const Map<String, String> allowed = <String, String>{
    'fushi/tool/i18n_source.dart': '唯一定义合成表文件名（i18nAssembledFileName）',
    'fushi/tool/i18n_replay_legacy.dart': '读旧布局的提交，搬在途分支的改动',
    'fushi/test/i18n/i18n_source_layout_guard_test.dart': '本守卫',
    'fushi/test/tools/i18n_sync_ops_test.dart': '合成表与旧布局读取的单测',
    'fushi/test/tools/local_gate_reads_test.dart': '临时目录里的合成树夹具，不读仓库文案',
    'fushi/test/tools/heavy_analyze_split_test.dart': '临时目录里的合成树夹具，不读仓库文案',
  };

  test('测试与工具只经 i18n_source.dart 读文案（不直接读整体 json）', () {
    final ProcessResult ls = Process.runSync('git', <String>[
      'ls-files',
      '--',
      'test',
      'tool',
      '../tool',
      '../tools',
      '../.github',
    ], workingDirectory: '.');
    expect(ls.exitCode, 0, reason: '${ls.stderr}');
    final List<String> files = (ls.stdout as String)
        .split('\n')
        .where((String l) => l.isNotEmpty)
        .where(
          (String l) =>
              RegExp(r'\.(dart|js|mjs|cjs|sh|ps1|py|ya?ml)$').hasMatch(l),
        )
        .toList();
    expect(files.length, greaterThan(500), reason: '扫描面失效成空壳');
    final List<String> offenders = <String>[];
    for (final String rel in files) {
      final File f = File(rel);
      if (!f.existsSync()) continue;
      final String repoRel = _repoRelative(rel);
      if (allowed.containsKey(repoRel)) continue;
      final String text = f.readAsStringSync();
      if (text.contains('.i18n.json') ||
          RegExp(r"""['"]lib['"],\s*['"]i18n['"]""").hasMatch(text)) {
        offenders.add(repoRel);
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          '这些文件直接读整体 i18n json：改用 tool/i18n_source.dart 的 '
          'appI18nTable / appI18nText / appI18nLocales（真相源是 '
          'fushi/i18n_src/），确属例外的加进 allowed 写明理由',
    );
    for (final String rel in allowed.keys) {
      expect(
        File('../$rel').existsSync(),
        isTrue,
        reason: 'allowed 里的 $rel 已不存在，删掉这条',
      );
    }
  });
}

/// `git ls-files` 在 fushi/ 下给出的路径（`test/x`、`../tool/x`）→ 仓库相对路径。
String _repoRelative(String rel) =>
    rel.startsWith('../') ? rel.substring(3) : 'fushi/$rel';
