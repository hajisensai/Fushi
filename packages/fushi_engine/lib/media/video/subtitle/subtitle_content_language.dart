/// 字幕**正文**语言检测（纯函数）。
///
/// 文件名标签（`[JPN]` / `[CHS]`）经常是错的——上传者复制模板、打包改名都会
/// 留下错标签；正文才是权威（参照 RSS-Subtitle-Manager 的同名判据）。本模块
/// 只看对白文本：ASS 取 `Dialogue:` 行第 10 字段起，SRT/VTT 去序号与时间轴，
/// 再剥 `{...}` / `<...>` 标签后统计假名 / 汉字 / 天城文基础字母 / 拉丁字母。
///
/// 判定规则（阈值与 RSS-Subtitle-Manager 对齐，全部有单测）：
/// - 天城文基础字母 ≥ 8（不含标点 `।॥॰`、数字 `०–९` 与组合元音/halant，避免
///   纯标点/数字行或英文里的短印地语引用误劫持）且多于假名、汉字与拉丁字母的
///   1/3 → 印地语；
/// - 否则假名 ≥ 8 → 日语；其中「无假名且汉字 ≥ 2 的行」与含假名行各自 ≥ 3 行且
///   占对白行 ≥ 20% → 中日双语（`日文行\N中文行` 的典型形态）；
/// - 否则汉字 ≥ 8 → 按简/繁判别字符集计数分简体/繁体；
/// - 否则拉丁字母 ≥ 30 → 英语；
/// - 都不够 → 未知（**不猜**）。
library;

/// 检测结果。粗粒度语言码投影见 [coarseLanguageCode]。
enum SubtitleContentLanguage {
  japanese,
  simplifiedChinese,
  traditionalChinese,

  /// 中日双语（同屏两行，学日语用户的高价值版本，单列一类不并入 zh）。
  bilingualJaZh,
  english,
  hindi,
  unknown,
}

/// 投影到既有 `ja/zh/en/ko/hi` 粗码；unknown → null。双语归 zh（含中文即可被「中文」筛选
/// 命中；细分标签由 [subtitleContentLanguageNativeLabel] 展示）。
String? coarseLanguageCode(SubtitleContentLanguage language) =>
    switch (language) {
      SubtitleContentLanguage.japanese => 'ja',
      SubtitleContentLanguage.simplifiedChinese ||
      SubtitleContentLanguage.traditionalChinese ||
      SubtitleContentLanguage.bilingualJaZh => 'zh',
      SubtitleContentLanguage.english => 'en',
      SubtitleContentLanguage.hindi => 'hi',
      SubtitleContentLanguage.unknown => null,
    };

/// 母语写法显示名（与 `jimakuLanguageLabel` 同姿态：不随界面语言变，不走 i18n）。
String? subtitleContentLanguageNativeLabel(SubtitleContentLanguage language) =>
    switch (language) {
      SubtitleContentLanguage.japanese => '日本語',
      SubtitleContentLanguage.simplifiedChinese => '简体中文',
      SubtitleContentLanguage.traditionalChinese => '繁體中文',
      SubtitleContentLanguage.bilingualJaZh => '中日双语',
      SubtitleContentLanguage.english => 'English',
      SubtitleContentLanguage.hindi => 'हिन्दी',
      SubtitleContentLanguage.unknown => null,
    };

/// 简体判别集：只在简体文本出现、繁体文本写作另一形的常用字。
const String _kSimplifiedOnlyChars =
    '们这对时东乐买卖医还见观说话读书写马鸟龙风'
    '电开关门问间众优传体华单卫压发变经给绝统继绿网义习学为点让边远运进军农'
    '动劳办务历层岁带帮广应张当录隐忆态怀恶悬爱战抢护报担拟拥挂币帅师归';

/// 繁体判别集：与 [_kSimplifiedOnlyChars] 一一对应的繁体形。
const String _kTraditionalOnlyChars =
    '們這對時東樂買賣醫還見觀說話讀書寫馬鳥龍風'
    '電開關門問間眾優傳體華單衛壓發變經給絕統繼綠網義習學為點讓邊遠運進軍農'
    '動勞辦務歷層歲帶幫廣應張當錄隱憶態懷惡懸愛戰搶護報擔擬擁掛幣帥師歸';

final Set<int> _simplifiedOnly = _kSimplifiedOnlyChars.runes.toSet();
final Set<int> _traditionalOnly = _kTraditionalOnlyChars.runes.toSet();

bool _isKana(int rune) =>
    (rune >= 0x3041 && rune <= 0x3096) || // 平假名
    (rune >= 0x30A1 && rune <= 0x30FA) || // 片假名（不含长音符/中点等标点）
    // 半角片假名（ｦ–ﾝ）：广播 CC 抽轨常见（`(ｲﾘｱ)ﾕﾌｨﾘｱ様｡`），不算进来
    // 纯半角片假名的日语字幕会被汉字计数判成中文。
    (rune >= 0xFF66 && rune <= 0xFF9D);

bool _isHan(int rune) =>
    (rune >= 0x4E00 && rune <= 0x9FFF) ||
    (rune >= 0x3400 && rune <= 0x4DBF) ||
    rune == 0x3005; // 々

/// 假名判据的公开出口（与正文语言检测同一套：平 / 片 / 半角片假名）。双语拆分
/// （`bilingual_subtitle_split.dart`）逐行判日语要和这里判「是不是双语」口径一致。
bool isSubtitleKanaRune(int rune) => _isKana(rune);

/// 汉字判据的公开出口（含扩展 A 与「々」），口径同 [isSubtitleKanaRune]。
bool isSubtitleHanRune(int rune) => _isHan(rune);

bool _isLatinLetter(int rune) =>
    (rune >= 0x41 && rune <= 0x5A) || (rune >= 0x61 && rune <= 0x7A);

/// 天城文**基础字母**判据：只计独立元音、辅音（含预组合 Nukta 辅音与扩展字母
/// 如 `ॲ`）、Avagraha `ऽ` 与 Om `ॐ`；显式排除天城文标点（`।` `॥` `॰`，`0x0964..0x0965` /
/// `0x0970`）、数字（`०–९`，`0x0966..0x096F`）以及组合元音/halant 等附加记号
/// （避免 `"।।।।।।।。”`、纯数字行或英文里夹少量天城文短语把整条轨劫持成印地语）。
bool _isDevanagariLetter(int rune) =>
    (rune >= 0x0904 && rune <= 0x0939) ||
    rune == 0x093D ||
    rune == 0x0950 ||
    (rune >= 0x0958 && rune <= 0x0961) ||
    (rune >= 0x0972 && rune <= 0x097F);

/// 天城文基础字母判据的公开出口，供证据语言判定（`subtitle_evidence.dart`）与
/// 双语行版式识别（`bilingual_line_layout.dart`）共用同一口径。
bool isSubtitleDevanagariRune(int rune) => _isDevanagariLetter(rune);

/// 从字幕全文提取「对白行」列表（纯函数，便于单测）。
///
/// - ASS/SSA：只取 `Dialogue:` 行的第 10 个逗号字段起（Text 字段本身可含逗号），
///   `\N`/`\n` 内联换行拆成多行（双语字幕的典型形态就在这一步现形）。
/// - SRT/VTT：丢纯序号行、时间轴行（含 `-->`）与 `WEBVTT` 头。
/// - 通用：剥 `{...}`（ASS 覆写块）与 `<...>`（HTML 风格标签）。
List<String> extractSubtitleDialogueLines(String text) {
  final List<String> out = <String>[];
  final bool looksAss = text.contains('Dialogue:');
  for (final String rawLine in text.split(RegExp(r'\r?\n'))) {
    String line = rawLine.trim();
    if (line.isEmpty) continue;
    if (looksAss) {
      if (!line.startsWith('Dialogue:')) continue;
      final List<String> parts = line.split(',');
      if (parts.length < 10) continue;
      line = parts.sublist(9).join(',');
    } else {
      if (line.contains('-->')) continue;
      if (RegExp(r'^\d+$').hasMatch(line)) continue;
      if (line == 'WEBVTT' || line.startsWith('NOTE ')) continue;
    }
    for (final String piece in line.split(RegExp(r'\\[Nn]'))) {
      final String cleaned = piece
          .replaceAll(RegExp(r'\{[^}]*\}'), '')
          .replaceAll(RegExp(r'<[^>]*>'), '')
          .trim();
      if (cleaned.isNotEmpty) out.add(cleaned);
    }
  }
  return out;
}

/// 见 library doc。输入是**解码后的全文**（字节 → 文本用既有
/// `decodeTextBytes`，本模块不管编码）。
SubtitleContentLanguage detectSubtitleContentLanguage(String text) {
  final List<String> lines = extractSubtitleDialogueLines(text);
  int totalKana = 0;
  int totalHan = 0;
  int totalDevanagari = 0;
  int totalLatin = 0;
  int hanOnlyLines = 0;
  int hanOnlyHan = 0;
  int kanaLines = 0;
  int contentLines = 0;
  int simplifiedHits = 0;
  int traditionalHits = 0;
  for (final String line in lines) {
    int lineKana = 0;
    int lineHan = 0;
    for (final int rune in line.runes) {
      if (_isKana(rune)) {
        lineKana++;
      } else if (_isHan(rune)) {
        lineHan++;
        if (_simplifiedOnly.contains(rune)) simplifiedHits++;
        if (_traditionalOnly.contains(rune)) traditionalHits++;
      } else if (_isDevanagariLetter(rune)) {
        totalDevanagari++;
      } else if (_isLatinLetter(rune)) {
        totalLatin++;
      }
    }
    totalKana += lineKana;
    totalHan += lineHan;
    if (lineKana > 0) kanaLines++;
    if (lineKana > 0 || lineHan > 0) contentLines++;
    if (lineKana == 0 && lineHan >= 2) {
      hanOnlyLines++;
      hanOnlyHan += lineHan;
    }
  }
  if (totalDevanagari >= 8 &&
      totalDevanagari > totalKana &&
      totalDevanagari > totalHan &&
      totalDevanagari > totalLatin ~/ 3) {
    return SubtitleContentLanguage.hindi;
  }
  if (totalKana >= 8) {
    // 双语的判据必须**对称**：两条轨都要占到实质的对白行比例。
    //
    // 旧判据是 `hanOnlyHan >= max(12, totalHan/5)` —— 只拿汉字**总量**跟它自己的
    // 五分之一比。这对「日语主体 + 零星汉字拟声行」方向有保护力，但反方向门槛恒被
    // 自己撑爆：一份中文字幕组的 .ass（300 行中文对白、~2500 汉字）只要带 20 行日文
    // OP/ED 卡拉 OK 歌词（中文字幕组几乎标配，8 个假名就够），就会 hanOnlyHan=2500
    // ≥ floor=500 而被判成「中日双语」——这次重做的核心卖点在最常见的样本上判错。
    //
    // 改成按**行占比**双向卡：两条轨各自既要有最低行数，又要各占对白行的 20% 以上。
    // 6% 的日文歌词行不构成日语轨，25% 的汉字拟声行也不构成中文轨（后者靠 >=3 行的
    // 最低行数挡住）。
    final bool bothTracksPresent = kanaLines >= 3 && hanOnlyLines >= 3;
    final bool bothTracksSubstantial =
        contentLines > 0 &&
        kanaLines * 5 >= contentLines &&
        hanOnlyLines * 5 >= contentLines;
    if (bothTracksPresent && bothTracksSubstantial) {
      return SubtitleContentLanguage.bilingualJaZh;
    }
    // 不是双语时还要选一条轨：假名行只是零星点缀（OP/ED 歌词）而正文全是无假名汉字
    // 行时，正文其实是中文，旧实现在这里一律返回日语，等于把中文字幕标成日语。
    // 反向仍偏保守：中文轨要够行数够总量才敢改判，否则维持日语。
    if (kanaLines < hanOnlyLines && hanOnlyLines >= 3 && hanOnlyHan >= 12) {
      return traditionalHits > simplifiedHits
          ? SubtitleContentLanguage.traditionalChinese
          : SubtitleContentLanguage.simplifiedChinese;
    }
    return SubtitleContentLanguage.japanese;
  }
  if (totalHan >= 8) {
    return traditionalHits > simplifiedHits
        ? SubtitleContentLanguage.traditionalChinese
        : SubtitleContentLanguage.simplifiedChinese;
  }
  if (totalLatin >= 30) return SubtitleContentLanguage.english;
  return SubtitleContentLanguage.unknown;
}

/// 正文检测结果是否**正面否定**「这是 [wanted] 语言的字幕」（BUG-3069）。
///
/// [wanted] 是字幕域语言码（`normalizeSubtitleLanguageCode` 的值域）。检测器只认得
/// 假名 / 汉字 / 拉丁字母三类，所以：
/// - 检测成日语 / 中文 / 中日双语是硬证据：与 [wanted] 不符即否定（双语对 `ja` 与
///   `zh` 都算符合——两条轨都在）；
/// - 检测成「英语」其实只是「拉丁字母为主」：法语、印尼语也长这样。它只能否定
///   中日韩这类非拉丁文字的 [wanted]；
/// - 检测不出（[SubtitleContentLanguage.unknown]）不否定任何东西——**不猜**。
bool subtitleContentContradictsLanguage(
  SubtitleContentLanguage detected,
  String wanted,
) => switch (detected) {
  SubtitleContentLanguage.japanese => wanted != 'ja',
  SubtitleContentLanguage.simplifiedChinese ||
  SubtitleContentLanguage.traditionalChinese => wanted != 'zh',
  SubtitleContentLanguage.bilingualJaZh => wanted != 'ja' && wanted != 'zh',
  SubtitleContentLanguage.english => const <String>{
    'ja',
    'zh',
    'ko',
    'hi',
  }.contains(wanted),
  SubtitleContentLanguage.hindi => !const <String>{
    'hi',
    'mr',
    'ne',
    'sa',
  }.contains(wanted),
  SubtitleContentLanguage.unknown => false,
};
