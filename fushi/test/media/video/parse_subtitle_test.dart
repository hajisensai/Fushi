import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/video_import_dialog.dart'
    show parseSubtitleCues;

void main() {
  test('routes srt content to SrtParser cues', () async {
    const srt = '1\n00:00:00,000 --> 00:00:01,000\nhello\n';
    final cues = await parseSubtitleCues(
      content: srt,
      format: 'srt',
      bookUid: 'video/1',
    );
    expect(cues, hasLength(1));
    expect(cues.first.text, 'hello');
    expect(cues.first.startMs, 0);
    expect(cues.first.endMs, 1000);
  });

  test('throws on unsupported format', () async {
    // 格式来自文件扩展名（运行期数据）：不认识是可遇的失败（FormatException），
    // 不是调用方违约（ArgumentError）。
    await expectLater(
      parseSubtitleCues(content: 'x', format: 'mp3', bookUid: 'video/1'),
      throwsFormatException,
    );
  });
}
