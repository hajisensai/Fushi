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
// 2026-12-12 由 setup 的 keygen 作业在 fushitrain 下生成（后量子，ML-KEM-768 + X25519）。
const String? kSrsDonationContentRecipient =
    'age1pq1kwms9jsv0keqx8n0u7gjjtxwkearnpgncnz6d8lrw5nz8wyqghmxuqeknjsqvzc'
    'jr9zq0vnrmdsr2r3z2uaez8rzryedaqt2m99j4chvspkw2n075ahv2y5rsnkpdyv9xqp8g'
    'rhvvgl4q2a32adfvedrryml2za54djx33g0usetuf2jrq539frnvk0mf9nelaq2avtx04d'
    'uft0m2qfkufnl0jgc5q7qp0fryq3swg8xj95d75aql3lxhdsyrgy0wgv662eqvf9m4ycmq'
    'fc0gf4r574u0cage926e3uj9d0ex3vxc27djk3q9heprms9vgwl5lq3qs0nfvqujqvu6aj'
    '2yp9j55uz0p8369af6unm0cetf70e5s8nykdgvud0admtytjc07yhwjaye2aqu6wqm6aph'
    'xypwhcr56zz4jy2nf9wj3rjmatpt7zaqxhw22pgxsa6z2zjtcwyd9dz5tcrqankxzwyxyg'
    'ysl4ysx3cwef2agjqn25sltkpmlskw69t5slqhpzc0ddlq2tr7emrn9e3x0gt2nzhy3v7c'
    'm3cws0ud3fgy779gaw9jw96yurgrsyh3506j7u5hqq4tp3vsug8g06uceu8w2f2gsdgdpe'
    '82zs6xqnrxl74xwcy7hrdqzyglpkr734uchjgeslmmv4fl2m8dlm43hs2h49n0pw8exneq'
    'xcg7v22kknr85g0s35xzq6a8ydd6f9u2a3z5he9k0nchv7xu6qnhqjyw7vh5r9e3pphhsa'
    'h6z6nz653twf45qlhg0fledgv87myy2zhl9h34398z0he5sw38d9a0m9pugyvz403h9ffq'
    '5vxg33gsk227cehet5tt9j25ennxlzkud93z5lrpmdqww3tgp5jauyhgyykfx3qjujxyf9'
    'nyxnxsswt2davaz0peueh5x7wdvea8dfqvu96xk85sjzp33v9w0zyy7gxwcuys5munn4ve'
    '3deyqsupf2dnduj8adrx8z02q0ac76hqyqpuv5ruj6spvqj2sxcvtqx23zgcrjxas4qfzu'
    '0su2mj5xt8cq890vv5eqps8sr5rmr9ync9cfunluu62sz3nurrzl99dxpj9enndse9278j'
    'yujh077z566h7dt8la4xz0587qaqz8rcadvaucjt95sqcvvr3vgrscl7wrps5yanwseppq'
    '3v6drc88q26un626njz6hnqfv8jq7s73za083dm9zzdccpam8q8et80lf9zrxpse359gxj'
    'xvjghvgfvhqezlf0v4gawm8fqr8en65pwlpxx5ktv5mu2rq96m3prwgg6mc2asc22japy5'
    '84gjyn5xt3x86wutsw663xaj250uqv5dp8jkr0s4l4d4qlukys5kt3msx5a0vqnqrcgg7m'
    'susnnw60c278z275lxunj26ufpcwdqzk5xcnfg22a0erp24hjy3qws4xnjsvhf5h366zg9'
    'g43cy9sa58uyvf3chgdhlpn9hc695ywauqzpkyt72hzgy9vdgtj3k9l9cz50vvlxu79pdt'
    'w4xmyf4v7exhtagrzq274dd8paampu5qsuxktrxe2ahrq85d7u4x9v5edznrzmrxuxmaf9'
    '0krxwr6m4cc32hzljx8jsdnr08vf72q2zr3g92d2d3jy3wf6sv6wzzwx8qhkxfj05yfeuq'
    'nzpn2u28dxfv669kr96k5gtp2ferxndv5qrpjm5dh95nzz3yty5eeylpcrn7y5gtck9tvn'
    'jwat54qwryvu8awxs9p7rkqvywftxqgdww2qsxphm9qq2yytknqgs0djjtrqqx8gnw2qxk'
    '7w06s3pp9th5c2tg9p32gwhkd4x9zf25fsvrpzy2j78rppprzwestfa2jw3trrmgg8uk4k'
    '4gppdy7rxq3cwelu4v3ae40l4s8juth30s09kav5cs5wcjh90yxr9rfks2qkezv4erjy4';

/// 内容上传用的收件人（null = 不可用）。测试覆盖成测试密钥。
final Provider<String?> srsDonationContentRecipientProvider = Provider<String?>(
  (Ref ref) => kSrsDonationContentRecipient,
);
