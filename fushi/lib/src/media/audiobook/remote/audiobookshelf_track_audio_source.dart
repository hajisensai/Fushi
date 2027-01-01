/// Audiobookshelf 一条音轨的按需流式源：令牌每次请求现取，过期了就在
/// [AudiobookshelfApi.openRange] 里刷新重试——所以播放一小时以后再 seek 也不会 401。
/// 区间换算见 [HttpRangeAudioSource]。
library;

import 'package:fushi/src/media/audiobook/remote/http_range_audio_source.dart';
import 'package:fushi_engine/media/audiobook/audiobookshelf/audiobookshelf_api.dart';

class AudiobookshelfTrackAudioSource extends HttpRangeAudioSource {
  AudiobookshelfTrackAudioSource({
    required AudiobookshelfApi api,
    required String itemId,
    required String ino,
    super.mimeType,
    super.sizeBytes,
  }) : super(
         openRange: (int? start, int? end) =>
             api.openRange(api.fileUri(itemId, ino), start: start, end: end),
         tag: 'abs:$itemId:$ino',
       );
}
