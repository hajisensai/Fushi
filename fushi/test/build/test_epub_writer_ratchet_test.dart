// tests-for-changes: fushi/test/**
// tests-for-changes: fushi/integration_test/**

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Test code must not write its own EPUB package: production has exactly one
/// EPUB writer, `EpubBuilder.assemblePackage` (`packages/fushi_audio`), and tests
/// build their books with it (the integration-test helper `EpubGenerator` and
/// the `reader_*_itest.dart` fixtures already do).
///
/// A `.dart` file under `test/` or `integration_test/` that contains the EPUB
/// MIME literal is either writing a package by hand or touching the MIME type;
/// both must be listed in [_allowed] with the reason. Shrink-only: a new file
/// is red until it is built with `EpubBuilder` (or, for a deliberate
/// exception, listed here in review), and a listed file that no longer
/// contains the literal is red until its entry is removed.
// Split so this guard does not match itself.
const String _needle =
    'application/epub'
    '+zip';

const Map<String, String> _allowed = <String, String>{
  'test/epub/epub_import_dir_ownership_test.dart':
      'Hand-rolled EPUB zip (own mimetype entry); not yet moved onto EpubBuilder.assemblePackage.',
  'test/epub/epub_importer_test.dart':
      'Hand-rolled EPUB zip (own mimetype entry); not yet moved onto EpubBuilder.assemblePackage.',
  'test/epub/epub_isbn_test.dart':
      'Hand-rolled EPUB zip (own mimetype entry); not yet moved onto EpubBuilder.assemblePackage.',
  'test/epub/epub_svg_cover_and_manga_test.dart':
      'Hand-rolled EPUB zip (own mimetype entry); not yet moved onto EpubBuilder.assemblePackage.',
  'test/media/audiobook/cues_to_epub_test.dart':
      'Asserts on bytes produced by the production EpubBuilder; writes nothing itself.',
  'test/media/audiobook/text_to_epub_test.dart':
      'Asserts on bytes produced by the production EpubBuilder; writes nothing itself.',
  'test/media/discovery/import/discovery_import_production_test.dart':
      'Hand-rolled EPUB zip (own mimetype entry); not yet moved onto EpubBuilder.assemblePackage.',
  'test/media/discovery/sources/opds_discovery_source_test.dart':
      'Only mentions the EPUB MIME type (OPDS / open-with / sync headers); no package is built.',
  'test/media/discovery/sources/opds_feed_parser_test.dart':
      'Only mentions the EPUB MIME type (OPDS / open-with / sync headers); no package is built.',
  'test/media/discovery/sources/opds_komga_compat_test.dart':
      'Only mentions the EPUB MIME type (OPDS / open-with / sync headers); no package is built.',
  'test/media/import/android_open_with_test.dart':
      'Only mentions the EPUB MIME type (OPDS / open-with / sync headers); no package is built.',
  'test/media/import/book_archive_import_dialog_test.dart':
      'Hand-rolled EPUB zip (own mimetype entry); not yet moved onto EpubBuilder.assemblePackage.',
  'test/media/import/book_import_dialog_epub_metadata_title_test.dart':
      'Hand-rolled EPUB zip (own mimetype entry); not yet moved onto EpubBuilder.assemblePackage.',
  'test/media/import/book_import_dialog_real_carrier_memo_test.dart':
      'Hand-rolled EPUB zip (own mimetype entry); not yet moved onto EpubBuilder.assemblePackage.',
  'test/media/import/external_book_test.dart':
      'Hand-rolled EPUB zip (own mimetype entry); not yet moved onto EpubBuilder.assemblePackage.',
  'test/media/manga/manga_folder_batch_test.dart':
      'Hand-rolled EPUB zip (own mimetype entry); not yet moved onto EpubBuilder.assemblePackage.',
  'test/media/manga/manga_import_dialog_async_test.dart':
      'Hand-rolled EPUB zip (own mimetype entry); not yet moved onto EpubBuilder.assemblePackage.',
  'test/pages/reader_remote_interconnect_test.dart':
      'Hand-rolled EPUB zip (own mimetype entry); not yet moved onto EpubBuilder.assemblePackage.',
  'test/sync/cloud_book_folder_tags_test.dart':
      'Hand-rolled EPUB zip (own mimetype entry); not yet moved onto EpubBuilder.assemblePackage.',
  'test/sync/cloud_legacy_manga_sniffer_test.dart':
      'Hand-rolled EPUB zip (own mimetype entry); not yet moved onto EpubBuilder.assemblePackage.',
  'test/sync/cloud_manga_content_sync_test.dart':
      'Hand-rolled EPUB zip (own mimetype entry); not yet moved onto EpubBuilder.assemblePackage.',
  'test/sync/cloud_remote_book_client_test.dart':
      'Hand-rolled EPUB zip (own mimetype entry); not yet moved onto EpubBuilder.assemblePackage.',
  'test/sync/epub_content_repackage_test.dart':
      'Hand-rolled EPUB zip (own mimetype entry); not yet moved onto EpubBuilder.assemblePackage.',
  'test/sync/external_reader_import/hoshi_backup_fixture.dart':
      'Hand-rolled EPUB zip (own mimetype entry); not yet moved onto EpubBuilder.assemblePackage.',
  'test/sync/fushi_library_host_service_books_test.dart':
      'Writes the mimetype file into an already-extracted book directory; no zip package is built.',
  'test/sync/fushi_sync_server_books_test.dart':
      'Only mentions the EPUB MIME type (OPDS / open-with / sync headers); no package is built.',
  'test/sync/interconnect_pdf_push_test.dart':
      'Writes the mimetype file into an already-extracted book directory; no zip package is built.',
  'test/sync/interconnect_push_respects_host_tombstone_test.dart':
      'Writes the mimetype file into an already-extracted book directory; no zip package is built.',
  'test/sync/manga_sync_package_test.dart':
      'Writes the mimetype file into an already-extracted book directory; no zip package is built.',
  'test/sync/mime_types_test.dart':
      'Only mentions the EPUB MIME type (OPDS / open-with / sync headers); no package is built.',
  'test/sync/sync_compare_download_test.dart':
      'Hand-rolled EPUB zip (own mimetype entry); not yet moved onto EpubBuilder.assemblePackage.',
  'test/sync/sync_compare_live_book_test.dart':
      'Hand-rolled EPUB zip (own mimetype entry); not yet moved onto EpubBuilder.assemblePackage.',
  'test/sync/sync_manager_content_upload_test.dart':
      'Hand-rolled EPUB zip (own mimetype entry); not yet moved onto EpubBuilder.assemblePackage.',
  'test/sync/sync_orchestrator_live_audio_test.dart':
      'Writes the mimetype file into an already-extracted book directory; no zip package is built.',
  'test/sync/sync_orchestrator_live_book_test.dart':
      'Writes the mimetype file into an already-extracted book directory; no zip package is built.',
};

const List<String> _roots = <String>['test', 'integration_test'];

void main() {
  test('test code does not hand-write EPUB packages (shrink-only)', () {
    final Set<String> found = <String>{};
    for (final String root in _roots) {
      final Directory dir = Directory(root);
      expect(dir.existsSync(), isTrue, reason: 'run from fushi/: $root');
      for (final FileSystemEntity e in dir.listSync(recursive: true)) {
        if (e is! File || !e.path.endsWith('.dart')) continue;
        if (e.readAsStringSync().contains(_needle)) {
          found.add(e.path.replaceAll('\\', '/'));
        }
      }
    }

    final List<String> unlisted =
        (found.difference(_allowed.keys.toSet()).toList()..sort());
    final List<String> stale = (_allowed.keys.toSet().difference(found).toList()
      ..sort());
    expect(
      unlisted,
      isEmpty,
      reason:
          'These files contain the EPUB MIME literal but are not on the '
          'allowlist. Build the book with EpubBuilder.assemblePackage instead '
          'of writing a zip by hand: $unlisted',
    );
    expect(
      stale,
      isEmpty,
      reason:
          'These allowlisted files no longer contain the literal: delete '
          'their entries from _allowed (the list only shrinks): $stale',
    );
  });
}
