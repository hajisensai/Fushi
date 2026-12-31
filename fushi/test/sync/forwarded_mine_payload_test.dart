import 'dart:convert';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:fushi_anki/fushi_anki_core.dart' show SubtitleTrackTexts;
import 'package:fushi_engine/sync/forwarded_mine_payload.dart';

/// 互联「制卡到服务端」转发载体的序列化守卫。核心不变式：
/// * rawPayloadJson + context 文本 + 四类媒体字节能完整 round-trip；
/// * 单个媒体 base64 坏了只降级为 null，绝不因此把整个请求抛掉（只有 rawPayloadJson 缺失
///   才是真正的坏请求 → FormatException → 400）。
void main() {
  group('ForwardedMinePayload', () {
    test('synchronized video wire flag preserves one media payload', () {
      final payload = ForwardedMinePayload(
        rawPayloadJson: '{}',
        sentence: 's',
        synchronizedVideo: true,
        originalSentenceAudioMissed: true,
        coverBytes: Uint8List.fromList(<int>[1]),
        coverExt: 'mp4',
        sentenceAudioBytes: Uint8List.fromList(<int>[1]),
        sentenceAudioExt: 'mp4',
      );
      final json = payload.toJson();
      expect(json['synchronizedVideo'], isTrue);
      expect(json.containsKey('sentenceAudioBase64'), isFalse);
      expect(json.containsKey('sentenceAudioExt'), isFalse);
      final parsed = ForwardedMinePayload.fromJson(json);
      expect(parsed.synchronizedVideo, isTrue);
      expect(parsed.originalSentenceAudioMissed, isTrue);
      expect(parsed.coverBytes, <int>[1]);
      expect(parsed.sentenceAudioBytes, isNull);
    });

    test('web source url round-trips; older peers omit it', () {
      const ForwardedMinePayload p = ForwardedMinePayload(
        rawPayloadJson: '{}',
        sentence: 's',
        documentTitle: 'Page',
        sourceUrl: 'https://example.com/a?b=1',
      );
      final Map<String, dynamic> j =
          jsonDecode(jsonEncode(p.toJson())) as Map<String, dynamic>;
      expect(j['sourceUrl'], 'https://example.com/a?b=1');
      expect(
        ForwardedMinePayload.fromJson(j).sourceUrl,
        'https://example.com/a?b=1',
      );
      const ForwardedMinePayload legacy = ForwardedMinePayload(
        rawPayloadJson: '{}',
        sentence: 's',
      );
      expect(legacy.toJson().containsKey('sourceUrl'), isFalse);
      expect(ForwardedMinePayload.fromJson(legacy.toJson()).sourceUrl, isNull);
    });

    test(
      'older peers omit synchronized video and retain independent audio',
      () {
        const payload = ForwardedMinePayload(
          rawPayloadJson: '{}',
          sentence: 's',
        );
        final json = payload.toJson();
        expect(json.containsKey('synchronizedVideo'), isFalse);
        expect(json.containsKey('originalSentenceAudioMissed'), isFalse);
        expect(ForwardedMinePayload.fromJson(json).synchronizedVideo, isFalse);
      },
    );

    test('全字段（含四类媒体字节）round-trip', () {
      final ForwardedMinePayload p = ForwardedMinePayload(
        rawPayloadJson: '{"expression":"猫"}',
        sentence: '猫がいる',
        cueSentence: 'cue',
        documentTitle: 'Book',
        sentenceOffset: 42,
        source: 'book',
        bookTitleTag: 'Book_tag',
        clipStartMs: 12345,
        clipEndMs: 67890,
        coverBytes: Uint8List.fromList(<int>[1, 2, 3]),
        coverExt: 'jpg',
        sentenceAudioBytes: Uint8List.fromList(<int>[4, 5]),
        sentenceAudioExt: 'aac',
        wordAudioBytes: Uint8List.fromList(<int>[6]),
        wordAudioExt: 'mp3',
        dictionaryMedia: <ForwardedDictMedia>[
          ForwardedDictMedia(
            dictionary: '明鏡',
            path: 'a/b.svg',
            bytes: Uint8List.fromList(<int>[7, 8]),
          ),
        ],
      );

      final Map<String, dynamic> j =
          jsonDecode(jsonEncode(p.toJson())) as Map<String, dynamic>;
      final ForwardedMinePayload r = ForwardedMinePayload.fromJson(j);

      expect(r.rawPayloadJson, p.rawPayloadJson);
      expect(r.sentence, '猫がいる');
      expect(r.cueSentence, 'cue');
      expect(r.documentTitle, 'Book');
      expect(r.sentenceOffset, 42);
      expect(r.source, 'book');
      expect(r.bookTitleTag, 'Book_tag');
      expect(r.clipStartMs, 12345);
      expect(r.clipEndMs, 67890);
      expect(r.coverBytes, <int>[1, 2, 3]);
      expect(r.coverExt, 'jpg');
      expect(r.sentenceAudioBytes, <int>[4, 5]);
      expect(r.sentenceAudioExt, 'aac');
      expect(r.wordAudioBytes, <int>[6]);
      expect(r.wordAudioExt, 'mp3');
      expect(r.dictionaryMedia.single.dictionary, '明鏡');
      expect(r.dictionaryMedia.single.path, 'a/b.svg');
      expect(r.dictionaryMedia.single.bytes, <int>[7, 8]);
    });

    test('片段时间窗：不带两键的旧对端 → 解析成 null，卡照建', () {
      // 服务端渲染 `{clip-timestamp}` 时两端 null → 空串（唯一有效性判据在
      // AnkiHandlebarRenderer.formatClipTimestamp）。旧版本对端不发这两个键，
      // 解析必须落 null 而不是 0/抛异常——否则整条远端制卡请求挂掉。
      final ForwardedMinePayload r = ForwardedMinePayload.fromJson(
        <String, dynamic>{
          'rawPayloadJson': '{"expression":"猫"}',
          'sentence': 'x',
        },
      );
      expect(r.clipStartMs, isNull);
      expect(r.clipEndMs, isNull);
    });

    test('片段时间窗：null 时不写进 wire（旧服务端不会收到多余键）', () {
      const ForwardedMinePayload p = ForwardedMinePayload(
        rawPayloadJson: '{"expression":"猫"}',
        sentence: '猫がいる',
      );
      final Map<String, dynamic> j = p.toJson();
      expect(j.containsKey('clipStartMs'), isFalse);
      expect(j.containsKey('clipEndMs'), isFalse);
    });

    test('片段时间窗：0 起点是有效值，必须照发不误当缺失', () {
      // `if (clipStartMs != null)` 而不是真值判断——0ms 起点（从头截的片段）
      // 是完全合法的窗口起点，被吞掉会让卡上时间窗错位。
      const ForwardedMinePayload p = ForwardedMinePayload(
        rawPayloadJson: '{}',
        sentence: 's',
        clipStartMs: 0,
        clipEndMs: 4200,
      );
      final Map<String, dynamic> j = p.toJson();
      expect(j['clipStartMs'], 0);
      expect(j['clipEndMs'], 4200);
      final ForwardedMinePayload r = ForwardedMinePayload.fromJson(
        jsonDecode(jsonEncode(j)) as Map<String, dynamic>,
      );
      expect(r.clipStartMs, 0);
      expect(r.clipEndMs, 4200);
    });

    test('rawPayloadJson 缺失/空 → FormatException（真正的坏请求）', () {
      expect(
        () => ForwardedMinePayload.fromJson(<String, dynamic>{'sentence': 'x'}),
        throwsFormatException,
      );
      expect(
        () => ForwardedMinePayload.fromJson(<String, dynamic>{
          'rawPayloadJson': '',
        }),
        throwsFormatException,
      );
    });

    test('坏 base64 媒体降级为 null，不抛', () {
      final ForwardedMinePayload r = ForwardedMinePayload.fromJson(
        <String, dynamic>{
          'rawPayloadJson': '{}',
          'coverBase64': '!!!not base64!!!',
        },
      );
      expect(r.coverBytes, isNull);
    });

    test('无字节的词典媒体条目被过滤掉', () {
      final ForwardedMinePayload r = ForwardedMinePayload.fromJson(
        <String, dynamic>{
          'rawPayloadJson': '{}',
          'dictionaryMedia': <dynamic>[
            <String, dynamic>{'path': 'a.svg'}, // 无 base64 → 丢弃
            <String, dynamic>{
              'path': 'b.svg',
              'base64': base64Encode(<int>[1]),
            },
          ],
        },
      );
      expect(r.dictionaryMedia.length, 1);
      expect(r.dictionaryMedia.single.path, 'b.svg');
    });

    test('sanitizeExt 剥分隔符、截断、空/非串回 null', () {
      expect(ForwardedMinePayload.sanitizeExt('JPG'), 'jpg');
      expect(ForwardedMinePayload.sanitizeExt('../etc'), 'etc');
      expect(ForwardedMinePayload.sanitizeExt('a' * 20), 'a' * 8);
      expect(ForwardedMinePayload.sanitizeExt(''), isNull);
      expect(ForwardedMinePayload.sanitizeExt(123), isNull);
    });

    test('speechSubtitle 往返；false 与老对端都不带键', () {
      const ForwardedMinePayload on = ForwardedMinePayload(
        rawPayloadJson: '{}',
        sentence: 's',
        speechSubtitle: true,
      );
      expect(ForwardedMinePayload.fromJson(on.toJson()).speechSubtitle, isTrue);
      const ForwardedMinePayload off = ForwardedMinePayload(
        rawPayloadJson: '{}',
        sentence: 's',
      );
      expect(off.toJson().containsKey('speechSubtitle'), isFalse);
      expect(
        ForwardedMinePayload.fromJson(off.toJson()).speechSubtitle,
        isFalse,
      );
    });

    test('nsfwCover 往返；false 与老对端都不带键', () {
      const ForwardedMinePayload on = ForwardedMinePayload(
        rawPayloadJson: '{}',
        sentence: 's',
        nsfwCover: true,
      );
      expect(ForwardedMinePayload.fromJson(on.toJson()).nsfwCover, isTrue);
      const ForwardedMinePayload off = ForwardedMinePayload(
        rawPayloadJson: '{}',
        sentence: 's',
      );
      expect(off.toJson().containsKey('nsfwCover'), isFalse);
      expect(ForwardedMinePayload.fromJson(off.toJson()).nsfwCover, isFalse);
    });

    test('要遮住的封面不走旧主机认识的键（旧主机不落没遮的原图），新主机读得到', () {
      final Uint8List cover = Uint8List.fromList(<int>[1, 2, 3]);
      Map<String, dynamic> wire({required bool nsfw}) => ForwardedMinePayload(
        rawPayloadJson: '{}',
        sentence: 's',
        nsfwCover: nsfw,
        coverBytes: cover,
        coverExt: 'jpg',
      ).toJson();
      expect(wire(nsfw: true).containsKey('coverBase64'), isFalse);
      expect(wire(nsfw: false).containsKey('nsfwCoverBase64'), isFalse);
      for (final bool nsfw in <bool>[true, false]) {
        final ForwardedMinePayload back = ForwardedMinePayload.fromJson(
          wire(nsfw: nsfw),
        );
        expect(back.nsfwCover, nsfw);
        expect(back.coverBytes, cover);
      }
    });

    test('toJson 省略空的可选字段（体积/向后兼容）', () {
      const ForwardedMinePayload p = ForwardedMinePayload(
        rawPayloadJson: '{}',
        sentence: '',
      );
      final Map<String, dynamic> j = p.toJson();
      expect(j.containsKey('coverBase64'), isFalse);
      expect(j.containsKey('dictionaryMedia'), isFalse);
      expect(j.containsKey('source'), isFalse);
      expect(j.containsKey('cueSentence'), isFalse);
    });

    // 制卡位置文本（反馈 MhQHXQI-sB：写进 MiscInfo，不再是 `chars_12345` 标签）：小说
    // 阅读器按界面语言格式化好，经互联转发到主机端由 buildMinedFields 写进 MiscInfo。
    // 撤掉 forwarded_mine_payload.dart 里
    // `if (charPositionText != null) 'charPositionText': charPositionText`
    // 或 fromJson 的 `charPositionText: json['charPositionText'] as String?`
    // 任一行，这几条里就有红的。
    test('主 / 副字幕原文（反馈 di6Ket2Np7）：往返原样；旧对端不发 = null；空时不写键', () {
      const ForwardedMinePayload p = ForwardedMinePayload(
        rawPayloadJson: '{"expression":"猫"}',
        sentence: '猫がいる',
        subtitleTracks: SubtitleTrackTexts(primary: '猫がいる', secondary: '有猫'),
        subtitleTimings: '[{"text":"猫がいる","start":0.0,"end":1.5}]',
      );
      final ForwardedMinePayload r = ForwardedMinePayload.fromJson(
        jsonDecode(jsonEncode(p.toJson())) as Map<String, dynamic>,
      );
      expect(
        r.subtitleTracks,
        const SubtitleTrackTexts(primary: '猫がいる', secondary: '有猫'),
      );
      expect(
        ForwardedMinePayload.fromJson(<String, dynamic>{
          'rawPayloadJson': '{}',
          'sentence': 'x',
        }).subtitleTracks,
        isNull,
      );
      const ForwardedMinePayload empty = ForwardedMinePayload(
        rawPayloadJson: '{}',
        sentence: '',
        subtitleTracks: SubtitleTrackTexts(),
      );
      expect(empty.toJson().containsKey('subtitleTracks'), isFalse);
      expect(empty.toJson().containsKey('subtitleTimings'), isFalse);
      expect(r.subtitleTimings, p.subtitleTimings);
    });

    test('系列名（出处「系列 → 集」，反馈 MCJLSBR5Wg）：往返原样；旧对端不发 = null；null 不写键', () {
      const ForwardedMinePayload p = ForwardedMinePayload(
        rawPayloadJson: '{"expression":"猫"}',
        sentence: '猫がいる',
        seriesTitle: 'RWBY',
      );
      final ForwardedMinePayload r = ForwardedMinePayload.fromJson(
        jsonDecode(jsonEncode(p.toJson())) as Map<String, dynamic>,
      );
      expect(r.seriesTitle, 'RWBY');
      expect(
        ForwardedMinePayload.fromJson(<String, dynamic>{
          'rawPayloadJson': '{}',
          'sentence': 'x',
        }).seriesTitle,
        isNull,
      );
      const ForwardedMinePayload none = ForwardedMinePayload(
        rawPayloadJson: '{}',
        sentence: '',
      );
      expect(none.toJson().containsKey('seriesTitle'), isFalse);
    });

    test('制卡位置：round-trip 原样往返', () {
      const ForwardedMinePayload p = ForwardedMinePayload(
        rawPayloadJson: '{"expression":"猫"}',
        sentence: '猫がいる',
        charPositionText: '制卡位置：第 12345 字',
      );
      final ForwardedMinePayload r = ForwardedMinePayload.fromJson(
        jsonDecode(jsonEncode(p.toJson())) as Map<String, dynamic>,
      );
      expect(r.charPositionText, '制卡位置：第 12345 字');
    });

    test('制卡位置：旧对端不发这个键 → 解析成 null，卡照建', () {
      // 主机端收到 null 就不写 MiscInfo 位置——绝不能因为对端版本旧
      // 就把整条远端制卡请求抛掉（对齐 clipStartMs/clipEndMs 的同一条纪律）。
      final ForwardedMinePayload r = ForwardedMinePayload.fromJson(
        <String, dynamic>{
          'rawPayloadJson': '{"expression":"猫"}',
          'sentence': 'x',
        },
      );
      expect(r.charPositionText, isNull);
    });

    test('制卡位置：null 时不写进 wire（旧服务端不会收到多余键）', () {
      const ForwardedMinePayload p = ForwardedMinePayload(
        rawPayloadJson: '{}',
        sentence: '',
      );
      expect(p.toJson().containsKey('charPositionText'), isFalse);
    });

    test('制卡位置：不复用旧 wire 键 charPositionTag（两个方向都不碰）', () {
      // 旧版接收端把 `charPositionTag` 的值当 Anki 标签打：新发送端往这个键里塞一句
      // 位置文本，旧主机上就会长出「制卡位置：第_1_字」这种垃圾标签。旧发送端送来的
      // `chars_12345` 标签字面量也不再读——位置已经不进标签。
      const ForwardedMinePayload p = ForwardedMinePayload(
        rawPayloadJson: '{}',
        sentence: '',
        charPositionText: '制卡位置：第 1 字',
      );
      expect(p.toJson().containsKey('charPositionTag'), isFalse);
      final ForwardedMinePayload legacy =
          ForwardedMinePayload.fromJson(<String, dynamic>{
            'rawPayloadJson': '{"expression":"猫"}',
            'sentence': 'x',
            'charPositionTag': 'chars_12345',
          });
      expect(legacy.charPositionText, isNull);
    });
  });
}
