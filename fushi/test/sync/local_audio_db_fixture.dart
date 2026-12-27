import 'dart:io';

import 'package:sqlite3/sqlite3.dart';

/// 一份最小的真实 SQLite 文件：同步不把读不开的库当成「本端有」（BUG-6481）。
File writeLocalAudioDbFixture(String path, {String mark = ''}) {
  final File file = File(path)..parent.createSync(recursive: true);
  sqlite3.open(path)
    ..execute('CREATE TABLE entries (source TEXT)')
    ..execute('INSERT INTO entries VALUES (?)', <Object?>[mark])
    ..dispose();
  return file;
}
