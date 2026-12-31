// Xt3RCTPKhX：远端视频字幕的状态模型——后端默认字幕（`_remoteSubtitlePath`）与本机
// 落盘字幕档（按集持久化）是两份互不覆盖的真相；主 / 副字幕菜单与手机遥控字幕列表
// 统一经 remoteSubtitleFileEntries 拼行。
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/video_subtitle_source.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart'
    show RemoteVideoSidecarSubtitle;
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/media/video/remote_subtitle_catalog.dart';

SubtitleSource _local(String path) =>
    SubtitleSource.external(externalPath: path, label: path.split('/').last);

/// 「持久化值能否按路径直接重放」（原 `isImportedExternalSubtitlePath`）：
/// [SubtitleTrackFile] 且扩展名可解析。
bool replayableSubtitleFile(String? persisted) =>
    switch (SubtitleTrackRef.parse(persisted)) {
      SubtitleTrackFile(:final bool hasParseableExtension) =>
        hasParseableExtension,
      _ => false,
    };

void main() {
  group('remoteSubtitleFileEntries', () {
    test('后端默认字幕一行（不可删）+ 每个本机档一行（可删）', () {
      final List<RemoteSubtitleFileEntry> rows = remoteSubtitleFileEntries(
        backendDefaultPath: '/tmp/host_ep1.srt',
        localFiles: <SubtitleSource>[
          _local('/docs/video_subtitles/a.srt'),
          _local('/docs/video_subtitles/b.ass'),
        ],
      );
      expect(
        rows.map((RemoteSubtitleFileEntry e) => e.kind),
        <RemoteSubtitleFileKind>[
          RemoteSubtitleFileKind.backendDefault,
          RemoteSubtitleFileKind.localFile,
          RemoteSubtitleFileKind.localFile,
        ],
      );
      expect(rows.first.deletable, isFalse);
      expect(
        rows.skip(1).every((RemoteSubtitleFileEntry e) => e.deletable),
        isTrue,
      );
    });

    test('后端默认与本机档同路径：只留可删的本机行（此前反过来，删不掉）', () {
      final List<RemoteSubtitleFileEntry> rows = remoteSubtitleFileEntries(
        backendDefaultPath: '/docs/video_subtitles/a.srt',
        localFiles: <SubtitleSource>[_local('/docs/video_subtitles/a.srt')],
      );
      expect(rows, hasLength(1));
      expect(rows.single.kind, RemoteSubtitleFileKind.localFile);
      expect(rows.single.local, isNotNull);
    });

    // 反馈 -CaVsioFhG：host 上一集有多条外挂字幕，菜单此前只出默认那一条。
    group('互联 host 的全部外挂字幕', () {
      const List<RemoteVideoSidecarSubtitle> sidecars =
          <RemoteVideoSidecarSubtitle>[
            RemoteVideoSidecarSubtitle(
              fileName: 'ep01.ja.srt',
              format: 'srt',
              language: 'ja',
              isDefault: true,
            ),
            RemoteVideoSidecarSubtitle(
              fileName: 'ep01.zh.ass',
              format: 'ass',
              language: 'zh',
            ),
            RemoteVideoSidecarSubtitle(fileName: 'ep01.en.vtt', format: 'vtt'),
          ];

      test('默认那条已下到本地：默认行 + 其余每条一行，全部标后端来源、不可删', () {
        final List<RemoteSubtitleFileEntry> rows = remoteSubtitleFileEntries(
          backendDefaultPath: '/tmp/fushi_remote_ep01.ja.srt',
          localFiles: <SubtitleSource>[_local('/docs/video_subtitles/a.srt')],
          hostSidecars: sidecars,
        );
        expect(
          rows.map((RemoteSubtitleFileEntry e) => e.kind),
          <RemoteSubtitleFileKind>[
            RemoteSubtitleFileKind.backendDefault,
            RemoteSubtitleFileKind.hostSidecar,
            RemoteSubtitleFileKind.hostSidecar,
            RemoteSubtitleFileKind.localFile,
          ],
        );
        final List<RemoteSubtitleFileEntry> host = rows
            .where((RemoteSubtitleFileEntry e) => e.fromBackend)
            .toList();
        expect(host, hasLength(3));
        expect(host.every((RemoteSubtitleFileEntry e) => !e.deletable), isTrue);
        expect(
          rows
              .where(
                (RemoteSubtitleFileEntry e) =>
                    e.kind == RemoteSubtitleFileKind.hostSidecar,
              )
              .map((RemoteSubtitleFileEntry e) => e.label),
          <String>['ep01.zh.ass', 'ep01.en.vtt'],
        );
      });

      test('默认那条还没下到本地：每条（含默认）都成行，选择编码按文件名', () {
        final List<RemoteSubtitleFileEntry> rows = remoteSubtitleFileEntries(
          backendDefaultPath: null,
          localFiles: const <SubtitleSource>[],
          hostSidecars: sidecars,
        );
        expect(rows, hasLength(3));
        expect(
          rows.every(
            (RemoteSubtitleFileEntry e) =>
                e.kind == RemoteSubtitleFileKind.hostSidecar && e.fromBackend,
          ),
          isTrue,
        );
        expect(rows.map((RemoteSubtitleFileEntry e) => e.path), <String>[
          'hostsidecar:ep01.ja.srt',
          'hostsidecar:ep01.zh.ass',
          'hostsidecar:ep01.en.vtt',
        ]);
        expect(rows.first.hostSidecar, same(sidecars.first));
      });

      test('选择编码往返：找回同一条；host 已没有 / 不是该编码 → null', () {
        final String key = SubtitleTrackHostSidecar('ep01.zh.ass').persisted;
        expect(
          (SubtitleTrackRef.parse(key) is SubtitleTrackHostSidecar),
          isTrue,
        );
        expect(remoteHostSidecarForSource(key, sidecars), same(sidecars[1]));
        expect(
          remoteHostSidecarForSource(
            SubtitleTrackHostSidecar('gone.srt').persisted,
            sidecars,
          ),
          isNull,
        );
        expect(remoteHostSidecarForSource('embedded:2', sidecars), isNull);
        expect(remoteHostSidecarForSource(null, sidecars), isNull);
      });

      test('默认档下好后并进默认行：选中态仍认 host 默认外挂字幕的选择编码', () {
        final List<RemoteSubtitleFileEntry> rows = remoteSubtitleFileEntries(
          backendDefaultPath: '/tmp/fushi_remote_ep01.ja.srt',
          localFiles: const <SubtitleSource>[],
          hostSidecars: sidecars,
        );
        final RemoteSubtitleFileEntry def = rows.first;
        expect(def.kind, RemoteSubtitleFileKind.backendDefault);
        expect(def.isSelectedBy('/tmp/fushi_remote_ep01.ja.srt'), isTrue);
        expect(
          def.isSelectedBy(SubtitleTrackHostSidecar('ep01.ja.srt').persisted),
          isTrue,
        );
        expect(
          def.isSelectedBy(SubtitleTrackHostSidecar('ep01.zh.ass').persisted),
          isFalse,
        );
        expect(def.isSelectedBy(null), isFalse);
        final RemoteSubtitleFileEntry zh = rows[1];
        expect(
          zh.isSelectedBy(SubtitleTrackHostSidecar('ep01.zh.ass').persisted),
          isTrue,
        );
        expect(
          zh.isSelectedBy(SubtitleTrackHostSidecar('ep01.ja.srt').persisted),
          isFalse,
        );
      });

      test('选择编码不是本机文件路径：不会被当成导入档去按路径重放', () {
        final String key = SubtitleTrackHostSidecar('ep01.ja.srt').persisted;
        expect((SubtitleTrackRef.parse(key) is SubtitleTrackFile), isFalse);
        expect(replayableSubtitleFile(key), isFalse);
      });
    });

    test('无后端默认字幕时不出「服务端字幕」行', () {
      final List<RemoteSubtitleFileEntry> rows = remoteSubtitleFileEntries(
        backendDefaultPath: null,
        localFiles: <SubtitleSource>[_local('/docs/video_subtitles/a.srt')],
      );
      expect(
        rows.where(
          (RemoteSubtitleFileEntry e) =>
              e.kind == RemoteSubtitleFileKind.backendDefault,
        ),
        isEmpty,
      );
    });
  });

  group('按集持久化的本机档列表', () {
    test('登记新的在前、按路径去重；移除只去掉那一条', () {
      List<String> paths = const <String>[];
      paths = addRemoteLocalSubtitleFile(paths, '/s/a.srt');
      paths = addRemoteLocalSubtitleFile(paths, '/s/b.srt');
      paths = addRemoteLocalSubtitleFile(paths, '/s/a.srt');
      expect(paths, <String>['/s/a.srt', '/s/b.srt']);
      expect(removeRemoteLocalSubtitleFile(paths, '/s/a.srt'), <String>[
        '/s/b.srt',
      ]);
    });

    test('重建只留磁盘上还在的档，顺序保持', () {
      final List<SubtitleSource> restored = restoreRemoteLocalSubtitleFiles(
        const <String>['/s/a.srt', '/s/gone.srt', '/s/b.srt', ''],
        exists: (String path) => path != '/s/gone.srt',
      );
      expect(restored.map((SubtitleSource s) => s.externalPath), <String>[
        '/s/a.srt',
        '/s/b.srt',
      ]);
    });

    test('PreferencesRepository 跨实例记住、按集隔离、空列表删 key', () async {
      final FushiDatabase db = FushiDatabase.forTesting(
        DatabaseConnection(NativeDatabase.memory()),
      );
      addTearDown(db.close);
      final PreferencesRepository repo = PreferencesRepository(db);
      await repo.loadFromDb();
      addTearDown(repo.dispose);

      expect(repo.remoteSubtitleFiles('bk', episodeIndex: 1), isEmpty);
      await repo.setRemoteSubtitleFiles('bk', 1, <String>[
        '/s/a.srt',
        '/s/b.srt',
      ]);
      await repo.setRemoteSubtitleFiles('bk', 2, <String>['/s/c.srt']);

      final PreferencesRepository reloaded = PreferencesRepository(db);
      await reloaded.loadFromDb();
      addTearDown(reloaded.dispose);
      expect(reloaded.remoteSubtitleFiles('bk', episodeIndex: 1), <String>[
        '/s/a.srt',
        '/s/b.srt',
      ], reason: '切走再切回 / 退出重进要能重建本集下过的全部字幕');
      expect(reloaded.remoteSubtitleFiles('bk', episodeIndex: 2), <String>[
        '/s/c.srt',
      ]);

      await reloaded.setRemoteSubtitleFiles('bk', 1, const <String>[]);
      expect(reloaded.remoteSubtitleFiles('bk', episodeIndex: 1), isEmpty);
      expect(reloaded.remoteSubtitleFiles('bk', episodeIndex: 2), isNotEmpty);
    });
  });

  group('播放页接线（源码守卫）', () {
    final String page = File(
      'lib/src/pages/implementations/video_fushi_page.dart',
    ).readAsStringSync();
    final String subtitle = File(
      'lib/src/pages/implementations/video_fushi/subtitle.part.dart',
    ).readAsStringSync();
    final String remote = File(
      'lib/src/pages/implementations/video_fushi/playback_remote.part.dart',
    ).readAsStringSync();

    String loadRemoteEpisodeBody() {
      final int start = page.indexOf('Future<void> _loadRemoteStream(');
      expect(start, greaterThanOrEqualTo(0));
      final int end = page.indexOf('_separatedAudio.runLoad', start);
      expect(end, greaterThan(start));
      return page.substring(start, end);
    }

    test('换集 / 重进从持久化重建本机档列表，不再清空了事；后端默认槽先清空', () {
      final String body = loadRemoteEpisodeBody();
      // 后端默认槽随新一程的本集状态（VideoEpisodeState）从空起，不再手写清空：换集
      // 由 [_openRemoteEpisode] 开新一程再交给 [_loadRemoteStream]。
      final int openAt = page.indexOf('Future<void> _openRemoteEpisode(');
      expect(openAt, greaterThanOrEqualTo(0));
      final int openEnd = page.indexOf('await _loadRemoteStream(', openAt);
      expect(openEnd, greaterThan(openAt));
      expect(
        page.substring(openAt, openEnd).replaceAll(RegExp(r'\s+'), ''),
        contains(
          '_episodeSlot.open(identity,exit:exit,sameEpisode:sameEpisode,);',
        ),
      );
      expect(body.contains('remoteSubtitlePath = null;'), isFalse);
      final String compact = body.replaceAll(RegExp(r'\s+'), '');
      const String restore =
          'finalList<SubtitleSource>restoredLocalSubtitles=await_subtitleStore.restoreLocalFiles(identity.progressKey);';
      const String staleGate = 'if(!seq.isCurrent||!mounted)return;';
      const String assign = '.importedSubtitleSources=restoredLocalSubtitles;';
      final int restoreAt = compact.indexOf(restore);
      expect(restoreAt, greaterThanOrEqualTo(0), reason: '按本集持久化重建');
      // 作废门必须夹在 await 与落列表之间：快速连切时较早那集的 `File.exists` 可能晚回，
      // 先落再判会把它那集的档覆盖到当前集列表上。
      final int gateAt = compact.indexOf(staleGate, restoreAt);
      expect(gateAt, greaterThan(restoreAt));
      expect(compact.indexOf(assign, gateAt), greaterThan(gateAt));
      expect(
        compact.contains('.importedSubtitleSources=await'),
        isFalse,
        reason: '不得在集序号校验之前直接落列表',
      );
      expect(
        body.contains('.importedSubtitleSources = const <SubtitleSource>[];'),
        isFalse,
      );
    });

    test('重放上次选的本机档不写进后端默认槽（不再变成删不掉的「服务端字幕」行）', () {
      final String body = loadRemoteEpisodeBody();
      expect(body.contains('remoteSubtitlePath = persistedSub;'), isFalse);
      // 唯一保留的写入点是后端默认字幕下载分支。
      expect(
        'remoteSubtitlePath = '.allMatches(body).length,
        1,
        reason: '只有后端默认字幕下载这一处写入',
      );
      expect(body, contains('t.video_subtitle_restore_failed('));
    });

    test('主 / 副字幕菜单与手机遥控列表都走同一份行模型，不再各自按路径去重', () {
      expect(
        '_remoteSubtitleFileRows'.allMatches(subtitle).length,
        greaterThanOrEqualTo(3),
      );
      expect(remote, contains('_state._remoteSubtitleFileRows'));
      expect(
        subtitle.contains('!sameExternalSubtitlePathForMenu(source, hostSub)'),
        isFalse,
      );
      expect(
        remote.contains('sameExternalSubtitlePathForMenu(source, hostSub)'),
        isFalse,
      );
    });

    test('登记 / 删除本机档同步写按集持久化列表', () {
      final String compact = subtitle.replaceAll(RegExp(r'\s+'), '');
      // 落点（远端写偏好、本机库书不记）由后端的字幕存取策略定，见
      // video_subtitle_store_test。
      expect(
        compact,
        contains(
          '_rememberLocalSubtitleFile(_currentProgressKey,path,add:true)',
        ),
      );
      expect(
        compact,
        contains(
          '_rememberLocalSubtitleFile(_progressKeyOf(session),path,add:false)',
        ),
      );
    });
  });
}
