import 'package:args/args.dart';
import 'package:fushi_cli/cli_output.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:test/test.dart';

CtlCommandSpec _spec(String command) =>
    srsCommandGroups.single.find(command) ??
    (throw StateError('srs 组没有 $command'));

CtlRequestSpec _build(String command, List<String> args) {
  final CtlCommandSpec spec = _spec(command);
  final ArgParser parser = ArgParser();
  spec.configureParser(parser);
  return spec.build(CtlCommandContext(parser.parse(args)));
}

String _render(String command, Object? data) => _spec(command).render!(data);

Matcher _usageError() => throwsA(isA<CtlUsageError>());

/// 命令经操作目录入口执行 [op]，会留撤销记录。
void _expectUndoableCall(
  CtlRequestSpec request,
  OpSpec op,
  Map<String, Object?> args,
) {
  expect((request.method, request.path), ('POST', kCtlOpsCallPath));
  expect(request.body, <String, Object?>{'id': op.id, 'args': args});
}

void main() {
  test('两端共用同一条 SRS 命令声明，服务端帮助覆盖双语且不引入桌面专属写入', () {
    final CtlCommandGroup app = srsCommandGroups.single;
    for (final CtlCommandSpec spec in serverSrsDataCommands) {
      expect(spec.summaryEn, isNotEmpty, reason: spec.name);
      if (spec.name == 'retained delete') {
        expect(
          spec.localizedRender,
          same(app.find('retained-delete')!.localizedRender),
        );
      } else {
        expect(spec, same(app.find(spec.name)), reason: spec.name);
      }
    }
    final Set<String> server = serverSrsDataCommands
        .map((CtlCommandSpec spec) => spec.name)
        .toSet();
    expect(server, isNot(contains('import-mined')));
    expect(server, isNot(contains('retained-delete')));
    expect(
      app.commands
          .map((CtlCommandSpec spec) => spec.name)
          .toSet()
          .difference(server),
      <String>{
        'retained-delete',
        'import-mined',
        'model-layout',
        'update-model-layout',
      },
    );
  });

  test('服务端英语渲染保留 RWKV 与损坏副本提示，不改变桌面中文', () {
    final String previous = outputLanguage;
    addTearDown(() {
      outputLanguage = previous;
    });
    outputLanguage = 'en';
    final Map<String, Object?> cards = <String, Object?>{
      'mode': 'cards',
      'total': 1,
      'items': <Object?>[
        <String, Object?>{'cardId': 'c1', 'byRecall': true, 'dueNow': true},
      ],
    };
    expect(_spec('notes').serverRender!(cards), contains('RWKV·due now'));
    expect(_render('notes', cards), contains('RWKV·此刻到期'));
    expect(
      _spec('retained').serverRender!(<String, Object?>{'copy': 'unreadable'}),
      contains('damaged'),
    );
    expect(
      _render('conflict-keep', <String, Object?>{'alreadyResolved': true}),
      contains('本次没有改动'),
    );
  });

  test('模板和样式指向同一组操作声明，修改经可撤销入口', () {
    expect(_spec('model-templates').op, same(SrsModelOps.templates));
    expect(
      _build('model-styling', <String>['Lapis']).path,
      SrsModelOps.styling.pattern,
    );
    final CtlRequestSpec request = _build('update-model-styling', <String>[
      '{"name":"Lapis","css":""}',
    ]);
    expect(request.path, kCtlOpsCallPath);
    expect(request.body!['id'], SrsModelOps.updateStyling.id);
    expect(
      () => _build('update-model-templates', <String>['[1]']),
      _usageError(),
    );
  });
  test('model-layout / update-model-layout：写走可撤销入口，试运行不留撤销记录', () {
    expect(_spec('model-layout').op, same(SrsModelOps.layout));
    expect(
      _build('model-layout', <String>['Lapis', '--template', 'Card 1']).query,
      <String, String>{'modelName': 'Lapis', 'template': 'Card 1'},
    );
    const String layout = '{"front":[{"kind":"field","field":"f"}]}';
    final CtlRequestSpec write = _build('update-model-layout', <String>[
      'Lapis',
      '--set-json',
      layout,
      '--revision',
      'r1',
      '--replace-code',
    ]);
    expect(write.path, kCtlOpsCallPath);
    expect(write.body, <String, Object?>{
      'id': SrsModelOps.updateLayout.id,
      'args': <String, Object?>{
        'modelName': 'Lapis',
        'revision': 'r1',
        'layout': <String, Object?>{
          'front': <Object?>[
            <String, Object?>{'kind': 'field', 'field': 'f'},
          ],
        },
        'replaceCode': true,
      },
    });
    final CtlRequestSpec dry = _build('update-model-layout', <String>[
      'Lapis',
      '--set-json',
      layout,
      '--revision',
      'r1',
      '--dry-run',
    ]);
    expect(dry.path, SrsModelOps.updateLayout.pattern);
    expect(dry.body!['dryRun'], isTrue);
    expect(
      () => _build('update-model-layout', <String>['Lapis']),
      _usageError(),
    );
    expect(
      () => _build('update-model-layout', <String>[
        'Lapis',
        '--set-json',
        layout,
      ]),
      _usageError(),
      reason: '没带 --revision',
    );
    expect(
      () =>
          _build('update-model-layout', <String>['Lapis', '--set-json', '[]']),
      _usageError(),
    );
  });
  test('lookup-exposures：天数可省，坏天数本地拦下', () {
    expect(_spec('lookup-exposures').op, same(SrsLookupOps.exposures));
    expect(_build('lookup-exposures', <String>['7']).query, <String, String>{
      'days': '7',
    });
    expect(() => _build('lookup-exposures', <String>['0']), _usageError());
  });
  test('deck-order / set-deck-order：同一组操作声明，写走可撤销入口，坏值与空改动本地拦下', () {
    expect(_spec('deck-order').op, same(SrsDeckOps.order));
    expect(_spec('set-deck-order').op, same(SrsDeckOps.updateOrder));
    expect(_build('deck-order', <String>['Core', '2k']).query, <String, String>{
      'deck': 'Core 2k',
    });
    final CtlRequestSpec write = _build('set-deck-order', <String>[
      'Core',
      '--new-order',
      'frequencyWaiting',
    ]);
    expect(write.path, kCtlOpsCallPath);
    expect(write.body, <String, Object?>{
      'id': SrsDeckOps.updateOrder.id,
      'args': <String, Object?>{'deck': 'Core', 'newOrder': 'frequencyWaiting'},
    });
    expect(() => _build('deck-order', <String>[]), _usageError());
    expect(() => _build('set-deck-order', <String>['Core']), _usageError());
    expect(
      () => _build('set-deck-order', <String>['Core', '--new-order', 'oldest']),
      throwsA(isA<FormatException>()),
    );
  });

  test('srs 组在总表里只注册一次，命令不重名、都有 summary 与 render', () {
    expect(
      kCtlCommandGroups.where((CtlCommandGroup g) => g.name == 'srs'),
      hasLength(1),
    );
    final Set<String> names = <String>{};
    for (final CtlCommandSpec s in srsCommandGroups.single.commands) {
      expect(names.add(s.name), isTrue, reason: s.name);
      expect(s.summary, isNotEmpty);
      expect(s.render, isNotNull, reason: s.name);
    }
  });

  test('trash：位置参数是条数与跳过几条；恢复走可撤销的操作目录，永久删除要 --yes', () {
    expect(_spec('trash').op, same(SrsTrashOps.list));
    expect(_build('trash', <String>['5', '10']).query, <String, String>{
      'limit': '5',
      'offset': '10',
    });
    expect(() => _build('trash', <String>['many']), _usageError());

    final CtlRequestSpec restore = _build('trash-restore', <String>[
      '--note',
      'a',
      '--note',
      'b',
    ]);
    expect(restore.path, kCtlOpsCallPath);
    expect(restore.body, <String, Object?>{
      'id': SrsTrashOps.restore.id,
      'args': <String, Object?>{
        'notes': <String>['a', 'b'],
      },
    });
    for (final List<String> args in <List<String>>[
      <String>[],
      <String>['--all', '--note', 'a'],
      <String>['a'],
    ]) {
      expect(() => _build('trash-restore', args), _usageError());
      expect(
        () => _build('trash-purge', <String>[...args, '--yes']),
        _usageError(),
      );
    }
    expect(() => _build('trash-purge', <String>['--all']), _usageError());
    final CtlRequestSpec purge = _build('trash-purge', <String>[
      '--all',
      '--yes',
    ]);
    expect(purge.path, SrsTrashOps.purge.pattern);
    expect(purge.body, <String, Object?>{'all': true, 'confirm': true});

    expect(
      _render('trash-restore', <String, Object?>{
        'restored': 2,
        'skipped': 0,
        'undoActionId': '7',
      }),
      contains('ai undo 7'),
    );
    expect(
      _render('trash-purge', <String, Object?>{
        'purged': 1,
        'skipped': 0,
        'keptLibraries': 2,
      }),
      contains('rebuild-discard'),
    );
  });

  test('pending-resolve 只接受明确的单一范围，走可撤销的操作目录', () {
    expect(_spec('pending-resolve').op, same(SrsPendingOps.resolve));
    final CtlRequestSpec all = _build('pending-resolve', <String>[
      'keep',
      '--all',
    ]);
    expect(all.path, kCtlOpsCallPath);
    expect(all.body, <String, Object?>{
      'id': SrsPendingOps.resolve.id,
      'args': <String, Object?>{'decision': 'keep', 'all': true},
    });
    expect(
      _build('pending-resolve', <String>[
        'delete',
        '--note',
        'a',
        '--note',
        'b',
      ]).body!['args'],
      <String, Object?>{
        'decision': 'delete',
        'notes': <String>['a', 'b'],
      },
    );
    for (final List<String> args in <List<String>>[
      <String>['delete'],
      <String>['keep', '--all', '--note', 'a'],
      <String>['bad', '--all'],
    ]) {
      expect(() => _build('pending-resolve', args), _usageError());
    }
    expect(
      _render('pending-resolve', <String, Object?>{
        'decision': 'delete',
        'resolved': 2,
        'undoActionId': '123',
      }),
      contains('ai undo 123'),
    );
  });

  test('decks / conflicts / stats：只读请求', () {
    expect(
      (_build('decks', <String>[]).method, _build('decks', <String>[]).path),
      ('GET', '/api/admin/srs/decks'),
    );
    expect(_build('conflicts', <String>[]).path, '/api/admin/srs/conflicts');
    final CtlRequestSpec stats = _build('stats', <String>['--deck', '日本語']);
    expect((stats.method, stats.path), ('GET', '/api/admin/srs/stats'));
    expect(stats.query, <String, String>{'deck': '日本語'});
    expect(_build('stats', <String>[]).query, isEmpty);
  });

  test('notes：位置参数拼成查询，--field / --deck / --cards / 分页', () {
    final CtlRequestSpec plain = _build('notes', <String>['tag:n5', 'is:due']);
    expect(plain.path, '/api/admin/srs/notes');
    expect(plain.query, <String, String>{
      'q': 'tag:n5 is:due',
      'mode': 'notes',
    });
    final CtlRequestSpec field = _build('notes', <String>[
      '魚',
      '--field',
      'Expression',
      '--deck',
      'JP::N5',
      '--cards',
      '--limit',
      '10',
      '--offset',
      '20',
    ]);
    expect(field.query, <String, String>{
      'q': '魚',
      'field': 'Expression',
      'deck': 'JP::N5',
      'mode': 'cards',
      'limit': '10',
      'offset': '20',
    });
    expect(
      () => _build('notes', <String>['--field', 'Expression']),
      _usageError(),
    );
    expect(() => _build('notes', <String>['--limit', '0']), _usageError());
    expect(() => _build('notes', <String>['--limit', 'x']), _usageError());
  });

  test('note：id 进路径（URL 编码）', () {
    expect(_build('note', <String>['a/b']).path, '/api/admin/srs/notes/a%2Fb');
    expect(() => _build('note', <String>[]), _usageError());
  });

  test('retained / retained-delete：删除必须 --yes，带 confirm；render 人类可读', () {
    final CtlRequestSpec state = _build('retained', <String>[]);
    expect((state.method, state.path), ('GET', '/api/admin/srs/retained'));
    expect(() => _build('retained-delete', <String>[]), _usageError());
    final CtlRequestSpec del = _build('retained-delete', <String>['--yes']);
    expect((del.method, del.path), ('POST', '/api/admin/srs/retained/delete'));
    expect(del.body, <String, Object?>{'confirm': true});
    expect(
      _render('retained', <String, Object?>{
        'copy': 'sealed',
        'bytes': 4096,
        'dueAtMs': null,
        'error': 'disk full',
      }),
      allOf(contains('4096'), contains('不会自动到期'), contains('disk full')),
    );
    expect(
      _render('retained', <String, Object?>{'copy': 'none'}),
      contains('没有旧版本保留副本'),
    );
    expect(
      _render('retained-delete', <String, Object?>{
        'deleted': true,
        'freedBytes': 4096,
      }),
      contains('4096'),
    );
    expect(
      _render('retained-delete', <String, Object?>{
        'deleted': false,
        'reason': 'check failed',
      }),
      contains('check failed'),
    );
  });

  test('conflict-delete / conflict-keep：keep 必须 --yes，带 confirm', () {
    expect(_spec('conflict-delete').op, same(SrsConflictOps.heldDelete));
    _expectUndoableCall(
      _build('conflict-delete', <String>['c1']),
      SrsConflictOps.heldDelete,
      <String, Object?>{'id': 'c1'},
    );
    expect(() => _build('conflict-keep', <String>['c1']), _usageError());
    final CtlRequestSpec keep = _build('conflict-keep', <String>[
      'c1',
      '--yes',
    ]);
    expect(keep.path, '/api/admin/srs/conflicts/held/c1/keep');
    expect(keep.body, <String, Object?>{'confirm': true});
  });

  test('conflict-resolve：三个位置参数 + --keep，kind 限值域', () {
    final CtlRequestSpec r = _build('conflict-resolve', <String>[
      'card',
      'c9',
      'flag',
      '--keep',
      'replaced',
    ]);
    _expectUndoableCall(r, SrsConflictOps.fieldResolve, <String, Object?>{
      'kind': 'card',
      'entity': 'c9',
      'key': 'flag',
      'keep': 'replaced',
    });
    expect(
      () => _build('conflict-resolve', <String>['card', 'c9', 'flag']),
      _usageError(),
    );
    expect(
      () => _build('conflict-resolve', <String>[
        'book',
        'c9',
        'flag',
        '--keep',
        'current',
      ]),
      _usageError(),
    );
    expect(
      () => _build('conflict-resolve', <String>[
        'card',
        'c9',
        'flag',
        '--keep',
        'both',
      ]),
      throwsA(isA<FormatException>()),
    );
  });

  test('merge / not-duplicate：参数个数校验', () {
    final CtlRequestSpec merge = _build('merge', <String>['k', 'a', 'b', 'k']);
    _expectUndoableCall(merge, SrsDuplicateOps.merge, <String, Object?>{
      'keep': 'k',
      'absorb': <String>['a', 'b'],
    });
    expect(() => _build('merge', <String>['k']), _usageError());
    expect(() => _build('merge', <String>['k', 'k']), _usageError());
    final CtlRequestSpec dismiss = _build('not-duplicate', <String>[
      'a',
      'b',
      'a',
    ]);
    _expectUndoableCall(dismiss, SrsDuplicateOps.dismiss, <String, Object?>{
      'notes': <String>['a', 'b'],
    });
    expect(() => _build('not-duplicate', <String>['a']), _usageError());
  });

  test('render：人类可读', () {
    expect(
      _render('decks', <String, Object?>{
        'decks': <Object?>[
          <String, Object?>{
            'id': 'd1',
            'name': 'JP',
            'new': 3,
            'learn': 1,
            'review': 7,
            'total': 20,
          },
        ],
      }),
      allOf(contains('JP'), contains('7'), isNot(contains('≈'))),
    );
    // RWKV 牌组的到期数是估计，被每日上限截断时附上符合的张数。
    expect(
      _render('decks', <String, Object?>{
        'decks': <Object?>[
          <String, Object?>{
            'id': 'd1',
            'name': 'JP',
            'new': 3,
            'learn': 1,
            'review': 400,
            'reviewEligible': 1130,
            'reviewByRwkv': true,
            'total': 2000,
          },
        ],
      }),
      allOf(contains('≈400'), contains('1130')),
    );
    expect(
      _render('stats', <String, Object?>{
        'today': <String, Object?>{
          'reviews': 5,
          'correctRate': 0.8,
          'again': 1,
          'hard': 0,
          'good': 3,
          'easy': 1,
        },
        'due': <String, Object?>{
          'today': 4,
          'tomorrow': 2,
          'overdue': 1,
          'next7Days': 9,
        },
        'cards': <String, Object?>{'new': 10, 'total': 30},
        'retention30d': <String, Object?>{'rate': 0.9, 'reviews': 40},
        'desiredRetention': 0.9,
        'streak': <String, Object?>{'current': 3, 'longest': 8},
      }),
      allOf(contains('复习 5 次'), contains('80.0%'), contains('今天 4')),
    );
    expect(
      _render('conflicts', <String, Object?>{
        'held': <Object?>[],
        'fields': <Object?>[],
        'pendingNotes': <Object?>[],
        'duplicates': <Object?>[],
      }),
      '没有冲突',
    );
    final String conflicts = _render('conflicts', <String, Object?>{
      'held': <Object?>[
        <String, Object?>{
          'id': 'c1',
          'label': '魚',
          'kind': 'delete_edit',
          'others': 1,
        },
      ],
      'duplicates': <Object?>[
        <String, Object?>{
          'notes': <Object?>[
            <String, Object?>{'id': 'n1', 'label': '雪', 'reviews': 2},
            <String, Object?>{'id': 'n2', 'label': '雪', 'reviews': 0},
          ],
        },
      ],
    });
    expect(conflicts, allOf(contains('c1'), contains('n1'), contains('n2')));
    expect(
      _render('merge', <String, Object?>{
        'keep': 'n1',
        'absorbed': <String>['n2'],
        'linkedCards': 1,
        'unmatchedCards': 0,
        'undoActionId': 7,
      }),
      allOf(contains('n2 并进 n1'), contains('ai undo 7')),
    );
    expect(
      _render('notes', <String, Object?>{
        'mode': 'notes',
        'total': 1,
        'items': <Object?>[
          <String, Object?>{'noteId': 'n1', 'sortField': '魚', 'cards': 2},
        ],
      }),
      allOf(contains('共 1 条'), contains('魚')),
    );
  });

  // 按 RWKV 回忆率排队的复习卡没有到期天数：表格写明此刻会不会出，不留空（空 = 被读成今天到期）。
  test('render：RWKV 回忆率排队的卡在到期列写明，按到期日的照写天数', () {
    final String cards = _render('notes', <String, Object?>{
      'mode': 'cards',
      'total': 3,
      'items': <Object?>[
        <String, Object?>{'cardId': 'c1', 'sortField': '猫', 'dueInDays': 4},
        <String, Object?>{
          'cardId': 'c2',
          'sortField': '犬',
          'dueInDays': null,
          'byRecall': true,
          'dueNow': true,
        },
        <String, Object?>{
          'cardId': 'c3',
          'sortField': '鳥',
          'dueInDays': null,
          'byRecall': true,
          'dueNow': false,
        },
      ],
    });
    final List<String> lines = cards.split('\n');
    expect(lines.firstWhere((String l) => l.contains('猫')), contains('4'));
    expect(
      lines.firstWhere((String l) => l.contains('犬')),
      contains('RWKV·此刻到期'),
    );
    expect(
      lines.firstWhere((String l) => l.contains('鳥')),
      contains('RWKV·回忆率仍高'),
    );

    final String note = _render('note', <String, Object?>{
      'id': 'n1',
      'noteType': 'Basic',
      'fields': <String, Object?>{'Front': '猫'},
      'cards': <Object?>[
        <String, Object?>{
          'id': 'c1',
          'queue': 'review',
          'byRecall': true,
          'dueNow': false,
        },
        <String, Object?>{'id': 'c2', 'queue': 'review', 'dueDay': 20800},
        // 老宿主不给 dueNow：只标 RWKV，不猜。
        <String, Object?>{'id': 'c3', 'queue': 'review', 'byRecall': true},
      ],
    });
    final List<String> rows = note.split('\n');
    expect(
      rows.firstWhere((String l) => l.startsWith('c1')),
      contains('RWKV·回忆率仍高'),
    );
    expect(
      rows.firstWhere((String l) => l.startsWith('c2')),
      isNot(contains('RWKV')),
    );
    final String c3 = rows.firstWhere((String l) => l.startsWith('c3'));
    expect(c3, contains('RWKV'));
    expect(c3, isNot(contains('RWKV·')));
  });

  test(
    'card-type / set-field / find-replace：目标必给；预演直打路由，真改经 /ops/call（留撤销记录）',
    () {
      final CtlRequestSpec type = _build('card-type', <String>[
        'word-and-sentence',
        '--q',
        '-IsWordAndSentenceCard:_*',
        '--dry-run',
      ]);
      expect(
        (type.method, type.path),
        ('POST', '/api/admin/srs/notes/batch/card-type'),
      );
      expect(type.body, <String, Object?>{
        'type': 'word-and-sentence',
        'q': '-IsWordAndSentenceCard:_*',
        'dryRun': true,
      });
      expect(() => _build('card-type', <String>['word']), _usageError());
      expect(
        () => _build('card-type', <String>['nope', '--note', 'n1']),
        _usageError(),
      );

      final CtlRequestSpec set = _build('set-field', <String>[
        'Hint',
        '--value',
        ' a b ',
        '--note',
        'n1',
        '--note',
        'n2',
      ]);
      expect((set.method, set.path), ('POST', kCtlOpsCallPath));
      expect(set.body, <String, Object?>{
        'id': 'srs.notes.set-field',
        'args': <String, Object?>{
          'targetField': 'Hint',
          'value': ' a b ',
          'notes': <String>['n1', 'n2'],
        },
      });
      expect(
        (_build('set-field', <String>['Hint', '--deck', 'JP']).body!['args']!
            as Map<String, Object?>)['value'],
        '',
      );
      final CtlRequestSpec realType = _build('card-type', <String>[
        'sentence',
        '--note',
        'n1',
      ]);
      expect(realType.path, kCtlOpsCallPath);
      expect(realType.body, <String, Object?>{
        'id': 'srs.notes.card-type',
        'args': <String, Object?>{
          'type': 'sentence',
          'notes': <String>['n1'],
        },
      });
      expect(
        () => _build('set-field', <String>['Hint', '--field', 'Term']),
        _usageError(),
      );

      final CtlRequestSpec fr = _build('find-replace', <String>[
        r'(\w+)',
        r'<b>$1</b>',
        '--note',
        'n1',
        '--in-field',
        'Sentence',
        '--regex',
        '--ignore-case',
      ]);
      expect(fr.path, kCtlOpsCallPath);
      expect(fr.body, <String, Object?>{
        'id': 'srs.notes.find-replace',
        'args': <String, Object?>{
          'find': r'(\w+)',
          'replace': r'<b>$1</b>',
          'targetField': 'Sentence',
          'regex': true,
          'caseSensitive': false,
          'notes': <String>['n1'],
        },
      });
      expect(
        () => _build('find-replace', <String>['a', '--note', 'n1']),
        _usageError(),
      );
      expect(
        (_build('find-replace', <String>[
              'a',
              '',
              '--note',
              'n1',
            ]).body!['args']!
            as Map<String, Object?>)['replace'],
        '',
      );
    },
  );

  test('批量改笔记 render：预演 / 已改 + 跳过 + 样例', () {
    final String text = _render('card-type', <String, Object?>{
      'dryRun': true,
      'notes': 2,
      'fieldChanges': 3,
      'skipped': 1,
      'unchanged': 0,
      'sample': <Object?>[
        <String, Object?>{
          'note': 'n1',
          'field': 'IsWordAndSentenceCard',
          'before': '',
          'after': 'x',
        },
      ],
    });
    expect(text, contains('预演：将修改 2 条笔记'));
    expect(text, contains('1 条笔记的类型没有所需字段'));
    expect(text, contains('n1  IsWordAndSentenceCard: "" → "x"'));
    expect(text, isNot(contains('撤销')));

    final String applied = _render('card-type', <String, Object?>{
      'dryRun': false,
      'notes': 2,
      'fieldChanges': 2,
      'conflicts': 1,
      'skipped': 0,
      'unchanged': 0,
      kCtlOpsUndoActionIdKey: 42,
    });
    expect(applied, contains('已修改 2 条笔记'));
    expect(applied, contains('撤销：fushi_cli ai undo 42'));
    expect(applied, contains('1 条笔记在此期间被别处改过'));
    // 没有撤销记录（直接打路由）就不声称能撤销。
    expect(
      _render('card-type', <String, Object?>{
        'dryRun': false,
        'notes': 1,
        'fieldChanges': 1,
      }),
      isNot(contains('撤销')),
    );
  });
}
