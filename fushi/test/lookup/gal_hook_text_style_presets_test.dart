// Galgame Hook 台词窗「样式方案」（拍板台 OX0GaMWn7M）：方案簿的纯函数语义、落盘编解码、
// 服务的写入顺序，以及「样式项登记齐全」的按类守卫。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/lookup/gal_hook_text_style_presets.dart';
import 'package:fushi/src/models/preference_keys.dart';
import 'package:fushi/src/prefs/app_pref_keys.dart';
import 'package:fushi/src/prefs/fushi_pref_registry.dart';
import 'package:fushi_core/fushi_core.dart';

GalHookTextStyle _style({double size = 30, double line = 1.0, bool? bold}) =>
    GalHookTextStyle.fromJson(<String, Object?>{
      'gal_hook_text_font_size': size,
      'gal_hook_text_line_height': line,
      'gal_hook_text_bold': ?bold,
    });

class _MemoryStore implements GalHookTextStyleStore {
  GalHookTextStyle live = GalHookTextStyle.defaults;
  String bookJson = '';
  final List<String> writes = <String>[];

  @override
  GalHookTextStyle readLive() => live;

  @override
  Future<void> writeLive(GalHookTextStyle style) async {
    writes.add('live');
    live = style;
  }

  @override
  String readBook() => bookJson;

  @override
  Future<void> writeBook(String encoded) async {
    writes.add('book');
    bookJson = encoded;
  }
}

const String _gameA = r'c:\games\a\a.exe';
const String _gameB = r'c:\games\b\b.exe';

void main() {
  group('按类守卫', () {
    test('方案覆盖全部 gal_hook_text_* 外观偏好：新增一项不进方案就红', () {
      // 台词窗外观偏好按 gal_hook_text_ 前缀登记：存量的在名字表里，新增的进带类型的
      // App 偏好登记（名字表只减不增）。两处都扫，新增一项落在哪边都逃不掉。位置矩形与
      // 方案簿自己在设备能力登记表里（设备本地），不属于样式。
      final Set<String> appearance = <String>{
        for (final String key in kKnownPreferenceKeys)
          if (key.startsWith('gal_hook_text_')) key,
        for (final PrefKeyDef def in kAppPrefKeyDefs)
          if (def is PrefKey && def.name.startsWith('gal_hook_text_')) def.name,
      };
      expect(appearance, isNotEmpty);
      expect(<String>{
        for (final GalHookTextStyleField f in GalHookTextStyle.fields)
          f.prefKey,
      }, appearance);
    });

    test('方案簿键是设备本地：不随 Profile、不同步、不进备份', () {
      const String key = 'gal_hook_text_style_presets';
      expect(kGalHookTextStylePresetsPref.name, key);
      expect(kFushiPrefRegistry.has(key, PrefTrait.outsideProfile), isTrue);
      expect(kFushiPrefRegistry.has(key, PrefTrait.unsyncable), isTrue);
      expect(kFushiPrefRegistry.has(key, PrefTrait.notBackedUp), isTrue);
      expect(kKnownPreferenceKeys.contains(key), isFalse);
    });
  });

  group('GalHookTextStyle', () {
    test('缺的 / 类型不对的项取默认值，JSON 往返不变', () {
      final GalHookTextStyle style =
          GalHookTextStyle.fromJson(const <String, Object?>{
            'gal_hook_text_font_size': 44,
            'gal_hook_text_bold': 'yes',
            'gal_hook_text_alignment': 'left',
            'unknown': 1,
          });
      expect(style.fontSize, 44.0);
      expect(style['gal_hook_text_bold'], isTrue);
      expect(style['gal_hook_text_alignment'], 'left');
      expect(style.toJson().containsKey('unknown'), isFalse);
      expect(GalHookTextStyle.fromJson(style.toJson()), style);
      expect(
        GalHookTextStyle.fromJson(const <String, Object?>{}),
        GalHookTextStyle.defaults,
      );
    });
  });

  group('游戏键', () {
    test('规范化 exe 路径；空 / null 没有游戏身份', () {
      expect(galHookStyleGameKey(r'C:/Games\A//A.exe '), r'c:\games\a\a.exe');
      expect(galHookStyleGameKey(null), isNull);
      expect(galHookStyleGameKey('  '), isNull);
    });
  });

  group('方案簿', () {
    test('存为新方案：改用它、绑定当前游戏、当前样式不动', () {
      final GalHookTextStyle live = _style(size: 40);
      final GalHookTextStylePresetStep step = GalHookTextStylePresetBook.empty
          .saveAsNew(name: '方案 1', live: live, gameKey: _gameA);
      expect(step.apply, isNull);
      expect(step.book.presets.single.id, 'p1');
      expect(step.book.presets.single.style, live);
      expect(step.book.activeId, 'p1');
      expect(step.book.games, <String, String>{_gameA: 'p1'});
      expect(step.book.gameCountOf('p1'), 1);
    });

    test('改用另一套：离开的那套存下当时的样式，换上目标的快照', () {
      GalHookTextStylePresetBook book = GalHookTextStylePresetBook.empty
          .saveAsNew(name: 'A', live: _style(size: 30), gameKey: _gameA)
          .book;
      book = book
          .saveAsNew(name: 'B', live: _style(size: 30), gameKey: _gameB)
          .book;
      // 用着 B 时把字号调到 52，再切回 A。
      final GalHookTextStylePresetStep step = book.activate(
        'p1',
        live: _style(size: 52),
      );
      expect(step.book.activeId, 'p1');
      expect(
        step.book.byId('p2')!.style,
        _style(size: 52),
        reason: 'B 记住调过的字号',
      );
      expect(step.apply, _style(size: 30), reason: '换上 A 的快照');
      // 没给游戏键：绑定不变。
      expect(step.book.games, <String, String>{_gameA: 'p1', _gameB: 'p2'});
    });

    test('已经在用的那套：不重写样式，只补游戏绑定', () {
      final GalHookTextStylePresetBook book = GalHookTextStylePresetBook.empty
          .saveAsNew(name: 'A', live: _style(size: 30))
          .book;
      final GalHookTextStylePresetStep step = book.activate(
        'p1',
        live: _style(size: 48),
        gameKey: _gameA,
      );
      expect(step.apply, isNull, reason: '用着它时的改动本来就算它的，不能被旧快照盖回去');
      expect(step.book.games, <String, String>{_gameA: 'p1'});
    });

    test('不存在的方案：什么都不变', () {
      final GalHookTextStylePresetStep step = GalHookTextStylePresetBook.empty
          .activate('nope', live: _style(), gameKey: _gameA);
      expect(step.book, GalHookTextStylePresetBook.empty);
      expect(step.apply, isNull);
    });

    test('游戏启动：绑过的换成它的方案；没绑过的放下使用中的方案；没有身份不动', () {
      GalHookTextStylePresetBook book = GalHookTextStylePresetBook.empty
          .saveAsNew(name: 'A', live: _style(size: 30), gameKey: _gameA)
          .book;
      book = book
          .saveAsNew(name: 'B', live: _style(size: 60), gameKey: _gameB)
          .book;
      // 正用着 B（60），启动游戏 A → 换回 A（30），B 存下现值。
      final GalHookTextStylePresetStep toA = book.onGameStarted(
        _gameA,
        live: _style(size: 60),
      );
      expect(toA.book.activeId, 'p1');
      expect(toA.apply, _style(size: 30));
      // 启动没绑过的游戏 → 放下方案，样式不动，A 存下现值；之后的改动不再记到 A 头上。
      final GalHookTextStylePresetStep toC = toA.book.onGameStarted(
        r'c:\games\c\c.exe',
        live: _style(size: 33),
      );
      expect(toC.book.activeId, isNull);
      expect(toC.apply, isNull);
      expect(toC.book.byId('p1')!.style, _style(size: 33));
      expect(toC.book.games.length, 2);
      // 没在用方案时再启动没绑过的游戏 / 没有游戏身份：原样。
      expect(
        toC.book.onGameStarted(r'c:\games\d\d.exe', live: _style()).book,
        toC.book,
      );
      expect(toA.book.onGameStarted(null, live: _style()).book, toA.book);
    });

    test('不使用方案：存下现值、解除当前游戏绑定，其它游戏的绑定留着', () {
      GalHookTextStylePresetBook book = GalHookTextStylePresetBook.empty
          .saveAsNew(name: 'A', live: _style(size: 30), gameKey: _gameA)
          .book;
      book = book.activate('p1', live: _style(), gameKey: _gameB).book;
      final GalHookTextStylePresetBook released = book.release(
        live: _style(size: 41),
        gameKey: _gameA,
      );
      expect(released.activeId, isNull);
      expect(released.byId('p1')!.style, _style(size: 41));
      expect(released.games, <String, String>{_gameB: 'p1'});
    });

    test('改名 / 删除：删掉的方案连带解绑，id 不复用', () {
      GalHookTextStylePresetBook book = GalHookTextStylePresetBook.empty
          .saveAsNew(name: 'A', live: _style(), gameKey: _gameA)
          .book;
      book = book.saveAsNew(name: 'B', live: _style(), gameKey: _gameB).book;
      book = book.rename('p1', '大字');
      expect(book.byId('p1')!.name, '大字');
      book = book.delete('p2');
      expect(book.presets.map((GalHookTextStylePreset p) => p.id), <String>[
        'p1',
      ]);
      expect(book.activeId, isNull, reason: '删的是使用中的那套');
      expect(book.games, <String, String>{_gameA: 'p1'});
      book = book.delete('p1');
      expect(book.encode(), '', reason: '没有方案 = 键没写过');
      final GalHookTextStylePresetBook again = GalHookTextStylePresetBook.empty
          .saveAsNew(name: 'A', live: _style())
          .book
          .saveAsNew(name: 'B', live: _style())
          .book
          .delete('p1')
          .saveAsNew(name: 'C', live: _style())
          .book;
      expect(again.presets.last.id, 'p3', reason: '旧绑定不能指到新方案上');
    });

    test('编解码往返；坏数据当作没有方案，悬空引用丢掉', () {
      GalHookTextStylePresetBook book = GalHookTextStylePresetBook.empty
          .saveAsNew(name: 'A', live: _style(size: 36, bold: false))
          .book;
      book = book
          .saveAsNew(name: 'B', live: _style(line: 1.4), gameKey: _gameB)
          .book;
      expect(GalHookTextStylePresetBook.decode(book.encode()), book);
      expect(
        GalHookTextStylePresetBook.decode(''),
        GalHookTextStylePresetBook.empty,
      );
      expect(
        GalHookTextStylePresetBook.decode('{oops'),
        GalHookTextStylePresetBook.empty,
      );
      expect(
        GalHookTextStylePresetBook.decode('[1,2]'),
        GalHookTextStylePresetBook.empty,
      );
      final GalHookTextStylePresetBook dangling =
          GalHookTextStylePresetBook.decode(
            '{"v":1,"presets":[{"id":"p1","name":"A","style":{}},'
            '{"id":"p1","name":"dup","style":{}},{"id":3}],'
            '"active":"p9","games":{"x":"p9","y":"p1"}}',
          );
      expect(dangling.presets.single.name, 'A');
      expect(dangling.activeId, isNull);
      expect(dangling.games, <String, String>{'y': 'p1'});
    });
  });

  group('服务', () {
    test('先落方案簿再写当前样式；返回当前样式有没有被换掉', () async {
      final _MemoryStore store = _MemoryStore()..live = _style(size: 30);
      final GalHookTextStylePresetService service =
          GalHookTextStylePresetService(store);
      expect(await service.saveAsNew('A', gameKey: _gameA), isFalse);
      expect(await service.saveAsNew('B', gameKey: _gameB), isFalse);
      // 用着 B 时调到 55，再切回 A。
      store.live = _style(size: 55);
      store.writes.clear();
      expect(await service.activate('p1'), isTrue);
      expect(store.writes, <String>['book', 'live']);
      expect(store.live, _style(size: 30));
      expect(service.book.activeId, 'p1');
      expect(service.book.byId('p2')!.style, _style(size: 55));
      // 目标快照与当前样式一样时不重写样式。
      store.live = _style(size: 55);
      store.writes.clear();
      expect(await service.activate('p2'), isFalse);
      expect(store.writes, <String>['book']);
    });

    test('按游戏换方案：A ↔ B 各自记住自己的样式', () async {
      final _MemoryStore store = _MemoryStore()..live = _style(size: 30);
      final GalHookTextStylePresetService service =
          GalHookTextStylePresetService(store);
      // 没有方案时游戏启动不写任何偏好。
      expect(await service.onGameStarted(_gameA), isFalse);
      expect(store.writes, isEmpty);

      await service.saveAsNew('A', gameKey: _gameA);
      // 玩游戏 B：先被放下方案，调成 48，存为 B。
      expect(await service.onGameStarted(_gameB), isFalse);
      expect(service.book.activeId, isNull);
      store.live = _style(size: 48);
      await service.saveAsNew('B', gameKey: _gameB);
      // 回到 A：30；A 里再调到 32；回到 B：48；再回 A：32。
      expect(await service.onGameStarted(_gameA), isTrue);
      expect(store.live, _style(size: 30));
      store.live = _style(size: 32);
      expect(await service.onGameStarted(_gameB), isTrue);
      expect(store.live, _style(size: 48));
      expect(await service.onGameStarted(_gameA), isTrue);
      expect(store.live, _style(size: 32));
      // 同一个游戏再启动一次：什么都不写。
      store.writes.clear();
      expect(await service.onGameStarted(_gameA), isFalse);
      expect(store.writes, isEmpty);
    });
  });
}
