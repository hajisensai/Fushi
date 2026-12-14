/// 词典自带脚本的 localStorage（拍板台 c3n-b6Qmjg）。
///
/// 带设置页的 MDX 词典（韦氏高阶双解的 `maldpeconfig`、OALDPEX 的 `oaldcfg`）把选项存在
/// `localStorage` 里，每次渲染词条都读它。词典脚本只在不透明源的沙箱 iframe 里跑
/// （`docs/specs/2026-10-23-dictionary-script-sandbox.md`），那里读 `localStorage` 直接抛
/// SecurityError，所以存储由宿主代持：popup.js 在沙箱文档里装一个 Storage 形状的垫片，
/// 初值与写入都经 `dictStorage` 桥走到这里。
///
/// 一本词典一个文件 `<support>/dictionary_script_storage/<词典名的 SHA-256>.json`
/// （[AppStorageArea.dictionaryScriptStorage]），词典之间互相读不到。放在词典资源目录之外：
/// 覆盖导入 / 更新一本词典会整个换掉它的资源目录，用户在设置页选的东西不该跟着没；
/// 词典被删除时由删除这件事本身清掉：本机删除与对端经互联删除都经
/// `DictionaryAttachedData`（`dictionary_attached_data.dart`）调 [DictScriptStorage.delete]。
///
/// 不在内存里留副本：Android 的应用外查词弹窗在 `:popup` 进程里有自己的引擎，两个进程
/// 都会读写同一本词典的文件，每次操作都从磁盘读、改完整份换掉。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';

/// 单个键的最大长度（UTF-16 码元）。与 popup.js `DICT_STORAGE_MAX_KEY_LENGTH` 同值。
const int kDictScriptStorageMaxKeyLength = 256;

/// 一本词典最多存多少个键。与 popup.js `DICT_STORAGE_MAX_ITEMS` 同值。
const int kDictScriptStorageMaxItems = 512;

/// 一本词典全部键与值的长度之和上限（UTF-16 码元）。与 popup.js `DICT_STORAGE_MAX_SIZE` 同值。
const int kDictScriptStorageMaxSize = 262144;

/// 词典名的长度上限：桥上的参数来自页面，不拿超长字符串去算文件名。
const int kDictScriptStorageMaxDictionaryNameLength = 512;

/// 一次写入里的一项：[value] 为 null 表示删掉 [key]。
typedef DictScriptStorageChange = ({String key, String? value});

/// 词典脚本存储的落盘端。[instance] 是 app 进程用的那一个；测试自己给目录。
class DictScriptStorage {
  DictScriptStorage({required Future<Directory> Function() directory})
    : _directory = directory;

  static final DictScriptStorage instance = DictScriptStorage(
    directory: () =>
        AppPaths.areaDirectory(AppStorageArea.dictionaryScriptStorage),
  );

  final Future<Directory> Function() _directory;

  /// 每本词典一条串行链：读改写不交错。
  final Map<String, Future<void>> _tails = <String, Future<void>>{};

  Future<T> _serial<T>(String dictionary, Future<T> Function() body) {
    final Future<void> previous = _tails[dictionary] ?? Future<void>.value();
    final Future<T> run = previous.then((_) => body());
    final Future<void> tail = run.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    _tails[dictionary] = tail;
    unawaited(
      tail.whenComplete(() {
        if (identical(_tails[dictionary], tail)) _tails.remove(dictionary);
      }),
    );
    return run;
  }

  Future<File> _fileOf(String dictionary) async {
    final Directory root = await _directory();
    final String name = sha256.convert(utf8.encode(dictionary)).toString();
    return File(p.join(root.path, '$name.json'));
  }

  Future<Map<String, String>> _read(File file) async {
    if (!file.existsSync()) return <String, String>{};
    final Object? decoded = jsonDecode(await file.readAsString());
    final Object? items = decoded is Map ? decoded['items'] : null;
    if (items is! Map) {
      throw FormatException('dictionary script storage: no items map', file);
    }
    return <String, String>{
      for (final MapEntry<Object?, Object?> entry in items.entries)
        if (entry.key is String && entry.value is String)
          entry.key! as String: entry.value! as String,
    };
  }

  /// [dictionary] 当前存着的全部键值。没存过回空表。
  Future<Map<String, String>> load(String dictionary) =>
      _serial(dictionary, () async => _read(await _fileOf(dictionary)));

  /// 把一批写入并到 [dictionary] 的存储里：先按 [clear] 清空，再按顺序应用 [changes]。
  ///
  /// 结果超出配额（[kDictScriptStorageMaxItems] / [kDictScriptStorageMaxSize]）或有键超过
  /// [kDictScriptStorageMaxKeyLength] 时整批不写，返回 false——沙箱里的垫片按同一组数先抛
  /// QuotaExceededError，合法的词典脚本走不到这里。
  Future<bool> apply(
    String dictionary, {
    required bool clear,
    required List<DictScriptStorageChange> changes,
  }) => _serial(dictionary, () async {
    final File file = await _fileOf(dictionary);
    final Map<String, String> before = await _read(file);
    final Map<String, String> after = clear
        ? <String, String>{}
        : Map<String, String>.of(before);
    for (final DictScriptStorageChange change in changes) {
      final String? value = change.value;
      if (value == null) {
        after.remove(change.key);
        continue;
      }
      if (change.key.length > kDictScriptStorageMaxKeyLength) return false;
      after[change.key] = value;
    }
    if (after.length > kDictScriptStorageMaxItems) return false;
    int size = 0;
    for (final MapEntry<String, String> entry in after.entries) {
      size += entry.key.length + entry.value.length;
    }
    if (size > kDictScriptStorageMaxSize) return false;
    if (after.isEmpty) {
      if (file.existsSync()) await file.delete();
      return true;
    }
    // 整份换掉：先写旁边的暂存文件再改名，读的一方（含另一个进程）看到的要么是旧的一份、
    // 要么是新的一份。
    await file.parent.create(recursive: true);
    final File pending = File('${file.path}$kAtomicWritePendingSuffix');
    await pending.writeAsString(
      jsonEncode(<String, Object?>{'dictionary': dictionary, 'items': after}),
      flush: true,
    );
    await pending.rename(file.path);
    return true;
  });

  /// 删掉 [dictionary] 的全部存储（用户删这本词典时）。
  Future<void> delete(String dictionary) => _serial(dictionary, () async {
    final File file = await _fileOf(dictionary);
    if (file.existsSync()) await file.delete();
  });

  /// 删掉所有词典的存储（用户清空全部词典时）。
  Future<void> deleteAll() async {
    final Directory root = await _directory();
    if (root.existsSync()) await root.delete(recursive: true);
  }
}

/// popup.js 的 `dictStorage` 桥（app 内弹窗与三端应用外查词窗共用这一个出口）。两种请求：
///
///  - `{op: 'load', dictionary}`：回 `[[key, value], …]`（不回对象：键可以是 `__proto__`）。
///  - `{op: 'apply', dictionary, clear, changes: [[key, value | null], …]}`：回 bool，
///    语义见 [DictScriptStorage.apply]；`changes` 形状不对也回 false。
///
/// 参数不是这两种形状一律回 null。
Future<Object?> dictStorageBridgeReply(
  Object? raw, {
  DictScriptStorage? storage,
}) async {
  if (raw is! Map) return null;
  final Object? dictionary = raw['dictionary'];
  if (dictionary is! String ||
      dictionary.isEmpty ||
      dictionary.length > kDictScriptStorageMaxDictionaryNameLength) {
    return null;
  }
  final DictScriptStorage store = storage ?? DictScriptStorage.instance;
  switch (raw['op']) {
    case 'load':
      final Map<String, String> items = await store.load(dictionary);
      return <List<String>>[
        for (final MapEntry<String, String> entry in items.entries)
          <String>[entry.key, entry.value],
      ];
    case 'apply':
      final List<DictScriptStorageChange>? changes = _changesOf(raw['changes']);
      if (changes == null) return false;
      return store.apply(
        dictionary,
        clear: raw['clear'] == true,
        changes: changes,
      );
    default:
      return null;
  }
}

List<DictScriptStorageChange>? _changesOf(Object? raw) {
  if (raw is! List) return null;
  final List<DictScriptStorageChange> changes = <DictScriptStorageChange>[];
  for (final Object? item in raw) {
    if (item is! List || item.length != 2) return null;
    final Object? key = item[0];
    final Object? value = item[1];
    if (key is! String || (value != null && value is! String)) return null;
    changes.add((key: key, value: value as String?));
  }
  return changes;
}
