import 'dart:io';

import 'package:drift/native.dart';
import 'package:sqlite3/sqlite3.dart' show Database;

/// 测试夹具用的文件库连接：关掉逐语句 fsync（`PRAGMA synchronous = OFF`）。
///
/// 写照样经 write() 进文件，同进程重开 / 直接读文件字节都看得到；只是不等落到盘片。
/// app、各包的测试共用这一份（fushi/test/helpers/file_test_database.dart 转出）。
/// 用它的测试测的是「写没写进文件、关库前有没有排空」，不测掉电持久性。不关的话
/// 新建一份文件库时整条迁移阶梯每句一次 fsync：本机 3～4 s，满载的慢节点上单个
/// 用例就超过 30 s 的预算。生产路径（`FushiDatabase(dir)`）不经这里。
NativeDatabase fileTestNativeDatabase(File file) => NativeDatabase(
  file,
  setup: (Database raw) => raw.execute('PRAGMA synchronous = OFF'),
);
