import 'package:fushi_engine/epub/book_import_landing.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/audiobook/standalone_subtitle_book.dart'
    show StandaloneSubtitleBookImport, rollbackStandaloneSubtitleBook;
import 'package:fushi_engine/media/discovery/discovery_models.dart';

import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart' show discoveryHostProvider;
import 'package:fushi/src/ops/ctl_library_lookup.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/reader/reader_session_remote.dart';
import 'package:fushi/src/sync/media_server_books/media_server_book_link.dart';

/// `discover stream`：发现页「在线播放」按钮同一个 `DiscoveryHost.streamAudiobook`（声明见
/// [DiscoveryStreamOps]）。只放上书架、不打开——打开走通用的打开操作。
List<FushiOp> buildDiscoveryStreamOps(
  OpContext context, {
  required OpGate discovery,
  required DiscoveryResourceItem? Function(String id) resultOf,
}) => buildDiscoveryStreamOpsFor(
  database: () => context.appModel.database,
  gates: context.gates,
  discovery: discovery,
  resultOf: resultOf,
  canStream: (DiscoveryResourceItem item) =>
      context.ref
          .read(discoveryHostProvider)
          .mediaDiscoveryService
          .sourceById(item.sourceId)
          ?.canStream(item) ??
      false,
  // 声明目录时应用模型还没装配（快照 / 帮助只读声明），调用时才取。
  stream: (DiscoveryResourceItem item) =>
      context.ref.read(discoveryHostProvider).streamAudiobook(item),
);

List<FushiOp> buildDiscoveryStreamOpsFor({
  required FushiDatabase Function() database,
  required OpGates gates,
  required OpGate discovery,
  required DiscoveryResourceItem? Function(String id) resultOf,
  required bool Function(DiscoveryResourceItem item) canStream,
  required Future<({SrtBook book, StandaloneSubtitleBookImport? created})>
  Function(DiscoveryResourceItem item)
  stream,
}) => <FushiOp>[
  DiscoveryStreamOps.stream.bind(
    availability: discovery,
    availabilityFor: gates.writes,
    handler: (OpArgs args) async {
      final String id = args.requiredText(DiscoveryStreamOps.id);
      final DiscoveryResourceItem? item = resultOf(id);
      if (item == null) {
        throw CtlFailure.notFound(
          '没有结果 $id（结果只在本次 app 运行内有效，先 discover search）',
        );
      }
      if (!canStream(item)) {
        throw CtlFailure.rejected('结果 $id 不是服务器上的有声书，不能在线播放');
      }
      final ({SrtBook book, StandaloneSubtitleBookImport? created}) opened =
          await stream(item);
      final CtlLibraryLookup library = CtlLibraryLookup(database());
      // 书架上已有、但上了锁的那本：不说出它在库里。
      if (await library.srt(opened.book.uid) == null) {
        throw CtlFailure.rejected('结果 $id 现在不能在线播放');
      }
      final EpubBookRow? body = await library.book(opened.book.bookKey);
      return <String, Object?>{
        'id': id,
        'key': 'book:${opened.book.bookKey}',
        'title': opened.book.title,
        'created': opened.created != null,
        // 正文换进了原有的行（同名旧书的内容丢了）：那是用户的书，撤销不删它。
        if (opened.created?.body?.restored == false && body != null)
          'creation': <String, Object?>{
            'srtUid': opened.book.uid,
            'bookKey': body.bookKey,
            'bookUid': body.uid,
            'importedAt': body.importedAt,
          },
      };
    },
    undo: opCustomUndo(
      ownedFields: const <String>{'book'},
      payloadOf: (CtlCall call, Map<String, Object?> before, Object? result) =>
          <String, Object?>{
            'creation': result is Map ? result['creation'] : null,
          },
      describe: (Map<String, Object?> p) => 'streamed audiobook',
      restore: ConditionalRestore(
        (Map<String, Object?> payload, Set<String> ownedFields) async =>
            await _undo(database(), payload['creation'])
            ? const OpUndoOutcome.done()
            : const OpUndoOutcome.superseded('这本书已经打开过、改过或不在了'),
      ),
    ),
  ),
];

/// 只删这次新建、之后没听过也没改过的那本。服务器上的进度可能已经同步下来，那不算听过。
Future<bool> _undo(FushiDatabase db, Object? creation) async {
  if (creation case {
    'srtUid': final String srtUid,
    'bookKey': final String bookKey,
    'bookUid': final String bookUid,
    'importedAt': final int importedAt,
  }) {
    final MediaServerBookLink? link = await MediaServerBookLinkRepository(
      db,
    ).get(MediaServerLinkHost.audiobook, srtUid);
    final AudiobookPosition heard = await AudiobookStateStore(
      db,
    ).position(await SrtBookRepository(db).stateKeyOf(srtUid));
    final bool untouched =
        heard.updatedAtMs == 0 || heard.updatedAtMs == link?.syncedLocalAt;
    if (!untouched ||
        readerSessionRemotes.current.value?.snapshot()?.bookKey == bookKey ||
        ReaderFushiSource.instance.overrideTitleForBookKey(bookKey) != null ||
        !await db.canUndoBookInsert(
          bookKey,
          uid: bookUid,
          importedAt: importedAt,
          withAudiobook: true,
        )) {
      return false;
    }
    return rollbackStandaloneSubtitleBook(
      db: db,
      repo: SrtBookRepository(db),
      uid: srtUid,
      body: BookImportLanding(bookKey: bookKey, restored: false),
      savedBook: true,
      persistDir: null,
    );
  }
  return false;
}
