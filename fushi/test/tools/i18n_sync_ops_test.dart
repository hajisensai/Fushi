import 'dart:io';

import 'package:test/test.dart';

import '../../tool/i18n_replay_legacy.dart';
import '../../tool/i18n_source.dart';
import '../../tool/i18n_sync.dart';

/// `fushi/tool/i18n_sync.dart` 的命令行契约测试。
///
/// 真 bug（2026-08-19）：`--remove a --remove b --remove c` 只删掉了 `a`，`b` / `c`
/// 被**静默丢弃**——没有报错、没有非零退出码，`Changed 17 files.` 照常打印，
/// 于是「删了 5 个 key」的调用实际只删了 1 个，剩下 4 个留在 17 份 json 里，
/// 直到有人再 grep 才发现。
///
/// 根因不是「一次只能传一个」这种使用限制，而是解析方式本身允许写错：
/// 旧实现 `args.indexOf('--remove')` 只认第一个 flag，再用
/// `args.sublist(idx + 1).where((a) => !a.startsWith('--'))` 把**后面所有**非 flag
/// token 收成一个列表，最后只取 `rest[0]`——多出来的 operand 没有任何归宿，只能被吞。
///
/// 修法是换数据结构：命令行 = 有序 op 列表，逐 token 消费，任何没被 flag 消费的
/// token 都是 usage error。下面的用例锁的就是这两条：**重复 flag 全部生效** +
/// **多余 / 缺失 / 错位的 operand 一律报错而非静默吞掉**。
void main() {
  Map<String, dynamic> table() => <String, dynamic>{
    'alpha': 'A',
    'beta': 'B',
    'gamma': 'C',
  };

  I18nApplyResult run(
    List<String> args,
    Map<String, dynamic> json, {
    bool isZhCn = false,
  }) {
    final I18nCommand command = parseI18nCommand(args);
    return applyI18nOps(
      json: json,
      ops: command.ops,
      locale: isZhCn ? 'zh-CN' : 'test',
    );
  }

  group('重复 flag 全部生效（本次真 bug 的回归）', () {
    test('多个 --remove 全部删除，不再只认第一个', () {
      final I18nCommand command = parseI18nCommand(<String>[
        '--remove',
        'alpha',
        '--remove',
        'beta',
        '--remove',
        'gamma',
      ]);
      expect(
        command.ops,
        hasLength(3),
        reason: '三个 --remove 必须解析成三个 op，多出来的不得被丢弃',
      );

      final I18nApplyResult result = run(<String>[
        '--remove',
        'alpha',
        '--remove',
        'beta',
        '--remove',
        'gamma',
      ], table());
      expect(result.json, isEmpty, reason: '三个 key 必须都被删掉');
      expect(result.hitsPerOp, <int>[1, 1, 1]);
    });

    test('多个 --add 全部写入，且 zh-CN 取中文值', () {
      final I18nApplyResult en = run(<String>[
        '--add',
        'one',
        'One',
        '一',
        '--add',
        'two',
        'Two',
        '二',
      ], <String, dynamic>{});
      expect(en.json, <String, dynamic>{'one': 'One', 'two': 'Two'});

      final I18nApplyResult zh = run(
        <String>['--add', 'one', 'One', '一', '--add', 'two', 'Two', '二'],
        <String, dynamic>{},
        isZhCn: true,
      );
      expect(zh.json, <String, dynamic>{'one': '一', 'two': '二'});

      final I18nCommand addCmd = parseI18nCommand(<String>[
        '--add',
        'one',
        'One',
        '一',
      ]);
      final I18nApplyResult zhHk = applyI18nOps(
        json: <String, dynamic>{},
        ops: addCmd.ops,
        locale: 'zh-HK',
      );
      expect(zhHk.json, <String, dynamic>{
        'one': '一',
      }, reason: 'zh-HK 新增 key 应与 missingKeyFillValue 一致回落中文，不再灌入英文');
      final I18nApplyResult ja = applyI18nOps(
        json: <String, dynamic>{},
        ops: addCmd.ops,
        locale: 'ja',
      );
      expect(ja.json, <String, dynamic>{'one': 'One'});
    });

    test('不同 flag 混用按给出的顺序执行', () {
      final I18nApplyResult result = run(
        <String>[
          '--remove',
          'beta',
          '--rename',
          'alpha',
          'zeta',
          '--add',
          'delta',
          'D',
          'D中',
          '--sort',
        ],
        // 起点故意不排序（omega 在首位）：--add / --rename 现在都按字典序就位，
        // 起点有序时末尾 --sort 无事可做、测不到它确实执行了。
        <String, dynamic>{
          ...<String, dynamic>{'omega': 'O'},
          ...table(),
        },
      );
      expect(result.json.keys.toList(), <String>[
        'delta',
        'gamma',
        'omega',
        'zeta',
      ], reason: '删/改名/新增都要落地，且末尾 --sort 对最终结果排序');
      expect(result.hitsPerOp, <int>[1, 1, 1, 1]);
    });

    test('顺序敏感：先改名到 b 再删 b，最终 b 不存在', () {
      final I18nApplyResult result = run(<String>[
        '--rename',
        'alpha',
        'beta2',
        '--remove',
        'beta2',
      ], table());
      expect(result.json.containsKey('beta2'), isFalse);
      expect(result.json.containsKey('alpha'), isFalse);
    });
  });

  group('没有任何参数可以被静默忽略', () {
    test('rejects values Git Bash rewrote into its install path', () {
      expect(
        () => parseI18nCommand(<String>[
          '--add',
          'a_key',
          r'C:/Program Files/Git/ $total chars',
          r'C:/Program Files/Git/ $total 字',
        ]),
        throwsA(isA<I18nUsageError>()),
      );
      expect(
        parseI18nCommand(<String>[
          '--add',
          'a_key',
          r'/ $n chars',
          r'/ $n 字',
        ]).ops,
        hasLength(1),
      );
    });

    test('未知参数报 usage error', () {
      expect(
        () => parseI18nCommand(<String>['--remove', 'alpha', 'stray']),
        throwsA(isA<I18nUsageError>()),
        reason: '多出来的裸 operand 旧实现会吞掉，现在必须报错',
      );
      expect(
        () => parseI18nCommand(<String>['--nope']),
        throwsA(isA<I18nUsageError>()),
      );
    });

    test('缺 operand 报 usage error', () {
      expect(
        () => parseI18nCommand(<String>['--remove']),
        throwsA(isA<I18nUsageError>()),
      );
      expect(
        () => parseI18nCommand(<String>['--add', 'k', 'en']),
        throwsA(isA<I18nUsageError>()),
      );
      expect(
        () => parseI18nCommand(<String>['--rename', 'old']),
        throwsA(isA<I18nUsageError>()),
      );
    });

    test('operand 位置上出现 flag 报错，不会被当成 key 吃掉', () {
      expect(
        () => parseI18nCommand(<String>['--remove', '--dry-run']),
        throwsA(isA<I18nUsageError>()),
        reason: '把 --dry-run 当 key 删掉是最坏的静默失败',
      );
      expect(
        () => parseI18nCommand(<String>['--add', 'k', '--sort', 'zh']),
        throwsA(isA<I18nUsageError>()),
      );
    });

    test('--rename 到同名报错', () {
      expect(
        () => parseI18nCommand(<String>['--rename', 'alpha', 'alpha']),
        throwsA(isA<I18nUsageError>()),
      );
    });
  });

  group('单 op 行为与历史一致（向后兼容）', () {
    test('--dry-run 只是标志位，可出现在任意位置', () {
      expect(
        parseI18nCommand(<String>['--dry-run', '--remove', 'a']).dryRun,
        isTrue,
      );
      expect(
        parseI18nCommand(<String>['--remove', 'a', '--dry-run']).dryRun,
        isTrue,
      );
      expect(parseI18nCommand(<String>['--remove', 'a']).dryRun, isFalse);
    });

    test('无参数 = 无 op（走补全缺失 key 模式）', () {
      expect(parseI18nCommand(<String>[]).ops, isEmpty);
      expect(parseI18nCommand(<String>['--dry-run']).ops, isEmpty);
    });

    test('--add 已存在的 key 跳过，不覆盖既有翻译', () {
      final I18nApplyResult result = run(<String>[
        '--add',
        'alpha',
        'NEW',
        'NEW中',
      ], table());
      expect(result.json['alpha'], 'A');
      expect(result.hitsPerOp, <int>[0]);
      expect(result.changed, isFalse);
    });

    test('--remove 不存在的 key 不改动该文件', () {
      final I18nApplyResult result = run(<String>['--remove', 'nope'], table());
      expect(result.json, table());
      expect(result.hitsPerOp, <int>[0]);
    });

    test('--rename 目标已存在 → 抛 I18nOpError（整轮中止，不写半份）', () {
      expect(
        () => run(<String>['--rename', 'alpha', 'beta'], table()),
        throwsA(isA<I18nOpError>()),
      );
    });

    test('--rename 保留原值与键序', () {
      final I18nApplyResult result = run(<String>[
        '--rename',
        'beta',
        'beta_renamed',
      ], table());
      expect(result.json.keys.toList(), <String>[
        'alpha',
        'beta_renamed',
        'gamma',
      ], reason: '改名必须就地换键，不得把键挪到末尾');
      expect(result.json['beta_renamed'], 'B');
    });

    // PR #2980 审查：改错的源文案曾只能 --remove + --add，16 种语言的译文一并退成英文。
    // --set 只改指定语言那一份，键位不动，其余语言逐字不变。
    test('--set 只改 locale 对上的那份文件、原位改值，其余文件不动', () {
      final I18nApplyResult hit = run(<String>[
        '--set',
        'beta',
        'test',
        'B2',
      ], table());
      expect(hit.json.keys.toList(), <String>['alpha', 'beta', 'gamma']);
      expect(hit.json['beta'], 'B2');
      expect(hit.changed, isTrue);

      final I18nCommand command = parseI18nCommand(<String>[
        '--set',
        'beta',
        'ja',
        'B2',
      ]);
      final I18nApplyResult miss = applyI18nOps(
        json: table(),
        ops: command.ops,
        locale: 'test',
      );
      expect(miss.changed, isFalse, reason: 'locale 不符的文件一字不改');
      expect(miss.json, table());
    });

    // 批量导入译文（2026-11-28，15 种语言补译约 13 万条）：逐条 --set 撑爆命令行，
    // 绕开工具手写 json 又违反 i18n 纪律。--set-file 把 {key: value} 展开成同序的
    // --set，语义（只改该 locale、原位改值、未知 key 整轮中止）与单条 --set 完全一致。
    test('--set-file 展开成同序 --set，只改该 locale、键序不动', () {
      final List<SetValueOp> ops = setValueOpsFromJson(
        locale: 'test',
        source: '{"gamma": "C2", "alpha": "A2"}',
        origin: 'f.json',
      );
      expect(ops.map((SetValueOp o) => o.key).toList(), <String>[
        'gamma',
        'alpha',
      ]);
      final I18nApplyResult hit = applyI18nOps(
        json: table(),
        ops: ops,
        locale: 'test',
      );
      expect(hit.json, <String, dynamic>{
        'alpha': 'A2',
        'beta': 'B',
        'gamma': 'C2',
      });
      expect(hit.json.keys.toList(), <String>['alpha', 'beta', 'gamma']);

      final I18nApplyResult miss = applyI18nOps(
        json: table(),
        ops: ops,
        locale: 'ja',
      );
      expect(miss.changed, isFalse);
    });

    test('--set-file 里有不存在的 key → 抛 I18nOpError（整轮不写）', () {
      expect(
        () => applyI18nOps(
          json: table(),
          ops: setValueOpsFromJson(
            locale: 'test',
            source: '{"alpha": "A2", "nope": "X"}',
            origin: 'f.json',
          ),
          locale: 'test',
        ),
        throwsA(isA<I18nOpError>()),
      );
    });

    test('--set-file 载荷不合法（非 JSON / 非对象 / 非字符串值 / 文件不存在）→ usage error', () {
      for (final String bad in <String>['{', '["a"]', '{"alpha": 1}']) {
        expect(
          () => setValueOpsFromJson(locale: 'test', source: bad, origin: 'f'),
          throwsA(isA<I18nUsageError>()),
          reason: bad,
        );
      }
      expect(
        () => parseI18nCommand(<String>[
          '--set-file',
          'ja',
          'definitely/missing/file.json',
        ]),
        throwsA(isA<I18nUsageError>()),
      );
      expect(
        () => parseI18nCommand(<String>['--set-file', 'ja']),
        throwsA(isA<I18nUsageError>()),
      );
    });

    test('--set 不存在的 key → 抛 I18nOpError（不偷偷新增）', () {
      expect(
        () => run(<String>['--set', 'nope', 'test', 'X'], table()),
        throwsA(isA<I18nOpError>()),
      );
    });

    test('--rename 到字典序别处的名字 → 挪到新名字的有序位置（不破坏全排序）', () {
      final I18nApplyResult result = run(<String>[
        '--rename',
        'alpha',
        'zeta',
      ], table());
      expect(result.json.keys.toList(), <String>[
        'beta',
        'gamma',
        'zeta',
      ], reason: '源文件只按有序存（i18n_source_layout_guard_test），结果必须有序');
      expect(result.json['zeta'], 'A');
    });

    test('--sort 幂等：已排序的表不算改动', () {
      final I18nApplyResult sorted = run(
        <String>['--sort'],
        <String, dynamic>{'a': '1', 'b': '2'},
      );
      expect(sorted.changed, isFalse);

      final I18nApplyResult unsorted = run(
        <String>['--sort'],
        <String, dynamic>{'b': '2', 'a': '1'},
      );
      expect(unsorted.json.keys.toList(), <String>['a', 'b']);
      expect(unsorted.changed, isTrue);
    });

    test('applyI18nOps 不修改传入的 map（预演阶段必须无副作用）', () {
      final Map<String, dynamic> original = table();
      run(<String>['--remove', 'alpha', '--add', 'new', 'N', 'N中'], original);
      expect(original, table(), reason: '入参被就地改掉会让「全读完再写」的原子性失效');
    });
  });

  /// 结果表一律按 key 有序：源文件只按有序存，新 key 落在它字典序的位置上。
  group('--add 的结果按字典序就位', () {
    test('插在比它小的最大 key 之后，而不是末尾', () {
      final I18nApplyResult result = run(<String>[
        '--add',
        'beta_x',
        'X',
        'X中',
      ], table());
      expect(result.json.keys.toList(), <String>[
        'alpha',
        'beta',
        'beta_x',
        'gamma',
      ]);
    });

    test('没有更小的 key 时插到最前', () {
      final I18nApplyResult result = run(<String>[
        '--add',
        'aaa',
        'X',
        'X中',
      ], table());
      expect(result.json.keys.first, 'aaa');
    });
  });

  group('mergeI18nThreeWay：按 key 三方合并（i18n_replay_legacy 的核心）', () {
    Map<String, dynamic> base() => <String, dynamic>{'a': '1', 'b': '2'};

    test('两边各加相邻 key → 都保留且结果有序，无冲突', () {
      final I18nMergeResult r = mergeI18nThreeWay(
        base: base(),
        ours: <String, dynamic>{...base(), 'a_x': 'X'},
        theirs: <String, dynamic>{...base(), 'a_y': 'Y'},
      );
      expect(r.json.keys.toList(), <String>['a', 'a_x', 'a_y', 'b']);
      expect(r.conflicts, isEmpty);
    });

    test('一边删、另一边没动 → 删除生效', () {
      final I18nMergeResult r = mergeI18nThreeWay(
        base: base(),
        ours: base(),
        theirs: <String, dynamic>{'b': '2'},
      );
      expect(r.json, <String, dynamic>{'b': '2'});
      expect(r.conflicts, isEmpty);
    });

    test('一边改译文、另一边没动 → 取改动方', () {
      final I18nMergeResult r = mergeI18nThreeWay(
        base: base(),
        ours: base(),
        theirs: <String, dynamic>{'a': '1!', 'b': '2'},
      );
      expect(r.json['a'], '1!');
    });

    test('两边做了同样的改动 → 不算冲突', () {
      final I18nMergeResult r = mergeI18nThreeWay(
        base: base(),
        ours: <String, dynamic>{...base(), 'c': 'C'},
        theirs: <String, dynamic>{...base(), 'c': 'C'},
      );
      expect(r.conflicts, isEmpty);
      expect(r.json['c'], 'C');
    });

    test('两边把同一 key 改成不同值 / 一改一删 → 报冲突并保留 ours', () {
      final I18nMergeResult edit = mergeI18nThreeWay(
        base: base(),
        ours: <String, dynamic>{'a': 'ours', 'b': '2'},
        theirs: <String, dynamic>{'a': 'theirs', 'b': '2'},
      );
      expect(edit.conflicts, <String>['a']);
      expect(edit.json['a'], 'ours');

      final I18nMergeResult editDelete = mergeI18nThreeWay(
        base: base(),
        ours: <String, dynamic>{'b': '2'},
        theirs: <String, dynamic>{'a': 'theirs', 'b': '2'},
      );
      expect(editDelete.conflicts, <String>['a']);
      expect(editDelete.json.containsKey('a'), isFalse);
    });
  });

  group('I18nSource：按域拆分的源文件读写', () {
    late Directory app;
    late I18nSource source;

    setUp(() {
      app = Directory.systemTemp.createTempSync('i18n_source_test_');
      source = I18nSource(app.path);
      for (final String d in <String>['video', 'video_player', '_misc']) {
        Directory('${app.path}/i18n_src/$d').createSync(recursive: true);
      }
    });
    tearDown(() => app.deleteSync(recursive: true));

    test('key 归最长的域名前缀，没有域认领的进 _misc', () {
      final List<String> domains = <String>['video', 'video_player', 'ai'];
      expect(i18nDomainOfKey('video_title', domains), 'video');
      expect(i18nDomainOfKey('video_player_seek', domains), 'video_player');
      expect(i18nDomainOfKey('video', domains), 'video');
      expect(i18nDomainOfKey('videos_tab', domains), kI18nMiscDomain);
      expect(i18nDomainOfKey('aim_help', domains), kI18nMiscDomain);
      expect(i18nDomainOfKey('ai_chat', domains), 'ai');
    });

    test('writeAll 按域分文件、每份有序，readLocale 合回整表', () {
      final I18nWriteResult r = source.writeAll(<String, Map<String, dynamic>>{
        'en': <String, dynamic>{
          'video_title': 'Title',
          'other_key': 'Other',
          'video_player_seek': 'Seek',
          'video_a': 'A',
        },
      });
      expect(r.written, <String>[
        'i18n_src/_misc/en.json',
        'i18n_src/video/en.json',
        'i18n_src/video_player/en.json',
      ]);
      expect(
        File('${app.path}/i18n_src/video/en.json').readAsStringSync(),
        encodeI18nJson(<String, dynamic>{
          'video_a': 'A',
          'video_title': 'Title',
        }),
      );
      expect(source.readLocale('en').keys.toList(), <String>[
        'other_key',
        'video_a',
        'video_player_seek',
        'video_title',
      ]);
      expect(source.locales(), <String>['en']);

      final I18nWriteResult again = source.writeAll(
        <String, Map<String, dynamic>>{'en': source.readLocale('en')},
      );
      expect(again.changed, isFalse, reason: '内容不变就一个文件都不写');
    });

    test('域里的 key 全删光 → 删文件，域目录空了也删', () {
      source.writeAll(<String, Map<String, dynamic>>{
        'en': <String, dynamic>{'video_player_seek': 'Seek', 'x': 'X'},
      });
      final I18nWriteResult r = source.writeAll(<String, Map<String, dynamic>>{
        'en': <String, dynamic>{'x': 'X'},
      });
      expect(r.deleted, <String>['i18n_src/video_player/en.json']);
      expect(
        Directory('${app.path}/i18n_src/video_player').existsSync(),
        isFalse,
      );
    });

    test('同一 key 出现在两个域 / 值不是字符串 → I18nSourceError', () {
      File(
        '${app.path}/i18n_src/_misc/en.json',
      ).writeAsStringSync('{\n  "video_a": "A"\n}\n');
      File(
        '${app.path}/i18n_src/video/en.json',
      ).writeAsStringSync('{\n  "video_a": "B"\n}\n');
      expect(() => source.readLocale('en'), throwsA(isA<I18nSourceError>()));
      File(
        '${app.path}/i18n_src/_misc/en.json',
      ).writeAsStringSync('{\n  "x": 1\n}\n');
      expect(() => source.readLocale('en'), throwsA(isA<I18nSourceError>()));
    });

    test('assemble 写出 slang 读的整体表（en 是 strings.i18n.json）', () {
      source.writeAll(<String, Map<String, dynamic>>{
        'en': <String, dynamic>{'video_a': 'A', 'x': 'X'},
        'zh-CN': <String, dynamic>{'video_a': '甲', 'x': '叉'},
      });
      expect(source.assemble(), <String>[
        '$kI18nAssembledDir/strings.i18n.json',
        '$kI18nAssembledDir/strings_zh-CN.i18n.json',
      ]);
      expect(
        File(
          '${app.path}/$kI18nAssembledDir/strings_zh-CN.i18n.json',
        ).readAsStringSync(),
        encodeI18nJson(<String, dynamic>{'video_a': '甲', 'x': '叉'}),
      );
    });

    test('两条分支各加不同域的 key → 改的是不同文件，互不相碰', () {
      source.writeAll(<String, Map<String, dynamic>>{
        'en': <String, dynamic>{'video_a': 'A', 'x': 'X'},
      });
      final Map<String, String> base = source.readLocale('en');
      final I18nWriteResult ours = source.writeAll(
        <String, Map<String, dynamic>>{
          'en': applyI18nOps(
            json: base,
            ops: parseI18nCommand(<String>['--add', 'video_b', 'B', 'B']).ops,
            locale: 'en',
          ).json,
        },
        dryRun: true,
      );
      final I18nWriteResult theirs = source.writeAll(
        <String, Map<String, dynamic>>{
          'en': applyI18nOps(
            json: base,
            ops: parseI18nCommand(<String>['--add', 'y', 'Y', 'Y']).ops,
            locale: 'en',
          ).json,
        },
        dryRun: true,
      );
      expect(ours.written, <String>['i18n_src/video/en.json']);
      expect(theirs.written, <String>['i18n_src/_misc/en.json']);
    });
  });

  group('--add-domain', () {
    test('解析成 AddDomainOp；不像 key 前缀的名字报 usage error', () {
      final List<I18nOp> ops = parseI18nCommand(<String>[
        '--add-domain',
        'video_player',
      ]).ops;
      expect(ops.single, isA<AddDomainOp>());
      expect((ops.single as AddDomainOp).prefix, 'video_player');
      for (final String bad in <String>['Video', '_misc', 'a-b', 'a__b']) {
        expect(
          () => parseI18nCommand(<String>['--add-domain', bad]),
          throwsA(isA<I18nUsageError>()),
          reason: bad,
        );
      }
    });
  });

  group('i18n_replay_legacy：旧整体 json 上的改动搬到 i18n_src', () {
    test('分支加 / 删 / 改的 key 落到当前源上，develop 自己的改动保留', () {
      final ({Map<String, Map<String, dynamic>> tables, List<String> conflicts})
      r = replayLegacyI18n(
        legacyBase: <String, Map<String, dynamic>>{
          'en': <String, dynamic>{'a': '1', 'b': '2', 'c': '3'},
        },
        legacyHead: <String, Map<String, dynamic>>{
          'en': <String, dynamic>{'a': '1!', 'c': '3', 'n': 'new'},
        },
        current: <String, Map<String, String>>{
          'en': <String, String>{'a': '1', 'b': '2', 'c': 'dev', 'd': 'D'},
          'ja': <String, String>{'a': 'ア'},
        },
      );
      expect(r.conflicts, isEmpty);
      expect(r.tables.keys, <String>['en'], reason: 'ja 分支没动，不写');
      expect(r.tables['en'], <String, dynamic>{
        'a': '1!',
        'c': 'dev',
        'd': 'D',
        'n': 'new',
      });
    });

    test('两边把同一 key 改成不同值 → 报冲突、保留当前值', () {
      final ({Map<String, Map<String, dynamic>> tables, List<String> conflicts})
      r = replayLegacyI18n(
        legacyBase: <String, Map<String, dynamic>>{
          'zh-CN': <String, dynamic>{'a': '旧'},
        },
        legacyHead: <String, Map<String, dynamic>>{
          'zh-CN': <String, dynamic>{'a': '分支'},
        },
        current: <String, Map<String, String>>{
          'zh-CN': <String, String>{'a': '主线'},
        },
      );
      expect(r.conflicts, <String>['zh-CN: a']);
      expect(r.tables, isEmpty);
    });

    test('readLegacyI18nTables 从 git 提交里读旧布局（没有就是空表）', () {
      final Directory repo = Directory.systemTemp.createTempSync(
        'i18n_legacy_repo_',
      );
      addTearDown(() => repo.deleteSync(recursive: true));
      ProcessResult git(List<String> args) => Process.runSync('git', <String>[
        '-c',
        'user.name=t',
        '-c',
        'user.email=t@t',
        '-c',
        'commit.gpgsign=false',
        '-C',
        repo.path,
        ...args,
      ]);
      expect(git(<String>['init', '-q']).exitCode, 0);
      File('${repo.path}/README').writeAsStringSync('x\n');
      expect(git(<String>['add', '.']).exitCode, 0);
      expect(git(<String>['commit', '-q', '-m', 'empty']).exitCode, 0);
      expect(readLegacyI18nTables(repo.path, 'HEAD'), isEmpty);

      File('${repo.path}/${legacyI18nPath('en')}')
        ..createSync(recursive: true)
        ..writeAsStringSync('{\n  "a": "A"\n}\n');
      File(
        '${repo.path}/${legacyI18nPath('zh-CN')}',
      ).writeAsStringSync('{\n  "a": "甲"\n}\n');
      expect(git(<String>['add', '.']).exitCode, 0);
      expect(git(<String>['commit', '-q', '-m', 'legacy']).exitCode, 0);
      expect(readLegacyI18nTables(repo.path, 'HEAD'), <String, Object>{
        'en': <String, dynamic>{'a': 'A'},
        'zh-CN': <String, dynamic>{'a': '甲'},
      });
      expect(legacyI18nLocale('strings.i18n.json'), 'en');
      expect(legacyI18nLocale('strings_pt-BR.i18n.json'), 'pt-BR');
      expect(legacyI18nLocale('strings.g.dart'), isNull);
    });
  });

  group('--add 与缺 key 补全对 zh-* 口径一致 + --add-domain 干跑预览', () {
    test('--add 给 zh-HK 填中文占位值，给非中文语言填英文（与 missingKeyFillValue 一致）', () {
      final I18nCommand command = parseI18nCommand(<String>[
        '--add',
        'sample_key',
        'Sample',
        '示例',
      ]);
      final I18nApplyResult zhHk = applyI18nOps(
        json: <String, dynamic>{},
        ops: command.ops,
        locale: 'zh-HK',
      );
      expect(zhHk.json['sample_key'], '示例');

      final I18nApplyResult ja = applyI18nOps(
        json: <String, dynamic>{},
        ops: command.ops,
        locale: 'ja',
      );
      expect(ja.json['sample_key'], 'Sample');
    });

    test('writeAll(dryRun: true, extraDomains: ...) 预告新建域的路由改动但不落盘', () {
      final Directory tmp = Directory.systemTemp.createTempSync(
        'i18n_dom_dry_',
      );
      addTearDown(() => tmp.deleteSync(recursive: true));
      final I18nSource src = I18nSource(tmp.path);
      Directory('${src.rootPath}/_misc').createSync(recursive: true);
      src.writeAll(<String, Map<String, dynamic>>{
        'en': <String, dynamic>{'foo_bar': 'Bar', 'other_key': 'Other'},
      });
      final I18nWriteResult preview = src.writeAll(
        <String, Map<String, dynamic>>{
          'en': <String, dynamic>{'foo_bar': 'Bar', 'other_key': 'Other'},
        },
        dryRun: true,
        extraDomains: const <String>['foo'],
      );
      expect(preview.written, contains('i18n_src/foo/en.json'));
      expect(preview.written, contains('i18n_src/_misc/en.json'));
      expect(Directory('${src.rootPath}/foo').existsSync(), isFalse);
    });
  });
}
