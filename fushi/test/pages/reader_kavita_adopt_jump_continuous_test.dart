import 'package:fushi/src/reader/reader_view_mode.dart';

import 'reader_kavita_adopt_jump_test.dart'
    show KavitaAdoptJump, readerKavitaAdoptJumpTests;

/// 连续滚动：跟读、暂停、重开时采用服务器的章。
void main() => readerKavitaAdoptJumpTests(
  KavitaAdoptJump.adopting,
  mode: ReaderViewMode.continuous,
);
