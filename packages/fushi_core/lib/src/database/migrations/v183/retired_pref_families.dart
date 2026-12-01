/// 第 3 批搬出偏好表的键族（F5 第二步，设计 §3.5、§10.1 第 3 条）。
///
/// 每个搬键族的 PR（H1 / I1 / I2 / E3 / F5b）在**这里**加一条
/// `PrefKeyFamily.retired(prefix: …, movedTo: '<表>')`，并删掉该族在 app 登记表里原来的
/// 声明（同模式重复登记会让 `PrefKeyRegistry` 构造期就抛）。app 与服务端的登记表都展开
/// 本列表，于是：
/// - F5 写入口、设置同步、Profile 快照导入、备份合并按 `isRetired` 拒写 / 丢弃；
/// - v183 的 `z99/verify` 断言它们在 `preferences` 与 `profile_settings` 里零行。
library;

import '../../../prefs/pref_key.dart';

/// 已退役的偏好键族（见库文档）。P0 落地时为空，各项 PR 追加。
final List<PrefKeyFamily<Object?>> kV183RetiredPrefKeyFamilies =
    List<PrefKeyFamily<Object?>>.unmodifiable(<PrefKeyFamily<Object?>>[]);
