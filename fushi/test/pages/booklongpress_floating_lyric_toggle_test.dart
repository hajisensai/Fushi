import 'package:test/test.dart';
import 'reader_history_source_corpus.dart';

/// 守卫（TODO-160子d / BUG-227 / TODO-291 阶段2）：书架长按 EPUB 书籍菜单的 extraActions
/// 含悬浮字幕入口。TODO-291 阶段2 把该入口从「只切 setShowFloatingLyric 偏好」升级为
/// 「启动该书的后台听书会话」（无正在播用该书启动 + 拉悬浮窗；该书已是活动会话则停止），
/// 走 AudiobookSessionHost.startBackgroundListening / stopBackgroundListening。host 跑不到 dialog
/// 渲染与 Platform 分支，故源码扫描钉接线。
void main() {
  late String src;
  setUpAll(() {
    src = readReaderHistorySource();
  });

  test('extraActions 含悬浮字幕开关 label', () {
    expect(
      src.contains('floating_lyric_toggle_action'),
      isTrue,
      reason: '长按书籍菜单必须有悬浮字幕开关入口。',
    );
  });

  test('书架入口启动/停止后台听书会话（TODO-291 阶段2）', () {
    expect(
      src.contains('_toggleFloatingLyricFromShelf'),
      isTrue,
      reason: '书架入口走专用切换方法。',
    );
    expect(
      src.contains('startBackgroundListening'),
      isTrue,
      reason: '书架入口必须启动该书的后台听书会话（不再只切偏好）。',
    );
    expect(
      src.contains('stopBackgroundListening'),
      isTrue,
      reason: '该书已是活动会话时入口必须能停止后台听书。',
    );
  });

  test('入口门控与 isSupported 同源（不删现有入口）', () {
    expect(
      src.contains('FloatingLyricChannel.supported &&'),
      isTrue,
      reason:
          '悬浮字幕入口只认 FloatingLyricChannel.supported（Android / Windows / '
          'macOS），不各自写 Platform 判据。',
    );
  });

  // BUG-5827：书卡与字幕书 / 有声书卡的菜单不再是两份手抄清单，而是同一张登记表
  // （BookMenuAction）经 `_bookMenuAction` 一处构建；下面的断言都落在这个构建点上，
  // 卡片身份分派（书卡落 epub、字幕书卡落 srt）在同一个 case 里。登记表本身的对齐
  // 守卫见 book_menu_actions_parity_guard_test.dart。
  String bookMenu() => _sectionSource(
    src,
    'List<DialogAction> _bookMenuAction(',
    '  List<DialogAction> _bookMenuAudioWorkbench(',
  );
  String audioWorkbench() => _sectionSource(
    src,
    'List<DialogAction> _bookMenuAudioWorkbench(',
    '  Future<void> _openSrtBookLanguagePicker(',
  );

  test('书籍长按菜单含「标签」项（统一三库页卡菜单）并保留其它管理动作', () {
    final String menu = bookMenu();
    final String workbench = audioWorkbench();

    // 用户 2026-07-28 拍板正式推翻 TODO-455：书卡与视频/游戏卡对称含「标签」
    // 项（此前书打标签只有拖标签/批量两条路径，与另两库页不一致）。两种卡走
    // 共享标签池 TagPickerPage（媒体路，MediaRef 身份）。
    expect(
      menu,
      contains('t.tag_label'),
      reason:
          '统一三库页卡菜单：书卡与视频/游戏卡对称含「标签」项'
          '（用户 2026-07-28 拍板推翻 TODO-455）。',
    );
    expect(menu, contains('Icons.sell_outlined'));
    expect(
      menu,
      contains('_openMediaTagPicker'),
      reason: '书卡「标签」走共享 TagPickerPage 入口。',
    );
    expect(menu, contains('MediaRef(kind: MediaKind.epub'));
    expect(menu, contains('MediaRef(kind: MediaKind.srt'));

    // 统一三库页刮削入口：书卡菜单直挂「在线刮削封面」（不再必须绕编辑信息弹窗）；
    // 拍板 left3612：有声书 / 字幕书卡对称直挂，同一刮削流程。
    expect(
      menu,
      contains('t.book_scrape_cover'),
      reason: '书卡 / 有声书卡菜单必须直挂「在线刮削封面」（统一刮削入口层级）。',
    );
    expect(menu, contains('_scrapeBookItem(item)'));

    expect(menu, contains('t.view_illustrations'));
    // 「导入有声书」/「重新导入」/「制作有声书」由 bookCardAudioWorkbenchActions 排
    // （拍板 Ew0AxAgycu，顺序与主次见 book_card_audio_actions_test.dart）。
    expect(workbench, contains('importAudiobook: canAttachAudiobook'));
    expect(menu, contains('t.profile_book_profile'));
    expect(menu, contains('t.book_css_editor_edit_css'));

    // TODO-1191：卡菜单不再列冗余的「选择封面图片」——选封面统一走「编辑信息」
    // 弹窗（MediaItemEditDialogPage 的封面覆盖字段）。
    expect(
      menu,
      isNot(contains('t.srt_import_pick_cover')),
      reason: 'TODO-1191：卡菜单移除冗余「选择封面图片」，走编辑信息弹窗。',
    );
    // 「导入音频」已扩成「重新导入」（音频 + 字幕两半，见 SrtBookReimportDialog）：
    // 旧入口只能换音频，字幕书的字幕在首次导入后全仓无处可换。它占工作台的「导入」位。
    expect(src, contains('add(t.srt_book_reimport'));
    expect(workbench, contains('_openSrtBookReimport(reimportBook)'));
    // TODO-1068：SRT/有声书卡与 EPUB 卡同一个悬浮字幕入口、同一回调、同一平台门。
    expect(menu, contains('floating_lyric_toggle_action'));
    expect(menu, contains('_toggleFloatingLyricFromShelf'));
    expect(menu, contains('FloatingLyricChannel.supported'));
  });

  test('单卡长按菜单含「加入合集」入口，合集详情页语境隐藏', () {
    final String menu = bookMenu();
    // 两种卡都有入口；合集详情页成员卡语境（注入了「移出合集」）隐藏。
    expect(menu, contains('t.add_to_collection'));
    expect(menu, contains('if (target.removeFromCollection != null)'));
    expect(menu, contains('_addEpubToCollection(item, bookKey)'));
    expect(menu, contains('_addSrtToCollection(book)'));
    // v83 换算针：落库入口必须先 bookKey→uid（换算不上兜底沿用 bookKey——透传
    // 语义），再以换算结果传 entryKey。切出 _addEpubToCollection 方法体单独断言，
    // 免得同文件标签域（tag_assignments epub 键冻结在 bookKey，有意分期）的
    // `entryKey: bookKey` 字面量把「isNot」断言污染成假红/假绿。
    final String addToCollectionBody = _sectionSource(
      src,
      'Future<void> _addEpubToCollection(MediaItem item, String bookKey)',
      '  Future<void> _toggleBookCompleted(',
    );
    // P5：mediaType 走 MediaKind 枚举（落库串仍 'epub'，见 media_kind_test）。
    expect(addToCollectionBody, contains('mediaType: MediaKind.epub'));
    expect(
      addToCollectionBody,
      contains('resolveEpubBookUid(bookKey) ?? bookKey'),
      reason:
          'v83：单卡加入合集必须把 bookKey 换算成成员表键域的 uid'
          '（换算不上沿用 bookKey，与批量档兜底口径一致）。',
    );
    expect(
      addToCollectionBody,
      contains('entryKey: entryKey'),
      reason: '落库传换算后的 entryKey（uid）。',
    );
    expect(
      addToCollectionBody,
      isNot(contains('entryKey: bookKey')),
      reason: '直接拿 bookKey 当合集成员 entryKey 是 v83 前的旧域——回归即红。',
    );
    // SRT/有声书卡：entryKey 编码一致（srt → uid）。
    final String addSrtBody = _sectionSource(
      src,
      'Future<void> _addSrtToCollection(SrtBook book)',
      '  Future<void> _showSrtBookDialog(',
    );
    expect(addSrtBody, contains('mediaType: MediaKind.srt'));
    expect(addSrtBody, contains('entryKey: book.uid'));
    // 合集详情页渲染路径必须真的把「移出合集」交给构建点（它同时藏掉「加入合集」）。
    final String epubDialog = _sectionSource(
      src,
      'Future<void> _showEpubItemMenu(',
      '    if (isHistory && mounted) {',
    );
    expect(
      epubDialog,
      contains('removeFromCollection: removeFromCollection'),
      reason: '详情页成员卡菜单必须经构建点隐藏「加入合集」。',
    );
    // 两侧落库都走共享单卡弹窗（与批量三档同一 addToCollection DAO 路径）。
    expect(addToCollectionBody, contains('showAddToCollectionDialog'));
    expect(addSrtBody, contains('showAddToCollectionDialog'));
  });

  test('SRT 卡长按菜单对称补「查看插画」并 EPUB-backed 门控（TODO-1191）', () {
    final String menu = bookMenu();
    // 同一构建点：字幕书卡与 EPUB 卡同一个「查看插画」项、同一 _openIllustrations 回调。
    expect(menu, contains('t.view_illustrations'));
    expect(
      menu,
      contains('_openIllustrations(item, bookKey)'),
      reason: 'SRT 卡「查看插画」复用 EPUB 侧同一 _openIllustrations 回调。',
    );
    // 门控：字幕书卡仅在该 bookKey 有对应 EpubBooks 行（extractDir 存在）时展示；
    // 纯字幕书 / EPUB 未生成完不命中，入口不显示。
    expect(
      menu,
      contains('_epubBackedBookKeys.contains(bookKey)'),
      reason: 'SRT 卡「查看插画」必须按 EPUB-backing 门控（纯 SRT 无 EPUB 不显示）。',
    );
  });

  test('_epubBackedBookKeys 由 books（EpubBooks 行）真值填充（TODO-1191）', () {
    // 门控真值来源：books 列表（fushiBooksProvider 的全部 EpubBooks 行）解析出的
    // bookKey 全集；确保门控不是空集导致入口永不显示。
    expect(
      src.contains('epubBackedBookKeys.add(key)'),
      isTrue,
      reason: '_epubBackedBookKeys 必须从 books 的 EpubBooks 行填充。',
    );
    expect(
      src.contains('_epubBackedBookKeys = epubBackedBookKeys;'),
      isTrue,
      reason: '填充后的 EPUB-backing 集合必须写回 state 供菜单门控读取。',
    );
  });

  test('SRT 卡封面尊重编辑信息弹窗写入的 override thumbnail（TODO-1191）', () {
    // 移除外层「选择封面图片」后，选封面唯一入口是编辑信息弹窗，它经
    // MediaSource.setOverrideThumbnailFromMediaItem 写 override thumbnail 文件。
    // 因此 SRT 卡封面渲染必须优先读该 override（否则编辑信息里选的封面不生效）。
    final String srtCover = _sectionSource(
      src,
      'Widget _buildSrtCover(SrtBook book',
      '  MediaItem _srtBookMediaItem(SrtBook book) {',
    );
    // BUG-1317 起读取入口改为 resolveOverrideThumbnailFile——它在规范文件名之外
    // 还认得存量的旧文件名（源键烧进 hash）并就地迁移；裸
    // getOverrideThumbnailFilename 会把未迁移的封面判成「没有」。
    expect(
      srtCover,
      contains('resolveOverrideThumbnailFile'),
      reason:
          'SRT 卡封面必须优先读编辑信息弹窗写入的 override thumbnail（TODO-1191），'
          '且必须走迁移感知入口（BUG-1317）。',
    );
    // 仍保留 book.coverPath 回退，向后兼容历史外层「选择封面图片」写入的封面。
    expect(
      srtCover,
      contains('book.coverPath'),
      reason: '无 override 时仍回退历史 book.coverPath（向后兼容）。',
    );
  });

  test('书籍长按对话框隐藏阅读按钮，点击卡片仍负责阅读', () {
    final String srtDialog = _sectionSource(
      src,
      // 复查F3 起签名带 onRemoveFromCollection 注入参，锚点用前缀。
      'Future<void> _showSrtBookDialog(',
      '  bool _srtBookHasMissingAudio(',
    );
    // BUG-2969：EPUB / 漫画 / PDF 书卡的长按对话框抽成 _showEpubItemMenu（书架卡与
    // 合集详情成员卡同一入口），书卡的 onLongPress 只转发到它。
    final String epubCard = _sectionSource(
      src,
      'Widget _buildEpubBookCard(',
      '      child: buildMediaItemContent(item),',
    );
    expect(
      epubCard,
      matches(
        RegExp(
          // 副屏「库」模式（S5）起长按先经 _companionPressed（副屏接管时转成焦点驱动），
          // 本机仍落到 _showEpubItemMenu。
          r'onLongPress: \(\) =>[\s\S]{0,240}?_showEpubItemMenu\(\s*item,\s*removeFromCollection: removeFromCollection\s*\),',
        ),
      ),
    );
    final String epubDialog = _sectionSource(
      src,
      'Future<void> _showEpubItemMenu(',
      '    if (isHistory && mounted) {',
    );

    expect(srtDialog, contains('showLaunchAction: false'));
    expect(epubDialog, contains('showLaunchAction: false'));
    // 副屏「库」模式（S5）起点按书卡的打开逻辑抽成 _openEpubCard（副屏焦点驱动
    // 与本机点按共用），它负责 openMedia 开书。#3515 起书卡 onTap 先经
    // _activateEpubCard：刮削过的书进元数据详情页，没刮削的仍落到 _openEpubCard。
    expect(epubCard, contains('onTap: () => _activateEpubCard(item),'));
    final String activateCard = _sectionSource(
      src,
      'Future<void> _activateEpubCard(MediaItem item) async {',
      '\n  }\n',
    );
    expect(activateCard, contains('await _openEpubCard(item);'));
    final String openCard = _sectionSource(
      src,
      'Future<void> _openEpubCard(MediaItem item) async {',
      '\n  }\n',
    );
    expect(openCard, contains('await appModel.openMedia('));
  });
}

String _sectionSource(String source, String startToken, String endToken) {
  final int start = source.indexOf(startToken);
  final int end = source.indexOf(endToken, start + startToken.length);
  expect(start, isNonNegative, reason: 'Missing source marker: $startToken');
  expect(
    end,
    greaterThan(start),
    reason: 'Missing end marker after $startToken: $endToken',
  );
  return source.substring(start, end);
}
