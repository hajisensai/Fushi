import 'dart:typed_data';

import 'package:drift/drift.dart' show DatabaseConnection;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/mining_sentence_draft.dart';
import 'package:fushi/src/media/video/video_mining_text.dart';
import 'package:fushi/src/media/video/web_video_mine_snapshot.dart';
import 'package:fushi/src/mining/web_mine_queue_store.dart';
import 'package:fushi_anki/fushi_anki_core.dart'
    show MiningRequestOverrides, SubtitleTrackTexts;
import 'package:fushi_audio/fushi_audio.dart'
    show AudioCue, SubtitleCueStyle, SubtitleMarkup, SubtitleSpan;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/immersion_mine_payload.dart';

import '../../helpers/source_guard.dart';
import '../../pages/video_fushi_page_source_corpus.dart';

/// BUG-6490：聊天回放里查词制卡，句子必须是那条聊天，锚点字幕只给音画时间窗。
AudioCue _cue(int start, int end, String text) => AudioCue()
  ..bookKey = 'b'
  ..chapterHref = ''
  ..sentenceIndex = 0
  ..textFragmentId = ''
  ..text = text
  ..startMs = start
  ..endMs = end
  ..audioFileIndex = 0;

/// ASS 字幕：同起止、同 Style 的几条是一句（[simultaneousCueText] 的判据；无 Style 不合并）。
AudioCue _assCue(int start, int end, String text) =>
    _cue(start, end, text)
      ..markup = SubtitleMarkup(
        plainText: text,
        spans: const <SubtitleSpan>[],
        cueStyle: const SubtitleCueStyle(fontName: 'Default'),
      );

void main() {
  final AudioCue anchor = _cue(1000, 2000, '字幕の文');

  ({String sentence, String? cueSentence}) resolve({
    String lookup = 'チャットの文',
    VideoLookupTextOrigin origin = VideoLookupTextOrigin.chat,
    AudioCue? cue,
    List<AudioCue>? stream,
    MiningSentenceDraft? draft,
  }) => resolveVideoMiningText(
    lookupSentence: lookup,
    origin: origin,
    cue: cue,
    cueStream: stream ?? <AudioCue>[?cue],
    draft: draft ?? MiningSentenceDraft(),
  );

  group('resolveVideoMiningText', () {
    test('聊天查词：sentence 与 cueSentence 都是聊天文本，不是锚点字幕', () {
      expect(resolve(cue: anchor), (sentence: 'チャットの文', cueSentence: 'チャットの文'));
    });

    test('字幕查词：行为不变——句子是被点的字幕，cueSentence 是锚点整句', () {
      final AudioCue tapped = _assCue(1000, 2000, '字幕の文');
      final AudioCue other = _assCue(1000, 2000, '同時の行');
      final ({String sentence, String? cueSentence}) r = resolve(
        lookup: '字幕の文',
        origin: VideoLookupTextOrigin.subtitle,
        cue: tapped,
        stream: <AudioCue>[tapped, other],
      );
      expect(r.sentence, '字幕の文');
      expect(r.cueSentence, contains('字幕の文'));
      expect(r.cueSentence, contains('同時の行'));
    });

    test('没查过词就制卡：句子取锚点那句；没有锚点就是空', () {
      expect(
        resolve(
          lookup: '',
          origin: VideoLookupTextOrigin.subtitle,
          cue: anchor,
        ).sentence,
        '字幕の文',
      );
      expect(resolve(lookup: '', origin: VideoLookupTextOrigin.subtitle), (
        sentence: '',
        cueSentence: null,
      ));
    });
  });

  test('withVideoMiningSentence：已有句子优先，其余字段原样', () {
    expect(withVideoMiningSentence(<String, String>{'a': '1'}, '文'), {
      'a': '1',
      'sentence': '文',
    });
    expect(
      withVideoMiningSentence(<String, String>{'sentence': '手机'}, '文'),
      <String, String>{'sentence': '手机'},
    );
  });

  group('网页档一句卡的快照：直裁与入队是同一份', () {
    // 「不带句子音频」方案按钮的字段：句子照样是聊天。
    final Map<String, String> fields = MiningRequestOverrides.attach(
      <String, String>{'expression': '草'},
      const MiningRequestOverrides(omitAudio: true),
    );
    final ({String sentence, String? cueSentence}) text = resolve(cue: anchor);
    WebVideoMineSnapshot snapshot(String href) => WebVideoMineSnapshot(
      bookUid: 'uid',
      videoKey: 'k',
      href: href,
      documentTitle: 'T',
      fields: fields,
      sentence: text.sentence,
      cueSentence: text.cueSentence,
      subtitleTracks: const SubtitleTrackTexts(primary: '字幕の文'),
      speechSubtitle: Future<bool>.value(true),
      // 字幕延迟 +500ms：都已换到播放器轴。
      sentenceStartMs: 1500,
      sentenceEndMs: 2500,
      clipStartMs: 1400,
      clipEndMs: 2700,
      pageClip: Future<PageMediaClip?>.value(
        PageMediaClip(
          audio: Uint8List.fromList(<int>[1]),
          video: Uint8List.fromList(<int>[2]),
          mediaStartMs: 1000,
        ),
      ),
    );

    test('YouTube 直裁：聊天文本 + 含留白的窗', () async {
      final WebVideoMineSnapshot s = snapshot(
        'https://www.youtube.com/watch?v=dQw4w9WgXcQ',
      );
      final ImmersionMinePayload p = await s.directPayload(s.youtubeVideoId!);
      expect(p.sentence, 'チャットの文');
      expect(p.cueSentence, 'チャットの文');
      expect(p.subtitleTracks?.primary, '字幕の文');
      expect(p.speechSubtitle, isTrue);
      expect((p.clipStartMs, p.clipEndMs), (1400, 2700));
      expect(p.pageClip?.mediaStartMs, 1000, reason: '页面已缓冲的音画随直裁带上');
      expect(MiningRequestOverrides.readFrom(p.fields)?.omitAudio, isTrue);
    });

    test('先冻结、字段后到：句子与时间窗仍是冻结的，手改过的句子优先', () {
      final WebVideoMineSnapshot frozen = snapshot('https://x/1');
      final WebVideoMineSnapshot late = frozen.withFields(<String, String>{
        'expression': '草',
      });
      expect(late.sentence, 'チャットの文');
      expect(late.fields['expression'], '草');
      expect(late.sentenceStartMs, 1500);
      expect(
        frozen.withFields(<String, String>{'sentence': '手改'}).sentence,
        '手改',
      );
    });

    test('入队：聊天文本 + 未留白、已计入字幕延迟的窗', () async {
      final FushiDatabase db = FushiDatabase.forTesting(
        DatabaseConnection(NativeDatabase.memory()),
      );
      addTearDown(db.close);
      final WebMineQueueStore store = WebMineQueueStore(db);
      final WebVideoMineSnapshot s = snapshot('https://www.netflix.com/w/1');
      expect(s.youtubeVideoId, isNull);
      await s.enqueueTo(store);
      final WebMineQueueRow row = (await store.pending('uid')).single;
      expect(row.sentence, 'チャットの文');
      expect(row.cueSentence, 'チャットの文');
      expect((row.cueStartMs, row.cueEndMs), (1500, 2500));
      expect(row.speechSubtitle, isTrue);
      expect(
        MiningRequestOverrides.readFrom(
          decodeWebMineFields(row.fieldsJson),
        )?.omitAudio,
        isTrue,
      );
    });
  });

  group('接线', () {
    test('聊天查词以 chat 来源进 _lookupAt；复制当前句按来源取', () {
      final String src = readVideoFushiSource();
      expect(
        compactCode(methodBody(src, 'void _handleLiveChatLookup(')),
        contains('origin:VideoLookupTextOrigin.chat'),
      );
      expect(
        compactCode(methodBody(src, 'String _lookupSentenceText(')),
        contains('_lastLookupOrigin==VideoLookupTextOrigin.subtitle&&'),
      );
    });

    test('本机播放器与网页档的句子都出自 resolveVideoMiningText，不直接写锚点字幕', () {
      final String src = readVideoFushiSource();
      for (final String method in <String>[
        '_resolveVideoMiningRange(VideoPlayerController controller)',
        'Future<MinePopupResult> _onWebMineEntry(',
      ]) {
        final String body = compactCode(methodBody(src, method));
        expect(body, isNot(contains('cueSentence:cue.text')), reason: method);
        expect(body, isNot(contains('cue.text.trim()')), reason: method);
      }
      expect(
        compactCode(
          methodBody(src, 'Future<MinePopupResult> _onWebMineEntry('),
        ),
        allOf(
          contains('_webMiningInputs(fields)'),
          contains('_state._mineFieldsOnly(_withLookupSentence(fields))'),
        ),
      );
      // 两档都经同一个冻结函数取区间与文本。
      expect(
        compactCode(
          methodBody(src, '_VideoMiningInputs? _captureMiningInputs('),
        ),
        allOf(
          contains('_resolveVideoMiningRange(controller)'),
          contains('_videoMiningText(controller,anchor).sentence'),
        ),
      );
      expect(
        compactCode(src),
        contains('_state._updateFieldsOnly(note,_withLookupSentence(fields))'),
      );
    });
  });
}
