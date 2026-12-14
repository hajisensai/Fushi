import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/dictionary/dict_script_storage.dart';
import 'package:path/path.dart' as p;

/// 词典自带脚本的 localStorage（拍板台 c3n-b6Qmjg）：落盘端 [DictScriptStorage]、
/// `dictStorage` 桥的出口 [dictStorageBridgeReply]，以及这条桥在各宿主上的接线守卫。
/// 沙箱里的垫片与父页面攒批见 `tools/browser-extension/dict-script-sandbox.test.js`，
/// 真浏览器里不透明源下的行为见 `popup_dict_sandbox_harness.mjs` 场景 25。
void main() {
  late Directory temp;
  late DictScriptStorage storage;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('dict-script-storage-');
    // 目录还不存在：第一次写入时才建。
    storage = DictScriptStorage(
      directory: () async => Directory(p.join(temp.path, 'area')),
    );
  });

  tearDown(() {
    temp.deleteSync(recursive: true);
  });

  List<File> files() {
    final Directory area = Directory(p.join(temp.path, 'area'));
    return area.existsSync()
        ? area.listSync().whereType<File>().toList()
        : <File>[];
  }

  group('DictScriptStorage', () {
    test('没存过回空表，也不建目录', () async {
      expect(await storage.load('OALD'), isEmpty);
      expect(Directory(p.join(temp.path, 'area')).existsSync(), isFalse);
    });

    test('写入按顺序应用，重新读出来；null 是删除', () async {
      expect(
        await storage.apply(
          'OALD',
          clear: false,
          changes: <DictScriptStorageChange>[
            (key: 'cfg', value: 'en'),
            (key: '__proto__', value: 'p'),
            (key: 'tmp', value: '1'),
            (key: 'cfg', value: 'zh-hans'),
            (key: 'tmp', value: null),
            (key: 'never-there', value: null),
          ],
        ),
        isTrue,
      );
      expect(await storage.load('OALD'), <String, String>{
        'cfg': 'zh-hans',
        '__proto__': 'p',
      });
      // 另起一个实例（另一个进程 / 重启后）读到同一份。
      final DictScriptStorage other = DictScriptStorage(
        directory: () async => Directory(p.join(temp.path, 'area')),
      );
      expect(await other.load('OALD'), <String, String>{
        'cfg': 'zh-hans',
        '__proto__': 'p',
      });
      // 不留暂存文件。
      expect(files().map((File f) => p.extension(f.path)), <String>['.json']);
    });

    test('按词典名分区：互相读不到，文件名不含词典名', () async {
      const String odd = r'韦氏/高阶\..:*?"<>| 2019';
      await storage.apply(
        odd,
        clear: false,
        changes: <DictScriptStorageChange>[(key: 'k', value: 'a')],
      );
      await storage.apply(
        'OALD',
        clear: false,
        changes: <DictScriptStorageChange>[(key: 'k', value: 'b')],
      );
      expect(await storage.load(odd), <String, String>{'k': 'a'});
      expect(await storage.load('OALD'), <String, String>{'k': 'b'});
      expect(await storage.load('oald'), isEmpty);
      expect(files(), hasLength(2));
      for (final File file in files()) {
        expect(p.basename(file.path), matches(RegExp(r'^[0-9a-f]{64}\.json$')));
      }
    });

    test('clear 先清空再应用这一批；清到空就删文件', () async {
      await storage.apply(
        'D',
        clear: false,
        changes: <DictScriptStorageChange>[
          (key: 'a', value: '1'),
          (key: 'b', value: '2'),
        ],
      );
      await storage.apply(
        'D',
        clear: true,
        changes: <DictScriptStorageChange>[(key: 'c', value: '3')],
      );
      expect(await storage.load('D'), <String, String>{'c': '3'});
      await storage.apply(
        'D',
        clear: true,
        changes: const <DictScriptStorageChange>[],
      );
      expect(await storage.load('D'), isEmpty);
      expect(files(), isEmpty);
    });

    test('超配额整批不写', () async {
      await storage.apply(
        'D',
        clear: false,
        changes: <DictScriptStorageChange>[(key: 'keep', value: 'v')],
      );
      // 键太长。
      expect(
        await storage.apply(
          'D',
          clear: false,
          changes: <DictScriptStorageChange>[
            (key: 'ok', value: '1'),
            (key: 'k' * (kDictScriptStorageMaxKeyLength + 1), value: 'v'),
          ],
        ),
        isFalse,
      );
      // 总长超限（keep + v 已占 5）。
      expect(
        await storage.apply(
          'D',
          clear: false,
          changes: <DictScriptStorageChange>[
            (key: 'big', value: 'x' * (kDictScriptStorageMaxSize - 7)),
          ],
        ),
        isFalse,
      );
      // 条目数超限。
      expect(
        await storage.apply(
          'D',
          clear: false,
          changes: <DictScriptStorageChange>[
            for (int i = 0; i < kDictScriptStorageMaxItems; i++)
              (key: 'k$i', value: ''),
          ],
        ),
        isFalse,
      );
      expect(await storage.load('D'), <String, String>{'keep': 'v'});
      // 正好卡在上限上可以写。
      expect(
        await storage.apply(
          'D',
          clear: false,
          changes: <DictScriptStorageChange>[
            (key: 'big', value: 'x' * (kDictScriptStorageMaxSize - 8)),
          ],
        ),
        isTrue,
      );
    });

    test('同一本词典的并发写入不交错', () async {
      final List<Future<bool>> writes = <Future<bool>>[
        for (int i = 0; i < 20; i++)
          storage.apply(
            'D',
            clear: false,
            changes: <DictScriptStorageChange>[(key: 'k$i', value: '$i')],
          ),
      ];
      expect(await Future.wait(writes), everyElement(isTrue));
      expect(await storage.load('D'), <String, String>{
        for (int i = 0; i < 20; i++) 'k$i': '$i',
      });
    });

    test('delete 只删这一本，deleteAll 全删', () async {
      for (final String name in <String>['A', 'B', 'C']) {
        await storage.apply(
          name,
          clear: false,
          changes: <DictScriptStorageChange>[(key: 'k', value: name)],
        );
      }
      await storage.delete('B');
      await storage.delete('never-stored');
      expect(await storage.load('A'), <String, String>{'k': 'A'});
      expect(await storage.load('B'), isEmpty);
      await storage.deleteAll();
      expect(await storage.load('A'), isEmpty);
      expect(await storage.load('C'), isEmpty);
      // 清空之后照常能写。
      expect(
        await storage.apply(
          'A',
          clear: false,
          changes: <DictScriptStorageChange>[(key: 'k', value: 'again')],
        ),
        isTrue,
      );
      expect(await storage.load('A'), <String, String>{'k': 'again'});
    });

    test('文件坏了不当成空存储', () async {
      await storage.apply(
        'D',
        clear: false,
        changes: <DictScriptStorageChange>[(key: 'k', value: 'v')],
      );
      files().single.writeAsStringSync('{"items": 3}');
      await expectLater(storage.load('D'), throwsFormatException);
      await expectLater(
        storage.apply(
          'D',
          clear: false,
          changes: <DictScriptStorageChange>[(key: 'k', value: 'w')],
        ),
        throwsFormatException,
      );
      // 一次失败不卡住这本词典后面的操作。
      await storage.delete('D');
      expect(await storage.load('D'), isEmpty);
    });
  });

  group('dictStorageBridgeReply', () {
    Future<Object?> call(Object? raw) =>
        dictStorageBridgeReply(raw, storage: storage);

    test('load 回 [[key, value], …]，apply 回 bool', () async {
      expect(
        await call(<String, Object?>{'op': 'load', 'dictionary': 'D'}),
        <List<String>>[],
      );
      expect(
        await call(<String, Object?>{
          'op': 'apply',
          'dictionary': 'D',
          'clear': false,
          'changes': <Object?>[
            <Object?>['cfg', 'en'],
            <Object?>['__proto__', 'p'],
            <Object?>['gone', null],
          ],
        }),
        isTrue,
      );
      final Object? loaded = await call(<String, Object?>{
        'op': 'load',
        'dictionary': 'D',
      });
      expect(loaded, <List<String>>[
        <String>['cfg', 'en'],
        <String>['__proto__', 'p'],
      ]);
      // 过桥的值要能编成 JSON。
      expect(jsonDecode(jsonEncode(loaded)), loaded);
      expect(
        await call(<String, Object?>{
          'op': 'apply',
          'dictionary': 'D',
          'clear': true,
          'changes': <Object?>[],
        }),
        isTrue,
      );
      expect(
        await call(<String, Object?>{'op': 'load', 'dictionary': 'D'}),
        <List<String>>[],
      );
    });

    test('changes 形状不对回 false，什么都不写', () async {
      for (final Object? changes in <Object?>[
        null,
        'no',
        <Object?>['k'],
        <Object?>[
          <Object?>['k'],
        ],
        <Object?>[
          <Object?>['k', 1],
        ],
        <Object?>[
          <Object?>[1, 'v'],
        ],
        <Object?>[
          <Object?>['k', 'v', 'x'],
        ],
        <Object?>[
          <Object?>['ok', 'v'],
          <Object?>['k' * (kDictScriptStorageMaxKeyLength + 1), 'v'],
        ],
      ]) {
        expect(
          await call(<String, Object?>{
            'op': 'apply',
            'dictionary': 'D',
            'clear': false,
            'changes': changes,
          }),
          isFalse,
          reason: '$changes',
        );
      }
      expect(files(), isEmpty);
    });

    test('不是这两种请求回 null', () async {
      expect(await call(null), isNull);
      expect(await call('load'), isNull);
      expect(await call(<String, Object?>{'op': 'load'}), isNull);
      expect(
        await call(<String, Object?>{'op': 'load', 'dictionary': ''}),
        isNull,
      );
      expect(
        await call(<String, Object?>{'op': 'load', 'dictionary': 7}),
        isNull,
      );
      expect(
        await call(<String, Object?>{
          'op': 'load',
          'dictionary': 'x' * (kDictScriptStorageMaxDictionaryNameLength + 1),
        }),
        isNull,
      );
      expect(
        await call(<String, Object?>{'op': 'wipe', 'dictionary': 'D'}),
        isNull,
      );
      expect(files(), isEmpty);
    });
  });

  group('接线守卫', () {
    String read(String path) => File(path).readAsStringSync();

    int constant(String source, String declaration, String where) {
      final RegExpMatch? match = RegExp(
        '\\b$declaration = (\\d+);',
      ).firstMatch(source);
      expect(match, isNotNull, reason: '$where 里找不到 $declaration');
      return int.parse(match!.group(1)!);
    }

    test('配额三个数在 Dart、popup.js、外层中继、扩展落盘端同值', () {
      const Map<String, int> expected = <String, int>{
        'DICT_STORAGE_MAX_KEY_LENGTH': kDictScriptStorageMaxKeyLength,
        'DICT_STORAGE_MAX_ITEMS': kDictScriptStorageMaxItems,
        'DICT_STORAGE_MAX_SIZE': kDictScriptStorageMaxSize,
      };
      // bridge-shim.js 与 vendor/popup.js 在同一个 content script 全局作用域里，同名的顶层
      // var / const 会让后加载的 popup.js 整份报 SyntaxError，所以那一份带前缀。
      const Map<String, String> sources = <String, String>{
        'assets/popup/popup.js': 'const ',
        '../tools/browser-extension/dict-frame.js': 'var ',
        '../tools/browser-extension/bridge-shim.js': 'var FUSHI_EXT_',
      };
      sources.forEach((String path, String prefix) {
        final String source = read(path);
        expected.forEach((String name, int value) {
          expect(
            constant(source, '$prefix$name', path),
            value,
            reason: '$path 的 $name',
          );
        });
      });
      expect(
        read('../tools/browser-extension/bridge-shim.js'),
        isNot(contains(RegExp(r'\b(var|let|const) DICT_STORAGE_'))),
        reason: 'bridge-shim.js 不能声明与 popup.js 同名的顶层常量',
      );
    });

    test('扩展的三份脚本与随 app 打包的那份逐字节一致', () {
      for (final (String tools, String bundled) in <(String, String)>[
        (
          '../tools/browser-extension/dict-frame.js',
          'assets/browser_extension/dict-frame.js',
        ),
        (
          '../tools/browser-extension/bridge-shim.js',
          'assets/browser_extension/bridge-shim.js',
        ),
        (
          '../tools/browser-extension/vendor/popup.js',
          'assets/browser_extension/vendor/popup.js',
        ),
        ('assets/popup/popup.js', 'assets/browser_extension/vendor/popup.js'),
      ]) {
        expect(read(tools), read(bundled), reason: '$tools ≠ $bundled');
      }
    });

    // 沙箱宿主（popup.js / dict-media.js 的父页面一侧）等回包的桥：每个加载 popup.js 的宿主都
    // 要么接上、要么明确回 null。漏接一处的后果各不相同——app 外查词窗的原生路由不把它列进
    // deferred 就立刻回 null（设置永远存不下来 / 词典脚本取不到），而这在别的宿主上测不出来。
    const List<String> sandboxValueBridges = <String>[
      'getDictAsset',
      'dictStorage',
    ];

    test('沙箱要回包的桥在每个宿主上都接了', () {
      final String popupWebview = read(
        'lib/src/pages/implementations/dictionary_popup_webview.dart',
      );
      final String overlay = read(
        'lib/src/lookup/overlay_bridge_handlers.dart',
      );
      final String preview = read(
        'lib/src/pages/implementations/dict_style_preview.dart',
      );
      final String windows = read('windows/runner/global_lookup_window.cpp');
      final String macos = read('macos/Runner/GlobalLookupOverlay.swift');
      final String linux = read('linux/lookup_card/card_overlay.cc');
      final String extension = read(
        '../tools/browser-extension/bridge-shim.js',
      );
      final String page =
          read('assets/popup/popup.js') + read('assets/popup/dict-media.js');
      for (final String name in sandboxValueBridges) {
        expect(
          page,
          contains("callHandler('$name'"),
          reason: '页面不再调 $name 的话把它从这张表里拿掉',
        );
        expect(
          popupWebview,
          contains("handlerName: '$name'"),
          reason: 'app 内弹窗没注册 $name',
        );
        expect(
          overlay,
          contains("case '$name':"),
          reason: '应用外查词（Dart 侧）没处理 $name',
        );
        expect(
          preview,
          contains("  '$name',"),
          reason: '样式预览的 no-op 名单缺 $name',
        );
        expect(
          windows,
          contains('body.find("\\"$name\\"")'),
          reason: 'Windows 应用外查词窗没把 $name 列为 deferred',
        );
        expect(
          macos,
          contains('"$name",'),
          reason: 'macOS 应用外查词窗没把 $name 列为 deferred',
        );
        expect(
          linux,
          contains('"$name",'),
          reason: 'Linux 应用外查词窗没把 $name 列为 deferred',
        );
        expect(
          extension,
          contains("case '$name':"),
          reason: '浏览器扩展的 bridge-shim 没接 $name',
        );
      }
    });

    test('沙箱 frame 仍是不透明源：存储靠垫片，不靠 allow-same-origin', () {
      final String popup = read('assets/popup/popup.js');
      expect(
        popup,
        contains("frame.setAttribute('sandbox', 'allow-scripts');"),
      );
      expect(popup, contains("install('localStorage'"));
      expect(popup, contains('__dictSandboxStorageScript(storage) +'));
    });

    test('删词典清掉它的脚本存储；覆盖导入不清', () {
      final String maintenance = read(
        'lib/src/models/dictionary_maintenance_service.dart',
      );
      expect(
        maintenance,
        contains('DictScriptStorage.instance.delete(dictionary.name)'),
      );
      expect(maintenance, contains('DictScriptStorage.instance.deleteAll()'));
      expect(
        read('lib/src/models/dictionary_import_manager.dart'),
        isNot(contains('DictScriptStorage')),
      );
    });
  });
}
