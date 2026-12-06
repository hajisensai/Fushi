import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/manga/reader/manga_reader_study_stats.dart';
import 'package:fushi/src/reader/reader_statistics_sheet.dart'
    show ReaderPositionSnapshot;

import '../../helpers/source_guard.dart';

void main() {
  group('mangaStatsPosition（统计侧栏位置读口）', () {
    test('本地卷：本章 = 当前页（从 1 起）/ 页数，没有章序', () {
      final ReaderPositionSnapshot p = mangaStatsPosition(
        currentPage: 0,
        pageCount: 24,
        chapterIndex: -1,
        chapterCount: 0,
      );
      expect(p.chapterCurrent, 1);
      expect(p.chapterTotal, 24);
      expect(p.bookCurrent, isNull);
      expect(p.bookTotal, isNull);
    });

    test('书架在线条目：章表按新→旧，章序 = 章数 − 下标（最旧一话是第 1 章）', () {
      final ReaderPositionSnapshot oldest = mangaStatsPosition(
        currentPage: 9,
        pageCount: 20,
        chapterIndex: 4,
        chapterCount: 5,
      );
      expect(oldest.chapterCurrent, 10);
      expect(oldest.bookCurrent, 1);
      expect(oldest.bookTotal, 5);
      final ReaderPositionSnapshot newest = mangaStatsPosition(
        currentPage: 19,
        pageCount: 20,
        chapterIndex: 0,
        chapterCount: 5,
      );
      expect(newest.chapterCurrent, 20);
      expect(newest.bookCurrent, 5);
    });

    test('没有正文（未装好 / 本章未下载）页数两项为 null；下标越界章序为 null', () {
      final ReaderPositionSnapshot p = mangaStatsPosition(
        currentPage: 3,
        pageCount: 0,
        chapterIndex: 7,
        chapterCount: 5,
      );
      expect(p.chapterCurrent, isNull);
      expect(p.chapterTotal, isNull);
      expect(p.bookCurrent, isNull);
      expect(p.bookTotal, isNull);
    });

    test('当前页夹进 [1, 页数]（换章瞬间旧页号越过新章页数）', () {
      expect(
        mangaStatsPosition(
          currentPage: 40,
          pageCount: 12,
          chapterIndex: -1,
          chapterCount: 0,
        ).chapterCurrent,
        12,
      );
    });
  });

  group('mangaStudyContentAbsent（页内遮挡判据）', () {
    test('加载失败 / 本章未下载 = 屏上没有可读正文，停表；都没有 = 照常计', () {
      expect(
        mangaStudyContentAbsent(loadFailed: false, chapterNotDownloaded: false),
        isFalse,
      );
      expect(
        mangaStudyContentAbsent(loadFailed: true, chapterNotDownloaded: false),
        isTrue,
      );
      expect(
        mangaStudyContentAbsent(loadFailed: false, chapterNotDownloaded: true),
        isTrue,
      );
    });
  });

  group('漫画页学习计时接线（源码守卫：整页过重，无法在 widget test 拉起）', () {
    final String src = maskComments(
      File(
        'lib/src/media/manga/reader/manga_fushi_page.dart',
      ).readAsStringSync().replaceAll('\r\n', '\n'),
    );
    // 手动暂停与统计侧栏归 MangaStatisticsController（第 6 批）。
    final String stats = maskComments(
      File(
        'lib/src/media/manga/reader/page/manga_statistics_controller.dart',
      ).readAsStringSync().replaceAll('\r\n', '\n'),
    );
    // 计时门 / 开始方式门 / 时钟归 MangaStudySession（第 4 批拆漫画页 State）。
    final String study = maskComments(
      File(
        'lib/src/media/manga/reader/page/manga_study_session.dart',
      ).readAsStringSync().replaceAll('\r\n', '\n'),
    );

    test('页内遮挡唯一喂点在 setState 覆写里，按 mangaStudyContentAbsent 判', () {
      final String body = methodBody(src, '  void setState(VoidCallback fn) {');
      expect(body, contains('super.setState(fn);'));
      expect(body, contains('_study.setContentAbsent('));
      expect(body, contains('mangaStudyContentAbsent('));
      expect(
        '.setContentAbsent('.allMatches(src).length +
            '.setLocallyCovered('.allMatches(src).length,
        1,
        reason: '页内遮挡只许一个喂点，散落各处必有漏喂',
      );
    });

    test('手动暂停只经 StudyClockRunGate（控制条计时键 + 统计侧栏暂停键同一入口）', () {
      final String toggle = methodBody(stats, '  void toggleManualPause() {');
      // 暂停旗唯一持有者是开始方式门：先翻它（同时结束「等首次翻页」），再推进运行门。
      expect(toggle, contains('_study.toggleManualPause'));
      expect(
        methodBody(study, '  void toggleManualPause() =>'),
        contains('_runGate.setManualPause(_startGate.toggleManualPause())'),
      );
      expect(
        stats,
        contains('onTogglePause: toggleManualPause'),
        reason: '统计侧栏 hero 的暂停键与控制条计时键必须是同一执行体',
      );
      // 控制条归 MangaReaderChromeLayer（第 3 批）：计时键经宿主回调落到同一执行体。
      expect(
        src,
        contains(
          'void chromeHostToggleStudyClock() => _stats.toggleManualPause();',
        ),
        reason: '控制条 studyTimer 键',
      );
      expect(
        File(
          'lib/src/media/manga/reader/page/manga_reader_chrome_layer.dart',
        ).readAsStringSync(),
        contains('onPressed: host.chromeHostToggleStudyClock'),
        reason: '控制条 studyTimer 键',
      );
      // 页面不许绕过门直接起停表（关书 onSourcePagePop 的 stop 除外：那是退出）。
      for (final String source in <String>[src, study, stats]) {
        expect(
          RegExp(r'_c\w*lock\?\.start\(\)').allMatches(source),
          isEmpty,
          reason: '起表只经 StudyClockRunGate 的判据',
        );
      }
    });

    test('统计侧栏：漫画口径 + 路由构造时声明豁免（侧栏不遮正文，开着照常计时）', () {
      final String open = methodBody(stats, '  Future<void> open() async {');
      expect(open, contains('showReaderSideSheet<void>('));
      expect(open, contains('studyClockTransparentWhen: transparent'));
      expect(open, contains('media: ReaderStatsMedia.manga'));
      expect(open, contains('sessionPages: () => _study.sessionPages'));
      // 「打开完整记录」先关侧栏再 push 统计中心（被路由盖住自动停表）。
      expect(open, contains('_host.statsHostOpenStatisticsCenter()'));
      expect(
        methodBody(src, '  Future<void> statsHostOpenStatisticsCenter() =>'),
        contains('StatsCenterTab.reading'),
      );
      final String totals = methodBody(
        stats,
        '  Future<ReaderBookStatTotals> loadBookTotals() async {',
      );
      expect(totals, contains('mediaKey: _bookKey'));
      expect(
        totals,
        contains('bookKey: _bookKey'),
        reason: '本书统计身份必须与时钟 mediaKey 同为 widget.bookKey（永不按 title 认）',
      );
      expect(
        src,
        contains(
          'MangaStatisticsController(\n'
          '      host: this,\n'
          '      study: _study,\n'
          '      loader: _loader,\n'
          '      navigator: _nav,\n'
          '      review: _review,\n'
          '      database: appModelNoUpdate.database,\n'
          '      bookKey: widget.bookKey,',
        ),
        reason: '统计对象的书身份就是 widget.bookKey',
      );
    });
  });
}
