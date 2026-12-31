// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/lib/**
// tests-for-changes: packages/*/*

import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart'
    show
        Comment,
        CompilationUnit,
        Expression,
        ParenthesizedExpression,
        PrefixedIdentifier,
        PropertyAccess,
        SimpleIdentifier;
import 'package:flutter_test/flutter_test.dart';

import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';
import '../helpers/product_source_roots.dart';
import '../helpers/scan_scale.dart';
import '../helpers/source_corpus.dart';
import '../helpers/source_corpus_ast.dart';
import '../helpers/source_guard.dart';

Expression _unwrapParens(Expression expr) {
  Expression current = expr;
  while (current is ParenthesizedExpression) {
    current = current.expression;
  }
  return current;
}

int _countNakedRuneOrCharLength(CompilationUnit unit) {
  int count = 0;
  for (final PropertyAccess p in nodesOf<PropertyAccess>(unit)) {
    if (p.thisOrAncestorOfType<Comment>() != null) continue;
    if (p.propertyName.name != 'length') continue;
    final Expression? recv = receiverOf(p);
    if (recv == null) continue;
    final String? middle = switch (_unwrapParens(recv)) {
      PrefixedIdentifier(:final SimpleIdentifier identifier) => identifier.name,
      PropertyAccess(:final SimpleIdentifier propertyName) => propertyName.name,
      _ => null,
    };
    if (middle == 'runes' || middle == 'characters') {
      count++;
    }
  }
  return count;
}

/// BUG-2058 的**结构性**守卫：口径统一这件事本身此前零护栏。
///
/// 这条 PR 把「学习字数」从四种各写各的口径（视频字幕裸 `runes.length`、EPUB/漫画/
/// galgame 各自一套）收敛到一个原语上：Dart 侧 `countStudyChars`、JS 侧
/// `window.fushiStudyUnits`。但收敛完之后，**把任何一条路径改回旧口径，全套测试照绿**：
///
///   · `video_watch_tracker.dart` 的 `countStudyChars(_pendingCueText)` 改回
///     `_pendingCueText.runes.length` → 3262 例全绿（实测）；
///   · `reader_selection_scripts.dart` 里的调用点漏改一个（`fushiStudyUnits.isUnitEnd`
///     换回 `fushiReader.isMatchableChar`）→ 1445 例全绿（实测）。
///
/// 第二条的症状正是这条 PR 要防的那一个：`charOffset` 用错口径写进 DB，**续读位置静默
/// 偏移，不崩不报错**。行为测试抓不到它，因为每条路径单看都自洽——错的是「四条路径之间
/// 是否同源」，那是结构不变式，只有源码扫描能钉。
///
/// 三组断言，各防一个方向：
///   A. 四条 Dart 写入路径都必须调 `countStudyChars`，且自己不得再出现裸码点计数；
///   B. 全仓兜底：`.runes.length` / `.characters.length` 只许出现在白名单里那几处
///      **非学习字数**用途（日志截断 / 排版 / 查词索引 / 输入校验 / 富文本区间）；
///   C. JS 侧做**计数/偏移**的函数一律走 `fushiStudyUnits`，做 **cue 匹配/归一化**的
///      一律留 `isMatchableChar`——按行为分组，不按行号。两个方向都断言，避免「一刀切
///      全换成 fushiStudyUnits」把有声书 cue 匹配也顺手换掉。
void main() {
  // ── A. 四条学习字数写入路径 ──
  //
  // 每个域一条，路径写死是**故意**的：这四条就是全部的记账入口，新增第五条属于设计
  // 变更，应该由改动者显式把它加进这张表（顺带被 B 组的全仓兜底逼着表态）。
  // 文件不存在直接红（重命名不许静默放行）。
  //
  // 值是（路径，该路径必须出现的同源计数调用）。EPUB 的每章字数在原生章节扫描里算
  // （`ffc_parse_epub_chapter` 的 `studyChars`，与 `countStudyChars` 背后的
  // `ffc_parse_study_chars_utf16` 是同一个 `StudyCharState` 内核，组末另有断言钉住），
  // 所以它认的是扫描结果字段，不是 Dart 函数名。
  const Map<String, (String, String)> studyCharWritePaths =
      <String, (String, String)>{
        'EPUB 阅读器（每章 characters）': (
          '../packages/fushi_engine/lib/epub/epub_book.dart',
          '.studyChars!',
        ),
        '漫画（每页 charsRead）': (
          'lib/src/media/manga/manga_reading_stats.dart',
          'countStudyChars(',
        ),
        '视频字幕（StudyClock.addChars）': (
          'lib/src/media/video/video_watch_tracker.dart',
          'countStudyChars(',
        ),
        'galgame（活动累加器）': (
          'lib/src/mining/galgame_char_count.dart',
          'countStudyChars(',
        ),
      };

  group('A. 四条学习字数写入路径同源', () {
    studyCharWritePaths.forEach((String domain, (String, String) entry) {
      final (String path, String sameSourceCall) = entry;
      test('[$domain] 走 countStudyChars，且自己不再裸数码点', () {
        final File f = File(path);
        expect(
          f.existsSync(),
          isTrue,
          reason:
              '$path 不在了。学习字数写入路径重命名/删除必须同步改这张表，'
              '否则守卫会静默退化成零断言。',
        );
        // 剥注释：video_watch_tracker.dart 的注释里就写着「此前是裸 runes.length」，
        // 不剥的话反向断言会被自己的迁移说明命中。
        final String src = maskComments(f.readAsStringSync());
        expect(
          src.contains(sameSourceCall),
          isTrue,
          reason:
              '$path 不再调 $sameSourceCall —— $domain 这一条又自己算了一套口径。\n'
              '四个域的字数进的是同一列（study_segments.chars），口径不同源时'
              '跨媒体的每日目标与热力图本身就不成立。',
        );
        for (final String naked in const <String>[
          '.runes.length',
          '.characters.length',
        ]) {
          expect(
            src.contains(naked),
            isFalse,
            reason:
                '$path 里出现了 $naked —— 学习字数写入路径不许裸数码点/字素，'
                '一律走 countStudyChars（../packages/fushi_engine/lib/stats/study_char_count.dart）。',
          );
        }
      });
    });

    test('[EPUB 阅读器] 原生章节扫描的字数与 countStudyChars 同一个内核', () {
      // countStudyChars → ffc_parse_study_chars_utf16 → StudyCharState（parse.rs）；
      // 章节扫描必须用同一个状态机数纯文本，不许在 epub.rs 里另写一套判定。
      const String scan = '../native/fushi_compute/src/parse/epub.rs';
      final String src = File(scan).readAsStringSync();
      expect(
        src.contains('StudyCharState::default()') &&
            src.contains('add_utf16(&pt.text)'),
        isTrue,
        reason: '$scan 的每章字数不再走 StudyCharState —— 与其它三个域口径不同源。',
      );
    });
  });

  // ── B. 全仓兜底：裸码点计数只许留在白名单里那几处非学习字数用途 ──
  //
  // A 组只钉住已知的四条路径；新加的第五条写入路径（新媒体类型）不会出现在那张表里。
  // 这一组反过来扫全树，逼任何新的 `.runes.length` / `.characters.length` 显式表态：
  // 要么它是学习字数（那就该用 countStudyChars），要么它是普通长度（那就登记进来）。
  group('B. 裸码点/字素计数的全仓白名单', () {
    test('lib/ 与 packages/*/lib 下没有未登记的裸码点计数', () {
      // 路径（正斜杠、相对本测试的扫描根）→ 允许出现的**次数**。数量也钉住：同一文件
      // 里多冒出一处同样要表态，这正是「漏改一个」的形状。
      const Map<String, int> allowed = <String, int>{
        // 截屏识字诊断日志：每个识别框的字素数（`…/12c`），是排障摘要不是学习计数。
        'lib/src/floating_ball/app_floating_ball_host.dart': 1,
        // 发现页搜索相关度：查询词按码点数加权算命中覆盖率，是排序判据不是学习计数。
        'lib/src/media/discovery/discovery_search_relevance.dart': 1,
        // BUG-2767 切片 OCR 合并：重叠区重复行去重时按文本码点长度排序（长行先
        // 占位、短行若被包含就丢），比较器两侧各一处，是排序键不是学习计数。
        'packages/fushi_engine/lib/ocr/ocr_page_tiling.dart': 2,
        // 加密音乐备份的口令长度门（LockedMusicBackup.acceptsPassphrase，对话框与
        // 内核调用前共用这一处）：按码点数校验口令，不是学习计数。
        'packages/fushi_engine/lib/sync/locked_music_backup.dart': 1,
        // AI 整理库：新合集名的长度上限（80 个码点），是校验判据不是学习计数。
        'packages/fushi_engine/lib/media/collections/library_organize/library_organize_plan.dart':
            1,
        // TXT 分章：自动识别的标题长度上限、用户正则认的标题长度上限（按码点，两处），
        // 是「这行像不像标题」的判据不是学习计数。
        'packages/fushi_engine/lib/media/audiobook/text_chapter_detector.dart':
            2,
        // PDF 文字层：一页文字层字素数是否达到「整页正文就是文字层」门槛
        // （kPdfTextLayerCompletePageMinChars），是覆盖判据不是学习计数。
        'packages/fushi_engine/lib/media/manga/manga_pdf_text_layer.dart': 1,
        // 年度总结挑「最像一句话」的收藏句：按句子码点长度打分（长度适中优先），
        // 是挑选判据不是学习计数。
        'packages/fushi_engine/lib/stats/year_wrapped.dart': 1,
        // 全屏歌词动画（PR #4211，照 folia-major 移植）：按歌词行的码点 / 字素数排版
        // （逐字格宽、气泡与图形尺寸、单字判定、按字数分配时长），是排版几何与动画
        // 计时，不是学习计数。cappella_scene 那处是逐字排布计划的条目数。
        'lib/src/media/music/lyrics/visualizer/modes/cappella/cappella_messages.dart':
            1,
        'lib/src/media/music/lyrics/visualizer/modes/cappella/cappella_scene.dart':
            1,
        // hanabi_collage_plan：拼贴字块宽度按码点数估算、片头标题按码点数定字号（排版几何）。
        'lib/src/media/music/lyrics/visualizer/modes/hanabi/hanabi_collage_plan.dart':
            2,
        'lib/src/media/music/lyrics/visualizer/modes/hanabi/hanabi_text_layout.dart':
            1,
        'lib/src/media/music/lyrics/visualizer/modes/metaphor/metaphor_figures.dart':
            1,
        'lib/src/media/music/lyrics/visualizer/modes/mindscape/mindscape_layout.dart':
            1,
        'lib/src/media/music/lyrics/visualizer/modes/mindscape/mindscape_scene.dart':
            1,
        'lib/src/media/music/lyrics/visualizer/modes/partita/partita_layout.dart':
            2,
        // 漫画页面注音（BUG-5216）：无逐行框时按最长行码点数均分行框（两处，是
        // 排版几何），学已注音词时单字底本不学（一处，是匹配判据），都不是学习计数。
        'packages/fushi_engine/lib/media/manga/manga_ruby.dart': 3,
        // 作品图谱 L5 人物同名建议：归一化后的名字短于 2 个码点不出建议键（单字名
        // 撞名太多），是匹配判据不是学习计数。
        'packages/fushi_engine/lib/media/people/person_identity.dart': 1,
        // TTS 角色读音替换：「单字人名简称只在称呼后缀前命中」的判断（源串恰好一个
        // 码点），是匹配判据不是学习计数。
        'packages/fushi_engine/lib/tts/cast/cast_text_substitution.dart': 1,
        // 媒体追踪书目关联：书名方括号里的人名长度上限（≤24 码点才当作者名），
        // 与繁简折叠时「折叠结果恰好是单个码点」的判断，是匹配判据不是学习计数。
        'packages/fushi_engine/lib/media/tracking/book_tracking_link.dart': 2,
        // 视频字幕 AI 校对（spec 2026-10-19）：S4 片假名名字编辑距离 1 的长度比较
        // （与基准 consistency.py 的 len() 同口径），是匹配判据不是学习计数。
        'packages/fushi_engine/lib/media/video/subtitle/asr_proofread/subtitle_consistency_pass.dart':
            1,
        // 专名表身份校验：人名分段长度、「≥2 字才算听到」「≥3 字高频词」的门槛，
        // 是校验判据不是学习计数。
        'packages/fushi_engine/lib/media/video/subtitle/asr_proofread/subtitle_glossary_builder.dart':
            4,
        // 校对费用预估：按提示词 / 回复字符数估 token，是费用估算不是学习计数。
        'packages/fushi_engine/lib/media/video/subtitle/asr_proofread/video_subtitle_pipeline.dart':
            2,
        // ASS 歌词行逐字 \kf：每个码点一段唱时，唱时表长度须等于文本码点数才输出卡拉 OK，
        // 是对齐校验不是学习计数。
        'packages/fushi_engine/lib/media/video/subtitle/asr_proofread/subtitle_ass_style_transfer.dart':
            1,
        // 排行榜昵称长度校验（与服务端「1–24 个码点」同口径），是表单校验不是记账。
        'lib/src/pages/implementations/leaderboard/leaderboard_account_page.dart':
            1,
        'lib/src/pages/implementations/leaderboard/leaderboard_sign_in_page.dart':
            1,
        // 复习时编辑：卡片 HTML 里一个字符实体解码后是否恰好是单个码点（能否当作一个
        // 可见字符映射回字段 HTML 偏移），是选区映射判据不是学习计数。
        'lib/src/srs/srs_review_edit.dart': 1,
        // galgame 校准 OCR：判断一个 CTC token / 墨迹单元是否恰好是单个码点（能否
        // 与源文本逐字对齐），是对齐校验不是记账。
        'lib/src/ocr/gal_lookup_calibration_ocr.dart': 1,
        'lib/src/ocr/gal_lookup_ocr_ink_geometry.dart': 1,
        // 媒体库全景：「像一个日语单词」的长度上限（≤12 码点）与展示词截断（16 码点），
        // 是展示判据不是学习计数。
        'lib/src/media/panorama/panorama_library.dart': 2,
        // 有声书片段排版：决定字号/换行的文本长度，不进统计。
        'lib/src/media/audiobook/audiobook_clip_pipeline.dart': 1,
        // 判断是否「逐字 cue」（per-character cue），不是计数。
        'lib/src/media/video/video_subtitle_jump_panel.dart': 1,
        // 从上面那个面板抽出来的共享整句渲染器：字素数是**键盘光标在句内左右移动
        // 的边界**（_handleKey 里 count == 0 就不接键），是导航不是记账。
        'lib/src/media/video/subtitle_transcript_text.dart': 1,
        // 游戏串流手柄查词模式：当前行与命中词的字素数是查词光标的移动边界、跳过
        // 命中词的步长与命中高亮范围（_moveLookupCaret / lookupHighlight），是导航不是记账。
        'lib/src/pages/implementations/game_stream_page.dart': 2,
        // 手柄查词模式（书 / 漫画 / 视频三处 ControllerLookupTarget）：查词命中长度
        // 由 UTF-16 码元折成字素、光标到句尾的字素数、扫描出的查询串字素数，都是查词
        // 选区右端的上界与步长，是导航不是记账。
        'lib/src/lookup/lookup_match_measure.dart': 1,
        'lib/src/media/manga/reader/page/manga_controller_lookup_target.dart':
            1,
        'lib/src/pages/implementations/reader_fushi/controller_lookup.part.dart':
            1,
        'lib/src/pages/implementations/video_fushi/controller_lookup.part.dart':
            1,
        // 无封面时按标题生成的封面：首字母的字素数决定排版字号（一字 / 两字），
        // 是排版不是记账。
        'lib/src/utils/components/fushi_generated_cover.dart': 1,
        // 书店系列注记（`<系列名> (文库名)`）判据：尖括号内少于 2 个码点不当系列名，
        // 是解析校验不是记账。
        'packages/fushi_engine/lib/media/collections/store_series_annotation.dart':
            1,
        // 玻璃输入框的字数计数器（maxLength 显示），是表单 UI 不是记账。
        'lib/src/utils/components/glass/fushi_glass_inputs.dart': 1,
        // 源文本条是否被查词高亮完整覆盖：字素坐标范围比较，不写学习统计。
        'lib/src/utils/components/clipboard_lookup_text_panel.dart': 1,
        // galgame 文本线程记忆：按最近预览行码点长度的中位数（典型行长）区分同一
        // hook code 下的名字牌 / 正文兄弟线程，是线程消歧不是记账。
        'lib/src/mining/gal_hook_session_controller.dart': 1,
        // OCR 行逐字框数校验：Rust 内核按「每个码点 4 个 float」收框，这里用码点数
        // 预检长度对不上就不交给内核，是 FFI 契约校验不是记账。
        'lib/src/mining/gal_ocr_line_source.dart': 1,
        // BUG-2091 字幕查词高亮：把引擎回报的匹配长度（**码点**数）折算成 grapheme
        // 数，供高亮区间用。是长度换算不是记账——查词字数走的是制卡那条路。
        'lib/src/pages/implementations/video_fushi_page.dart': 1,
        // 复习卡面点词查词：点击位置的码元偏移折成字素下标（查词高亮定位），以及
        // 查词串的长度上限（100 字素）保护；是定位 / 校验不是记账。
        'lib/src/pages/implementations/srs/srs_card_lookup.dart': 2,
        // 音乐歌词页手柄查词的选区右端上限：光标到行尾的字素数，是定位不是记账。
        'lib/src/pages/implementations/music/music_lyrics_page.dart': 1,
        // 捐赠内容文件的 `chars` 特征（srsDonationCharCount）：词头码点数，是与训练端
        // tool/rwkv_train content.py（Python len = 码点数）的线上契约，不是学习计数。
        'packages/fushi_engine/lib/srs/apkg/srs_donation_content.dart': 1,
        // 签给浏览器扩展的凭据名：长度上限校验（最多 64 个码点），不是学习计数。
        'packages/fushi_engine/lib/sync/interconnect_extension_tokens.dart': 1,
      };

      final Map<String, int> found = <String, int>{};
      int scanned = 0;

      final Directory pkgs = Directory('../packages');
      expect(
        pkgs.existsSync(),
        isTrue,
        reason: '../packages 不存在——测试的工作目录不是 fushi/，扫描面塌了',
      );
      for (final SourceFile f in productDartSources()) {
        scanned++;
        if (!f.text.contains('.runes') && !f.text.contains('.characters')) {
          continue;
        }
        final int n = _countNakedRuneOrCharLength(f.unit);
        if (n == 0) continue;
        final String prefix = f.path.startsWith('../packages/')
            ? 'packages/${f.path.split('/')[2]}/'
            : '';
        found['$prefix${f.path.substring(f.path.indexOf('lib/'))}'] = n;
      }
      expectScanScale(
        scanned,
        what: 'fushi/lib + packages/*/lib 下的 .dart',
        atLeast: 900,
        measured: 1210,
      );

      final List<String> offenders = <String>[];
      found.forEach((String path, int n) {
        final int? cap = allowed[path];
        if (cap == null) {
          offenders.add('$path: $n 处（未登记）');
        } else if (n != cap) {
          offenders.add('$path: $n 处（白名单登记的是 $cap 处）');
        }
      });
      // 白名单里登记了、实际却一处都没有 = 那处被删了或被改成 countStudyChars 了；
      // 不清理白名单，它就会一直替某个不存在的用途留着口子。
      for (final String path in allowed.keys) {
        if (!found.containsKey(path)) {
          offenders.add('$path: 白名单登记了但一处都没扫到（白名单该清了）');
        }
      }
      expect(
        offenders,
        isEmpty,
        reason:
            '`.runes.length` / `.characters.length` 的白名单对不上：\n'
            '${offenders.join('\n')}\n\n'
            '如果它是**学习字数**，改用 countStudyChars'
            '（../packages/fushi_engine/lib/stats/study_char_count.dart）；\n'
            '如果它是普通字符串长度（日志/排版/校验/索引），把它登记进本测试的白名单'
            '并写清用途。',
      );
    });
  });

  // ── C. JS 侧：计数走 fushiStudyUnits，cue 匹配留 isMatchableChar ──
  //
  // 判据按**行为分组**（函数名），不按行号——行号会随任何编辑漂移，漂移后的守卫要么
  // 假红要么假绿。两个方向都断言：
  //   · 计数函数里出现 isMatchableChar = 「调用点漏改一个」，charOffset 静默偏移；
  //   · cue 匹配函数里出现 fushiStudyUnits = 「一刀切全换」，有声书高亮对不上音频。
  const String engine = 'assets/reader_engine';
  const String corePath = '$engine/core.js';
  const String pagedPath = '$engine/mode_paginated.js';
  const String continuousPath = '$engine/mode_continuous.js';
  const String selectionPath = '$engine/selection.js';
  const String vnPath = '$engine/mode_vn.js';

  // `<文件>|<JS 函数头>` → **逐个出现**必须命中的证据串（按文件出现顺序）。
  //
  // 列表长度即「这个函数在文件里有几份实现」：分页 mode 与连续 mode 各有一份
  // `getFirstVisibleCharOffset` / `scrollToCharOffset`（各在自己的文件里），VN 有一份
  // 真实现加一份转发。长度也是断言的一部分——多冒出一份没登记的实现就红，这正是
  // 「漏改一个」的形状。
  //
  // 证据串两种：
  //   · `fushiStudyUnits` —— 自己就在数，必须走学习单位原语；
  //   · 某个**已被本表钉住**的计数函数名 —— 它只是转发，被转发方已在表里。
  //     转发是合法的，但转发目标必须自己也在本表内，否则等于开了后门。
  const Map<String, List<String>> countingFns = <String, List<String>>{
    // 第一处是 R.textSemantics 的真实现（三种 mode 共用的唯一一份）；第二处是分页 / 连续
    // fushiReader 上的转发。
    '$corePath|countChars: function(text) {': <String>[
      'fushiStudyUnits',
      'R.textSemantics.countChars',
    ],
    '$corePath|countCharsBeforeViewport: function(': <String>[
      'fushiStudyUnits',
    ],
    '$corePath|countCharsBeforeViewportPaged: function(': <String>[
      'fushiStudyUnits',
    ],
    // 分页 mode 转发给 _charOffsetAtPoint（下一条已钉；页首 / 页尾两个 caret 探点共用
    // 同一份「节点基址 + 节点内学习单位累加」）；连续 mode 自己数。
    '$pagedPath|getFirstVisibleCharOffset: function() {': <String>[
      '_charOffsetAtPoint',
    ],
    '$continuousPath|getFirstVisibleCharOffset: function() {': <String>[
      'fushiStudyUnits',
    ],
    '$pagedPath|_charOffsetAtPoint: function(': <String>['fushiStudyUnits'],
    // 分页版自己数；连续版转发给 collapsedRangeAtCharOffset（下一条已钉）。
    '$pagedPath|scrollToCharOffset: function(': <String>['fushiStudyUnits'],
    '$continuousPath|scrollToCharOffset: function(': <String>[
      'collapsedRangeAtCharOffset',
    ],
    '$continuousPath|collapsedRangeAtCharOffset: function(': <String>[
      'fushiStudyUnits',
    ],
    '$selectionPath|getNormalizedOffset: function(': <String>[
      'fushiStudyUnits',
    ],
    // VN 内容流的转发：textSemantics() 就是 core 的 R.textSemantics（上面第一处）。
    '$vnPath|countChars(text) {': <String>['textSemantics().countChars'],
    '$vnPath|textItems: function() {': <String>['fushiStudyUnits'],
  };
  const List<List<String>> cueMatchingFns = <List<String>>[
    <String>[corePath, 'buildSentenceAudioNormIndex: function() {'],
    <String>[vnPath, 'collectMatchableSegments: function('],
  ];

  /// 引擎 JS 源码，注释等长掩成空白（下标与行数不漂移）。
  String maskedEngineSource(String path) {
    final File f = File(path);
    expect(f.existsSync(), isTrue, reason: '$path 不在了');
    return maskJsComments(f.readAsStringSync());
  }

  /// 按**缩进**取 JS 函数体：从函数头那一行起，到第一条「与函数头同缩进的收口行」
  /// （`}` / `},` / `};`）为止。
  ///
  /// 不用花括号配对：JS 里的正则字面量 / 字符串会把配对带偏。引擎文件的 JS 缩进稳定，
  /// 行锚点确定。同名函数（同一文件里出现多次的 `countChars(text) {`）**全部**取出来
  /// 逐个断言，不许只看第一个。
  ///
  /// [source] **必须**是 [maskJsComments] 掩过的：`textItems` 里那句「有声书 cue 的
  /// collectMatchableSegments 仍走 isMatchableChar」注释不掩就会先被 `contains` 命中，
  /// 把一条本该绿的反向断言变成恒红。共享掩码是**等长**的（注释字符换空白、不删行），
  /// 行数与缩进都不漂移，所以下面按缩进取收口行的锚点照旧成立。手写剥注释是全仓禁用
  /// 形态（守卫 `test/tools/source_guard_adoption_test.dart`）：它放过块注释与行尾注释，
  /// 删行还会让下标与原文错位。
  List<String> jsFunctionBodies(String source, String header) {
    final List<String> lines = maskJsComments(source).split('\n');
    final List<String> bodies = <String>[];
    for (int i = 0; i < lines.length; i++) {
      final String line = lines[i];
      final int at = line.indexOf(header);
      if (at < 0) continue;
      final String indent = RegExp(r'^\s*').firstMatch(line)!.group(0)!;
      final StringBuffer body = StringBuffer();
      bool closed = false;
      for (int j = i + 1; j < lines.length; j++) {
        final String trimmedRight = lines[j].trimRight();
        if (trimmedRight == '$indent}' ||
            trimmedRight == '$indent},' ||
            trimmedRight == '$indent};') {
          closed = true;
          break;
        }
        body.writeln(lines[j]);
      }
      expect(
        closed,
        isTrue,
        reason:
            '取不到 `$header` 的函数体收口行（缩进 ${indent.length} 空格）。'
            '缩进变了就换锚点，别把守卫留在恒不匹配的状态上——那等于零断言。',
      );
      bodies.add(body.toString());
    }
    return bodies;
  }

  group('C. JS 计数口径按行为分组', () {
    countingFns.forEach((String key, List<String> evidence) {
      final int bar = key.indexOf('|');
      final String path = key.substring(0, bar);
      final String header = key.substring(bar + 1);
      test('[计数] ${path.split('/').last} · $header 走学习单位口径', () {
        final List<String> bodies = jsFunctionBodies(
          maskedEngineSource(path),
          header,
        );
        expect(
          bodies.length,
          evidence.length,
          reason:
              '$path 里 `$header` 有 ${bodies.length} 份实现，本表登记了 '
              '${evidence.length} 份。\n'
              '多出来的那份没被任何断言盯着 —— 这正是「调用点漏改一个」的形状；'
              '少了则是函数改名/删除，同步改表。',
        );
        for (int i = 0; i < bodies.length; i++) {
          final String body = bodies[i];
          expect(
            body.contains(evidence[i]),
            isTrue,
            reason:
                '$path 的 `$header`（第 ${i + 1} 处）里找不到 '
                '`${evidence[i]}`。\n'
                '这是**计数/偏移**函数，口径必须与 Dart countStudyChars 同源'
                '（自己数就走 window.fushiStudyUnits，转发就转给本表里的另一条）；'
                '换回逐码点判据会让 charOffset 用错口径写进 DB —— '
                '续读位置静默偏移，不崩不报错。',
          );
          expect(
            body.contains('isMatchableChar'),
            isFalse,
            reason:
                '$path 的 `$header`（第 ${i + 1} 处）里出现了 isMatchableChar。\n'
                'isMatchableChar 是**有声书 cue 匹配/归一化**的白名单判据，'
                '不是学习单位判据；拿它做计数就是「调用点漏改一个」的形状。',
          );
        }
      });
    });

    for (final List<String> entry in cueMatchingFns) {
      final String path = entry[0];
      final String header = entry[1];
      test('[cue 匹配] ${path.split('/').last} · $header 保留 isMatchableChar', () {
        final List<String> bodies = jsFunctionBodies(
          maskedEngineSource(path),
          header,
        );
        expect(bodies, isNotEmpty, reason: '$path 里找不到 `$header`');
        for (final String body in bodies) {
          expect(
            body.contains('isMatchableChar'),
            isTrue,
            reason:
                '$path 的 `$header` 丢了 isMatchableChar。\n'
                '这是有声书 cue 与 DOM 文本的**归一化匹配**，口径必须与音频侧的'
                'AudioTextNormalizer 一致，不是学习单位口径。',
          );
          expect(
            body.contains('fushiStudyUnits'),
            isFalse,
            reason:
                '$path 的 `$header` 改用了 fushiStudyUnits。\n'
                '把 cue 匹配也一刀切换成学习单位判据，会让有声书高亮与音频对不上。',
          );
        }
      });
    }

    test('取函数体的锚点自身可信（不会把相邻函数一起吞进来）', () {
      final String src = maskedEngineSource(selectionPath);
      final List<String> bodies = jsFunctionBodies(
        src,
        'getNormalizedOffset: function(',
      );
      expect(bodies.length, 1);
      final String body = bodies.single;
      expect(body.contains('fushiStudyUnits.isUnitEnd'), isTrue);
      // 紧邻的下一个函数不得被吞进来——否则「这个函数里有没有 X」的断言就没意义了。
      expect(
        body.contains('clearHighlightWrappers: function'),
        isFalse,
        reason: '函数体收口失败，把下一个方法也吞进来了',
      );
    });
  });
}
