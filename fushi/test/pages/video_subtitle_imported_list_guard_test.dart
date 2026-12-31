import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_engine/media/video/video_subtitle_source.dart';

import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';

/// BUG-1861：「获取的字幕能被应用上，但不会出现在列表里」。
///
/// BUG-1329 已经把「下载完当场并入列表」接上了，但那条并入路径带着一个前置门
/// （`_subtitleMenuSourcesPath != videoPath` → 直接 return，且 `_isRemote` 整个跳过）。
/// 于是三种情况下新档仍被静默丢弃：枚举在途（大容器 ffprobe 要数秒到数十秒）、枚举
/// 失败（缓存 key 永远不写）、换集后没再进过字幕分类。远端模式更彻底——字幕轨行只覆盖
/// YouTube 轨 / host sidecar / host 内封轨，本机下载的档案根本没有能承载它的行。
///
/// 修法是把两件事拆成两份独立真相：`_subtitleMenuSources` 只装枚举结果，
/// `.importedSubtitleSources` 装本会话落盘的档案，渲染时由
/// [mergeImportedSubtitleSourcesForMenu] 合并。下面一半是纯函数行为测试，一半是调用点
/// 静态守卫（media_kit 跑不了 headless，字幕轨行渲染进不了 widget 测试）。

/// 「持久化值能否按路径直接重放」（原 `isImportedExternalSubtitlePath`）：
/// [SubtitleTrackFile] 且扩展名可解析。
bool replayableSubtitleFile(String? persisted) =>
    switch (SubtitleTrackRef.parse(persisted)) {
      SubtitleTrackFile(:final bool hasParseableExtension) =>
        hasParseableExtension,
      _ => false,
    };

void main() {
  group('mergeImportedSubtitleSourcesForMenu', () {
    SubtitleSource ext(String path) =>
        SubtitleSource.external(externalPath: path, label: path);

    test('导入档排在枚举结果之前', () {
      final List<SubtitleSource> merged = mergeImportedSubtitleSourcesForMenu(
        <SubtitleSource>[
          const SubtitleSource.embedded(streamIndex: 0, label: '内封 0'),
          ext('/videos/ep01.ja.srt'),
        ],
        <SubtitleSource>[ext('/docs/video_subtitles/jimaku.srt')],
      );
      expect(merged.length, 3);
      expect(merged.first.externalPath, '/docs/video_subtitles/jimaku.srt');
    });

    test('枚举结果为空（无内封轨 / 无 sidecar）时导入档仍然可见', () {
      // 这是用户报的那一屏：生肉视频枚举恒空，列表里就该只有刚下载的那一条。
      final List<SubtitleSource> merged = mergeImportedSubtitleSourcesForMenu(
        const <SubtitleSource>[],
        <SubtitleSource>[ext('/docs/video_subtitles/jimaku.srt')],
      );
      expect(merged.length, 1);
      expect(merged.single.externalPath, '/docs/video_subtitles/jimaku.srt');
    });

    test('同一路径不重复列出（导入档同时是视频同目录 sidecar）', () {
      final List<SubtitleSource> merged = mergeImportedSubtitleSourcesForMenu(
        <SubtitleSource>[ext('/videos/ep01.srt')],
        <SubtitleSource>[ext('/videos/./ep01.srt')],
      );
      expect(merged.length, 1);
    });

    test('导入档之间也按路径去重', () {
      final List<SubtitleSource> merged = mergeImportedSubtitleSourcesForMenu(
        const <SubtitleSource>[],
        <SubtitleSource>[
          ext('/docs/video_subtitles/a.srt'),
          ext('/docs/video_subtitles/./a.srt'),
        ],
      );
      expect(merged.length, 1);
    });

    test('无导入档时原样返回枚举结果（不复制、不重排）', () {
      final List<SubtitleSource> enumerated = <SubtitleSource>[
        const SubtitleSource.embedded(streamIndex: 0, label: '内封 0'),
      ];
      expect(
        identical(
          mergeImportedSubtitleSourcesForMenu(
            enumerated,
            const <SubtitleSource>[],
          ),
          enumerated,
        ),
        isTrue,
      );
    });

    test('内封源（无 externalPath）混进导入列表时被忽略而不是崩', () {
      final List<SubtitleSource> merged = mergeImportedSubtitleSourcesForMenu(
        const <SubtitleSource>[],
        <SubtitleSource>[
          const SubtitleSource.embedded(streamIndex: 1, label: '内封 1'),
        ],
      );
      expect(merged, isEmpty);
    });
  });

  group('sameSubtitleFilePath', () {
    test('归一化 `..` 与冗余分隔符后视为同一档案', () {
      expect(sameSubtitleFilePath('/a/b/../b/x.srt', '/a/b/x.srt'), isTrue);
    });

    test('不同档案不误判', () {
      expect(sameSubtitleFilePath('/a/x.srt', '/a/y.srt'), isFalse);
    });
  });

  group('登记判据：SubtitleTrackFile（不看扩展名）', () {
    test('普通档案路径收下——含 provider 可能给出的非白名单扩展名', () {
      // BUG-1861：Jimaku / OpenSubtitles 的 fileName 只经 safeSubtitleFileName 防路径
      // 逃逸，不做扩展名白名单。拿扩展名当登记门 = 这些档下完之后在列表里彻底消失。
      for (final String path in <String>[
        '/docs/video_subtitles/a.srt',
        '/docs/video_subtitles/a.ass',
        '/docs/video_subtitles/a.sup',
        '/docs/video_subtitles/a.smi',
        '/docs/video_subtitles/a.ttml',
        '/docs/video_subtitles/A.SRT',
        '/docs/video_subtitles/no-extension-at-all',
      ]) {
        expect(
          (SubtitleTrackRef.parse(path) is SubtitleTrackFile),
          isTrue,
          reason: path,
        );
      }
    });

    test('源指针 / 哨兵 / 空串不收', () {
      expect(
        (SubtitleTrackRef.parse('embedded:2') is SubtitleTrackFile),
        isFalse,
      );
      expect((SubtitleTrackRef.parse('off:') is SubtitleTrackFile), isFalse);
      expect((SubtitleTrackRef.parse('') is SubtitleTrackFile), isFalse);
      expect((SubtitleTrackRef.parse('   ') is SubtitleTrackFile), isFalse);
    });

    test('与「可按路径重放」（hasParseableExtension）是两件事，不得互相取代', () {
      // 后者判的是「一条**持久化值**能不能按路径直接重放」，扩展名是它的必要条件；
      // 它在换集恢复链路上还有消费方，这条测试钉住两者的行为差异不被合并掉。
      expect(replayableSubtitleFile('/d/a.sup'), isFalse);
      expect((SubtitleTrackRef.parse('/d/a.sup') is SubtitleTrackFile), isTrue);
    });
  });

  group('BUG-1861 调用点契约', () {
    final DartSource page = DartSource.library(
      'lib/src/pages/implementations/video_fushi_page.dart',
    );

    final FunctionBody register = page.body('_registerImportedSubtitleSource');

    test('登记新档没有任何前置门', () {
      final AssignmentExpression write = nodesOf<AssignmentExpression>(register)
          .singleWhere(
            (AssignmentExpression a) =>
                a.leftHandSide.toSource() == '_episode.importedSubtitleSources',
          );
      expect(write.operator.lexeme, '=');
      expect(
        (write.rightHandSide as ListLiteral).typeArguments?.toSource(),
        '<SubtitleSource>',
      );
      final List<SimpleIdentifier> names = nodesOf<SimpleIdentifier>(register);
      final Set<String> before = <String>{
        for (final SimpleIdentifier name in names)
          if (name.offset < write.offset) name.name,
      };
      // 刚写到盘上的档案无论本地、远端都要登记，provider 还可能提供白名单外的扩展名。
      for (final String gate in <String>[
        '_subtitleMenuSourcesPath',
        '_currentVideoPath',
        'hasParseableExtension',
      ]) {
        expect(
          before,
          isNot(contains(gate)),
          reason: '$gate 不得成为登记的前置条件（BUG-1861）',
        );
      }
      expect(countExpressions(register, '_backend.remote'), 0);
      final Statement guard = singleStatement(
        register,
        'if (SubtitleTrackRef.parse(path) is! SubtitleTrackFile) return;',
      );
      expect(guard.offset, lessThan(write.offset));
      expect(
        callsNamed(register, '_rememberLocalSubtitleFile').single.offset,
        greaterThan(write.end),
        reason: '按集持久化是登记之后的副作用',
      );
    });

    test('登记首行判 mounted（四个调用点全在 await 之后）', () {
      final Statement mounted = singleStatement(
        register,
        'if (!mounted) return;',
      );
      expect(
        callsNamed(register, '_rebuild').first.offset,
        greaterThan(mounted.end),
        reason: 'await 期间退页后不能再调用 setState',
      );
    });

    Iterable<ForEachPartsWithDeclaration> loops(
      AstNode node,
      String iterable,
    ) => nodesOf<ForEachPartsWithDeclaration>(node).where(
      (ForEachPartsWithDeclaration loop) =>
          loop.iterable.toSource() == iterable,
    );
    void expectRows(
      String list,
      String variable,
      String primary,
      String secondary,
    ) {
      final List<ForEachPartsWithDeclaration> all =
          <ForEachPartsWithDeclaration>[
            for (final CompilationUnit unit in page.units) ...loops(unit, list),
          ];
      expect(all, hasLength(2), reason: '主、副字幕两处各读一次 $list');
      for (final String name in <String>[primary, secondary]) {
        final ForEachPartsWithDeclaration loop = loops(
          page.body(name),
          list,
        ).single;
        expect(sameCode(loop.loopVariable.toSource(), variable), isTrue);
      }
    }

    test('本地字幕轨行与副字幕行都读合并后的列表', () {
      expectRows(
        '_menuSubtitleSources',
        'final SubtitleSource source',
        '_libraryPrimarySubtitleRows',
        '_buildLibrarySecondarySubtitleRows',
      );
      for (final CompilationUnit unit in page.units) {
        expect(
          loops(unit, '_subtitleMenuSources'),
          isEmpty,
          reason: '渲染不得再直接遍历纯枚举结果，那样导入档永远不显示（BUG-1861）',
        );
      }
    });

    test('远端主 / 副字幕轨列表都给本机导入档留了行', () {
      expectRows(
        '_remoteSubtitleFileRows',
        'final RemoteSubtitleFileEntry entry',
        '_remotePrimarySubtitleRows',
        '_buildRemoteSecondarySubtitleRows',
      );
      final Expression model = callsNamed(
        page.body('_remoteSubtitleFileRows'),
        'remoteSubtitleFileEntries',
      ).single;
      expect(
        namedArgumentOf(model, 'localFiles')?.toSource(),
        '_episode.importedSubtitleSources',
        reason: '后端默认、本机档共用行模型，本机档必须来自导入档列表',
      );
    });

    test('远端下载 / 导入两条落盘路径都登记', () {
      final FunctionBody download = page.body('_applyDownloadedRemoteSubtitle');
      final Statement add = singleStatement(
        download,
        '_registerImportedSubtitleSource(downloaded);',
      );
      final Expression apply = callsNamed(
        download,
        '_applyRemoteSubtitle',
      ).single;
      expect(apply.parent, isA<AwaitExpression>());
      expect(add.end, lessThan(apply.offset), reason: '远端 Jimaku 下载先登记再应用');
      for (final String method in <String>[
        '_importRemoteSubtitleFile',
        '_importRemoteSecondarySubtitleFile',
      ]) {
        expect(
          hasStatement(
            page.body(method),
            '_registerImportedSubtitleSource(applyPath);',
          ),
          isTrue,
          reason: '$method 落盘后同样要登记',
        );
      }
    });

    test('换视频源时导入档一并清空（本地换源 + 远端换集 + 原盘换标题）', () {
      // 只数赋值，不能让字段声明占掉一个名额。
      final List<AssignmentExpression> clears = <AssignmentExpression>[
        for (final CompilationUnit unit in page.units)
          for (final AssignmentExpression a in nodesOf<AssignmentExpression>(
            unit,
          ))
            if (a.operator.lexeme == '=' &&
                a.leftHandSide.toSource().endsWith(
                  '.importedSubtitleSources',
                ) &&
                sameCode(
                  a.rightHandSide.toSource(),
                  'const <SubtitleSource>[]',
                ))
              a,
      ];
      expect(clears, hasLength(3), reason: '本地换源、本机与远端原盘换标题各清一次，远端换集整体重建');

      // 本地：清空必须落在 `clipExportSourceChanged` 那个块里（与枚举缓存同一作用域），
      // 而不是块外的某处——块外清等于每次 load 都清，同一视频重载也会把刚下的档冲掉。
      final IfStatement localReset =
          nodesOf<IfStatement>(page.body('_applyLoad')).singleWhere(
            (IfStatement s) =>
                s.expression.toSource() == 'clipExportSourceChanged' &&
                s.thenStatement is Block,
          );
      expect(
        hasAssignment(
          localReset.thenStatement,
          '_subtitleMenuSourcesPath',
          'null',
        ),
        isTrue,
      );
      expect(
        hasAssignment(
          localReset.thenStatement,
          'session.state.importedSubtitleSources',
          'const <SubtitleSource>[]',
        ),
        isTrue,
        reason: '本地清空须与枚举缓存复位处于同一换源分支',
      );

      final FunctionBody remote = page.body('_loadRemoteStream');
      final Statement replace = singleStatement(
        remote,
        'seq.state.importedSubtitleSources = restoredLocalSubtitles;',
      );
      for (final SpreadElement spread in nodesOf<SpreadElement>(remote)) {
        if (spread.expression.toSource() ==
            'seq.state.importedSubtitleSources') {
          expect(
            spread.offset,
            greaterThan(replace.end),
            reason: '换集不得把上一集的导入档并进新列表',
          );
        }
      }

      final FunctionBody disc = page.body('_bindDiscPlaylist');
      expect(hasAssignment(disc, '_discBookUid', 'selected.bookUid'), isTrue);
      expect(
        hasAssignment(
          disc,
          'generation.session.state.importedSubtitleSources',
          'const <SubtitleSource>[]',
        ),
        isTrue,
      );
      final IfStatement remoteDisc = nodesOf<IfStatement>(disc).singleWhere(
        (IfStatement s) =>
            s.expression.toSource() == 'controller.isRemoteDiscSession',
      );
      final Statement reset = singleStatement(
        remoteDisc.thenStatement,
        '_episode.importedSubtitleSources = const <SubtitleSource>[];',
      );
      final MethodInvocation bind =
          callsNamed(remoteDisc.thenStatement, 'bindRemoteDiscTitle').single
              as MethodInvocation;
      expect(receiverOf(bind)?.toSource(), 'controller');
      expect(reset.end, lessThan(bind.offset), reason: '远端原盘换标题也要在绑定前清空导入档');
    });
  });
}
