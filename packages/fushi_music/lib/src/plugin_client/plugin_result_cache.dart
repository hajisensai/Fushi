import 'dart:convert';
import 'dart:io';

import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;

/// 插件只读能力（推荐页 / 歌单 / 专辑 / 艺人）上次成功结果的磁盘缓存：页面先用它立刻画出
/// 上次的内容，同时向插件取新的（stale-while-revalidate）。大歌单（几千首的「我喜欢的音乐」）
/// 每次都要几秒，缓存让再次打开不用等。
///
/// 存的是插件原样返回的 JSON（未经宿主解析）：读出后照常走 [MusicPluginSource] 的解析与封面授权
/// 核对，授权 / 解析规则变了也不会放出旧的越权地址。
///
/// 布局：`<root>/<插件 id>/<键>.json`，每个插件一个目录；登录 / 退出、装 / 卸插件时按插件整目录
/// 清掉（[clear]），缓存里只会有当前账号的内容。每个插件最多留 [maxEntriesPerPlugin] 条，
/// 超出按修改时间删最旧的。读写在后台 isolate（[runIsolateWithRoots]）做（大歌单的 JSON 有几 MB，不卡 UI）。
class MusicPluginResultCache {
  MusicPluginResultCache(this.root);

  final Directory root;

  /// 各插件缓存的代次：[clear] 一次加一。
  final Map<String, int> _generations = <String, int>{};

  /// 插件 [pluginId] 当前的缓存代次。取结果之前记下，写入时交给 [write]：期间被 [clear] 过
  /// （登录状态变了）的结果不写。
  int generationOf(String pluginId) => _generations[pluginId] ?? 0;

  /// 各插件排队中的写 / 清：同一插件的写与清依次进行，清目录不会撞上正在写的文件（Windows
  /// 上删不掉被占用的文件）。
  final Map<String, Future<void>> _queues = <String, Future<void>>{};

  Future<void> _serial(String pluginId, Future<void> Function() op) {
    final Future<void> prev = _queues[pluginId] ?? Future<void>.value();
    final Future<void> next = prev.then(
      (_) => op(),
      onError: (Object _) => op(),
    );
    _queues[pluginId] = next;
    return next.whenComplete(() {
      if (identical(_queues[pluginId], next)) _queues.remove(pluginId);
    });
  }

  /// 每个插件最多缓存的结果条数。
  static const int maxEntriesPerPlugin = 64;

  static final RegExp _plainKey = RegExp(r'^[A-Za-z0-9_-]{1,100}$');

  /// 能力名 + 参数 → 文件名：参数是普通 id 时直接用，否则取 UTF-8 的十六进制（不会拼出路径分隔
  /// 符或保留名；过长的截断后接长度与哈希，碰撞只会让两个键互相覆盖，不会读错插件）。
  static String keyOf(String capability, [String? arg]) {
    if (arg == null) return capability;
    if (_plainKey.hasMatch(arg)) return '${capability}_$arg';
    final String hex = utf8
        .encode(arg)
        .map((int b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    if (hex.length <= 100) return '${capability}_x$hex';
    return '${capability}_x${hex.substring(0, 80)}_${hex.length}_'
        '${arg.hashCode.toUnsigned(32).toRadixString(16)}';
  }

  File _file(String pluginId, String key) =>
      File('${root.path}/$pluginId/$key.json');

  /// 读一条缓存；没有返回 null。文件损坏（写到一半断电等）当作没有，并删掉它。
  Future<Object?> read(String pluginId, String key) =>
      _readInIsolate(_file(pluginId, key).path);

  // isolate 里跑的闭包只能带可发送的数据：在静态函数里建，不捕获缓存对象本身（它持有 Future）。
  static Future<Object?> _readInIsolate(String path) => runIsolateWithRoots(() {
    final File f = File(path);
    if (!f.existsSync()) return null;
    try {
      return jsonDecode(f.readAsStringSync());
    } on FormatException {
      f.deleteSync();
      return null;
    }
  });

  static Future<void> _writeInIsolate(String dir, String path, Object? value) =>
      runIsolateWithRoots(() {
        Directory(dir).createSync(recursive: true);
        final File tmp = File(
          '$path.${pid}_${DateTime.now().microsecondsSinceEpoch}.tmp',
        );
        tmp.writeAsStringSync(jsonEncode(value));
        tmp.renameSync(path);
        _prune(Directory(dir));
      });

  /// 写一条缓存（先写临时文件再改名，读的一方不会读到半个文件），超出条数上限时删最旧的。
  ///
  /// [generation]（[generationOf] 在取结果之前的值）与当前代次不同时不写。
  Future<void> write(
    String pluginId,
    String key,
    Object? value, {
    required int generation,
  }) {
    if (generation != generationOf(pluginId)) return Future<void>.value();
    final String dir = '${root.path}/$pluginId';
    final String path = _file(pluginId, key).path;
    return _serial(pluginId, () async {
      // 排队期间被清过：不写。
      if (generation != generationOf(pluginId)) return;
      await _writeInIsolate(dir, path, value);
    });
  }

  static void _prune(Directory dir) {
    final DateTime staleTmp = DateTime.now().subtract(const Duration(hours: 1));
    final List<File> files = <File>[];
    for (final FileSystemEntity e in dir.listSync()) {
      if (e is! File) continue;
      if (e.path.endsWith('.json')) {
        files.add(e);
      } else if (e.path.endsWith('.tmp')) {
        // 写到一半进程没了留下的临时文件。
        try {
          if (e.statSync().modified.isBefore(staleTmp)) e.deleteSync();
        } on FileSystemException {
          // 同上：下次再收拾。
        }
      }
    }
    if (files.length <= maxEntriesPerPlugin) return;
    final Map<File, DateTime> mtime = <File, DateTime>{
      for (final File f in files) f: f.statSync().modified,
    };
    files.sort((File a, File b) => mtime[a]!.compareTo(mtime[b]!));
    for (final File f in files.take(files.length - maxEntriesPerPlugin)) {
      try {
        f.deleteSync();
      } on FileSystemException {
        // 正被另一处同时删 / 改名：下次写入时再收拾。
      }
    }
  }

  /// 清掉某插件的全部缓存（登录状态变化、装 / 卸插件）。
  /// 排在它之前的写先写完（随即被清掉），之后的写按新代次判定。
  Future<void> clear(String pluginId) {
    _generations[pluginId] = generationOf(pluginId) + 1;
    return _serial(pluginId, () async {
      final Directory dir = Directory('${root.path}/$pluginId');
      if (dir.existsSync()) await dir.delete(recursive: true);
    });
  }
}
