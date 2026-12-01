/// 互联 host 模块挂操作路由的分发器：唯一的建法。
///
/// 互联端点是不同版本的已配对设备之间的 wire：新版客户端多带的字段，老 host 照旧
/// 忽略，不因为一个没见过的键整条拒掉。这是「互联这一面」的属性，所以写在分发器上
/// （[CtlShelfDispatcher.peerWire]，每次调用都带 `CtlCall.peerWire`），不逐条写在操作
/// 声明里——同一条操作挂在 app 控制通道 / 服务端 admin 上时照样严格校验。互联模块一律
/// 经这里建分发器（`interconnect_op_dispatcher_guard_test.dart` 卡住 engine 里别处
/// 不许直接 `CtlShelfDispatcher(`），新模块漏了宽松写不出来。
library;

import 'package:fushi_cli/fushi_cli.dart';

/// 互联模块的操作分发器（见库文档）。[presenter] 是这个模块自己的线上形状。
CtlShelfDispatcher interconnectOpDispatcher({
  required List<CtlRoute> Function() routes,
  required CtlShelfPresenter presenter,
}) => CtlShelfDispatcher(routes: routes, presenter: presenter, peerWire: true);
