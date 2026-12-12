import 'package:fushi_engine/media/collections/collection_season_groups.dart';
import 'package:fushi_engine/media/video/bluray/bluray_disc.dart'
    show blurayDiscRootForFile;
import 'package:fushi_engine/media/video/bluray/bluray_source.dart'
    show blurayDiscRootForPlaylistPath;
import 'package:fushi_engine/media/video/disc/disc_format.dart';
import 'package:fushi_engine/media/video/dvd/dvd_disc.dart'
    show dvdDiscRootForFile;
import 'package:fushi_engine/media/video/dvd/dvd_title_path.dart';
import 'package:test/test.dart';

/// 原盘成员路径的文本切分按**路径自己的形态**来，不看本机平台：根外路径存规范形
/// （`canonicalExternalPath`，Windows 形一律反斜杠），库也可能经互联 / 备份来自别的
/// 平台。曾经按宿主的 `package:path` 切，POSIX 宿主（fushi_server、Linux / macOS 桌面、
/// Linux CI）上 `D:\…\BDMV\PLAYLIST\00001.mpls` 只切出一段，盘根认不出，切了集的
/// 蓝光盘分季全错（同盘特典被拉回正片季、第 2 张盘被当成第 2 季）。
void main() {
  const String vol1 = r'D:\video\Bocchi [BDMV]\Bocchi vol.1';
  const String vol2 = r'D:\video\Bocchi [BDMV]\Bocchi vol.2';

  test('Windows 形的蓝光成员路径在任何宿主上都认得出盘根', () {
    expect(
      blurayDiscRootForPlaylistPath('$vol1\\BDMV\\PLAYLIST\\00005.mpls'),
      vol1,
    );
    expect(
      discRootForMemberPath('$vol1\\BDMV\\PLAYLIST\\00001.p02.mpls'),
      vol1,
    );
    expect(isDiscMemberPath('$vol1\\BDMV\\PLAYLIST\\00005.mpls'), isTrue);
    expect(blurayDiscRootForFile('$vol1\\BDMV\\index.bdmv'), vol1);
    expect(blurayDiscRootForFile('$vol1\\BDMV\\STREAM\\00002.m2ts'), vol1);
  });

  test('Windows 形的 DVD 成员路径在任何宿主上都认得出盘根与 title 号', () {
    const String root = r'E:\dvd\Movie';
    final String title = dvdTitlePath(root, 3);
    expect(title, r'E:\dvd\Movie\VIDEO_TS\TITLE_03.dvdtitle');
    expect(dvdDiscRootForTitlePath(title), root);
    expect(dvdTitleNumberForPath(title), 3);
    expect(
      dvdTitleBackingFilePath(title),
      r'E:\dvd\Movie\VIDEO_TS\VIDEO_TS.IFO',
    );
    expect(dvdDiscRootForFile(r'E:\dvd\Movie\VIDEO_TS\VTS_01_1.VOB'), root);
  });

  test('切了集的盘按 Windows 形路径整批分季：分集进第 1 季、同盘整条标题进特典（BUG-5391）', () {
    expect(
      collectionGroupKeysForPaths(<String>[
        '$vol1\\BDMV\\PLAYLIST\\00001.p01.mpls',
        '$vol1\\BDMV\\PLAYLIST\\00001.p02.mpls',
        '$vol1\\BDMV\\PLAYLIST\\00005.mpls',
        '$vol2\\BDMV\\PLAYLIST\\00001.p01.mpls',
      ]),
      <String>['s1', 's1', kCollectionExtrasGroupKey, 's1'],
    );
  });
}
