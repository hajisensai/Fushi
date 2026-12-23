/// 有声书制作台的一章成品旁边那份清单文件的命名（`tts_s0003.m4a` +
/// `tts_s0003.tts-chapter.json`）。
///
/// 清单是「这个文件是哪一章、怎么做的」的唯一记录：丢了它，制作出来的有声书就和导入的
/// 分不开，接着补一章只能整本替换。所以同步包把它跟着音频一起带（
/// `SyncAssetPackageService`），清单内容仍只由制作台（app 层）解释。
library;

import 'package:path/path.dart' as p;

/// 清单文件名 = 音频主干 + 这个后缀。
const String kAudiobookChapterManifestSuffix = '.tts-chapter.json';

/// 音频 [audioPath] 的章清单路径（或文件名，看传入的是哪种）；存不存在由调用方看。
String audiobookChapterManifestOf(String audioPath) =>
    '${p.withoutExtension(audioPath)}$kAudiobookChapterManifestSuffix';
