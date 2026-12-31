import 'package:fushi/src/lookup/lookup_ime_channel.dart';
import 'package:fushi/src/ops/ctl_library_lookup.dart';
import 'package:fushi/src/ops/ctl_library_entries.dart';
import 'package:fushi_audio/fushi_audio_core.dart' show SrtBook;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/settings/content_language_cli.dart';

/// 内容语言行下的流程入口。两行自己的值（默认内容语言、查词输入法语言）声明在
/// 拥有者行上（`SettingsNavigationItem.cliValue`），这里只留不是这两行的值的操作：
/// 条目级内容语言（界面入口在书架 / 视频库条目菜单）与输入法可用性检查。
List<SettingsItem> defaultContentLanguageFlowOps() => <SettingsItem>[
  SettingsActionItem(
    id: kCtlItemLanguageId,
    title: t.book_language_action,
    subtitle: t.book_language_description,
    cli: SettingsCliAction(
      run: _itemLanguage,
      params: <SettingsCliParam>[
        const SettingsCliParam(
          'key',
          help:
              '条目键 book:<bookKey> / srt:<uid> / video:<bookUid>（library ls），'
              '或 collection:<合集 id>（整部作品的默认语言，没单独设置的成员继承）',
        ),
        SettingsCliParam(
          'language',
          help:
              '${ctlContentLanguageOptions().where((String o) => o != kCtlContentLanguageUnset).join(' / ')}'
              ' 或 $kCtlItemLanguageAuto（恢复自动）；省略 = 只查询',
          required: false,
        ),
      ],
    ),
    // 逃生口条目不进设置页渲染；界面入口是书架 / 视频库条目菜单。
    onTap: (SettingsContext _) =>
        throw UnsupportedError('$kCtlItemLanguageId 只经控制通道执行'),
  ),
];

List<SettingsItem> lookupImeLanguageFlowOps() => <SettingsItem>[
  SettingsActionItem(
    id: 'lookup.ime_language.cli.check',
    title: '${t.settings_lookup_ime_language_title} · check',
    subtitle: '查询当前设定的输入法语言在系统里是否有可用输入法',
    cli: const SettingsCliAction(run: _checkImeLanguage),
    onTap: (SettingsContext c) =>
        _checkImeLanguage(c, const <String, String>{}),
  ),
];

/// 条目级内容语言：书架 / 视频库条目右键「内容语言」（`showContentLanguagePicker`
/// 的 `onSelected`）写的同一列。`key` 与 `fushi_cli library ls` 的条目键同形。
const String kCtlItemLanguageId = 'library.content_language.cli.item';

/// 条目语言里「清除手动指定、恢复自动」的写法（列写回 null）。
const String kCtlItemLanguageAuto = 'auto';

/// 作品级默认语言的键前缀：`collection:<合集 id>`。
const String kCtlItemLanguageCollectionPrefix = 'collection:';

Future<Object?> _itemLanguage(
  SettingsContext c,
  Map<String, String> args,
) async {
  final String rawKey = args['key']!.trim();
  if (rawKey.startsWith(kCtlItemLanguageCollectionPrefix)) {
    return _collectionLanguage(c, rawKey, args['language']);
  }
  final LibraryCtlKey? key = LibraryCtlKey.tryParse(rawKey);
  if (key == null || key.store == LibraryCtlStore.game) {
    throw ArgumentError(
      'key 写成 book:<bookKey> / srt:<uid> / video:<bookUid> / collection:<id>'
      '（library ls 的条目键；游戏用 fushi_cli game 的 language 选项）',
    );
  }
  final FushiDatabase db = c.appModel.database;
  final CtlLibraryLookup lookup = CtlLibraryLookup(db);
  Future<({String? language})?> read() async => switch (key.store) {
    LibraryCtlStore.book => switch (await lookup.book(key.id)) {
      final EpubBookRow row => (language: row.language),
      null => null,
    },
    LibraryCtlStore.srt => switch (await lookup.srt(key.id)) {
      final SrtBook row => (language: row.language),
      null => null,
    },
    LibraryCtlStore.video => switch (await lookup.video(key.id)) {
      final VideoBookRow row => (language: row.language),
      null => null,
    },
    LibraryCtlStore.game => null,
  };
  if (await read() == null) throw ArgumentError('没有条目「${key.wire}」');
  final String? raw = args['language']?.trim();
  if (raw != null && raw.isNotEmpty) {
    final String? tag = raw.toLowerCase() == kCtlItemLanguageAuto
        ? null
        : _requireItemTag(raw);
    switch (key.store) {
      case LibraryCtlStore.book:
        await db.updateEpubBookLanguage(key.id, tag);
      case LibraryCtlStore.srt:
        await db.updateSrtBookLanguage(key.id, tag);
      case LibraryCtlStore.video:
        await db.updateVideoBookLanguage(key.id, tag);
      case LibraryCtlStore.game:
        break;
    }
  }
  return <String, Object?>{
    'key': key.wire,
    'language': (await read())?.language ?? kCtlItemLanguageAuto,
    // 「自动」时从所在作品继承到的语言（没有则不出这个键）。
    'inherited': ?await declaredContentLanguage(
      db,
      switch (key.store) {
        LibraryCtlStore.book => MediaKind.epub,
        LibraryCtlStore.srt => MediaKind.srt,
        LibraryCtlStore.video => MediaKind.video,
        LibraryCtlStore.game => throw StateError('unreachable'),
      },
      key.id,
      own: null,
    ),
  };
}

/// 作品级默认内容语言：合集菜单「内容语言」写的同一列。
Future<Object?> _collectionLanguage(
  SettingsContext c,
  String rawKey,
  String? rawLanguage,
) async {
  final FushiDatabase db = c.appModel.database;
  final int? id = int.tryParse(
    rawKey.substring(kCtlItemLanguageCollectionPrefix.length),
  );
  if (id == null || await CtlLibraryLookup(db).collection(id) == null) {
    throw ArgumentError('没有合集「$rawKey」');
  }
  final String? raw = rawLanguage?.trim();
  if (raw != null && raw.isNotEmpty) {
    await db.updateMediaCollectionContentLanguage(
      id,
      raw.toLowerCase() == kCtlItemLanguageAuto ? null : _requireItemTag(raw),
    );
  }
  return <String, Object?>{
    'key': rawKey,
    'language':
        (await db.getMediaCollectionById(id))?.contentLanguage ??
        kCtlItemLanguageAuto,
  };
}

String _requireItemTag(String raw) {
  final String tag = parseCtlContentLanguage(raw);
  if (tag.isEmpty) {
    throw ArgumentError('条目语言用 $kCtlItemLanguageAuto 恢复自动，不收「$raw」');
  }
  return tag;
}

Future<Object?> _checkImeLanguage(
  SettingsContext c,
  Map<String, String> _,
) async {
  final String tag = c.appModel.prefsRepo.lookupImeLanguage;
  return <String, Object?>{
    'language': ctlContentLanguageShown(tag),
    // 与设置页选完后的提示同一判据：系统里没装这个输入法时设了也没反应。
    'available': await LookupImeChannel.isLanguageAvailable(tag),
  };
}
