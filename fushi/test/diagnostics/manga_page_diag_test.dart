import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/diagnostics/manga_page_diag.dart';

void main() {
  setUp(MangaPageDiag.resetForTest);

  test('probe is null when nothing was served', () {
    expect(MangaPageDiag.probe(), isNull);
  });

  test('window summary counts fitted / raw pages, bytes, size and peak', () {
    MangaPageDiag.begin();
    MangaPageDiag.begin();
    MangaPageDiag.noteHead(3840, 5400);
    MangaPageDiag.noteHead(1000, 1000);
    MangaPageDiag.notePage(
      kind: MangaPageServe.fitted,
      sourceBytes: 24 << 20,
      servedBytes: 2 << 20,
    );
    MangaPageDiag.end();
    MangaPageDiag.noteFitFailed();
    MangaPageDiag.notePage(
      kind: MangaPageServe.raw,
      sourceBytes: 20 << 20,
      servedBytes: 20 << 20,
      noFitParam: true,
    );
    expect(
      MangaPageDiag.probe(),
      'mpg=[n=2 fit=1 raw=1(nofit=1 fail=1) src=44MB/max24MB '
      'out=22MB/max20MB maxpx=3840x5400 peak=2 now=1]',
    );
    // 窗口清零，仍在飞的一张带进下个窗口。
    expect(
      MangaPageDiag.probe(),
      'mpg=[n=0 fit=0 raw=0(nofit=0 fail=0) src=0MB/max0MB out=0MB/max0MB '
      'peak=1 now=1]',
    );
    MangaPageDiag.end();
    expect(MangaPageDiag.probe(), isNull);
  });
}
