import 'package:test/test.dart';
import '../helpers/reader_engine_sources.dart';

/// BUG-492 (TODO-1053 Bug A) 源码守卫：收藏/制卡写入的 sectionIndex 必须绑定到「选中该句
/// 时」的真实章号，不能在写入时刻再读裸 _currentChapter（有声书连续推进/跨章滚动会在选区
/// 与写入之间异步改写 _currentChapter → 记成相邻错章 → 恢复端跳错章、charAnchor 在错章内
/// 合法 → scrollToCharOffset 静默停错位）。
///
/// 契约：① 存在选区时刻快照字段（ReaderSelectionController.sectionIndex）+ 消费 getter
/// _favoriteSectionIndex；② 收藏 toggle / 制卡 / isFavorited 查询三处消费 _favoriteSectionIndex
/// 而非裸 _lookupSectionIndex；③ 三个选区缓存点都同批快照 section；④ 恢复端对越界 charAnchor
/// 有回退章首兜底（护住旧脏收藏），不静默停错位。
void main() {
  String read(String path, {List<String> engine = const <String>[]}) =>
      readReaderSources(dart: <String>[path], engine: engine);

  test('选区章号快照字段 + _favoriteSectionIndex 消费 getter', () {
    final String src = read(
      'lib/src/pages/implementations/reader_fushi_page.dart',
    );
    final String controller = read(
      'lib/src/pages/implementations/reader_fushi/controllers/reader_selection_controller.dart',
    );
    expect(
      controller,
      contains('int? _sectionIndex;'),
      reason: '选区时刻快照所属章号的字段必须存在',
    );
    expect(
      src,
      contains(
        'int get _favoriteSectionIndex =>\n'
        '      _selection.sectionIndex ?? _lookupSectionIndex;',
      ),
      reason: '消费 getter 优先用快照、无快照回退当前 _lookupSectionIndex',
    );
    // clear 时复位快照，避免跨句串味。
    expect(
      controller,
      contains('_sectionIndex = null;'),
      reason: 'clear 必须复位选区章号快照',
    );
    expect(
      src,
      contains('_selection.clear();'),
      reason: 'clearDictionaryResult 必须清选区快照',
    );
  });

  test(
    '收藏 toggle 与制卡写入的 section 取自 _favoriteSectionIndex（非裸 _lookupSectionIndex）',
    () {
      final String chrome = read(
        'lib/src/pages/implementations/reader_fushi/chrome.part.dart',
      );
      final String mining = read(
        'lib/src/pages/implementations/reader_fushi/mining.part.dart',
      );
      final String compact = chrome.replaceAll(RegExp(r'\s+'), '');
      expect(
        compact,
        contains(
          'finalint?section=selection==null?_favoriteSectionIndex:selection.sectionIndex;',
        ),
        reason: '显式拖选只用快照本身的章号，只有查词收藏取查词快照',
      );
      final int before = compact.indexOf(
        'finalintbodySection=_currentChapter;',
      );
      final int capture = compact.indexOf(
        '_menuSelectionFor(nativeSelection,bodySection)',
      );
      expect(before, isNonNegative);
      expect(capture, greaterThan(before));
      expect(
        capture,
        lessThan(compact.indexOf('awaitshowFushiContextMenu<String>(', before)),
      );
      expect(
        compact,
        contains('_toggleFavoriteSentence(selection:favoriteSelection)'),
      );
      expect(
        compact,
        contains(
          '_selection.showActionBar(_menuSelectionFor(data,_currentChapter),',
        ),
      );
      expect(compact, contains('_toggleFavoriteSentence(selection:taken)'));
      expect(compact, contains('finalint?section=selection.sectionIndex;'));
      expect(compact, contains('finalint?offset=selection.offset;'));
      expect(
        compact,
        contains(
          'resolveLyricsStudySelection(rows:rows,window:_lyrics.cueList,text:data.text,',
        ),
      );
      // 回看会话（BUG-2503）把卡片自带的章号放在前面：回写到原卡的 section 必须是
      // 那张卡的章，不是当前查词位置；普通制卡仍取选区快照 getter。
      expect(
        mining,
        contains(
          'final int section =\n'
          '          context.sourceLink?.chapterIndex ?? _favoriteSectionIndex;',
        ),
        reason: '制卡历史落库的 section 必须来自选区快照 getter（回看时卡片章号优先）',
      );
      // 不得再在这两处直接用裸 _lookupSectionIndex 当 section 写入。
      expect(
        chrome.contains('final int section = _lookupSectionIndex;'),
        isFalse,
        reason: '收藏写入点不得回退裸 _lookupSectionIndex',
      );
      expect(
        mining.contains('final int section = _lookupSectionIndex;'),
        isFalse,
        reason: '制卡写入点不得回退裸 _lookupSectionIndex',
      );
    },
  );

  test('三个选区缓存点都同批快照 section；isFavorited 查询消费快照', () {
    final String lookup = read(
      'lib/src/pages/implementations/reader_fushi/lookup.part.dart',
    );
    final String chrome = read(
      'lib/src/pages/implementations/reader_fushi/chrome.part.dart',
    );
    // 歌词 cue 路径在 lookup.part 自己写快照（章号取自 cue fragment）。
    expect(
      lookup,
      contains('sectionIndex: frag.sectionIndex,'),
      reason: '歌词 cue 路径要写 section 快照',
    );
    // 主 onTextSelected 路径经共用写点 `_applyLookupStateFromSelectionData`
    // （chrome.part，下面那条断言钉的就是它）写快照，不再自己抄一份（BUG-4824）。
    expect(
      lookup,
      contains('_applyLookupStateFromSelectionData(data);'),
      reason: 'lookup 主选区路径要经共用写点写 section 快照',
    );
    // 原生选区路径（导出/制卡）也写快照。
    expect(
      chrome.replaceAll(RegExp(r'\s+'), ''),
      contains(
        '_selection.adoptSelectionData(data,sectionIndex:_lookupSectionIndex,'
        'lyricsSelection:_lyricsSelectionFor(data),);',
      ),
      reason: '原生选区路径同样锁定所属章号',
    );
    // isFavorited 查询用快照 getter，保证「是否已收藏」判定与写入同源 section。
    expect(
      lookup,
      contains('sectionIndex: _favoriteSectionIndex,'),
      reason: 'isFavorited 查询 section 与写入同源，避免星标判定错位',
    );
  });

  test('恢复端对越界 charAnchor 有回退章首兜底（分页 + 连续两 shell）', () {
    final String js = read(
      'lib/src/reader/reader_pagination_scripts.dart',
      engine: const <String>['core', 'mode_paginated', 'mode_continuous'],
    );
    expect(
      js,
      contains('charOffsetInRange: function(charOffset)'),
      reason: '共享越界判据必须存在',
    );
    // 连续 shell：越界回退章首。
    expect(
      js,
      contains('if (!this.charOffsetInRange(charOffset)) {'),
      reason: '连续恢复越界回退 scrollToChapterStart',
    );
    // 分页 shell：越界 / 章首(charOffset<=0，BUG-594) 回退章首（scrollToProgressPaged 0）。
    expect(
      js,
      contains('if (charOffset <= 0 || !this.charOffsetInRange(charOffset)) {'),
      reason: '分页恢复越界 / charOffset<=0 章首回退 scrollToProgressPaged(context, 0)',
    );
  });
}
