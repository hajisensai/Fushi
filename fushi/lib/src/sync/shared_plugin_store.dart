import 'dart:typed_data';

/// 一个已安装插件包在本机的样子。
final class SharedPluginPackage {
  const SharedPluginPackage({
    required this.id,
    required this.label,
    required this.digest,
    required this.signer,
    this.bundled = false,
  }) : available = true;

  /// 目录在、但此刻校验不过（文件正被更新 / 被杀软锁住 / 被改过）：列不出摘要与签名者。
  /// 来源共享对它一律不动——host 侧发 unavailable 条目、client 侧不更新也不删，
  /// 「列不出」不等于「卸载了」。
  const SharedPluginPackage.unavailable({required this.id, required this.label})
    : digest = '',
      signer = null,
      bundled = false,
      available = false;

  final String id;
  final String label;

  /// 包摘要（`files.json` 的 sha256）。
  final String digest;

  /// 签名公钥；未签名 null。
  final String? signer;

  /// 随 app 自带的包（内置 / 预装）：每台设备各有一份，不共享、也不被共享覆盖或卸载。
  final bool bundled;

  final bool available;
}

/// 一类插件在本机的读写面（音乐 / 追踪各一个实现）。
abstract interface class SharedPluginStore {
  /// wire 上的种类名（冻结）。
  String get kind;

  /// 已安装的插件（含 [SharedPluginPackage.bundled] 的；校验不过的以
  /// [SharedPluginPackage.unavailable] 列出，不能漏掉——漏掉会被对端当成卸载）。
  Future<List<SharedPluginPackage>> installed();

  Future<Uint8List?> exportPackage(String id);

  /// 校验待装包（不写盘）；坏包抛。
  Future<SharedPluginPackage> inspect(Uint8List zip);

  Future<void> install(Uint8List zip, String digest);

  Future<void> uninstall(String id);
}
