import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/controls/control_layout_cli.dart';
import 'package:fushi/src/media/audiobook/lyrics_player/lyrics_control_layout.dart';
import 'package:fushi/src/media/manga/reader/manga_control_layout.dart';
import 'package:fushi/src/media/video/video_control_customization.dart';
import 'package:fushi/src/media/video/video_immersive_control_layout.dart';
import 'package:fushi/src/media/video/video_remote_control_layout.dart';
import 'package:fushi/src/media/video/video_settings_cli.dart';
import 'package:fushi/src/reader/reader_control_layout.dart';
import 'package:fushi/src/settings/settings_schema_listening.dart';
import 'package:fushi/src/settings/settings_schema_manga.dart';
import 'package:fushi/src/settings/settings_schema_reading.dart';
import 'package:fushi/src/settings/settings_schema_video.dart';

/// 宽 / 窄写法解析后各段的 encode()（null = 那段没给）。
typedef Parse = ({String? wide, String? compact}) Function(String raw);

/// 控制通道写按钮布局一律严格解码：宽松解码会静默跳过的东西（拼错的按钮 / 槽位、
/// 类型不对、空布局）必须报错，不能悄悄写成出厂布局还回成功。
void main() {
  Map<String, dynamic> json(String encoded) =>
      jsonDecode(encoded) as Map<String, dynamic>;

  /// 往 [layout] 第一个可见槽里塞一个拼错的按钮名。
  Map<String, dynamic> withTypo(String encoded) {
    final Map<String, dynamic> layout = json(encoded);
    final Map<String, dynamic> slots = layout['slots'] as Map<String, dynamic>;
    final String first = slots.keys.first;
    slots[first] = <Object?>[...slots[first] as List<Object?>, 'no_such_btn'];
    return layout;
  }

  Matcher rejects(String needle) => throwsA(
    isA<FormatException>().having(
      (FormatException e) => e.message,
      'message',
      contains(needle),
    ),
  );

  group('宽 / 窄两份的写法（漫画 / 阅读器 / 歌词）', () {
    ({String? wide, String? compact}) encoded<L extends Object>(
      ({L? wide, L? compact}) parsed,
      String Function(L layout) encode,
    ) {
      final L? wide = parsed.wide;
      final L? compact = parsed.compact;
      return (
        wide: wide == null ? null : encode(wide),
        compact: compact == null ? null : encode(compact),
      );
    }

    final List<(String, Parse, String, String)> hosts =
        <(String, Parse, String, String)>[
          (
            'manga',
            (String raw) => encoded<MangaControlLayout>(
              parseMangaControlLayoutCli(raw),
              (MangaControlLayout l) => l.encode(),
            ),
            MangaControlLayout.defaults.encode(),
            MangaControlLayout.compactDefaults.encode(),
          ),
          (
            'reader',
            (String raw) => encoded<ReaderControlLayout>(
              parseReaderControlLayoutCli(raw),
              (ReaderControlLayout l) => l.encode(),
            ),
            ReaderControlLayout.defaults.encode(),
            ReaderControlLayout.compactDefaults.encode(),
          ),
          (
            'lyrics',
            (String raw) => encoded<LyricsControlLayout>(
              parseLyricsControlLayoutCli(raw),
              (LyricsControlLayout l) => l.encode(),
            ),
            LyricsControlLayout.defaults.encode(),
            LyricsControlLayout.compactDefaults.encode(),
          ),
        ];

    for (final (String name, Parse parse, String wide, String compact)
        in hosts) {
      test('$name：config get 的输出原样写回不变；窄屏那份按窄屏出厂位置解', () {
        final ({String? wide, String? compact}) parsed = parse(
          jsonEncode(<String, Object?>{
            'wide': json(wide),
            'compact': json(compact),
          }),
        );
        expect(parsed.wide, wide, reason: name);
        expect(parsed.compact, compact, reason: name);
      });

      test('$name：拼错按钮 / 未知槽位 / 空布局 / 缺 version / 未知字段都拒绝', () {
        expect(
          () => parse(jsonEncode(<String, Object?>{'wide': withTypo(wide)})),
          rejects('未知按钮「no_such_btn」'),
        );
        expect(
          () => parse('{"compact":{"version":1,"slots":{"typo":["x"]}}}'),
          rejects('未知槽位「typo」'),
        );
        expect(
          () => parse('{"wide":{"version":1,"slots":{}}}'),
          rejects('一个按钮都没有'),
        );
        expect(
          () => parse('{"wide":{"slots":${jsonEncode(json(wide)['slots'])}}}'),
          throwsFormatException,
        );
        expect(() => parse('{"wide":$wide,"wdie":$wide}'), rejects('「wdie」'));
        expect(() => parse('[]'), throwsFormatException);
        expect(() => parse('nope'), throwsFormatException);
      });
    }
  });

  group('单份布局', () {
    test('遥控器：原样写回不变；拼错按钮 / 未知槽位 / 非字符串条目拒绝', () {
      final String raw = VideoRemoteControlLayout.defaults.encode();
      expect(
        parseVideoRemoteControlLayoutCli(raw),
        VideoRemoteControlLayout.defaults,
      );
      expect(
        () => parseVideoRemoteControlLayoutCli(jsonEncode(withTypo(raw))),
        rejects('未知按钮「no_such_btn」'),
      );
      expect(
        () => parseVideoRemoteControlLayoutCli(
          '{"version":1,"slots":{"typo":["x"]}}',
        ),
        rejects('未知槽位「typo」'),
      );
      expect(
        () => parseVideoRemoteControlLayoutCli(
          '{"version":1,"slots":{"primary":[1]}}',
        ),
        rejects('非字符串条目'),
      );
      expect(
        () => parseVideoRemoteControlLayoutCli('{"version":1}'),
        throwsFormatException,
      );
    });

    test('视频控件：v3 原样写回不变；必需按钮不能移除；v2 不能带 removed', () {
      final String raw = VideoControlLayout.currentChrome.encode();
      expect(
        parseVideoControlLayoutCli(raw).layout!.encode(),
        VideoControlLayout.currentChrome.encode(),
      );
      expect(
        () => parseVideoControlLayoutCli(
          jsonEncode(<String, Object?>{'layout': withTypo(raw)}),
        ),
        rejects('未知按钮「no_such_btn」'),
      );
      final Map<String, dynamic> removesPlay = json(raw)
        ..['removed'] = <String>[VideoControlItem.playPause.storageValue];
      expect(
        () => parseVideoControlLayoutCli(jsonEncode(removesPlay)),
        rejects('不能移除'),
      );
      final Map<String, dynamic> v2 = json(raw)
        ..['version'] = 2
        ..['removed'] = <String>[];
      expect(
        () => parseVideoControlLayoutCli(jsonEncode(v2)),
        throwsFormatException,
      );
      expect(
        () => parseVideoControlLayoutCli('{"version":3,"slots":{}}'),
        rejects('一个按钮都没有'),
      );
    });

    test('沉浸布局：原样写回不变；拼错按钮拒绝', () {
      final VideoControlLayout base = VideoControlLayout.currentChrome;
      final VideoImmersiveControlLayout derived =
          VideoImmersiveControlLayout.derivedFrom(base);
      expect(
        VideoImmersiveControlLayout.decodeStrict(
          decodeControlLayoutCliJson(derived.encode()),
          base: base,
        ),
        derived,
      );
      expect(
        () => VideoImmersiveControlLayout.decodeStrict(
          withTypo(derived.encode()),
          base: base,
        ),
        rejects('未知按钮「no_such_btn」'),
      );
    });
  });

  test('宽松解码（读存档）行为不变：同样的坏输入仍静默回落出厂布局', () {
    expect(
      LyricsControlLayout.decode('{"version":1,"slots":{"typo":["x"]}}'),
      LyricsControlLayout.defaults,
    );
    expect(
      VideoRemoteControlLayout.decode(
        jsonEncode(withTypo(VideoRemoteControlLayout.defaults.encode())),
      ),
      VideoRemoteControlLayout.defaults,
    );
  });
}
