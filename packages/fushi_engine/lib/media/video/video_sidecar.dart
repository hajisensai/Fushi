import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_audio/fushi_audio_core.dart'
    show
        UnicodeTextEncoding,
        decodeTextBytes,
        detectBomlessUtf16,
        detectEncodingFromBom;
import 'package:path/path.dart' as p;

import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/media/media_extensions.dart'
    show kAudioExtensions, kVideoExtensions;
import 'package:fushi_engine/media/video/subtitle/subtitle_content_language.dart';
import 'package:fushi_engine/media/video/subtitle/subtitle_language_target.dart';

/// sidecar 字幕的基础扩展名优先级：`.srt` > `.ass` > `.ssa` > `.vtt`（同一语言档内的
/// 次序键）。
const List<String> _baseSubtitleExtensions = <String>[
  '.srt',
  '.ass',
  '.ssa',
  '.vtt',
];

int _formatRank(String name) {
  final int i = _baseSubtitleExtensions.indexOf(
    p.extension(name).toLowerCase(),
  );
  return i < 0 ? _baseSubtitleExtensions.length : i;
}

/// 语言未知时用来判「这些带标记的字幕是不是同一种语言」的键（中文繁 / 简算两种）；
/// 标记不是语言写法（`forced` / `sdh`）返回 null。
String? _sidecarLanguageKey(String tag) {
  final String? code = subtitleTokenLanguageCode(tag);
  if (code == null) return null;
  final ChineseScript? script = code == 'zh'
      ? chineseScriptOfLanguageTag(tag)
      : null;
  return script == null ? code : '$code-${script.name}';
}

/// 一条 sidecar 的排名档（越小越先）；null = 不自动加载。规则见 [rankSidecarSubtitles]。
int? _sidecarTier({
  required String? tag,
  required SubtitleLanguageTarget? target,
  required ChineseScript? contentScript,
  required bool singleTaggedLanguage,
}) {
  if (target == null) {
    if (tag == null) return 0;
    if (_sidecarLanguageKey(tag) == null) return null;
    return singleTaggedLanguage ? 1 : null;
  }
  if (tag == null) {
    final ChineseScript? want = target.script;
    if (target.code == 'zh' && want != null && contentScript != null) {
      return contentScript == want ? 0 : 3;
    }
    return 2;
  }
  return switch (matchSubtitleTarget(
    target,
    languageTag: tag,
    contentScript: contentScript,
  )) {
    SubtitleTargetMatch.exact => 0,
    SubtitleTargetMatch.scriptUnknown => 1,
    // 外挂只有文件名语言标记、没有标题，[SubtitleTargetMatch.mentioned] 到不了这里；
    // 真有了也只排在最后。
    SubtitleTargetMatch.otherScript || SubtitleTargetMatch.mentioned => 3,
    SubtitleTargetMatch.none => null,
  };
}

/// 纯函数：把属于 `<videoBaseNameNoExt>` 的 sidecar [candidates]（[listSidecarSubtitles]
/// 的结果）按目标语言 [langCode] 排成自动加载的先后；**不该自动加载的不在结果里**。
///
/// [langCode] 是语言标签（`ja` / `zh-Hant` / `ko-KR` …，[SubtitleLanguageTarget.parse]
/// 能认的写法），空串 = 语言未知。语言标记按语言比较而不是按字面：`.jpn.srt`、
/// `.ja-JP.srt`、`.japanese.srt` 都算日语，`.chs` / `.sc` / `.zh-Hans` 都算简体中文。
///
/// 档次（目标已知）：
/// 0. 标记的语言对上（中文还要繁 / 简对上；无标记但正文判出同一书写系统的也在这档，
///    排在带标记的后面）；
/// 1. 标了中文但没标繁 / 简（目标是带书写系统的中文时）；
/// 2. 无语言标记（可能就是本片语言，旧行为里它也排在语言标记组之后）；
/// 3. 同为中文但书写系统相反（读得懂，最后才用）；
/// 标了别的语言（`.en.srt` 之于日语片）与标记不是语言写法（`.forced.srt`）的不自动加载。
///
/// 目标未知时**不猜**：无标记的先；带标记的只在它们全是同一种语言时才用（没得选
/// 也就无所谓猜）；混着几种语言就都不自动加载。
///
/// 同档内：带标记的先于无标记的、`.srt` > `.ass` > `.ssa` > `.vtt`、再按文件名。
/// [contentScripts] 是读正文判出的繁 / 简（见 [sidecarSubtitlesNeedingScriptSniff]），
/// 键为候选原名。
List<String> rankSidecarSubtitles(
  String videoBaseNameNoExt,
  List<String> candidates, {
  required String langCode,
  Map<String, ChineseScript> contentScripts = const <String, ChineseScript>{},
}) {
  final SubtitleLanguageTarget? target = SubtitleLanguageTarget.parse(langCode);
  final Set<String> taggedLanguages = <String>{
    for (final String name in candidates)
      if (sidecarSubtitleLanguageTag(videoBaseNameNoExt, name)
          case final String t)
        if (_sidecarLanguageKey(t) case final String key) key,
  };
  final List<({String name, int tier, int tagged, int format})> ranked =
      <({String name, int tier, int tagged, int format})>[];
  for (final String name in candidates) {
    final String? tag = sidecarSubtitleLanguageTag(videoBaseNameNoExt, name);
    final int? tier = _sidecarTier(
      tag: tag,
      target: target,
      contentScript: contentScripts[name],
      singleTaggedLanguage: taggedLanguages.length == 1,
    );
    if (tier == null) continue;
    ranked.add((
      name: name,
      tier: tier,
      tagged: tag == null ? 1 : 0,
      format: _formatRank(name),
    ));
  }
  ranked.sort((a, b) {
    int c = a.tier.compareTo(b.tier);
    if (c != 0) return c;
    c = a.tagged.compareTo(b.tagged);
    if (c != 0) return c;
    c = a.format.compareTo(b.format);
    if (c != 0) return c;
    return a.name.toLowerCase().compareTo(b.name.toLowerCase());
  });
  return <String>[for (final r in ranked) r.name];
}

/// 纯函数：目标是带书写系统的中文（`zh-Hant` / `zh-Hans`）、而 [candidates] 里没有
/// 一条靠标记就对上书写系统时，需要读正文判繁 / 简的候选（无标记的、只标了中文没标
/// 繁简的）。其余情况返回空表——标记已经够用，不读盘。
List<String> sidecarSubtitlesNeedingScriptSniff(
  String videoBaseNameNoExt,
  List<String> candidates, {
  required String langCode,
}) {
  final SubtitleLanguageTarget? target = SubtitleLanguageTarget.parse(langCode);
  if (target == null || target.code != 'zh' || target.script == null) {
    return const <String>[];
  }
  final List<String> ambiguous = <String>[];
  for (final String name in candidates) {
    final String? tag = sidecarSubtitleLanguageTag(videoBaseNameNoExt, name);
    if (tag == null) {
      ambiguous.add(name);
      continue;
    }
    switch (matchSubtitleTarget(target, languageTag: tag)) {
      case SubtitleTargetMatch.exact:
        return const <String>[];
      case SubtitleTargetMatch.scriptUnknown:
        ambiguous.add(name);
      case SubtitleTargetMatch.otherScript ||
          SubtitleTargetMatch.mentioned ||
          SubtitleTargetMatch.none:
        break;
    }
  }
  return ambiguous;
}

/// 外挂字幕的归属规则（三处共用：播放器选 / 列字幕、删视频带走字幕、iOS 收件箱搬入
/// 配对；拍板台 review-hbk-audit-220-player-sub-owner）：**最长文件名主干认领字幕**。
///
/// 字幕 `<stem>[.lang].srt|ass|ssa|vtt` 按前缀配对，同目录两个视频的 stem 互为前缀时
/// （`EP01.mkv` 与 `EP01.ja.mkv`、`ep01.mkv` 与 `ep01.5.mkv`），`EP01.ja.srt` 字面上对
/// 两边都成立（对 `EP01` 而言 `.ja` 像语言标记）。它只归能配上它的 stem 里**最长**的
/// 那个：`EP01.ja.srt` 是 `EP01.ja.mkv` 的字幕，不再被 `EP01.mkv` 当日语轨选上。
///
/// 纯函数：字幕文件名 [subtitleName] 在同目录主文件 stem [ownerStems] 里归谁——能配上它
/// 的**最长** stem（不分大小写比较，返回 [ownerStems] 里的原样写法；等长并列取先出现
/// 的），一个都配不上返回 null。
String? sidecarSubtitleOwnerStem(
  String subtitleName,
  Iterable<String> ownerStems,
) {
  String? owner;
  for (final String stem in ownerStems) {
    if (owner != null && stem.length <= owner.length) continue;
    if (_isRawSidecarOf(stem.toLowerCase(), subtitleName)) owner = stem;
  }
  return owner;
}

/// 字面配对：[name] 是否是 `<stemLower><可选语言标记><字幕扩展名>`（不看同目录别的
/// 视频；归属请走 [sidecarSubtitleOwnerStem] / [listSidecarSubtitles]）。
bool _isRawSidecarOf(String stemLower, String name) =>
    stemLower.isNotEmpty &&
    name.length > stemLower.length &&
    name.toLowerCase().startsWith(stemLower) &&
    isSidecarSubtitleSuffix(name.substring(stemLower.length));

/// 纯函数：给「去掉视频扩展名的 basename」与「同目录文件名列表」，按目标语言
/// [langCode]（语言标签，空串 = 未知）挑出最该自动加载的 sidecar 字幕文件名；无则
/// 返回 null。排序规则见 [rankSidecarSubtitles]。
///
/// 候选只取 [listSidecarSubtitles] 认给这个视频的（同目录 stem 更长的视频认领走的
/// 不算，见 [sidecarSubtitleOwnerStem]）。返回的是 [dirFiles] 中的原始文件名（保留
/// 原始大小写），便于调用方直接拼回目录得到绝对路径。
///
/// 抽成纯函数是为可测：不碰文件系统。
String? pickSidecar(
  String videoBaseNameNoExt,
  List<String> dirFiles, {
  required String langCode,
  Map<String, ChineseScript> contentScripts = const <String, ChineseScript>{},
}) {
  final List<String> mine = listSidecarSubtitles(videoBaseNameNoExt, dirFiles);
  if (mine.isEmpty) return null;
  final List<String> ranked = rankSidecarSubtitles(
    videoBaseNameNoExt,
    mine,
    langCode: langCode,
    contentScripts: contentScripts,
  );
  return ranked.isEmpty ? null : ranked.first;
}

/// 纯函数：列出 [dirFiles] 中**所有**属于 `<videoBaseNameNoExt>` 的 sidecar 字幕
/// 文件名（不区分大小写匹配，返回原始文件名，保持 [dirFiles] 顺序）。
///
/// 匹配规则：`<stem><suffix>`，suffix 为可选语言标记 + 字幕扩展名
/// （`.srt` / `.ja.srt` / `.zh-Hans.ass` …），再按「最长主干认领」去掉同目录 stem
/// 更长的视频文件（[kVideoExtensions]）认领的那些（[sidecarSubtitleOwnerStem]）。
/// 与 [pickSidecar] 的按语言挑选互补——互联 live push 用它把视频的全部外挂字幕推给
/// host（BUG-964），host 端再按自己的学习语言用 [pickSidecar] 解析首选，不在传输层
/// 替对端做语言决策；删视频带走字幕（`sidecarSubtitlesForDeletedVideo`）也是它。
List<String> listSidecarSubtitles(
  String videoBaseNameNoExt,
  List<String> dirFiles,
) {
  final String baseLower = videoBaseNameNoExt.toLowerCase();
  final List<String> raw = <String>[
    for (final String name in dirFiles)
      if (_isRawSidecarOf(baseLower, name)) name,
  ];
  if (raw.isEmpty) return raw;
  // 只有 stem 更长且以本 stem 开头的视频才可能抢走本 stem 的候选。
  final List<String> longerVideoStems = <String>[
    for (final String name in dirFiles)
      if (kVideoExtensions.contains(p.extension(name).toLowerCase()))
        if (p.basenameWithoutExtension(name) case final String stem
            when stem.length > baseLower.length &&
                stem.toLowerCase().startsWith(baseLower))
          stem,
  ];
  if (longerVideoStems.isEmpty) return raw;
  return <String>[
    for (final String name in raw)
      if (sidecarSubtitleOwnerStem(name, longerVideoStems) == null) name,
  ];
}

/// 纯函数：写入端的同一条「最长主干认领」——给 `<videoBaseNameNoExt>` 落一份后缀
/// [suffix] 的外挂字幕时，实际该用的后缀。
///
/// `<stem><suffix>` 会被同目录 stem 更长的视频认领时（`EP01.mkv` 旁有 `EP01.ja.mkv`，
/// 给 `EP01` 落 `.ja.srt` 得到的 `EP01.ja.srt` 归 `EP01.ja.mkv`），照原名写既让本视频
/// 看不到这份字幕（[pickSidecar] / [listSidecarSubtitles] 不认），又会盖掉 / 冒充别的
/// 视频的字幕；这时退回无语言标记的 `.<ext>`——`<stem>.<ext>` 恒归本视频（更长的
/// stem 后面剩不下一个合法的 `.<ext>` 后缀）。[dirFiles] 是同目录文件名清单。
/// [suffix] 不是合法 sidecar 后缀（[isSidecarSubtitleSuffix]）时原样返回，由调用方
/// 自己的校验处理。
String ownedSidecarSuffix(
  String videoBaseNameNoExt,
  String suffix,
  List<String> dirFiles,
) {
  if (!isSidecarSubtitleSuffix(suffix)) return suffix;
  final String name = '$videoBaseNameNoExt$suffix';
  final String nameLower = name.toLowerCase();
  final bool owned = listSidecarSubtitles(videoBaseNameNoExt, <String>[
    ...dirFiles,
    name,
  ]).any((String n) => n.toLowerCase() == nameLower);
  if (owned) return suffix;
  return suffix.substring(suffix.lastIndexOf('.'));
}

/// 纯函数：[suffix] 是否是合法的 sidecar 字幕后缀（`.<ext>` 或 `.<langTag>.<ext>`，
/// ext ∈ srt/ass/ssa/vtt，langTag 只允许 `[A-Za-z0-9_-]`）。互联字幕上传端点用它做
/// 服务端白名单校验（后缀由 client 报，绝不放行路径分隔符/穿越）。
bool isSidecarSubtitleSuffix(String suffix) => RegExp(
  r'^(\.[A-Za-z0-9_-]{1,32})?\.(srt|ass|ssa|vtt)$',
  caseSensitive: false,
).hasMatch(suffix);

/// 纯函数：sidecar 字幕文件名 [fileName] 里的语言标记（`<stem>.<tag>.<ext>` 的
/// `<tag>`，原样大小写）。不是 [videoBaseNameNoExt] 的 sidecar、或没有标记
/// （`<stem>.srt`）时返回 null。互联 host 列全部外挂字幕时给每条报语言（反馈
/// -CaVsioFhG）。
String? sidecarSubtitleLanguageTag(String videoBaseNameNoExt, String fileName) {
  final int stemLength = videoBaseNameNoExt.length;
  if (fileName.length <= stemLength ||
      !fileName.toLowerCase().startsWith(videoBaseNameNoExt.toLowerCase())) {
    return null;
  }
  final String suffix = fileName.substring(stemLength);
  if (!isSidecarSubtitleSuffix(suffix)) return null;
  final List<String> parts = suffix.split('.');
  // `.ja.srt` → ['', 'ja', 'srt']；`.srt` → ['', 'srt']。
  return parts.length == 3 ? parts[1] : null;
}

/// 纯函数：「设为该视频默认字幕」时落盘用的 sidecar 后缀——目标语言标记版
/// `.<规范标签>.<ext>`（`.ja.srt` / `.zh-Hant.ass`，[rankSidecarSubtitles] 最先的
/// 那一档），[langCode] 为空或认不出语言时退回无标记 `.<ext>`。[format] 取 `srt` /
/// `.ass` 等（大小写、前导点皆可）；不是字幕扩展名时返回 null。
String? defaultSidecarSubtitleSuffix(
  String format, {
  required String langCode,
}) {
  final String ext = format.toLowerCase().replaceFirst(RegExp(r'^\.'), '');
  if (!_baseSubtitleExtensions.contains('.$ext')) return null;
  final String lang = SubtitleLanguageTarget.parse(langCode)?.tag ?? '';
  final String suffix = lang.isEmpty ? '.$ext' : '.$lang.$ext';
  return isSidecarSubtitleSuffix(suffix) ? suffix : null;
}

/// 纯函数：把 `<videoBaseNameNoExt><placedSuffix>` 落成默认字幕时要让位的 sidecar
/// （小写文件名）——[ownedNames]（归这个视频的现有 sidecar）里按 [rankSidecarSubtitles]
/// 排在它前面或与它并列靠前的全部，加上同名的它自己（会被覆盖）。不让位的话，一份
/// 排得更前的旧字幕会继续被选中，上传等于白传。落下的这份本身不会被自动加载时
/// （语言对不上）只让位同名文件。
Set<String> sidecarNamesDisplacedBy(
  String videoBaseNameNoExt,
  String placedSuffix,
  List<String> ownedNames, {
  required String langCode,
}) {
  final String placedLower = '$videoBaseNameNoExt$placedSuffix'.toLowerCase();
  final List<String> pool = <String>[
    for (final String n in ownedNames)
      if (n.toLowerCase() != placedLower) n,
    '$videoBaseNameNoExt$placedSuffix',
  ];
  final List<String> ranked = rankSidecarSubtitles(
    videoBaseNameNoExt,
    pool,
    langCode: langCode,
  );
  final int index = ranked.indexWhere(
    (String n) => n.toLowerCase() == placedLower,
  );
  return <String>{
    placedLower,
    if (index > 0)
      for (final String n in ranked.sublist(0, index)) n.toLowerCase(),
  };
}

/// 在 [videoPath] 同目录查找同名 sidecar 字幕（IO 版，包装 [pickSidecar]）。
///
/// [langCode] 是本视频的目标语言标签（见 [rankSidecarSubtitles]；空串 = 未知）。
/// 目标是带书写系统的中文、而标记分不出繁简时，读那几份候选的正文判繁简
/// （[sidecarSubtitlesNeedingScriptSniff]，字幕文件只有几十 KB）。返回字幕绝对路径，
/// 无则 null。目录不存在 / 读取失败时静默返回 null。
///
/// [fallbackLanguage]：[langCode] 为空、而带标记的候选混着几种语言（不猜就挑不出）
/// 时才调一次，取最后一条证据（播放页传音轨语言，见 `audioSubtitleLanguageTarget`）；
/// 其余情况不调——它可能要起一次 ffmpeg。
///
/// async：视频常在网络盘（rclone / SMB 挂载）上，同步 listSync 冷目录时要逐级重列
/// 目录、单次数秒，会冻结调用方整条 isolate——互联 host 跑在 app 主 isolate 上，
/// 一次字幕请求就能把全部端点和 UI 一起卡住（BUG-3756）。
Future<String?> findSidecarSubtitle(
  String videoPath, {
  required String langCode,
  Future<String> Function()? fallbackLanguage,
}) async {
  final String dir = p.dirname(videoPath);
  final String baseNameNoExt = p.basenameWithoutExtension(videoPath);

  final List<String> dirFiles = <String>[];
  try {
    await for (final FileSystemEntity e in Directory(
      dir,
    ).list(followLinks: false)) {
      if (e is File) dirFiles.add(p.basename(e.path));
    }
  } on FileSystemException {
    // 目录不存在 / 无权限：与旧实现一致，静默返回 null。
    return null;
  }

  final List<String> mine = listSidecarSubtitles(baseNameNoExt, dirFiles);
  if (mine.isEmpty) return null;
  Future<Uint8List> readLocal(String name) =>
      File(p.join(dir, name)).readAsBytes();
  final String? picked = await pickSidecarWithScriptSniff(
    baseNameNoExt,
    mine,
    langCode: langCode,
    readCandidate: readLocal,
  );
  if (picked != null) return p.normalize(p.join(dir, picked));
  if (langCode.trim().isNotEmpty || fallbackLanguage == null) return null;
  final String fallback = (await fallbackLanguage()).trim();
  if (fallback.isEmpty) return null;
  final String? byFallback = await pickSidecarWithScriptSniff(
    baseNameNoExt,
    mine,
    langCode: fallback,
    readCandidate: readLocal,
  );
  return byFallback == null ? null : p.normalize(p.join(dir, byFallback));
}

/// 远端来源判繁简只读字幕开头这么多字节（`readSourceFileHead`）：流播来源本来零下载，
/// 不为判繁简把候选整份拉下来。256 KiB 远超常见 SRT / ASS 的对话量；把附件字体塞在
/// 对话前面的大 ASS 读不到对话时判不出，按「书写系统未知」排（与读不出同一档）。
const int kSubtitleScriptSniffRemoteBytes = 256 * 1024;

/// [pickSidecar] 的读正文版：[mine] 是已认给这个视频的外挂字幕原名（[listSidecarSubtitles]
/// 的结果），目标是带书写系统的中文而标记分不出繁简时，对
/// [sidecarSubtitlesNeedingScriptSniff] 列出的那几份读正文判繁简，再交给
/// [rankSidecarSubtitles] 排。播放器（[findSidecarSubtitle]，读本地整份）与来源扫描
/// （本地读整份、远端经 `readSourceFileHead` 只读开头一段）共用这一份，不各写一套。
///
/// [readCandidate] 交回一份候选的正文字节，可以只是开头一段（截断处的半个字符在这里
/// 剥掉）。**一份候选从取字节到解码判定，哪一步抛 [Exception]（本地 IO、SFTP / WebDAV
/// / 网络错误、传输不支持区间读……）都只让这一份按「书写系统未知」排并记一条诊断日志**，
/// 不让一份读不出的字幕拖垮挑选，更不让它连累视频入库。程序错误（[Error]）照常抛。
Future<String?> pickSidecarWithScriptSniff(
  String baseNameNoExt,
  List<String> mine, {
  required String langCode,
  required Future<Uint8List> Function(String name) readCandidate,
}) async {
  final Map<String, ChineseScript> contentScripts = <String, ChineseScript>{};
  for (final String name in sidecarSubtitlesNeedingScriptSniff(
    baseNameNoExt,
    mine,
    langCode: langCode,
  )) {
    final ChineseScript? script;
    try {
      script = chineseScriptOfSubtitleText(
        await decodeTextBytes(
          trimPartialTrailingCharacter(await readCandidate(name)),
        ),
      );
    } on Exception catch (e) {
      engineLog.logDiagnostic(
        'SidecarSubtitle',
        'script sniff skipped for $name (ranked as unknown script): $e',
      );
      continue;
    }
    if (script != null) contentScripts[name] = script;
  }
  final List<String> ranked = rankSidecarSubtitles(
    baseNameNoExt,
    mine,
    langCode: langCode,
    contentScripts: contentScripts,
  );
  return ranked.isEmpty ? null : ranked.first;
}

/// **纯函数**：字幕正文 [text] 的中文书写系统（[detectSubtitleContentLanguage]）；不是
/// 单一书写系统的中文时返回 null。
ChineseScript? chineseScriptOfSubtitleText(String text) =>
    switch (detectSubtitleContentLanguage(text)) {
      SubtitleContentLanguage.simplifiedChinese => ChineseScript.simplified,
      SubtitleContentLanguage.traditionalChinese => ChineseScript.traditional,
      _ => null,
    };

/// **纯函数**：剥掉 [bytes] 末尾被截断的半个字符，让「只读开头一段」的字节照样能按
/// UTF-8 严格解码（否则会掉进字符集猜测）。带 BOM / 无 BOM 的 UTF-16 对齐到 2 字节、
/// UTF-32 对齐到 4 字节；其余按 UTF-8 剥掉末尾不完整的多字节序列。完整的文件不受影响
/// （末尾没有半个字符时原样交回）。
Uint8List trimPartialTrailingCharacter(Uint8List bytes) {
  final int unit = switch (detectEncodingFromBom(bytes) ??
      detectBomlessUtf16(bytes)) {
    null || UnicodeTextEncoding.utf8Bom => 0,
    UnicodeTextEncoding.utf16leBom ||
    UnicodeTextEncoding.utf16beBom ||
    UnicodeTextEncoding.utf16leBomless ||
    UnicodeTextEncoding.utf16beBomless => 2,
    UnicodeTextEncoding.utf32leBom || UnicodeTextEncoding.utf32beBom => 4,
  };
  if (unit > 0) {
    final int keep = bytes.length - bytes.length % unit;
    return keep == bytes.length ? bytes : Uint8List.sublistView(bytes, 0, keep);
  }
  int lead = bytes.length - 1;
  while (lead >= 0 &&
      bytes.length - lead <= 4 &&
      (bytes[lead] & 0xC0) == 0x80) {
    lead--;
  }
  if (lead < 0 || bytes.length - lead > 4) return bytes;
  final int b = bytes[lead];
  final int need = b >= 0xF0
      ? 4
      : b >= 0xE0
      ? 3
      : b >= 0xC0
      ? 2
      : 1;
  return bytes.length - lead < need
      ? Uint8List.sublistView(bytes, 0, lead)
      : bytes;
}

/// 外挂音轨的扩展名（小写、带点）：纯音频扩展名（[kAudioExtensions]，`.mka` / `.flac`
/// / `.ac3` …）加发布组常用的裸音轨扩展名。播放器发现本地外挂音轨
/// （[listSidecarAudioTracks]）与下载整理带走外挂件共用这一份。
const Set<String> kSidecarAudioExtraExtensions = <String>{
  '.dts',
  '.dtshd',
  '.thd',
  '.truehd',
};

/// 纯函数：扩展名 [extension]（带点，大小写不敏感）是不是外挂音轨扩展名。
bool isSidecarAudioExtension(String extension) {
  final String ext = extension.toLowerCase();
  return kAudioExtensions.contains(ext) ||
      kSidecarAudioExtraExtensions.contains(ext);
}

/// 视频旁的一条外挂音轨（[listSidecarAudioTracks] 的产物）。
typedef SidecarAudioTrack = ({
  /// 相对视频所在目录的路径（同目录就是文件名；子目录里是 `子目录/文件名`，`/` 分隔）。
  String relativePath,

  /// 文件名里主干之后、扩展名之前的标记（`ep01.jpn.mka` → `jpn`，
  /// `Movie_Eng_Audio_5.1.mka` → `Eng_Audio_5.1`）；没有为 null。
  String? tag,
});

/// 主干之后的外挂音轨后缀：`<分隔符><标记>.<ext>` 或 `.<ext>`，分隔符取 `.` / `_` / `-`
/// （与下载整理器配外挂件同一口径；`Movie_Eng_Audio_5.1.mka` 用的是 `_`）。标记里不许
/// 出现路径分隔符。返回标记（可能为 null）；不是外挂音轨后缀返回 `false` 记号。
({bool ok, String? tag}) _sidecarAudioSuffix(String rest) {
  // 前面垫一个字符：裸的 `.flac`（无标记）在 path 包眼里是点文件、扩展名为空。
  final String ext = p.extension('x$rest');
  if (ext.isEmpty || !isSidecarAudioExtension(ext)) {
    return (ok: false, tag: null);
  }
  final String middle = rest.substring(0, rest.length - ext.length);
  if (middle.isEmpty) return (ok: true, tag: null);
  if (!'._-'.contains(middle[0])) return (ok: false, tag: null);
  final String tag = middle.substring(1).trim();
  if (tag.isEmpty || tag.length > 64 || tag.contains(RegExp(r'[\/]'))) {
    return (ok: false, tag: null);
  }
  return (ok: true, tag: tag);
}

/// 纯函数：视频 `<videoBaseNameNoExt>` 旁的全部外挂音轨。
///
/// - 位置：与视频同目录（[dirFiles]），或视频目录的**直接子目录**（[childDirFiles]：
///   子目录名 → 其中文件名；`Audio 5.1/<主干>_Eng_Audio_5.1.mka`）。
/// - 文件名：不分大小写以视频主干开头，后面是 `.<ext>` 或 `<.|_|->标记.<ext>`，ext 是
///   外挂音轨扩展名（[isSidecarAudioExtension]）。
/// - 归属：同目录 stem 更长、且同样配得上这个文件的视频认领走（最长主干认领，与外挂
///   字幕 [listSidecarSubtitles] 同一条规则）。
/// - 纯数字主干（`01.mkv`）不认子目录里的文件：`CDs/01.flac` 这类专辑曲目与剧集同号
///   很常见，不是外挂音轨（同目录照常认，`01.mkv` 旁的 `01.flac` 就是它的音轨）。
///
/// 同目录的在前、子目录的在后，各自保持输入顺序。不碰文件系统。
List<SidecarAudioTrack> listSidecarAudioTracks(
  String videoBaseNameNoExt,
  List<String> dirFiles, {
  Map<String, List<String>> childDirFiles = const <String, List<String>>{},
}) {
  final String stemLower = videoBaseNameNoExt.toLowerCase();
  if (stemLower.isEmpty) return const <SidecarAudioTrack>[];
  // 同目录里 stem 更长、以本 stem 开头的视频：可能把候选认领走。
  final List<String> longerStems = <String>[
    for (final String name in dirFiles)
      if (kVideoExtensions.contains(p.extension(name).toLowerCase()))
        if (p.basenameWithoutExtension(name).toLowerCase() case final String s
            when s.length > stemLower.length && s.startsWith(stemLower))
          s,
  ];
  ({bool ok, String? tag}) match(String name) {
    final String lower = name.toLowerCase();
    if (lower.length <= stemLower.length || !lower.startsWith(stemLower)) {
      return (ok: false, tag: null);
    }
    final ({bool ok, String? tag}) mine = _sidecarAudioSuffix(
      name.substring(videoBaseNameNoExt.length),
    );
    if (!mine.ok) return mine;
    for (final String longer in longerStems) {
      if (lower.startsWith(longer) &&
          lower.length > longer.length &&
          _sidecarAudioSuffix(name.substring(longer.length)).ok) {
        return (ok: false, tag: null);
      }
    }
    return mine;
  }

  final List<SidecarAudioTrack> out = <SidecarAudioTrack>[
    for (final String name in dirFiles)
      if (match(name) case (ok: true, tag: final String? tag))
        (relativePath: name, tag: tag),
  ];
  if (RegExp(r'^\d+$').hasMatch(videoBaseNameNoExt)) return out;
  for (final MapEntry<String, List<String>> child in childDirFiles.entries) {
    for (final String name in child.value) {
      if (match(name) case (ok: true, tag: final String? tag)) {
        out.add((relativePath: '${child.key}/$name', tag: tag));
      }
    }
  }
  return out;
}

/// 纯函数：外挂音轨标记 [tag] 给人看的名字与语言码。名字 = 标记里的 `_` 换成空格；
/// 标记的第一段（按 `.` / `_` / `-` / 空格切）是 2–3 个字母时当语言码（小写，
/// `jpn` / `eng` / `ja`），否则没有语言。没有标记时名字用文件名（[fileName]）。
({String label, String? language}) sidecarAudioLabel(
  String? tag,
  String fileName,
) {
  if (tag == null || tag.trim().isEmpty) {
    return (label: fileName, language: null);
  }
  final String first = tag.split(RegExp(r'[._\- ]')).first;
  return (
    label: tag.replaceAll('_', ' ').trim(),
    language: RegExp(r'^[A-Za-z]{2,3}$').hasMatch(first)
        ? first.toLowerCase()
        : null,
  );
}

/// 视频旁一条外挂音轨的落地结果（[discoverSidecarAudioTrackFiles] 的产物）：绝对
/// 路径 + 给人看的名字 / 语言码（[sidecarAudioLabel]）。
typedef SidecarAudioTrackFile = ({String path, String label, String? language});

/// 列 [dir] 的直接条目：文件名清单 + 子目录路径清单。读不了返回 null。
Future<({List<String> files, List<String> dirs})?> _listSidecarAudioDir(
  String dir,
) async {
  final List<String> files = <String>[];
  final List<String> dirs = <String>[];
  try {
    await for (final FileSystemEntity e in Directory(
      dir,
    ).list(followLinks: false)) {
      if (e is File) {
        files.add(p.basename(e.path));
      } else if (e is Directory) {
        dirs.add(e.path);
      }
    }
  } on FileSystemException {
    return null;
  }
  return (files: files, dirs: dirs);
}

/// 本机视频文件 [videoPath] 旁的全部外挂音轨（同目录 + 直接子目录，判据见
/// [listSidecarAudioTracks]），按发现顺序给出绝对路径与标签。本机播放器起播挂音轨、
/// 互联 host 给远端下发音轨（`/streamurl` 的 `externalAudioTracks`）共用这一份，
/// 两边认出的音轨不会不一样。目录读不了 / 没有时返回空表。
Future<List<SidecarAudioTrackFile>> discoverSidecarAudioTrackFiles(
  String videoPath,
) async {
  final String dir = p.dirname(videoPath);
  final ({List<String> files, List<String> dirs})? top =
      await _listSidecarAudioDir(dir);
  if (top == null) return const <SidecarAudioTrackFile>[];
  final String stem = p.basenameWithoutExtension(videoPath);
  final String stemLower = stem.toLowerCase();
  // 子目录只为找外挂音轨而读：只读一层、只读文件名，代价是几个 readdir。
  final Map<String, List<String>> children = <String, List<String>>{};
  for (final String child in top.dirs) {
    final ({List<String> files, List<String> dirs})? listed =
        await _listSidecarAudioDir(child);
    if (listed == null) continue;
    final List<String> hits = <String>[
      for (final String name in listed.files)
        if (name.toLowerCase().startsWith(stemLower)) name,
    ];
    if (hits.isNotEmpty) children[p.basename(child)] = hits;
  }
  return <SidecarAudioTrackFile>[
    for (final SidecarAudioTrack t in listSidecarAudioTracks(
      stem,
      top.files,
      childDirFiles: children,
    ))
      if (sidecarAudioLabel(t.tag, p.posix.basename(t.relativePath)) case (
        label: final String label,
        language: final String? language,
      ))
        (
          path: p.normalize(
            p.joinAll(<String>[dir, ...t.relativePath.split('/')]),
          ),
          label: label,
          language: language,
        ),
  ];
}
