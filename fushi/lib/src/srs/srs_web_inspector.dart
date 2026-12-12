import 'package:flutter_riverpod/flutter_riverpod.dart';

/// 仅本次应用会话、仅复习卡面使用。默认关闭，不写进 Profile 或同步设置。
class SrsWebInspector extends Notifier<bool> {
  @override
  bool build() => false;

  void setEnabled(bool enabled) => state = enabled;
}

final NotifierProvider<SrsWebInspector, bool> srsWebInspectorProvider =
    NotifierProvider<SrsWebInspector, bool>(SrsWebInspector.new);
