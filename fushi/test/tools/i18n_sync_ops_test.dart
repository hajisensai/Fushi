import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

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
      isZhCn: isZhCn,
      label: 'strings_test.i18n.json',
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
        isZhCn: false,
        label: 'lib/i18n/strings_test.i18n.json',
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
        isZhCn: false,
        label: 'strings_test.i18n.json',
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
        isZhCn: false,
        label: 'strings_ja.i18n.json',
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
          isZhCn: false,
          label: 'strings_test.i18n.json',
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

    test('i18nLocaleOfPath：基准文件是 en，其余取文件名后缀', () {
      expect(i18nLocaleOfPath('lib/i18n/strings.i18n.json'), 'en');
      expect(i18nLocaleOfPath(r'lib\i18n\strings_zh-CN.i18n.json'), 'zh-CN');
      expect(i18nLocaleOfPath('strings_pt-BR.i18n.json'), 'pt-BR');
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
      ], reason: '就地换键会把 zeta 留在首位，守卫 i18n_keys_sorted_guard_test 必红');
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

  /// 旧实现 `--add` 一律追加到文件末尾：任意两条各加 key 的并发分支都改同一处
  /// 尾部（新条目 + 给原末行补的逗号），17 份 json 每份都冲突。现在插到字典序
  /// 前驱之后，不同域的新增落在文件不同位置，git 能自动合并。
  group('--add 插在字典序前驱之后（避免并发分支的尾部合并冲突）', () {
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

    test('文件未全排序时仍按全局前驱定位（不是二分）', () {
      final I18nApplyResult result = run(
        <String>['--add', 'b_new', 'X', 'X中'],
        <String, dynamic>{'c': '1', 'a': '2', 'z': '3', 'b': '4', 'y': '5'},
      );
      expect(result.json.keys.toList(), <String>[
        'c',
        'a',
        'z',
        'b',
        'b_new',
        'y',
      ]);
    });

    test('补全缺失 key 按基准文件顺序就位，不堆到末尾', () {
      final Map<String, dynamic> filled = fillMissingKeysInBaseOrder(
        <String, dynamic>{'c': 'C', 'a': 'A', 'z': 'Z'},
        <String>['c', 'b', 'a', 'z', 'y'],
        (String k) => k.toUpperCase(),
      );
      expect(filled.keys.toList(), <String>['c', 'b', 'a', 'z', 'y']);
    });

    test('两条分支各 --add 一个不同域的 key → git merge-file 无冲突', () {
      final Map<String, dynamic> base = <String, dynamic>{
        for (final String domain in <String>['anki', 'reader', 'video'])
          for (int i = 0; i < 4; i++) '${domain}_item_$i': '$domain $i',
      };
      String encode(Map<String, dynamic> json) =>
          '${const JsonEncoder.withIndent('  ').convert(json)}\n';
      final Map<String, dynamic> ours = run(<String>[
        '--add',
        'anki_item_new',
        'A',
        'A中',
      ], base).json;
      final Map<String, dynamic> theirs = run(<String>[
        '--add',
        'video_item_new',
        'V',
        'V中',
      ], base).json;

      final Directory dir = Directory.systemTemp.createTempSync(
        'i18n_merge_test_',
      );
      addTearDown(() => dir.deleteSync(recursive: true));
      final File oursFile = File('${dir.path}/ours.json')
        ..writeAsStringSync(encode(ours));
      final File baseFile = File('${dir.path}/base.json')
        ..writeAsStringSync(encode(base));
      final File theirsFile = File('${dir.path}/theirs.json')
        ..writeAsStringSync(encode(theirs));

      final ProcessResult merge = Process.runSync('git', <String>[
        'merge-file',
        oursFile.path,
        baseFile.path,
        theirsFile.path,
      ]);
      expect(
        merge.exitCode,
        0,
        reason: 'git merge-file 退出码 = 冲突块数；非 0 说明两条新增又撞在一起了',
      );
      final Map<String, dynamic> merged =
          jsonDecode(oursFile.readAsStringSync()) as Map<String, dynamic>;
      expect(
        merged.keys,
        containsAll(<String>['anki_item_new', 'video_item_new']),
      );
      expect(merged.length, base.length + 2);
    });
  });

  group('mergeI18nThreeWay：按 key 三方合并（git 合并驱动的核心）', () {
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

    test('renderI18nMergeResult：无冲突时与 encodeI18nJson 逐字节一致', () {
      final Map<String, dynamic> ours = <String, dynamic>{
        ...base(),
        'a_x': 'X',
        'n': <String, dynamic>{'one': '1', 'other': 'n'},
      };
      final I18nMergeResult r = mergeI18nThreeWay(
        base: base(),
        ours: ours,
        theirs: <String, dynamic>{...base(), 'a_y': 'Y'},
      );
      expect(
        renderI18nMergeResult(r, ours: ours, theirs: base()),
        encodeI18nJson(r.json),
      );
    });

    test('renderI18nMergeResult：冲突 key 两边都写进冲突块，不静默取 ours', () {
      final Map<String, dynamic> ours = <String, dynamic>{
        'a': 'ours',
        'c': 'C',
      };
      final Map<String, dynamic> theirs = <String, dynamic>{
        'a': 'theirs',
        'b': '2',
      };
      final I18nMergeResult r = mergeI18nThreeWay(
        base: base(),
        ours: ours,
        theirs: theirs,
      );
      // a：两边改成不同值；b：ours 删、theirs 未动 → 删除生效；c：ours 新增。
      expect(r.conflicts, <String>['a']);
      final String text = renderI18nMergeResult(r, ours: ours, theirs: theirs);
      expect(
        text,
        '{\n'
        '<<<<<<< ours\n'
        '  "a": "ours",\n'
        '=======\n'
        '  "a": "theirs",\n'
        '>>>>>>> theirs\n'
        '  "c": "C"\n'
        '}\n',
      );
      expect(
        () => jsonDecode(text),
        throwsFormatException,
        reason: '留着冲突块的文件必须解析失败，误提交时 slang / 守卫当场拦住',
      );

      // 一边删、一边改：删的那侧在冲突块里是空段。
      final Map<String, dynamic> deleted = <String, dynamic>{'b': '2'};
      final I18nMergeResult editDelete = mergeI18nThreeWay(
        base: base(),
        ours: deleted,
        theirs: theirs,
      );
      expect(
        renderI18nMergeResult(editDelete, ours: deleted, theirs: theirs),
        '{\n'
        '<<<<<<< ours\n'
        '=======\n'
        '  "a": "theirs",\n'
        '>>>>>>> theirs\n'
        '  "b": "2"\n'
        '}\n',
      );
    });

    test('真 git 仓库：两分支加字典序相邻的 key，驱动接上后 git merge 无冲突', () {
      final Directory repo = Directory.systemTemp.createTempSync(
        'i18n_driver_e2e_',
      );
      addTearDown(() => repo.deleteSync(recursive: true));
      final String driver = File('tool/i18n_merge_driver.dart').absolute.path;

      ProcessResult git(List<String> args) {
        final ProcessResult r = Process.runSync('git', <String>[
          '-c',
          'user.name=t',
          '-c',
          'user.email=t@t',
          '-c',
          'commit.gpgsign=false',
          ...args,
        ], workingDirectory: repo.path);
        return r;
      }

      void write(Map<String, dynamic> json) => File(
        '${repo.path}/s.i18n.json',
      ).writeAsStringSync(encodeI18nJson(json));

      expect(git(<String>['init', '-q', '-b', 'main']).exitCode, 0);
      git(<String>['config', 'core.autocrlf', 'false']);
      git(<String>[
        'config',
        'merge.fushi-i18n-json.driver',
        'dart "${driver.replaceAll('\\', '/')}" %O %A %B',
      ]);
      File(
        '${repo.path}/.gitattributes',
      ).writeAsStringSync('*.i18n.json merge=fushi-i18n-json\n');
      write(<String, dynamic>{'a': '1', 'b': '2'});
      git(<String>['add', '.']);
      git(<String>['commit', '-q', '-m', 'base']);

      git(<String>['checkout', '-q', '-b', 'feature']);
      write(<String, dynamic>{'a': '1', 'a_y': 'Y', 'b': '2'});
      git(<String>['commit', '-q', '-am', 'theirs']);

      git(<String>['checkout', '-q', 'main']);
      write(<String, dynamic>{'a': '1', 'a_x': 'X', 'b': '2'});
      git(<String>['commit', '-q', '-am', 'ours']);

      final ProcessResult merge = git(<String>[
        'merge',
        '--no-edit',
        '-q',
        'feature',
      ]);
      expect(
        merge.exitCode,
        0,
        reason:
            '相邻 key 按行合并必冲突，驱动没生效才会到这里：'
            '${merge.stdout}${merge.stderr}',
      );
      final Map<String, dynamic> merged =
          jsonDecode(File('${repo.path}/s.i18n.json').readAsStringSync())
              as Map<String, dynamic>;
      expect(merged.keys.toList(), <String>['a', 'a_x', 'a_y', 'b']);
    }, timeout: const Timeout(Duration(minutes: 2)));

    /// 2026-11-27：worktree 里 git 把 GIT_DIR 传给合并驱动。驱动直接配成 `dart ...`
    /// 时 PATH 上的 Flutter `dart` 包装脚本拿它跑 `git -C $FLUTTER_ROOT rev-parse
    /// HEAD`，读到的是本仓 HEAD，于是重建工具、把 SDK 的 flutter.version.json
    /// 写成本仓版本号（3.50.0 → 「2.9.1」），bootstrap 随即拒用该 SDK。注册的入口
    /// `tool/git_hooks/i18n_merge_driver.sh` 必须先清掉这些变量再起 dart。
    test('linked worktree 里合并：入口脚本起的 dart 看不到 GIT_DIR（对照：直接 dart 看得到）', () {
      final Directory tmp = Directory.systemTemp.createTempSync(
        'i18n_driver_env_',
      );
      addTearDown(() => tmp.deleteSync(recursive: true));
      final String root = tmp.path.replaceAll('\\', '/');
      // 仓库布局的最小复制：真入口脚本 + 一个探针顶替 fushi/tool/i18n_merge_driver.dart，
      // 探针记下自己看到的 GIT_DIR，并以 theirs 作为合并结果。没有
      // .dart_tool/package_config.json，入口脚本退回 PATH 上的 dart。
      Directory('$root/layout/tool/git_hooks').createSync(recursive: true);
      Directory('$root/layout/fushi/tool').createSync(recursive: true);
      // 每个合并驱动入口都经 run_repo_dart.sh 起 dart：两个入口一起验。
      for (final String entry in <String>[
        'i18n_merge_driver.sh',
        'bugs_index_merge_driver.sh',
        'run_repo_dart.sh',
      ]) {
        File(
          '../tool/git_hooks/$entry',
        ).copySync('$root/layout/tool/git_hooks/$entry');
      }
      // docs/BUGS.md 驱动的探针：参数是 `merge-index %O %A %B`。
      File('$root/layout/tool/bug.dart').writeAsStringSync('''
import 'dart:io';

void main(List<String> args) {
  File(Platform.environment['I18N_PROBE_OUT']!).writeAsStringSync(
    Platform.environment['GIT_DIR'] ?? '<unset>',
  );
  File(args[2]).writeAsStringSync(File(args[3]).readAsStringSync());
}
''');
      final String probe = '$root/layout/fushi/tool/i18n_merge_driver.dart';
      File(probe).writeAsStringSync('''
import 'dart:io';

void main(List<String> args) {
  File(Platform.environment['I18N_PROBE_OUT']!).writeAsStringSync(
    Platform.environment['GIT_DIR'] ?? '<unset>',
  );
  File(args[1]).writeAsStringSync(File(args[2]).readAsStringSync());
}
''');

      final String out = '$root/probe.txt';
      ProcessResult git(String cwd, List<String> args) => Process.runSync(
        'git',
        <String>[
          '-c',
          'user.name=t',
          '-c',
          'user.email=t@t',
          '-c',
          'commit.gpgsign=false',
          ...args,
        ],
        workingDirectory: cwd,
        environment: <String, String>{'I18N_PROBE_OUT': out},
      );

      final String main = '$root/main';
      Directory(main).createSync();
      expect(git(main, <String>['init', '-q', '-b', 'main']).exitCode, 0);
      git(main, <String>['config', 'core.autocrlf', 'false']);
      File('$main/.gitattributes').writeAsStringSync('*.j merge=probe\n');
      File('$main/s.j').writeAsStringSync('base\n');
      git(main, <String>['add', '.']);
      git(main, <String>['commit', '-q', '-m', 'base']);
      git(main, <String>['checkout', '-q', '-b', 'feature']);
      File('$main/s.j').writeAsStringSync('theirs\n');
      git(main, <String>['commit', '-q', '-am', 'theirs']);
      git(main, <String>['checkout', '-q', 'main']);

      String mergeInWorktree(String name, String driver) {
        final String wt = '$root/$name';
        expect(
          git(main, <String>['worktree', 'add', '-q', '-b', name, wt]).exitCode,
          0,
        );
        File('$wt/s.j').writeAsStringSync('ours $name\n');
        git(wt, <String>['commit', '-q', '-am', 'ours']);
        git(wt, <String>['config', 'merge.probe.driver', driver]);
        final File record = File(out);
        if (record.existsSync()) record.deleteSync();
        final ProcessResult merge = git(wt, <String>[
          'merge',
          '--no-edit',
          '-q',
          'feature',
        ]);
        expect(
          merge.exitCode,
          0,
          reason: '驱动没跑通：${merge.stdout}${merge.stderr}',
        );
        expect(File('$wt/s.j').readAsStringSync(), 'theirs\n');
        return record.readAsStringSync();
      }

      // 对照组用 sh 探针而不是 `dart`：真用 PATH 上的 Flutter dart 包装脚本带着
      // GIT_DIR 跑一次，就会把跑测试这台机器的 SDK 版本缓存写坏——正是要防的事。
      final String shProbe = '$root/probe.sh';
      File(shProbe).writeAsStringSync(
        '#!/bin/sh\n'
        'printf %s "\${GIT_DIR-<unset>}" > "\$I18N_PROBE_OUT"\n'
        'cp "\$3" "\$2"\n',
      );
      expect(
        mergeInWorktree('direct', 'sh "$shProbe" %O %A %B'),
        isNot('<unset>'),
        reason: '对照组：git 在 linked worktree 里确实把 GIT_DIR 传给驱动，否则本测试测不到东西',
      );
      expect(
        mergeInWorktree(
          'entry',
          'sh "$root/layout/tool/git_hooks/i18n_merge_driver.sh" %O %A %B',
        ),
        '<unset>',
        reason: '入口脚本必须清掉 GIT_DIR，Flutter 的 dart 包装脚本才不会把本仓 HEAD 当成 SDK 版本',
      );
      expect(
        mergeInWorktree(
          'bugs',
          'sh "$root/layout/tool/git_hooks/bugs_index_merge_driver.sh" %O %A %B',
        ),
        '<unset>',
        reason: 'docs/BUGS.md 的驱动入口同样要清掉 GIT_DIR',
      );
    }, timeout: const Timeout(Duration(minutes: 3)));

    /// 失败安全：驱动报冲突 / 吃不下输入时，%A 必须同时带着两边的内容。旧实现
    /// 冲突时把 ours 的值写成一份「看起来已合好」的合法 JSON、非 JSON 输入时
    /// 原样留下 ours——`git add` 一下 theirs 的改动就静默没了。
    group('驱动进程（失败安全）', () {
      final String driver = File('tool/i18n_merge_driver.dart').absolute.path;
      late Directory dir;
      setUp(() => dir = Directory.systemTemp.createTempSync('i18n_driver_'));
      tearDown(() => dir.deleteSync(recursive: true));

      ProcessResult runDriver(String base, String ours, String theirs) {
        File('${dir.path}/O').writeAsStringSync(base);
        File('${dir.path}/A').writeAsStringSync(ours);
        File('${dir.path}/B').writeAsStringSync(theirs);
        // runInShell：Windows 上 PATH 里的 dart 可能是 dart.bat（Flutter SDK 的
        // bin/），CreateProcess 直接起不了 .bat。git 起驱动时同样经 shell。
        return Process.runSync('dart', <String>[
          driver,
          '${dir.path}/O',
          '${dir.path}/A',
          '${dir.path}/B',
        ], runInShell: true);
      }

      test('同 key 两边不同值 → 退出码 1，%A 留冲突块含两边的值', () {
        final ProcessResult r = runDriver(
          encodeI18nJson(<String, dynamic>{'a': '1', 'b': '2'}),
          encodeI18nJson(<String, dynamic>{'a': 'ours', 'b': '2'}),
          encodeI18nJson(<String, dynamic>{'a': 'theirs', 'b': '2', 'c': 'C'}),
        );
        expect(r.exitCode, 1, reason: '${r.stdout}${r.stderr}');
        final String out = File('${dir.path}/A').readAsStringSync();
        expect(out, contains('<<<<<<< ours\n  "a": "ours",\n'));
        expect(out, contains('=======\n  "a": "theirs",\n>>>>>>> theirs\n'));
        expect(out, contains('  "c": "C"\n'), reason: '非冲突的 theirs 新增照常合入');
        expect(r.stderr, contains('a'));
      }, timeout: const Timeout(Duration(minutes: 2)));

      test('输入不是 JSON → 退回 git merge-file 按行合并，%A 带两边的行', () {
        const String base = '{\n  "a": "1"\n}\n';
        final ProcessResult r = runDriver(
          base,
          '{\n<<<<<<< x\n  "a": "ours"\n=======\n  "a": "o2"\n>>>>>>> y\n}\n',
          '{\n  "a": "theirs"\n}\n',
        );
        expect(r.exitCode, 1, reason: '${r.stdout}${r.stderr}');
        final String out = File('${dir.path}/A').readAsStringSync();
        expect(out, contains('"a": "theirs"'), reason: 'theirs 的内容不能被丢掉');
        expect(out, contains('>>>>>>> theirs'));
      }, timeout: const Timeout(Duration(minutes: 2)));
    });
  });
}
