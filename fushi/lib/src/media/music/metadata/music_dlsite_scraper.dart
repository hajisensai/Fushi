/// 音声 / ASMR 专辑 DLsite 资料拉取已迁入引擎（#5551）；这里原样转出引擎实现并提供
/// app 界面语言 → DLsite 区域的换算。
library;

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi_engine/media/music/metadata/music_dlsite_album.dart'
    show dlsiteLocaleFor;

export 'package:fushi_engine/media/music/metadata/music_dlsite_scraper.dart';

/// 界面语言对应的 DLsite 请求区域。
String musicDlsiteLocaleForApp() {
  final AppLocale l = LocaleSettings.currentLocale;
  return dlsiteLocaleFor(l.languageCode, countryCode: l.countryCode);
}
