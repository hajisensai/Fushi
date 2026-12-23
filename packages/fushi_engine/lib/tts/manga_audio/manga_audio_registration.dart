/// 漫画有声成品在库里的形态：清单的一句对应哪条 cue、哪个音频文件（契约见
/// `manga_audio_render.dart` 文件头）。app 登记成品、卷就地更新后改登记都从这里取，形状
/// 只写一份。
library;

import 'dart:io';

import 'package:fushi_audio/fushi_audio_core.dart' show AudioCue;
import 'package:path/path.dart' as p;

import 'package:fushi_engine/tts/manga_audio/manga_audio_render.dart';

/// 清单里一句音频（相对清单目录）的绝对路径。
String mangaAudioLinePath(File manifestFile, MangaRenderedLine line) =>
    p.normalize(p.join(manifestFile.parent.path, line.file));

/// 库里每句一条 cue（与清单行一一对应）。
List<AudioCue> mangaAudioCues(String bookKey, MangaRenderManifest manifest) =>
    <AudioCue>[
      for (int i = 0; i < manifest.lines.length; i++)
        mangaAudioCue(bookKey, manifest.lines[i], i),
    ];

/// 清单第 [index] 句的 cue。
AudioCue mangaAudioCue(String bookKey, MangaRenderedLine line, int index) =>
    AudioCue()
      ..bookKey = bookKey
      ..chapterHref = mangaPageHref(line.page)
      ..sentenceIndex = index
      ..textFragmentId = mangaBlocksFragment(line.blocks)
      ..text = line.text
      ..startMs = 0
      ..endMs = line.durationMs
      ..audioFileIndex = index;
