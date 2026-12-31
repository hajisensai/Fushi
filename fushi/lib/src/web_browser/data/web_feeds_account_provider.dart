import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi_engine/media/greader/greader_service.dart';

import 'package:fushi/src/models/app_model.dart'
    show preferencesRepositoryProvider;

/// RSS 聚合服务账号的全局入口。待发送队列与联网顺序都归这一个对象管，网站订阅页、
/// 控制通道与回到前台时的补发共用它，不各建一份。
final Provider<GReaderService> webFeedsAccountProvider =
    Provider<GReaderService>((Ref ref) {
      final GReaderService service = GReaderService(
        prefs: ref.watch(preferencesRepositoryProvider),
      );
      ref.onDispose(service.dispose);
      return service;
    });
