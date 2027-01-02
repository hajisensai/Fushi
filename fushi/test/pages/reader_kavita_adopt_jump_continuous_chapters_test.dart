import 'package:fushi/src/reader/reader_view_mode.dart';

import 'reader_kavita_adopt_jump_test.dart'
    show KavitaAdoptJump, readerKavitaAdoptJumpTests;

/// 连续滚动：采用后换章、朗读、单图片章。
void main() => readerKavitaAdoptJumpTests(
  KavitaAdoptJump.chapters,
  mode: ReaderViewMode.continuous,
);
