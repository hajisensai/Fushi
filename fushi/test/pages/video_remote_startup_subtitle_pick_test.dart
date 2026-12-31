import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/remote_subtitle_catalog.dart';
import 'package:fushi/src/sync/jellyfin_video_client.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart'
    show RemoteVideoEmbeddedSubtitleTrack;

import '../helpers/source_guard.dart';
import 'video_fushi_page_source_corpus.dart';

/// 反馈 wCQIR4Pvz9「Jellyfin 标为默认的字幕起播不显示」。
///
/// 根因：① `JellyfinApi.parseMediaSource` 构造字幕流时不读 `IsDefault`（音轨才读）；
/// ② 远端起播只认后端默认**外挂**字幕（`subtitleUrl`），内嵌轨只能手选——服务器标了
/// 默认的内嵌字幕永远不会自动挂上。
///
/// 拍板：app 字幕偏好优先，偏好未命中再用服务器默认标记。
/// [pickRemoteStartupSubtitleTrack] 是这条优先级的唯一判据；页面接线用源码守卫钉住
/// （播放页在 headless test 里起不了真播放器）。
RemoteVideoEmbeddedSubtitleTrack _track(
  int index, {
  String? language,
  String? title,
  bool isText = true,
  bool isDefault = false,
  bool isExternalFile = false,
}) => RemoteVideoEmbeddedSubtitleTrack(
  streamIndex: index,
  codec: isText ? 'subrip' : 'PGSSUB',
  language: language,
  title: title,
  isText: isText,
  isDefault: isDefault,
  isExternalFile: isExternalFile,
);

void main() {
  group('pickRemoteStartupSubtitleTrack', () {
    final List<RemoteVideoEmbeddedSubtitleTrack> tracks =
        <RemoteVideoEmbeddedSubtitleTrack>[
          _track(2, language: 'eng', title: 'English - SRT'),
          _track(
            3,
            language: 'jpn',
            title: 'Japanese - Default - ASS',
            isDefault: true,
          ),
          _track(4, language: 'chi', title: '简体中文 ASS'),
        ];

    test('偏好为空 → 服务器默认标记那条', () {
      expect(
        pickRemoteStartupSubtitleTrack(
          tracks,
          preferences: const <String>[],
        )?.streamIndex,
        3,
      );
    });

    test('偏好命中 → 压过服务器默认标记', () {
      expect(
        pickRemoteStartupSubtitleTrack(
          tracks,
          preferences: const <String>['chs'],
        )?.streamIndex,
        4,
      );
      expect(
        pickRemoteStartupSubtitleTrack(
          tracks,
          preferences: const <String>['english'],
        )?.streamIndex,
        2,
      );
    });

    test('偏好按条目顺序：第一条没命中就看第二条', () {
      expect(
        pickRemoteStartupSubtitleTrack(
          tracks,
          preferences: const <String>['kor', 'eng'],
        )?.streamIndex,
        2,
      );
    });

    test('偏好全不命中 → 回到服务器默认标记', () {
      expect(
        pickRemoteStartupSubtitleTrack(
          tracks,
          preferences: const <String>['kor'],
        )?.streamIndex,
        3,
      );
    });

    // 拍板卡 pr6061 选 b：本地视频严格，服务器标了默认的字幕照样显示（BUG-4383 不变）。
    test('音频语言先于服务器默认标记；都没命中时异语默认轨照样显示', () {
      final List<RemoteVideoEmbeddedSubtitleTrack> nonJapanese =
          <RemoteVideoEmbeddedSubtitleTrack>[
            _track(3, language: 'spa', title: 'Spanish'),
            _track(2, language: 'eng', title: 'English', isDefault: true),
            _track(4, language: 'chi', title: '简体中文'),
          ];
      for (final ({String target, String audio}) intent
          in <({String target, String audio})>[
            (target: '', audio: 'jpn'),
            (target: 'ja', audio: ''),
          ]) {
        expect(
          pickRemoteStartupSubtitleTrack(
            nonJapanese,
            preferences: const <String>[],
            languageTag: intent.target,
            audioLanguageTag: intent.audio,
          )?.streamIndex,
          2,
        );
      }
      expect(
        pickRemoteStartupSubtitleTrack(
          <RemoteVideoEmbeddedSubtitleTrack>[
            ...nonJapanese,
            _track(5, language: 'jpn'),
          ],
          preferences: const <String>[],
          audioLanguageTag: 'jpn',
        )?.streamIndex,
        5,
      );
    });

    test('双语轨：标的是中文、标题写着简日双语，日语片命中它而不是服务器默认的英语', () {
      expect(
        pickRemoteStartupSubtitleTrack(
          <RemoteVideoEmbeddedSubtitleTrack>[
            _track(2, language: 'eng', title: 'English', isDefault: true),
            _track(3, language: 'chi', title: '简日双语'),
          ],
          preferences: const <String>[],
          audioLanguageTag: 'jpn',
        )?.streamIndex,
        3,
      );
    });

    test('没偏好命中也没默认标记 → null（调用方落回后端默认外挂字幕）', () {
      expect(
        pickRemoteStartupSubtitleTrack(
          <RemoteVideoEmbeddedSubtitleTrack>[
            _track(2, language: 'eng'),
            _track(5, language: 'jpn', isExternalFile: true),
          ],
          preferences: const <String>['kor'],
        ),
        isNull,
      );
      expect(
        pickRemoteStartupSubtitleTrack(
          const <RemoteVideoEmbeddedSubtitleTrack>[],
          preferences: const <String>['jpn'],
        ),
        isNull,
      );
    });

    test('只挑能转文本的轨：图形轨即使标了默认 / 命中偏好也不自动挂', () {
      final List<RemoteVideoEmbeddedSubtitleTrack> graphic =
          <RemoteVideoEmbeddedSubtitleTrack>[
            _track(2, language: 'jpn', isText: false, isDefault: true),
            _track(3, language: 'eng'),
          ];
      expect(
        pickRemoteStartupSubtitleTrack(graphic, preferences: const <String>[]),
        isNull,
      );
      expect(
        pickRemoteStartupSubtitleTrack(
          graphic,
          preferences: const <String>['jpn', 'eng'],
        )?.streamIndex,
        3,
      );
    });

    test('偏好可按标题词命中（DisplayTitle 带语言全名，轨语言码缺失）', () {
      expect(
        pickRemoteStartupSubtitleTrack(
          <RemoteVideoEmbeddedSubtitleTrack>[
            _track(2, title: 'English SDH', isDefault: true),
            _track(3, title: 'Japanese Full'),
          ],
          preferences: const <String>['japanese'],
        )?.streamIndex,
        3,
      );
    });

    test('偏好命中外挂文件轨也可以（它同样在轨列表里、可下载）', () {
      expect(
        pickRemoteStartupSubtitleTrack(
          <RemoteVideoEmbeddedSubtitleTrack>[
            _track(2, language: 'eng', isDefault: true),
            _track(7, language: 'jpn', isExternalFile: true),
          ],
          preferences: const <String>['ja'],
        )?.streamIndex,
        7,
      );
    });
  });

  group('服务器默认标记的数据通路', () {
    test('Jellyfin MediaStreams 的 IsDefault 读进字幕流', () {
      final JellyfinMediaSource source = JellyfinApi.parseMediaSource(
        <String, Object?>{
          'Id': 'src',
          'MediaStreams': <Object?>[
            <String, Object?>{'Type': 'Video', 'Index': 0, 'Codec': 'h264'},
            <String, Object?>{
              'Type': 'Subtitle',
              'Index': 2,
              'Codec': 'subrip',
              'Language': 'eng',
              'IsExternal': false,
              'IsTextSubtitleStream': true,
            },
            <String, Object?>{
              'Type': 'Subtitle',
              'Index': 3,
              'Codec': 'ass',
              'Language': 'jpn',
              'IsDefault': true,
              'IsExternal': false,
              'IsTextSubtitleStream': true,
            },
          ],
        },
      );
      expect(
        source.subtitleStreams.map((JellyfinSubtitleStream s) => s.isDefault),
        <bool>[false, true],
      );
    });

    test('Jellyfin defaultAudioLanguageForItem 优先 IsDefault 音轨', () {
      final JellyfinMediaSource mediaSource = JellyfinApi.parseMediaSource(
        <String, Object?>{
          'Id': 'src1',
          'MediaStreams': <Object?>[
            <String, Object?>{
              'Type': 'Audio',
              'Index': 1,
              'Codec': 'aac',
              'Language': 'eng',
              'IsDefault': false,
            },
            <String, Object?>{
              'Type': 'Audio',
              'Index': 2,
              'Codec': 'flac',
              'Language': 'jpn',
              'IsDefault': true,
            },
          ],
        },
      );
      final JellyfinItem item = JellyfinItem(
        id: 'ep1',
        name: 'Ep 1',
        type: 'Episode',
        mediaSourceId: 'src1',
        mediaSources: <JellyfinMediaSource>[mediaSource],
      );
      expect(JellyfinVideoClient.defaultAudioLanguageForItem(item), 'jpn');
    });

    test('isDefault 过 JSON 往返与 copyWith 不丢（互联 wire）', () {
      final RemoteVideoEmbeddedSubtitleTrack round =
          RemoteVideoEmbeddedSubtitleTrack.fromJson(
            _track(3, language: 'jpn', isDefault: true).toJson(),
          );
      expect(round.isDefault, isTrue);
      expect(
        RemoteVideoEmbeddedSubtitleTrack.fromJson(_track(2).toJson()).isDefault,
        isFalse,
      );
      expect(
        _track(3, isDefault: true).copyWith(url: 'x').isDefault,
        isTrue,
        reason: 'copyWith（libmpv 回落换本地文件）不得丢默认标记',
      );
    });

    test('Jellyfin 客户端把 isDefault 交给播放页的轨', () {
      final String src = maskComments(
        File(
          'lib/src/sync/jellyfin_video_client.dart',
        ).readAsStringSync().replaceAll('\r\n', '\n'),
      );
      final int at = src.indexOf('RemoteVideoEmbeddedSubtitleTrack(');
      expect(at, greaterThan(-1));
      final int end = src.indexOf('\n        ),', at);
      expect(end, greaterThan(at));
      expect(src.substring(at, end).contains('isDefault: s.isDefault'), isTrue);
    });
  });

  // 拍板卡 pr6061 选 b：只有服务器标了默认的才不看语言。
  group('remoteFallbackSubtitleAllowedByLanguage', () {
    bool allowed(
      RemoteVideoEmbeddedSubtitleTrack? track, {
      List<String> preferences = const <String>[],
      String target = '',
      String audio = '',
    }) => remoteFallbackSubtitleAllowedByLanguage(
      track,
      preferences: preferences,
      languageTag: target,
      audioLanguageTag: audio,
    );

    test('没标默认又明确是别的语言 → 不自动显示，只列出', () {
      expect(allowed(_track(1, language: 'eng'), audio: 'jpn'), isFalse);
      expect(allowed(_track(1, language: 'eng'), target: 'ja'), isFalse);
      expect(
        allowed(_track(1, language: 'eng'), preferences: <String>['jpn']),
        isFalse,
      );
      expect(
        planRemoteBackendDefaultSubtitle(
          backendOffersDefault: true,
          selectionRestored: false,
          hasPreresolvedCues: false,
          languageAllowed: false,
        ),
        RemoteBackendDefaultSubtitlePlan.listOnly,
      );
    });

    test('服务器默认 / 语言命中 / 没标语言 / 双语 / 语言全未知 → 照旧显示', () {
      expect(
        allowed(_track(1, language: 'eng', isDefault: true), audio: 'jpn'),
        isTrue,
      );
      expect(allowed(_track(1, language: 'jpn'), audio: 'jpn'), isTrue);
      expect(allowed(_track(1), audio: 'jpn'), isTrue);
      expect(
        allowed(
          _track(1, language: 'chi', title: '简日双语'),
          audio: 'jpn',
        ),
        isTrue,
      );
      expect(allowed(_track(1, language: 'eng')), isTrue);
    });

    test('后端自己挑定的默认（互联 / 在线源 / 网址导入）不看语言', () {
      expect(allowed(null, target: 'ja'), isTrue);
    });
  });

  group('播放页接线（源码守卫）', () {
    late String load;
    setUpAll(() {
      final String src = maskComments(readVideoFushiSource());
      final int start = src.indexOf('Future<void> _loadRemoteStream(');
      expect(start, greaterThan(-1));
      final int end = src.indexOf('\n  }\n', start);
      load = src.substring(start, end);
    });

    test('没有持久化选择时才自动挑轨，偏好取主字幕语言偏好', () {
      final int prefsAt = load.indexOf('subtitlePreferences =');
      expect(prefsAt, greaterThan(-1));
      final int pickAt = load.indexOf('pickRemoteStartupSubtitleTrack(');
      expect(pickAt, greaterThan(-1));
      final int guardAt = load.lastIndexOf('persistedSub == null', pickAt);
      expect(guardAt, greaterThan(-1), reason: '持久化选择（含显式关闭）压过自动挑轨');
      expect(
        load.indexOf(
          'appModel.prefsRepo.videoSubtitlePreferredLanguages',
          prefsAt,
        ),
        inInclusiveRange(prefsAt, pickAt),
      );
      expect(
        load.indexOf('preferences: subtitlePreferences', pickAt),
        greaterThan(pickAt),
      );
      expect(
        load,
        contains('languageAllowed: remoteFallbackSubtitleAllowedByLanguage('),
      );
    });

    test('自动挑中的轨走 embedded:<n> 重放路径，且先于后端默认字幕计划', () {
      final int startupAt = load.indexOf('persistedSub ??');
      expect(startupAt, greaterThan(-1));
      final int branchAt = load.indexOf('if (startupSub != null)');
      expect(branchAt, greaterThan(startupAt));
      expect(
        load.indexOf('startupRef is SubtitleTrackEmbedded', branchAt),
        greaterThan(branchAt),
      );
      final int planAt = load.indexOf('planRemoteBackendDefaultSubtitle(');
      expect(planAt, greaterThan(branchAt));
      // 旧写法：重放分支只认持久化选择。
      expect(load.contains('if (persistedSub != null) {'), isFalse);
    });

    test('自动挑轨不写持久化选择', () {
      expect(load.contains('setRemoteSubtitleSource('), isFalse);
      // 服务器抽不出、起播后交 libmpv 回落时，_showRemoteEmbeddedTrackViaPlayer 只替
      // 用户的选择票写记忆：起播这一处必须给恢复票，自动挑中的轨不得被固化。
      final int fallbackAt = load.indexOf(
        '? _showRemoteEmbeddedTrackViaPlayer(',
      );
      expect(fallbackAt, greaterThan(-1));
      final int graphicAt = load.indexOf(
        ': _showRemoteGraphicTrackViaPlayer(',
        fallbackAt,
      );
      expect(graphicAt, greaterThan(fallbackAt));
      expect(
        load
            .substring(fallbackAt, graphicAt)
            .contains('ticket: restoring.primary'),
        isTrue,
      );
    });
  });
}
