import 'package:args/args.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_cli/src/commands/dictionary_commands.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

CtlCommandSpec _spec(String group, String command) => dictionaryCommandGroups
    .firstWhere((CtlCommandGroup g) => g.name == group)
    .find(command)!;

/// 按 CLI 主循环同样的方式解析参数并 build。
CtlRequestSpec _build(String group, String command, List<String> args) {
  final CtlCommandSpec spec = _spec(group, command);
  final ArgParser parser = ArgParser()
    ..addFlag('help', abbr: 'h', negatable: false);
  spec.configure?.call(parser);
  return spec.build(CtlCommandContext(parser.parse(args)));
}

void main() {
  test('命令组与命令名不重复', () {
    final List<String> groups = dictionaryCommandGroups
        .map((CtlCommandGroup g) => g.name)
        .toList();
    expect(groups, <String>['dict', 'anki']);
    for (final CtlCommandGroup g in dictionaryCommandGroups) {
      final List<String> names = g.commands
          .map((CtlCommandSpec s) => s.name)
          .toList();
      expect(names.toSet().length, names.length, reason: g.name);
      for (final CtlCommandSpec s in g.commands) {
        expect(s.render, isNotNull, reason: '${g.name} ${s.name} 缺 render');
      }
    }
  });

  group('dict', () {
    test('ls', () {
      final CtlRequestSpec plain = _build('dict', 'ls', <String>[]);
      expect(plain.method, 'GET');
      expect(plain.path, '/api/admin/dictionaries');
      expect(plain.query, isNull);
      final CtlRequestSpec typed = _build('dict', 'ls', <String>[
        '--type',
        'pitch',
      ]);
      expect(typed.query, <String, String>{'type': 'pitch'});
      expect(
        () => _build('dict', 'ls', <String>['--type', 'nope']),
        throwsA(isA<ArgParserException>()),
      );
    });

    test('enable / disable 名字编码进路径', () {
      final CtlRequestSpec enable = _build('dict', 'enable', <String>[
        'JMdict',
        '[2024-01-01]',
      ]);
      expect(enable.method, 'PUT');
      expect(
        enable.path,
        '/api/admin/dictionaries/${Uri.encodeComponent('JMdict [2024-01-01]')}',
      );
      expect(enable.body, <String, Object?>{'enabled': true});
      final CtlRequestSpec disable = _build('dict', 'disable', <String>['大辞林']);
      expect(
        disable.path,
        '/api/admin/dictionaries/${Uri.encodeComponent('大辞林')}',
      );
      expect(disable.body, <String, Object?>{'enabled': false});
      expect(
        () => _build('dict', 'enable', <String>[]),
        throwsA(isA<CtlUsageError>()),
      );
    });

    test('order：最后一个参数是位置', () {
      final CtlRequestSpec order = _build('dict', 'order', <String>[
        'My',
        'Dict',
        '2',
      ]);
      expect(order.method, 'PUT');
      expect(order.path, '/api/admin/dictionaries/My%20Dict');
      expect(order.body, <String, Object?>{'position': 2});
      expect(
        () => _build('dict', 'order', <String>['JMdict']),
        throwsA(isA<CtlUsageError>()),
      );
      expect(
        () => _build('dict', 'order', <String>['JMdict', '0']),
        throwsA(isA<CtlUsageError>()),
      );
      expect(
        () => _build('dict', 'order', <String>['JMdict', 'x']),
        throwsA(isA<CtlUsageError>()),
      );
    });

    test('BUG-3573：kanji-enable / kanji-disable / kanji-order 只动汉字部分', () {
      final CtlRequestSpec on = _build('dict', 'kanji-enable', <String>[
        '現代新国語辞典',
      ]);
      expect(on.method, 'PUT');
      expect(
        on.path,
        '/api/admin/dictionaries/${Uri.encodeComponent('現代新国語辞典')}',
      );
      expect(on.body, <String, Object?>{'kanjiEnabled': true});
      expect(
        _build('dict', 'kanji-disable', <String>['X']).body,
        <String, Object?>{'kanjiEnabled': false},
      );
      final CtlRequestSpec order = _build('dict', 'kanji-order', <String>[
        'My',
        'Dict',
        '1',
      ]);
      expect(order.path, '/api/admin/dictionaries/My%20Dict');
      expect(order.body, <String, Object?>{'kanjiPosition': 1});
      expect(
        () => _build('dict', 'kanji-order', <String>['X', '0']),
        throwsA(isA<CtlUsageError>()),
      );
      expect(
        () => _build('dict', 'kanji-enable', <String>[]),
        throwsA(isA<CtlUsageError>()),
      );
      // 单本回显：混合词典带上汉字部分的开关，普通词典不多一个字。
      final String Function(Object?) render = _spec(
        'dict',
        'kanji-enable',
      ).render!;
      expect(
        render(<String, Object?>{
          'displayName': 'M',
          'enabled': false,
          'type': 'term',
          'order': 0,
          'kanjiEnabled': true,
          'kanjiOrder': 0,
        }),
        allOf(contains('停用'), contains('汉字部分启用')),
      );
      expect(
        render(<String, Object?>{
          'displayName': 'J',
          'enabled': true,
          'type': 'term',
          'order': 0,
        }),
        isNot(contains('汉字部分')),
      );
    });

    test('rm 需要 --yes', () {
      expect(
        () => _build('dict', 'rm', <String>['JMdict']),
        throwsA(isA<CtlUsageError>()),
      );
      final CtlRequestSpec rm = _build('dict', 'rm', <String>[
        'JMdict',
        '--yes',
      ]);
      expect(rm.method, 'DELETE');
      expect(rm.path, '/api/admin/dictionaries/JMdict');
      expect(rm.query, <String, String>{'confirm': 'true'});
    });

    test('import 把路径转成绝对路径', () {
      final CtlRequestSpec import = _build('dict', 'import', <String>[
        'a.zip',
        'style.css',
      ]);
      expect(import.method, 'POST');
      expect(import.path, '/api/admin/dictionaries/import');
      final List<String> paths = (import.body!['paths'] as List<String>);
      expect(paths, hasLength(2));
      expect(paths.every(p.isAbsolute), isTrue);
      expect(p.basename(paths.first), 'a.zip');
      expect(
        () => _build('dict', 'import', <String>[]),
        throwsA(isA<CtlUsageError>()),
      );
    });

    test('update / job / cancel', () {
      final CtlRequestSpec all = _build('dict', 'update', <String>[]);
      expect(all.method, 'POST');
      expect(all.path, '/api/admin/dictionaries/update');
      expect(all.body, <String, Object?>{'names': <String>[]});
      final CtlRequestSpec some = _build('dict', 'update', <String>[
        'JMdict',
        '--wait',
      ]);
      expect(some.body, <String, Object?>{
        'names': <String>['JMdict'],
        'wait': true,
      });
      final CtlRequestSpec job = _build('dict', 'job', <String>[]);
      expect((job.method, job.path), ('GET', '/api/admin/dictionaries/job'));
      final CtlRequestSpec cancel = _build('dict', 'cancel', <String>[]);
      expect(
        (cancel.method, cancel.path),
        ('POST', '/api/admin/dictionaries/job/cancel'),
      );
    });

    test('search', () {
      final CtlRequestSpec search = _build('dict', 'search', <String>[
        '食べる',
        '--limit',
        '3',
        '--wildcards',
      ]);
      expect(search.method, 'GET');
      expect(search.path, '/api/admin/dictionaries/search');
      expect(search.query, <String, String>{
        'term': '食べる',
        'limit': '3',
        'wildcards': 'true',
      });
      // --lang：调用方查词语言随请求下发（中文会补查繁体变体）；缺省不发，按 app 当前语言。
      final CtlRequestSpec zh = _build('dict', 'search', <String>[
        '头发',
        '--lang',
        'zh-CN',
      ]);
      expect(zh.query, <String, String>{'term': '头发', 'language': 'zh-CN'});
      expect(
        () => _build('dict', 'search', <String>[]),
        throwsA(isA<CtlUsageError>()),
      );
      expect(
        () => _build('dict', 'search', <String>['x', '--limit', 'abc']),
        throwsA(isA<CtlUsageError>()),
      );
      expect(
        () => _build('dict', 'search', <String>['x', '--limit', '0']),
        throwsA(isA<CtlUsageError>()),
      );
    });

    test('search 渲染出词条 / 读音 / 释义前几行', () {
      final String text = _spec('dict', 'search').render!(<String, Object?>{
        'term': '食べる',
        'truncated': false,
        'entries': <Object?>[
          <String, Object?>{
            'word': '食べる',
            'reading': 'たべる',
            'dictionary': 'JMdict',
            'meaning': 'to eat\nto live on\nto earn\nfourth',
          },
        ],
      });
      expect(text, contains('食べる【たべる】'));
      expect(text, contains('JMdict'));
      expect(text, contains('to eat'));
      expect(text, isNot(contains('fourth')));
    });
  });

  group('dict 推荐词典 / 改名 / 语言', () {
    test('recommended', () {
      final CtlRequestSpec plain = _build('dict', 'recommended', <String>[]);
      expect(
        (plain.method, plain.path, plain.query),
        ('GET', '/api/admin/dictionaries/recommended', null),
      );
      expect(
        _build('dict', 'recommended', <String>[
          '--learning',
          'en',
          '--gloss',
          'zh',
        ]).query,
        <String, String>{'learning': 'en', 'gloss': 'zh'},
      );
    });

    test('install', () {
      expect(
        () => _build('dict', 'install', <String>[]),
        throwsA(isA<CtlUsageError>()),
      );
      final CtlRequestSpec install = _build('dict', 'install', <String>[
        'jmdict',
        'kanjidic',
        '--gloss',
        'en',
        '--wait',
      ]);
      expect(
        (install.method, install.path),
        ('POST', '/api/admin/dictionaries/install'),
      );
      expect(install.body, <String, Object?>{
        'names': <String>['jmdict', 'kanjidic'],
        'gloss': 'en',
        'wait': true,
      });
      expect(
        _build('dict', 'install', <String>['--defaults']).body,
        <String, Object?>{'names': <String>[], 'defaults': true},
      );
    });

    test('rename', () {
      expect(
        () => _build('dict', 'rename', <String>['JMdict']),
        throwsA(isA<CtlUsageError>()),
      );
      expect(
        () => _build('dict', 'rename', <String>[
          'JMdict',
          '--to',
          'x',
          '--reset',
        ]),
        throwsA(isA<CtlUsageError>()),
      );
      final CtlRequestSpec rename = _build('dict', 'rename', <String>[
        'JMdict',
        '--to',
        '日英辞典',
      ]);
      expect(rename.method, 'PUT');
      expect(rename.path, '/api/admin/dictionaries/JMdict');
      expect(rename.body, <String, Object?>{'displayName': '日英辞典'});
      expect(
        _build('dict', 'rename', <String>['JMdict', '--reset']).body,
        <String, Object?>{'resetDisplayName': true},
      );
    });

    test('lang', () {
      expect(
        () => _build('dict', 'lang', <String>['JMdict']),
        throwsA(isA<CtlUsageError>()),
      );
      final CtlRequestSpec lang = _build('dict', 'lang', <String>[
        'My Dict',
        'ja',
      ]);
      expect(lang.method, 'PUT');
      expect(lang.path, '/api/admin/dictionaries/My%20Dict');
      expect(lang.body, <String, Object?>{'language': 'ja'});
    });

    test('pack 系列命令', () {
      final CtlRequestSpec status = _build('dict', 'pack', <String>[]);
      expect(
        (status.method, status.path),
        ('GET', '/api/admin/dictionary-pack'),
      );
      final CtlRequestSpec dl = _build('dict', 'pack-download', <String>[
        '--wait',
      ]);
      expect(
        (dl.method, dl.path),
        ('POST', '/api/admin/dictionary-pack/download'),
      );
      expect(dl.body, <String, Object?>{'wait': true});
      expect(
        _build('dict', 'pack-cancel', <String>[]).path,
        '/api/admin/dictionary-pack/cancel',
      );
      // 导入：必须显式二选一 + --yes。
      for (final List<String> bad in <List<String>>[
        <String>['--yes'],
        <String>['--merge', '--replace', '--yes'],
        <String>['--merge'],
        <String>['--merge', '--import-settings', '--yes'],
      ]) {
        expect(
          () => _build('dict', 'pack-import', bad),
          throwsA(isA<CtlUsageError>()),
          reason: '$bad',
        );
      }
      final CtlRequestSpec merge = _build('dict', 'pack-import', <String>[
        '--merge',
        '--category',
        'dictionary,books',
        '--yes',
      ]);
      expect(merge.path, '/api/admin/dictionary-pack/import');
      expect(merge.body, <String, Object?>{
        'confirm': true,
        'mode': 'merge',
        'categories': <String>['dictionary', 'books'],
      });
      expect(
        _build('dict', 'pack-import', <String>[
          '--replace',
          '--import-settings',
          '--yes',
        ]).body,
        <String, Object?>{
          'confirm': true,
          'mode': 'replace',
          'importSettings': true,
        },
      );
      expect(
        () => _build('dict', 'pack-discard', <String>[]),
        throwsA(isA<CtlUsageError>()),
      );
      final CtlRequestSpec discard = _build('dict', 'pack-discard', <String>[
        '--yes',
      ]);
      expect(
        (discard.method, discard.path),
        ('DELETE', '/api/admin/dictionary-pack'),
      );
      expect(discard.query, <String, String>{'confirm': 'true'});
    });

    test('pack 渲染', () {
      final String Function(Object?) render = _spec('dict', 'pack').render!;
      final String text = render(<String, Object?>{
        'stage': 'paused',
        'progress': 0.34,
        'receivedBytes': 3 * 1024 * 1024 * 1024,
        'error': 'boom',
      });
      expect(text, allOf(contains('已暂停'), contains('34%'), contains('boom')));
      expect(
        render(<String, Object?>{'stage': 'downloaded', 'progress': 0}),
        contains('pack-import'),
      );
    });

    test('install / job 渲染', () {
      final String Function(Object?) render = _spec('dict', 'install').render!;
      final String text = render(<String, Object?>{
        'id': 'dict-0a1b2c3d-3',
        'finished': true,
        'results': <Object?>[
          <String, Object?>{'key': 'jmdict', 'status': 'installed'},
          <String, Object?>{
            'key': 'kanji',
            'status': 'failed',
            'stage': 'download',
            'error': 'boom',
          },
        ],
      });
      expect(text, allOf(contains('已安装'), contains('下载阶段'), contains('boom')));
      final String job = _spec('dict', 'job').render!(<String, Object?>{
        'busy': false,
        'last': <String, Object?>{
          'id': 'dict-0a1b2c3d-3',
          'kind': 'install',
          'finished': true,
          'results': <Object?>[
            <String, Object?>{'key': 'jmdict', 'status': 'cancelled'},
          ],
        },
      });
      expect(job, allOf(contains('安装'), contains('已取消')));
    });
  });

  group('anki', () {
    test('status 按生效值说明制卡去向（#4911）', () {
      final String Function(Object?) render = _spec('anki', 'status').render!;
      Map<String, Object?> data({required bool forwards, required bool on}) =>
          <String, Object?>{
            'backend': 'ankiConnect',
            'mineToServer': forwards,
            'mineToServerSwitch': on,
          };
      expect(render(data(forwards: true, on: true)), contains('（制卡转发到互联主机）'));
      expect(
        render(data(forwards: false, on: true)),
        allOf(contains('制卡留在本机'), isNot(contains('制卡转发到互联主机'))),
      );
      final String local = render(data(forwards: false, on: false));
      expect(local, isNot(contains('互联')));
      // 旧版 app 不带 mineToServerSwitch：照旧只看 mineToServer。
      expect(
        render(<String, Object?>{'backend': 'ankiConnect'}),
        isNot(contains('互联')),
      );
    });

    test('status / decks / models / sync', () {
      final CtlRequestSpec status = _build('anki', 'status', <String>[]);
      expect(
        (status.method, status.path, status.query),
        ('GET', '/api/admin/anki', null),
      );
      expect(
        _build('anki', 'status', <String>['--no-probe']).query,
        <String, String>{'probe': 'false'},
      );
      expect(_build('anki', 'decks', <String>[]).path, '/api/admin/anki/decks');
      expect(
        _build('anki', 'models', <String>[]).path,
        '/api/admin/anki/models',
      );
      final CtlRequestSpec sync = _build('anki', 'sync', <String>[]);
      expect((sync.method, sync.path), ('POST', '/api/admin/anki/sync'));
    });

    test('set', () {
      expect(
        () => _build('anki', 'set', <String>[]),
        throwsA(isA<CtlUsageError>()),
      );
      final CtlRequestSpec set = _build('anki', 'set', <String>[
        '--deck',
        'Mining',
      ]);
      expect(set.method, 'PUT');
      expect(set.path, '/api/admin/anki/settings');
      expect(set.body, <String, Object?>{'deck': 'Mining'});
    });

    test('mine', () {
      expect(
        () => _build('anki', 'mine', <String>[]),
        throwsA(isA<CtlUsageError>()),
      );
      final CtlRequestSpec mine = _build('anki', 'mine', <String>[
        '--word',
        '食べる',
        '--sentence',
        'ご飯を食べる。',
        '--reading',
        'たべる',
        '--source',
        'https://example.com',
        '--field',
        'notes=hi=there',
        '--allow-duplicate',
        '--no-lookup',
      ]);
      expect(mine.method, 'POST');
      expect(mine.path, '/api/admin/anki/mine');
      expect(mine.body, <String, Object?>{
        'word': '食べる',
        'reading': 'たべる',
        'sentence': 'ご飯を食べる。',
        'source': 'https://example.com',
        'fields': <String, String>{'notes': 'hi=there'},
        'allowDuplicate': true,
        'lookup': false,
      });
      expect(
        _build('anki', 'mine', <String>['-w', '猫']).body,
        <String, Object?>{'word': '猫'},
      );
      expect(
        _build('anki', 'mine', <String>['-w', '头发', '--lang', 'zh']).body,
        <String, Object?>{'word': '头发', 'language': 'zh'},
      );
      expect(
        () => _build('anki', 'mine', <String>['-w', '猫', '--field', 'bad']),
        throwsA(isA<CtlUsageError>()),
      );
    });

    test('duplicate', () {
      final CtlRequestSpec dup = _build('anki', 'duplicate', <String>[
        '猫',
        '--reading',
        'ねこ',
      ]);
      expect(dup.method, 'GET');
      expect(dup.path, '/api/admin/anki/duplicate');
      expect(dup.query, <String, String>{'expression': '猫', 'reading': 'ねこ'});
      expect(
        () => _build('anki', 'duplicate', <String>[]),
        throwsA(isA<CtlUsageError>()),
      );
    });

    test('pending / send / retry / discard', () {
      expect(
        _build('anki', 'pending', <String>['--status', 'failed']).query,
        <String, String>{'status': 'failed'},
      );
      expect(
        () => _build('anki', 'pending', <String>['--status', 'nope']),
        throwsA(isA<ArgParserException>()),
      );
      final CtlRequestSpec all = _build('anki', 'send', <String>[]);
      expect((all.method, all.path), ('POST', '/api/admin/anki/pending/send'));
      expect(all.body, <String, Object?>{});
      expect(_build('anki', 'send', <String>['ab12']).body, <String, Object?>{
        'id': 'ab12',
      });
      final CtlRequestSpec retry = _build('anki', 'retry', <String>['ab12']);
      expect(
        (retry.method, retry.path),
        ('POST', '/api/admin/anki/pending/ab12/retry'),
      );
      expect(
        () => _build('anki', 'retry', <String>[]),
        throwsA(isA<CtlUsageError>()),
      );
      expect(
        () => _build('anki', 'discard', <String>['ab12']),
        throwsA(isA<CtlUsageError>()),
      );
      expect(
        () => _build('anki', 'discard', <String>['--yes']),
        throwsA(isA<CtlUsageError>()),
      );
      final CtlRequestSpec one = _build('anki', 'discard', <String>[
        'ab12',
        '--yes',
      ]);
      expect(
        (one.method, one.path),
        ('DELETE', '/api/admin/anki/pending/ab12'),
      );
      expect(one.query, <String, String>{'confirm': 'true'});
      final CtlRequestSpec failed = _build('anki', 'discard', <String>[
        '--failed',
        '--yes',
      ]);
      expect(
        (failed.method, failed.path),
        ('POST', '/api/admin/anki/pending/discard-failed'),
      );
      expect(failed.body, <String, Object?>{'confirm': true});
    });

    test('pending 渲染', () {
      final String Function(Object?) render = _spec('anki', 'pending').render!;
      expect(render(<String, Object?>{'pending': <Object?>[]}), contains('空'));
      expect(
        render(<String, Object?>{
          'pending': <Object?>[
            <String, Object?>{
              'id': 'ab12',
              'status': 'failed',
              'attempts': 2,
              'expression': '猫',
              'reading': 'ねこ',
              'lastError': 'bad field',
            },
          ],
        }),
        allOf(contains('ab12'), contains('bad field')),
      );
      final String Function(Object?) send = _spec('anki', 'send').render!;
      expect(
        send(<String, Object?>{
          'delivered': 3,
          'failed': 1,
          'remaining': 0,
          'unreachable': false,
          'skipped': false,
          'awaitingConfirmation': false,
        }),
        allOf(contains('送达 3'), contains('失败 1')),
      );
      expect(
        send(<String, Object?>{
          'delivered': 0,
          'failed': 0,
          'remaining': 5,
          'unreachable': true,
        }),
        contains('不可达'),
      );
    });

    test('mine 渲染区分成功 / 重复', () {
      final String Function(Object?) render = _spec('anki', 'mine').render!;
      expect(
        render(<String, Object?>{
          'result': 'success',
          'expression': '猫',
          'noteId': 42,
          'glossaryFilled': true,
        }),
        contains('note 42'),
      );
      expect(
        render(<String, Object?>{'result': 'duplicate', 'expression': '猫'}),
        contains('已有'),
      );
    });
  });
}
