/// 捐赠内容（卡片的词 + 查词事件）的加密收件人：训练账户 `fushitrain` 生成的原生后量子 age 公钥
/// （ML-KEM-768 + X25519 混合，`age1pq1…`，age >= 1.3 `age-keygen` 的默认密钥；`D:\fushi-train\public\recipient.txt`；
/// 私钥只在该账户的 DPAPI 下，设计 docs/specs/2026-12-11-srs-rwkv-content-lookup.md「C」「D」）。
///
/// 公钥是 app 内常量，不从服务端取：服务端拿不到私钥，也就不该能换掉收件人（换了就能让客户端把内容加密给别人）。
///
/// **null = 训练账户的后量子密钥还没生成**：这时内容上传整体不可用——捐赠页的「词与查词数据」一行显示「暂不可用」、
/// 不出「已捐赠者的新增提示」，捐赠只传 `.revlog` 与附加文件。没有占位密钥：加密给一把没人持有私钥的钥匙等于把数据
/// 扔掉，还会让用户以为已经捐了。生成后把 recipient.txt 的那一行原样写进来。
///
/// 只能是 `age1pq1…`：Rust 内核（donation_seal.rs）只认后量子收件人，经典 X25519（`age1…`）一律拒收；守卫测试
/// `srs_donation_content_recipient_test.dart` 对非后量子的常量直接红。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

/// 训练账户的后量子 age 公钥（`age1pq1…`）。
///
/// 待填：2026-12-11 所有者拍板改用后量子收件人，此前提交的 X25519 公钥作废（那时还没有任何内容上传）；新的
/// 后量子公钥由 `setup_train_account.ps1` 在 `fushitrain` 下生成后提交，在那之前保持 null（内容上传不可用）。
const String? kSrsDonationContentRecipient = null;

/// 内容上传用的收件人（null = 不可用）。测试覆盖成测试密钥。
final Provider<String?> srsDonationContentRecipientProvider = Provider<String?>(
  (Ref ref) => kSrsDonationContentRecipient,
);
