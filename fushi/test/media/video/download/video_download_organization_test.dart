// 下载任务内容形态（`organization_policy` 列）的编解码与能力表（batch4 N5）。
//
// 列里的字符串是冻结的持久格式：这里逐字节钉住每种形态落库的值，以及从库里读回
// 的形态。能力位是管线各处按形态分流的唯一判据，表格化地钉住，免得改一处漏一处。
import 'package:fushi_engine/media/discovery/discovery_models.dart'
    show DiscoveryMediaKind;
import 'package:fushi_engine/media/video/download/video_download_organization.dart';
import 'package:test/test.dart';

void main() {
  test('落库值逐字节冻结，读回同一形态', () {
    final Map<VideoDownloadOrganization, String> stored =
        <VideoDownloadOrganization, String>{
          const LibraryVideoOrganization(): 'library',
          const LegacyVideoOrganization(): 'legacy',
          for (final DiscoveryMediaKind kind in DiscoveryMediaKind.values) ...{
            DiscoveryImportOrganization(kind): 'discovery-${kind.name}',
            DownloadOnlyOrganization(kind): 'download-only-${kind.name}',
          },
        };
    expect(stored, hasLength(2 + 2 * DiscoveryMediaKind.values.length));
    stored.forEach((VideoDownloadOrganization organization, String value) {
      expect(organization.stored, value);
      expect(VideoDownloadOrganization.parse(value), organization);
    });
  });

  test('认不出的值按列默认值（受管视频）处理', () {
    for (final String value in <String>[
      '',
      'discovery-unknown',
      'download-only-',
      'Library',
    ]) {
      expect(
        VideoDownloadOrganization.parse(value),
        const LibraryVideoOrganization(),
        reason: value,
      );
    }
  });

  test('能力表', () {
    const DiscoveryMediaKind kind = DiscoveryMediaKind.audiobook;
    final List<(VideoDownloadOrganization, bool, bool, bool, bool)> rows =
        <(VideoDownloadOrganization, bool, bool, bool, bool)>[
          // (形态, 受管来源, 落进视频库, 完成摘种子, 完成后仍持有种子)
          (const LibraryVideoOrganization(), true, true, false, true),
          (const LegacyVideoOrganization(), false, true, false, false),
          (const DiscoveryImportOrganization(kind), false, false, false, true),
          (const DownloadOnlyOrganization(kind), false, false, true, true),
        ];
    for (final (
          VideoDownloadOrganization organization,
          bool managed,
          bool videoLibrary,
          bool detaches,
          bool keeps,
        )
        in rows) {
      expect(organization.usesManagedSource, managed, reason: '$organization');
      expect(
        organization.landsInVideoLibrary,
        videoLibrary,
        reason: '$organization',
      );
      expect(
        organization.detachesTorrentOnCompletion,
        detaches,
        reason: '$organization',
      );
      expect(
        organization.keepsTorrentAfterCompletion,
        keeps,
        reason: '$organization',
      );
    }
  });
}
