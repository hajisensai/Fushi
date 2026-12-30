// tests-for-changes: fushi/tool/disk_room.dart
// 「重活开跑前先腾地方」的真进程，日志重定向到被清理的那块盘上用（disk_room_test.dart）。
// 接法与 tool/heavy.dart 相同；只碰参数给的目录，不碰这台机器自己的。
//
//   dart test/helpers/disk_room_child.dart <repository> <temp> <heavy dir> <home>
import 'dart:io';

import '../../tool/disk/free_space.dart';
import '../../tool/disk/lasting_output.dart';
import '../../tool/disk/room.dart';
import '../../tool/disk_room.dart' show HeavyRoom;

Future<void> main(List<String> args) => withLastingOutput(() async {
  final [String root, String temp, String heavy, String home] = args;
  stdout.writeln('before, out');
  stderr.writeln('before, err');
  final HeavyRoom room = HeavyRoom.forRun(
    checkout: root,
    log: stderr.writeln,
    environment: const <String, String>{},
    room: DiskRoom(
      roots: <String>[root],
      temp: temp,
      heavyDir: Directory(heavy),
      environment: <String, String>{...Platform.environment, 'HOME': home},
      stores: false,
      ownMachine: false,
      now: () => DateTime.now().add(const Duration(days: 20)),
      volume: volumeAt,
    ),
  )!;
  await room.clear();
  final String? no = await room.refusal(what: 'flutter test', build: false);
  stdout.writeln(no ?? 'starts, out');
  stderr.writeln('starts, err');
});
