// 逐帧招牌字（拍板台 es5nO0TAgR）：Rust 解析层把同样式、同文字、都带位置、首尾相接的事件标成
// 一段，经 markup 掩码第 17 位解码成 [AudioCue.signRun]。这里走真 FFI 往返。
@TestOn('vm')
library;

import 'package:fushi_audio/fushi_audio.dart';
import 'package:test/test.dart';

const String _ass =
    '[Script Info]\nPlayResX: 1920\nPlayResY: 1080\n\n'
    '[V4+ Styles]\nFormat: Name, Fontname, Fontsize\n'
    'Style: Text,Arial,60\nStyle: Sign,Arial,60\n\n'
    '[Events]\nFormat: Layer, Start, End, Style, Text\n'
    'Dialogue: 0,0:00:01.00,0:00:01.04,Sign,{\\pos(1,1)\\frz5}紧拥\n'
    'Dialogue: 0,0:00:01.02,0:00:03.00,Text,台词\n'
    'Dialogue: 0,0:00:01.04,0:00:01.08,Sign,{\\pos(2,1)}紧拥\n'
    'Dialogue: 0,0:00:01.08,0:00:01.12,Sign,{\\pos(3,1)}紧拥\n'
    'Dialogue: 0,0:00:05.00,0:00:06.00,Text,はい\n'
    'Dialogue: 0,0:00:06.00,0:00:07.00,Text,はい\n';

void main() {
  test('逐帧招牌字折成一条，时间取整段；台词一句不少', () {
    final List<AudioCue> cues = AssParser.parseString(
      content: _ass,
      bookKey: 'b',
    );
    expect(cues, hasLength(6), reason: '画面要逐条画，解析结果不合并');
    final List<AudioCue> folded = foldSignRuns(cues);
    expect(
      <(String, int, int)>[
        for (final AudioCue c in folded) (c.text, c.shownStartMs, c.shownEndMs),
      ],
      <(String, int, int)>[
        ('紧拥', 1000, 1120),
        ('台词', 1020, 3000),
        ('はい', 5000, 6000),
        ('はい', 6000, 7000),
      ],
    );
    expect(isSameShownCue(folded.first, cues[3]), isTrue);
    expect(isSameShownCue(cues[4], cues[5]), isFalse);
    // 掩码第 17 位的负载读对了，后面的字段没有错位。
    expect(cues[2].markup!.posFraction!.xFraction, closeTo(2 / 1920, 1e-9));
  });

  test('没有招牌字时原样返回', () {
    final List<AudioCue> cues = SrtParser.parseString(
      content: '1\n00:00:01,000 --> 00:00:02,000\n台词\n',
      bookKey: 'b',
    );
    expect(identical(foldSignRuns(cues), cues), isTrue);
  });
}
