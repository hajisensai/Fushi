import 'package:fushi_core/fushi_core.dart';
import 'package:test/test.dart';

/// 原盘成员的视频身份带盘名（`disc_member_identity.dart`）：不同作品的盘同号播放列表
/// 不能共用一个基身份，否则删盘后空出的后缀身份被别的盘复用，旧合集成员串过去。
void main() {
  group('coreSingleVideoBookUid 对原盘成员取「盘名 - 标题号」', () {
    test('不同作品的 Disc 1 / 00001.mpls 得不同 uid', () {
      expect(
        coreSingleVideoBookUid(
          r'D:\视频\Cosmic Princess Kaguya\Disc 1\BDMV\PLAYLIST\00001.mpls',
        ),
        'video/Cosmic Princess Kaguya Disc 1 - 00001',
      );
      expect(
        coreSingleVideoBookUid(
          r'D:\视频\Hibike! Euphonium\Disc 1\BDMV\PLAYLIST\00001.mpls',
        ),
        'video/Hibike! Euphonium Disc 1 - 00001',
      );
    });

    test('跳过 BD 等包装目录：vol.N/BD/BDMV 取 vol.N', () {
      expect(
        coreSingleVideoBookUid(
          r'W:\ぼっち・ざ・ろっく！ [BDMV] (2022)\ぼっち・ざ・ろっく！ vol.6\BD\BDMV\PLAYLIST\00001.p01.mpls',
        ),
        'video/ぼっち・ざ・ろっく！ vol.6 - 00001.p01',
      );
    });

    test('BDMV 直接在作品目录下：取作品目录名，不接盘符', () {
      expect(
        coreSingleVideoBookUid(
          r'W:\BanG Dream! FILM LIVE [BDMV] (2019)\BDMV\PLAYLIST\00004.mpls',
        ),
        'video/BanG Dream! FILM LIVE [BDMV] (2019) - 00004',
      );
    });

    test('跨机器 / 换上层目录不变，两种分隔符同一结果', () {
      const String expected = 'video/Show Disc 2 - 00003';
      expect(
        coreSingleVideoBookUid(r'D:\a\Show\Disc 2\BDMV\PLAYLIST\00003.mpls'),
        expected,
      );
      expect(
        coreSingleVideoBookUid(
          '/mnt/media/b/Show/Disc 2/BDMV/PLAYLIST/00003.mpls',
        ),
        expected,
      );
    });

    test('DVD 虚拟 title：文件夹与镜像两种形态', () {
      expect(
        coreSingleVideoBookUid(
          r'D:\dvd\My Show DVD1\VIDEO_TS\TITLE_02.dvdtitle',
        ),
        'video/My Show DVD1 - TITLE_02',
      );
      expect(
        coreSingleVideoBookUid('D:/dvd/My Show.iso/VIDEO_TS/TITLE_02.dvdtitle'),
        'video/My Show - TITLE_02',
      );
    });

    test('普通视频与不完整的盘结构仍只按文件名', () {
      expect(
        coreSingleVideoBookUid(r'D:\v\Show - S01E01.mkv'),
        'video/Show - S01E01',
      );
      expect(coreSingleVideoBookUid(r'D:\v\loose\00001.mpls'), 'video/00001');
      expect(coreDiscMemberVideoBookUid(r'D:\v\Show - S01E01.mkv'), isNull);
    });

    test('coreFileNameVideoBookUid 保留只取文件名的旧口径', () {
      expect(
        coreFileNameVideoBookUid(r'D:\Show\Disc 1\BDMV\PLAYLIST\00001.mpls'),
        'video/00001',
      );
    });
  });

  group('discIdentityName', () {
    test('盘序号目录接上作品目录，包装目录跳过', () {
      expect(discIdentityName(r'D:\Show\DISC2'), 'Show DISC2');
      expect(discIdentityName(r'D:\Show\BD\Vol.3'), 'Show Vol.3');
      expect(discIdentityName(r'D:\Show\Season 1\BD'), 'Season 1');
      expect(discIdentityName(r'D:\Show (2026)'), 'Show (2026)');
    });
  });
}
