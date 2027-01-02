import 'package:fushi/src/reader/reader_view_mode.dart';

import 'reader_kavita_adopt_jump_test.dart'
    show KavitaAdoptJump, readerKavitaAdoptJumpTests;

/// 分页：采用后换章、朗读、单图片章。
void main() => readerKavitaAdoptJumpTests(
  KavitaAdoptJump.chapters,
  mode: ReaderViewMode.paginated,
);
