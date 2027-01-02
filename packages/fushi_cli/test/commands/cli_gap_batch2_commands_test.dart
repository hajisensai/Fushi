import 'package:args/args.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:test/test.dart';

/// 拍板台 PGpPujl99g 第二批补进 CLI 的命令（音乐以外）：game hook-codes*、
/// srs import-mined、leaderboard、config backdrop-image。
CtlRequestSpec _build(String group, String command, List<String> args) {
  final CtlCommandSpec spec = kCtlCommandGroups
      .singleWhere((CtlCommandGroup g) => g.name == group)
      .find(command)!;
  final ArgParser parser = ArgParser();
  spec.configureParser(parser);
  return spec.build(CtlCommandContext(parser.parse(args)));
}

Matcher _usageError() => throwsA(isA<CtlUsageError>());

void main() {
  test('game hook-codes：列出 / 导出（--overwrite）/ 导入', () {
    expect(
      _build('game', 'hook-codes', <String>[]).path,
      '/api/admin/game/hook-codes',
    );
    final CtlRequestSpec export = _build('game', 'hook-codes-export', <String>[
      'out.tsv',
      '--overwrite',
    ]);
    expect(export.path, '/api/admin/game/hook-codes/export');
    expect(export.body!['overwrite'], isTrue);
    expect('${export.body!['path']}', endsWith('out.tsv'));
    expect(
      _build('game', 'hook-codes-import', <String>['in.tsv']).path,
      '/api/admin/game/hook-codes/import',
    );
  });

  test('srs import-mined：不带 --yes 先预览，--yes 不带筛选保持既有请求体', () {
    final CtlRequestSpec preview = _build('srs', 'import-mined', <String>[]);
    expect(preview.path, '/api/admin/srs/import-mined');
    expect(preview.body, <String, Object?>{'dryRun': true});

    final CtlRequestSpec explicitDry = _build('srs', 'import-mined', <String>[
      '--dry-run',
    ]);
    expect(explicitDry.body, <String, Object?>{'dryRun': true});

    final CtlRequestSpec confirmed = _build('srs', 'import-mined', <String>[
      '--yes',
    ]);
    expect(confirmed.path, '/api/admin/srs/import-mined');
    expect(confirmed.body, <String, Object?>{'confirm': true});
  });

  test('srs import-mined：按语言 / 起止时间 / 来源筛选，并拦截冲突与非法参数', () {
    final CtlRequestSpec filteredPreview =
        _build('srs', 'import-mined', <String>[
          '--language',
          'ja-JP',
          '--language',
          'ko',
          '--since',
          '2026-09-01',
          '--until',
          '2026-09-05',
          '--source',
          'book',
          '--source',
          'video',
        ]);
    expect(filteredPreview.path, '/api/admin/srs/import-mined');
    expect(filteredPreview.body, <String, Object?>{
      'dryRun': true,
      'languages': <String>['ja', 'ko'],
      'since': '2026-09-01',
      'until': '2026-09-05',
      'sources': <String>['book', 'video'],
    });

    final CtlRequestSpec filteredConfirm = _build(
      'srs',
      'import-mined',
      <String>[
        '--language',
        'zh-Hans',
        '--since',
        '2026-09-01T12:00:00Z',
        '--yes',
      ],
    );
    expect(filteredConfirm.body, <String, Object?>{
      'confirm': true,
      'languages': <String>['zh-Hans'],
      'since': '2026-09-01T12:00:00Z',
    });

    expect(
      () => _build('srs', 'import-mined', <String>['--dry-run', '--yes']),
      _usageError(),
    );
    expect(
      () => _build('srs', 'import-mined', <String>['--since', 'not-a-date']),
      _usageError(),
    );
    expect(
      () => _build('srs', 'import-mined', <String>['--since', '2026-02-30']),
      _usageError(),
    );
    expect(
      () => _build('srs', 'import-mined', <String>[
        '--since',
        '2026-09-10',
        '--until',
        '2026-09-01',
      ]),
      _usageError(),
    );
    expect(
      () => _build('srs', 'import-mined', <String>['--language', 'und']),
      _usageError(),
    );
    expect(
      () => _build('srs', 'import-mined', <String>['--language', '']),
      _usageError(),
    );
    expect(
      () => _build('srs', 'import-mined', <String>['--since', '']),
      _usageError(),
    );

    final CtlCommandSpec spec = kCtlCommandGroups
        .singleWhere((CtlCommandGroup g) => g.name == 'srs')
        .find('import-mined')!;
    expect(
      spec.render!(const <String, Object?>{
        'dryRun': true,
        'wouldImport': 3,
        'imported': 0,
        'skipped': 1,
        'matched': 4,
        'total': 10,
        'excluded': 6,
      }),
      allOf(
        contains('预览'),
        contains('将导入 3 条'),
        contains('排除 6 条'),
        contains('--yes'),
      ),
    );
    expect(
      spec.render!(const <String, Object?>{
        'dryRun': false,
        'imported': 3,
        'skipped': 1,
        'matched': 4,
        'total': 10,
        'excluded': 6,
      }),
      '已导入 3 条，跳过 1 条（已导入过 / 词形为空），筛选排除 6 条',
    );
    expect(
      spec.render!(const <String, Object?>{
        'dryRun': false,
        'imported': 2,
        'skipped': 0,
        'matched': 2,
        'total': 2,
        'excluded': 0,
      }),
      '已导入 2 条，跳过 0 条（已导入过 / 词形为空）',
    );
  });

  test('leaderboard：status；recovery-import 从环境变量读恢复码、不收命令行明文', () {
    expect(
      _build('leaderboard', 'status', <String>[]).path,
      '/api/admin/leaderboard',
    );
    expect(
      () => _build('leaderboard', 'recovery-import', <String>[
        '--from-env',
        'FUSHI_TEST_SURELY_UNSET_VAR',
      ]),
      _usageError(),
    );
    expect(
      () => ArgParser()
        ..addOption('from-env')
        ..parse(<String>['--code', 'x']),
      throwsA(isA<ArgParserException>()),
    );
  });

  test('config backdrop-image：--portrait / --module', () {
    final CtlRequestSpec r = _build('config', 'backdrop-image', <String>[
      'bg.png',
      '--portrait',
      '--module',
      'music',
    ]);
    expect(r.path, '/api/admin/appearance/page-backdrop/image');
    expect(r.body!['portrait'], isTrue);
    expect(r.body!['module'], 'music');
    expect('${r.body!['path']}', endsWith('bg.png'));
    expect(r.body!.containsKey('page'), isFalse);
  });

  test('config backdrop-image：--page 只给模块里的某一页（拍板台 xxbbL0j15l）', () {
    final CtlRequestSpec r = _build('config', 'backdrop-image', <String>[
      'review.png',
      '--page',
      'srs_review',
    ]);
    expect(r.body!['page'], 'srs_review');
    expect(r.body!.containsKey('module'), isFalse);
  });
}
