// Downloads what a build hook would (hook_needs.dart), with a time limit, the
// content checked, into the machine cache and this worktree: the hook then
// finds its file and does not go to the network.
//
// Tests: test/tools/worktree_seed_hook_fetch_test.dart.

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'hook_downloads.dart';
import 'hook_needs.dart';

/// How long a server may stay silent, connecting or in the middle.
const Duration kHookFetchSilence = Duration(seconds: 30);

/// Puts [need] at its place under [targetShared] (and [cacheRoot]). Null, or
/// why it could not.
Future<String?> fetchHookDownload(
  HookNeed need, {
  required String targetShared,
  String? cacheRoot,
  Duration silence = kHookFetchSilence,
  Map<String, String> pins = kPdfiumSha256,
}) async {
  final HttpClient client = HttpClient()..connectionTimeout = silence;
  try {
    final HttpClientRequest request = await client
        .getUrl(need.url)
        .timeout(silence);
    final HttpClientResponse response = await request.close().timeout(silence);
    if (response.statusCode != HttpStatus.ok) {
      return 'HTTP ${response.statusCode}';
    }
    final BytesBuilder body = BytesBuilder(copy: false);
    await for (final List<int> part in response.timeout(silence)) {
      body.add(part);
    }
    final List<int>? library = _library(body.takeBytes(), need.member);
    if (library == null) return 'the archive has no ${need.member}';
    if (!hookDownloadVerifies(
      need.rel,
      sha256.convert(library).toString(),
      pins: pins,
    )) {
      return 'the content is not the pinned one';
    }
    for (final String root in <String>[
      if (cacheRoot != null) cacheRoot,
      targetShared,
    ]) {
      final String dst = p.join(root, need.rel);
      Directory(p.dirname(dst)).createSync(recursive: true);
      final File tmp = File('$dst.seeding-$pid')..writeAsBytesSync(library);
      tmp.renameSync(dst);
    }
    return null;
  } on TimeoutException {
    return 'no data for ${silence.inSeconds} s';
  } on IOException catch (e) {
    return '$e';
  } finally {
    client.close(force: true);
  }
}

List<int>? _library(Uint8List body, String? member) {
  if (member == null) return body;
  final ArchiveFile? file = TarDecoder()
      .decodeBytes(GZipCodec().decode(body))
      .findFile(member);
  return file?.content as List<int>?;
}
