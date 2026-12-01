import 'package:fushi_cli/subtitle_track_ref.dart';
import 'package:test/test.dart';

/// H3 `SubtitleTrackRefCodec`：冻结编码与类型互转，对现存持久化值完全向后兼容
/// （含历史 bug 写出的畸形值），往返不丢。
void main() {
  group('decode：现存编码逐态', () {
    test('null / 空串 / 纯空白 = 无偏好（不是关闭）', () {
      expect(SubtitleTrackRef.parse(null), isNull);
      expect(SubtitleTrackRef.parse(''), isNull);
      expect(SubtitleTrackRef.parse('   '), isNull);
    });

    test('off: = 显式关闭', () {
      expect(SubtitleTrackRef.parse('off:'), const SubtitleTrackOff());
      expect(SubtitleTrackRef.parse(' off: '), const SubtitleTrackOff());
    });

    test('embedded:<n> = 内封轨', () {
      expect(
        SubtitleTrackRef.parse('embedded:0'),
        const SubtitleTrackEmbedded(0),
      );
      expect(
        SubtitleTrackRef.parse('embedded:12'),
        const SubtitleTrackEmbedded(12),
      );
    });

    test('hostsidecar:<名> = 互联 host 外挂', () {
      expect(
        SubtitleTrackRef.parse('hostsidecar:ep01.ja.srt'),
        const SubtitleTrackHostSidecar('ep01.ja.srt'),
      );
      // 文件名里再带冒号也整体保留。
      expect(
        SubtitleTrackRef.parse('hostsidecar:a:b.ass'),
        const SubtitleTrackHostSidecar('a:b.ass'),
      );
    });

    test('其余 = 字幕档路径（POSIX / Windows 盘符 / 大小写 / UNC / 无扩展名）', () {
      for (final String path in <String>[
        '/data/app/documents/video_subtitles/Show S01E01.ja.srt',
        r'D:\Anime\Show\EP01.ASS',
        'C:/docs/video_subtitles/movie.ass',
        r'\\nas\share\ep.vtt',
        '/docs/video_subtitles/no-extension-at-all',
        '/docs/video_subtitles/a.sup',
        // 网页合成轨键、相对路径之类：不是保留前缀，就是路径分支（由消费方另判）。
        'youtube:captions:ja:human',
      ]) {
        expect(
          SubtitleTrackRef.parse(path),
          SubtitleTrackFile(path),
          reason: path,
        );
      }
    });
  });

  group('decode：历史畸形值归 Unrecognized，不当路径也不当轨', () {
    for (final String raw in <String>[
      'embedded:',
      'embedded:abc',
      'embedded:-1',
      'embedded:01',
      'embedded: 3',
      'hostsidecar:',
      'off:x',
      'off:off:',
    ]) {
      test(raw, () {
        expect(SubtitleTrackRef.parse(raw), SubtitleTrackUnrecognized(raw));
        expect(SubtitleTrackRef.parse(raw)!.persisted, raw, reason: '原样往返');
      });
    }
  });

  group('encode：冻结编码逐字不变', () {
    test('各分支', () {
      expect(const SubtitleTrackOff().persisted, 'off:');
      expect(const SubtitleTrackEmbedded(3).persisted, 'embedded:3');
      expect(
        const SubtitleTrackHostSidecar('ep01.zh.ass').persisted,
        'hostsidecar:ep01.zh.ass',
      );
      expect(const SubtitleTrackFile(r'D:\v\a.srt').persisted, r'D:\v\a.srt');
    });

    test('往返：encode(decode(s)) == s（规范值）', () {
      for (final String s in <String>[
        'off:',
        'embedded:0',
        'embedded:7',
        'hostsidecar:x.vtt',
        '/a/b.srt',
        r'C:\Users\x\Documents\video_subtitles\a.ass',
        'embedded:zz',
      ]) {
        expect(SubtitleTrackRef.parse(s)!.persisted, s, reason: s);
      }
    });

    test('往返：decode(encode(r)) == r', () {
      for (final SubtitleTrackRef r in <SubtitleTrackRef>[
        const SubtitleTrackOff(),
        const SubtitleTrackEmbedded(0),
        const SubtitleTrackEmbedded(42),
        const SubtitleTrackHostSidecar('h.srt'),
        const SubtitleTrackFile('/x/y.ass'),
      ]) {
        expect(SubtitleTrackRef.parse(r.persisted), r, reason: '$r');
      }
    });

    test('具体源的编码永不撞上关闭哨兵', () {
      expect(
        SubtitleTrackRef.parse(const SubtitleTrackEmbedded(0).persisted),
        isNot(const SubtitleTrackOff()),
      );
      expect(
        SubtitleTrackRef.parse(const SubtitleTrackFile('/off').persisted),
        isNot(const SubtitleTrackOff()),
      );
    });
  });

  group('subtitleTrackLabel（CLI 人读）', () {
    test('各分支', () {
      expect(subtitleTrackLabel(null), '未选');
      expect(subtitleTrackLabel(''), '未选');
      expect(subtitleTrackLabel('off:'), '关闭');
      expect(subtitleTrackLabel('embedded:3'), '内嵌轨 3');
      expect(subtitleTrackLabel('hostsidecar:a.srt'), '互联外挂 a.srt');
      expect(subtitleTrackLabel('/x/a.srt'), '/x/a.srt');
      expect(subtitleTrackLabel('embedded:abc'), 'embedded:abc');
    });
  });
}
