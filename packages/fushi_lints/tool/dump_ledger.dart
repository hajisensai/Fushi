// 把全部规则的放行面摘要打到 stdout（JSON）。
//
// 门（tool/gate.dart --base=<提交>）靠它求「基线提交的账」：把基线提交里的
// lib/src/ledger/ 与本文件原样取到一个临时目录，直接 `dart tool/dump_ledger.dart`
// ——没有 pubspec、没有 package_config、不装任何依赖。所以这里和 lib/src/ledger/
// 只能用相对 import 与 `dart:` 库（门每次都会按同样的方式跑一遍当前这份，依赖了
// 别的东西当场红）。
import 'dart:io';

import '../lib/src/ledger/ledgers.dart';
import '../lib/src/ledger/snapshot.dart';

void main() {
  stdout.write(encodeSnapshot(snapshotOf(fushiLedgers())));
}
