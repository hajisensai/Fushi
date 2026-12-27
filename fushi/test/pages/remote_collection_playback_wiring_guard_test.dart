import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';

/// 源码守卫：客户端互联视频合集连播的关键接线，防后续重构悄悄回退成「远端只认
/// host 下发的 episodes」（Phase 3 合集成员各自独立行、host 不填 episodes → 无列表无连播）。
///
/// 验证三条不变量：
///  1. 播放器 `_initRemote` 在合集模式下用远端后端的成员列表建 `_episodes`。
///  2. 播放器 `_openRemoteEpisode` 在合集模式下换的是**成员 id**，并把后端的当前成员
///     切到目标成员（`RemoteVideoPlaybackBackend.activateMember`，而非同 id 换 episodeIndex）。
///  3. 首页合集行把有序远端成员列表（`collectionMembers` / `remoteCollectionMembers`）传进播放器。
void main() {
  String read(String rel) {
    final File f = File(rel);
    expect(f.existsSync(), true, reason: '找不到源文件：$rel');
    return f.readAsStringSync();
  }

  test('播放器 _initRemote 合集模式用后端的成员列表建 _episodes', () {
    final String src = read(
      'lib/src/pages/implementations/video_fushi_page.dart',
    );
    // 成员列表由后端持有（架构重构 H7）：widget 透传的成员进调用方交进来的远端后端，
    // 在线视频源入库集重开时成员来自 buildAnimeSourceLaunch（PR #1707）。成员判据、
    // 当前成员跟随的行为测试见 test/media/video/backend/video_playback_backend_test.dart。
    // 压掉空白比对，format 折行不影响。
    final String flat = src.replaceAll(RegExp(r'\s+'), '');
    expect(
      flat.contains('members:widget.remoteCollectionMembers,'),
      true,
      reason: '调用方交进来的远端后端应带上 widget 透传的合集成员',
    );
    expect(
      flat.contains('members:launch.members,'),
      true,
      reason: '在线源 / 媒体服务器入库集解析出的后端应带上 launch 的合集成员',
    );
    expect(
      src.contains(
        'Future<void> _initRemote(RemoteVideoPlaybackBackend remote)',
      ),
      true,
      reason: '_initRemote 按手里的远端后端起播',
    );
    final DartSource videoAst = DartSource.library(
      'lib/src/pages/implementations/video_fushi_page.dart',
    );
    final FunctionBody initBody = videoAst.body('_initRemote');
    // 合集模式下用成员建 _episodes（每成员一个 _PlaylistEpisodeRef）。
    final List<ForElement> membersLoops = <ForElement>[
      for (final ForElement loop in nodesOf<ForElement>(initBody))
        if (loop.forLoopParts case ForEachPartsWithDeclaration(
          iterable: final Expression iterable,
        ) when sameCode(iterable.toSource(), 'members'))
          loop,
    ];
    expect(membersLoops, isNotEmpty, reason: '合集模式应遍历成员建剧集列表');
    final ForElement membersLoop = membersLoops.first;
    final ForEachPartsWithDeclaration loopParts =
        membersLoop.forLoopParts as ForEachPartsWithDeclaration;
    final String memberVar = loopParts.loopVariable.name.lexeme;
    // BUG-5084：远端成员的剧集面板分栏用 host 下发的生效分栏（host 的手动分栏 /
    // 手动季集指定 / 父目录季号），不留空让面板按标题现场派生。
    // 条目由 _remoteMemberRef 构造（库里有行时以库行的手动分栏为先，没有才用 host 的）。
    final List<Expression> memberCalls = callsNamed(
      membersLoop,
      '_remoteMemberRef',
    );
    expect(memberCalls, isNotEmpty, reason: '合集模式每个成员应建一条选集条目');
    expect(
      sameCode(
        memberCalls.first.toSource(),
        '_remoteMemberRef($memberVar, rows[$memberVar.id])',
      ),
      isTrue,
      reason: '成员要带上它自己的库行',
    );
    final List<Expression> refCalls = callsNamed(
      videoAst.body('_remoteMemberRef'),
      '_PlaylistEpisodeRef',
    );
    expect(
      refCalls,
      isNotEmpty,
      reason: '_remoteMemberRef 应构造 _PlaylistEpisodeRef',
    );
    final Expression? sectionKeyArg = namedArgumentOf(
      refCalls.first,
      'sectionKey',
    );
    expect(
      sectionKeyArg != null &&
          sameCode(
            sectionKeyArg.toSource(),
            'row?.sectionKey ?? member.collectionGroupKey',
          ),
      isTrue,
      reason: '远端合集成员的 _PlaylistEpisodeRef 应带 host 下发的生效分栏（BUG-5084）',
    );
    final Statement activateStmt = singleStatement(
      initBody,
      'remote.activateMember(startIndex);',
    );
    expect(
      activateStmt.offset,
      greaterThan(membersLoop.end),
      reason: '建完列表把当前成员切到起播成员',
    );
  });

  test('播放器 _openRemoteEpisode 合集模式换成员 id + 切当前成员指针', () {
    final String src = read(
      'lib/src/pages/implementations/video_fushi_page.dart',
    );
    expect(
      src.contains('remote.activateMember(identity.listIndex);'),
      true,
      reason: '换集时应把当前成员指针切到目标成员',
    );
    expect(
      src.contains('streamEpisodeIndex'),
      true,
      reason: '合集成员各自单视频，episodeIndex 应恒 0（streamEpisodeIndex）',
    );
  });

  test('首页保留有序远端成员 → 播放器的透传接线（_openRemote）', () {
    // 封面卡形态（用户拍板 2026-07-22）后合集成员不再直接渲染在库页，旧「行内
    // itemBuilder 收集有序远端成员」的调用点随横排行退役；但 _openRemote /
    // _buildRemoteVideoCard 的成员透传参数必须保留（散卡远端播放 + 后续详情页
    // 接入远端成员的既定通道），删参即回退成「远端只认 host 下发 episodes」。
    final String src = read(
      'lib/src/pages/implementations/home_video_page.dart',
    );
    expect(
      src.contains('remoteCollectionMembers:'),
      true,
      reason: '_openRemote 应把合集成员透传给 neutralizedRemote',
    );
    expect(
      src.contains('List<RemoteVideoInfo>? collectionMembers'),
      true,
      reason: '_openRemote/_buildRemoteVideoCard 必须保留有序成员透传参数',
    );
  });
}
