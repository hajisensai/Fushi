/// 远端书来源的对端身份：互联对端用会话所连 host 的身份（[HostIdentity.key]），其它来源无身份。
///
/// 从 hidden_remote_books.dart 拆出：那边的 [resolveShelfRemoteBookSources] 要 import
/// 云盘远端书客户端（经同步编排连到 AppModel），只想要「对端是谁」的有声书版本记录
/// （remote_audiobook_revision_store.dart）会因此被拖进 import 大环（import_cycle_guard）。
library;

import 'package:fushi_core/fushi_core.dart' show FushiDatabase;
import 'package:fushi/src/sync/interconnect_sync_backend.dart';
import 'package:fushi/src/sync/sync_remote_channel.dart';
import 'package:fushi/src/sync/remote_book_client.dart';
import 'package:fushi/src/sync/remote_library_source.dart'
    show kInterconnectRemoteLibrarySourceId;
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_engine/sync/host_identity.dart';

/// 当前互联对端的身份与展示名。
///
/// `identity`：[backend] 会话所连 host 的身份（[InterconnectSyncBackend.resolvedHostIdentity]，
/// 与会话身份 / 词典目录同一口径 [HostIdentity.of]）；会话未解析时为 null。
/// `label`：配对时记下的对端名（同一台 host 的任一地址行），没有就用所连地址的主机名。
({String? identity, String label}) describeInterconnectHost(
  HostIdentityBook<FushiClientUrl> book,
  InterconnectSyncBackend backend,
) {
  final String? identity = backend.resolvedHostIdentity;
  final String? baseUrl = backend.resolvedHostBaseUrl;
  String? name;
  if (identity != null) {
    for (final FushiClientUrl row in book.rows) {
      if (book.identityOf(row)?.key != identity) continue;
      final String? n = row.deviceName?.trim();
      if (n != null && n.isNotEmpty) {
        name = n;
        break;
      }
    }
  }
  final String? host = baseUrl == null ? null : Uri.tryParse(baseUrl)?.host;
  return (
    identity: identity,
    label: name ?? ((host == null || host.isEmpty) ? (baseUrl ?? '?') : host),
  );
}

/// [client] 是互联对端时它的身份（见 [describeInterconnectHost]），否则 null。
Future<String?> remoteBookSourceHost(
  FushiDatabase database,
  RemoteBookClient client,
) async {
  final InterconnectSyncBackend? host = interconnectHostOf(client);
  if (client.remoteLibrarySourceId != kInterconnectRemoteLibrarySourceId ||
      host == null) {
    return null;
  }
  return host.resolvedHostIdentity;
}
