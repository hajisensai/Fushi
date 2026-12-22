import 'package:fushi/src/media/novel/online/lnreader_manager.dart';
import 'package:fushi/src/models/online_sources_host.dart';

/// 小说在线源实现侧取具体宿主：公共代码只见通用契约（`novelSourceHost`）。
extension LnReaderHostAccess on OnlineSourcesHost {
  /// 用户侧取小说插件宿主（取即标 LNReader 运行时在用）。
  LnReaderManager get lnReaderManager => novelSourceHost as LnReaderManager;
}
