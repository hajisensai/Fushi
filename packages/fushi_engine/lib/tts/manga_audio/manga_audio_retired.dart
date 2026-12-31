/// 漫画有声里「退下来」的内容（BUG-6339）：来源里的卷变了、就地更新之后，图换过（或文字
/// 框换过一套）的页、被删掉的页上原来的台词与声音。
///
/// 它们不再对得上现在的画面，所以**不在**演出稿的 `lines` / 成品清单的 `lines` 里：播放、
/// 生成、导出、cue、覆盖率都只认那两张表，退下来的内容天然不参与。但用户手改过的台词、
/// 花额度出的声音不能跟着扔掉，原样留在这里，标成待重标，直到用户自己决定不要，或那一页
/// 又原样回来了（自动放回去，见 `manga_audio_page_relocation.dart`）。
///
/// 单独存（[MangaRetiredStore]），不放在演出稿或成品清单里：那两份会被整份换掉——导入别人
/// 的有声漫画包、清理成品、不认识这些字段的旧版 app 读写一遍——留着的东西不能跟着没了；
/// 导出的包里也不该带着它们。
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha1;
import 'package:path/path.dart' as p;

import 'package:fushi_engine/media/manga/manga_volume_update.dart'
    show MangaArchivedPage;
import 'package:fushi_engine/storage/long_path_tree.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_render.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_render_plan.dart'
    show kMangaLocalVoicePrefix;
import 'package:fushi_engine/tts/manga_audio/manga_audio_script.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart' show TtsCastSource;
import 'package:fushi_engine/utils/archive/media_package.dart'
    show isSafeMediaPackagePath;

/// 退下来的一句：行本身（页号与块下标是**旧版本**里的）与当时的台词文字——旧的 OCR 结果
/// 已经随那一页换掉了，不留文字就再也看不出这句说的是什么。
final class MangaRetiredLine {
  const MangaRetiredLine({required this.line, required this.text});

  final MangaScriptLine line;
  final String text;

  Map<String, Object?> toJson() => <String, Object?>{
    'l': line.toJson(),
    't': text,
  };

  static MangaRetiredLine? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final MangaScriptLine? line = MangaScriptLine.fromJson(raw['l']);
    if (line == null) return null;
    final Object? text = raw['t'];
    return MangaRetiredLine(line: line, text: text is String ? text : '');
  }
}

/// 一页退下来的内容现在是什么情形。
enum MangaRetiredState {
  /// 那一页还在（图换过），还没重新标注：这一页现在没有台词、不出声。
  awaitingAnnotation,

  /// 那一页已经重新标注过，旧内容只是留着备查。
  reannotated,

  /// 那一页在新版本里没有了。
  pageDeleted,
}

/// 一次卷更新里退下来的一页。
final class MangaRetiredPage {
  const MangaRetiredPage({
    required this.updateId,
    required this.fromPage,
    required this.toPage,
    required this.lines,
    this.directive,
    this.snapshot,
    this.intact = false,
    this.restored = false,
  });

  /// 哪一次卷更新。
  final String updateId;

  /// 在那次更新之前是第几页（0 起）。
  final int fromPage;

  /// 同一个位置现在是第几页（之后的更新继续跟着换算）；null = 那一页没有了。
  final int? toPage;

  final List<MangaRetiredLine> lines;

  /// 用户给被删掉的页写的逐页指令（页还在时指令留在新页上，这里为 null）。
  final MangaPageDirective? directive;

  /// 那一页当时的图与文字框：同一张图以后又回来时凭它认出来。
  final MangaArchivedPage? snapshot;

  /// 退下来的时候台词与那一页的文字框对得上（标过、演出稿没过期）。对不上的，那一页原样
  /// 回来了也不放回去。
  final bool intact;

  /// 台词已经放回去了，只剩下还没有地方可放的声音（那份成品不在了，或外部清单的盘还没接上）。
  final bool restored;

  /// 这一组的身份（台词与各份成品里的同一页用同一个）。
  String get key => mangaRetiredKey(updateId, fromPage);

  int get userEditedLines => lines
      .where((MangaRetiredLine l) => l.line.source == TtsCastSource.user)
      .length;

  MangaRetiredPage movedTo(int? page) => MangaRetiredPage(
    updateId: updateId,
    fromPage: fromPage,
    toPage: page,
    lines: lines,
    directive: directive,
    snapshot: snapshot,
    intact: intact,
    restored: restored,
  );

  /// 台词放回了第 [page] 页，还有声音没放回去。
  MangaRetiredPage restoredTo(int page) => MangaRetiredPage(
    updateId: updateId,
    fromPage: fromPage,
    toPage: page,
    lines: lines,
    directive: directive,
    snapshot: snapshot,
    intact: intact,
    restored: true,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'u': updateId,
    'from': fromPage,
    if (toPage != null) 'to': toPage,
    if (directive != null) 'dir': directive!.toJson(),
    'lines': <Object?>[for (final MangaRetiredLine l in lines) l.toJson()],
    if (snapshot != null) 'was': snapshot!.toJson(),
    if (intact) 'intact': true,
    if (restored) 'restored': true,
  };

  static MangaRetiredPage? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final Object? id = raw['u'];
    final Object? from = raw['from'];
    final Object? to = raw['to'];
    final Object? lines = raw['lines'];
    if (id is! String || id.isEmpty || from is! int || from < 0) return null;
    return MangaRetiredPage(
      updateId: id,
      fromPage: from,
      toPage: to is int && to >= 0 ? to : null,
      directive: raw['dir'] is Map
          ? MangaPageDirective.fromJson(raw['dir'])
          : null,
      snapshot: MangaArchivedPage.fromJson(raw['was']),
      intact: raw['intact'] == true,
      restored: raw['restored'] == true,
      lines: <MangaRetiredLine>[
        if (lines is List)
          for (final Object? l in lines)
            if (MangaRetiredLine.fromJson(l) case final MangaRetiredLine line)
              line,
      ],
    );
  }
}

String mangaRetiredKey(String updateId, int fromPage) => '$updateId:$fromPage';

/// 哪一份成品（枚举名就是落盘的键）。
enum MangaAudioProduct {
  /// 逐句合成（`manga_audio/<卷>/`）。
  audio,

  /// 广播剧 / 动画音轨（`manga_drama/<卷>/`）。
  drama,

  /// 用户自己目录里的外部清单。
  external,
}

/// 退下来的一句声音：清单行原样（含外部管线写的未知字段），`f` 换成它现在的位置（相对
/// [MangaRetiredStore.audioDirectoryFor]）。
final class MangaRetiredAudio {
  const MangaRetiredAudio({
    required this.updateId,
    required this.fromPage,
    required this.product,
    required this.row,
    this.manifest,
  });

  final String updateId;
  final int fromPage;

  /// 从哪一份成品里退下来的：那一页回来时放回同一份。
  final MangaAudioProduct product;

  /// 外部清单的路径（库里的逻辑路径文本）；app 自己的成品为 null。
  final String? manifest;

  /// 清单行的 JSON（[MangaRenderedLine.toJson] 的形状）。
  final Map<String, Object?> row;

  String get key => mangaRetiredKey(updateId, fromPage);

  String get file => '${row['f']}';

  /// 解析后的行；手改坏了的为 null（仍原样留着）。
  MangaRenderedLine? get line => MangaRenderedLine.fromJson(row);

  /// 用的是用户自己的音频时，它的指纹（原文件的副本一起留着，见 [mangaKeptLocalAudio]）。
  String? get localSig => mangaLocalSigOf(row['voice']);

  /// 是不是 [product]（外部的再看 [manifest]）里的。
  bool belongsTo(MangaAudioProduct product, String? manifest) =>
      this.product == product && this.manifest == manifest;

  Map<String, Object?> toJson() => <String, Object?>{
    'u': updateId,
    'from': fromPage,
    'product': product.name,
    if (manifest != null) 'manifest': manifest,
    'row': row,
  };

  static MangaRetiredAudio? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final Object? id = raw['u'];
    final Object? from = raw['from'];
    final Object? manifest = raw['manifest'];
    final Object? row = raw['row'];
    final MangaAudioProduct? product = MangaAudioProduct.values
        .asNameMap()[raw['product']];
    if (id is! String ||
        from is! int ||
        product == null ||
        row is! Map ||
        row['f'] is! String ||
        !isSafeMediaPackagePath(row['f']! as String)) {
      return null;
    }
    return MangaRetiredAudio(
      updateId: id,
      fromPage: from,
      product: product,
      manifest: manifest is String ? manifest : null,
      row: <String, Object?>{
        for (final MapEntry<Object?, Object?> e in row.entries)
          '${e.key}': e.value,
      },
    );
  }
}

/// 清单行的 `voice` 是本地音频标记时的指纹。
String? mangaLocalSigOf(Object? voice) =>
    voice is String && voice.startsWith(kMangaLocalVoicePrefix)
    ? voice.substring(kMangaLocalVoicePrefix.length)
    : null;

/// 一卷退下来的全部内容。
final class MangaRetiredContent {
  const MangaRetiredContent({
    this.epoch,
    this.pages = const <MangaRetiredPage>[],
    this.audio = const <MangaRetiredAudio>[],
  });

  static const MangaRetiredContent none = MangaRetiredContent();

  static const int schemaVersion = 1;

  /// 这一卷最近一次换页号的身份；null = 没换过。页号只在同一个 epoch 里可比：撤销凭据记着
  /// 它，换过页之后按旧页号写的凭据就不能再用。
  final String? epoch;

  /// 按退下来的先后。
  final List<MangaRetiredPage> pages;
  final List<MangaRetiredAudio> audio;

  /// [page] 现在的情形；[annotatedPages] = 演出稿里标注过的页。
  static MangaRetiredState stateOf(
    MangaRetiredPage page,
    Set<int> annotatedPages,
  ) => switch (page.toPage) {
    null => MangaRetiredState.pageDeleted,
    final int now when annotatedPages.contains(now) =>
      MangaRetiredState.reannotated,
    _ => MangaRetiredState.awaitingAnnotation,
  };

  /// 图换过、还没重新标注的页（现在的页号，升序）。
  List<int> pagesAwaiting(Set<int> annotatedPages) => <int>{
    for (final MangaRetiredPage r in pages)
      if (stateOf(r, annotatedPages) == MangaRetiredState.awaitingAnnotation)
        r.toPage!,
  }.toList()..sort();

  /// 以后可能原样回来的页（退下来的先后）。
  Map<String, MangaArchivedPage> get returnable => <String, MangaArchivedPage>{
    for (final MangaRetiredPage r in pages)
      if (r.intact && !r.restored)
        if (r.snapshot case final MangaArchivedPage was) r.key: was,
  };

  /// 去掉 [key] 这一页，连同它的声音。
  MangaRetiredContent without(String key) => MangaRetiredContent(
    epoch: epoch,
    pages: <MangaRetiredPage>[
      for (final MangaRetiredPage r in pages)
        if (r.key != key) r,
    ],
    audio: <MangaRetiredAudio>[
      for (final MangaRetiredAudio a in audio)
        if (a.key != key) a,
    ],
  );

  /// 换掉声音那一份：放回去的拿掉、新退下来的加上。每段声音都要有一页可归（界面按页列、按页
  /// 丢弃），没有台词的页补一条空的；台词与声音都没有了的页不再留。
  MangaRetiredContent withAudio(
    List<MangaRetiredAudio> audio, {
    required int? Function(int oldPage) slotOf,
  }) {
    final Set<String> sounding = <String>{
      for (final MangaRetiredAudio a in audio) a.key,
    };
    final Set<String> listed = <String>{
      for (final MangaRetiredPage r in pages) r.key,
    };
    return MangaRetiredContent(
      epoch: epoch,
      audio: audio,
      pages: <MangaRetiredPage>[
        for (final MangaRetiredPage r in pages)
          if (sounding.contains(r.key) ||
              (!r.restored && (r.lines.isNotEmpty || r.directive != null)))
            r,
        for (final MangaRetiredAudio a in audio)
          if (listed.add(a.key))
            MangaRetiredPage(
              updateId: a.updateId,
              fromPage: a.fromPage,
              toPage: slotOf(a.fromPage),
              lines: const <MangaRetiredLine>[],
            ),
      ],
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'v': schemaVersion,
    if (epoch != null) 'epoch': epoch,
    'pages': <Object?>[for (final MangaRetiredPage r in pages) r.toJson()],
    'audio': <Object?>[for (final MangaRetiredAudio a in audio) a.toJson()],
  };

  static MangaRetiredContent fromJson(Object? raw) {
    if (raw is! Map) return none;
    final Object? epoch = raw['epoch'];
    final Object? pages = raw['pages'];
    final Object? audio = raw['audio'];
    return MangaRetiredContent(
      epoch: epoch is String ? epoch : null,
      pages: <MangaRetiredPage>[
        if (pages is List)
          for (final Object? r in pages)
            if (MangaRetiredPage.fromJson(r) case final MangaRetiredPage page)
              page,
      ],
      audio: <MangaRetiredAudio>[
        if (audio is List)
          for (final Object? r in audio)
            if (MangaRetiredAudio.fromJson(r) case final MangaRetiredAudio a) a,
      ],
    );
  }
}

/// 用户自己的音频在退下来的目录里的副本（相对 [MangaRetiredStore.audioDirectoryFor]）。
String mangaKeptLocalAudio(String fileName) =>
    p.posix.join(_keptLocalDir, fileName);

const String _keptLocalDir = '_local';

/// 每卷一份：台词与索引在 [root]（与演出稿同一个目录）的 `<sha1(书键)>.manga-pages.json`，
/// 声音在 [audioRoot]（漫画有声成品区）的 `<sha1(书键)>.retired/`——在成品目录**之外**，
/// 生成端清扫、换包、清理成品都碰不到。写入方都在这一卷的读写闸里。
class MangaRetiredStore {
  const MangaRetiredStore({required this.root, required this.audioRoot});

  final Directory root;
  final Directory audioRoot;

  static String _name(String bookKey) =>
      '${sha1.convert(utf8.encode(bookKey))}';

  File fileFor(String bookKey) =>
      File(p.join(root.path, '${_name(bookKey)}.manga-pages.json'));

  Directory audioDirectoryFor(String bookKey) =>
      Directory(p.join(audioRoot.path, '${_name(bookKey)}.retired'));

  Future<MangaRetiredContent> load(String bookKey) async {
    final File file = fileFor(bookKey);
    if (!await file.exists()) return MangaRetiredContent.none;
    return MangaRetiredContent.fromJson(jsonDecode(await file.readAsString()));
  }

  Future<void> save(String bookKey, MangaRetiredContent content) async {
    final File file = fileFor(bookKey);
    await file.parent.create(recursive: true);
    final File tmp = File('${file.path}.tmp');
    await tmp.writeAsString(jsonEncode(content.toJson()), flush: true);
    await tmp.rename(file.path);
  }

  /// 用户明确不要 [key] 这一页了：连同它的声音一起删。
  Future<void> discard(String bookKey, String key) async {
    final MangaRetiredContent left = (await load(bookKey)).without(key);
    await save(bookKey, left);
    await prune(bookKey, left);
  }

  /// 删掉退下来的目录里 [content] 不再提到的声音（放回去了的、丢弃了的、断电留下的半份）。
  Future<void> prune(String bookKey, MangaRetiredContent content) async {
    final Directory dir = audioDirectoryFor(bookKey);
    if (!await dir.exists()) return;
    final Set<String> files = <String>{
      for (final MangaRetiredAudio a in content.audio)
        p.posix.normalize(a.file),
    };
    final Set<String> sigs = <String>{
      for (final MangaRetiredAudio a in content.audio) ?a.localSig,
    };
    final List<FileSystemEntity> found = await listTree(dir.path).toList();
    for (final FileSystemEntity e in found) {
      if (e is! File) continue;
      final List<String> parts = p.split(p.relative(e.path, from: dir.path));
      final bool kept = parts.first == _keptLocalDir
          ? sigs.contains(p.basenameWithoutExtension(e.path))
          : files.contains(p.posix.joinAll(parts));
      if (!kept) await e.delete();
    }
    // 深的在后面：先删里层，空了才轮到外层。
    for (final Directory d in <Directory>[
      dir,
      ...found.whereType<Directory>(),
    ].reversed) {
      if (await d.list().isEmpty) await d.delete();
    }
  }
}
