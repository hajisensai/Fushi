import 'package:fushi_audio/fushi_audio_core.dart';
import 'package:test/test.dart';

void main() {
  final EpubManifestItem item = EpubManifestItem.xhtml(
    id: 'body',
    href: 'body.xhtml',
    xhtml: '<html/>',
  );
  test('invalid EPUB manifests and spines fail before writing any bytes', () {
    for (final (List<EpubManifestItem> manifest, List<String> spine) in [
      ([item, item], ['body']),
      ([item], ['missing']),
      ([item], <String>[]),
    ]) {
      expect(
        () => EpubBuilder.assemblePackage(
          EpubPackage(
            identifier: 'book',
            title: 'Title',
            languageTag: 'en',
            manifest: manifest,
            spine: spine,
            toc: const <EpubTocEntry>[],
          ),
        ),
        throwsFormatException,
      );
    }
  });
}
