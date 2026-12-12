import 'package:fushi_cli/src/subtitle_track_label.dart';
import 'package:test/test.dart';

/// CLI 人读标签：wire 里的字幕选择值渲染成一行中文。
void main() {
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
