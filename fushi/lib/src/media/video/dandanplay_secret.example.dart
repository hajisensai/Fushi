// 模板（入库，只放空默认值）。真值文件是同目录的 `dandanplay_secret.dart`：被 .gitignore
// 忽略、从不入库。缺它时 fushi/tool/gen_i18n.dart（fushi/tool/baked_secrets.dart）
// 从本模板生成——bootstrap、heavy.dart、git 钩子、CI 都会跑，fresh clone 照常可编译。
// 本机要用真值：直接改那份生成文件，不需要任何 git 命令；CI 由
// .github/actions/provide-baked-secrets 写入同一路径。
// 本模板里的字符串必须保持为空：tool/git_hooks/secret_guard.sh 拒绝非空值入库。
//
// 真值来源：dandanplay 开放平台开发者中心 https://dev.dandanplay.com
//   创建应用（草稿需提交上线审核后凭据才对官方 API 生效）→ 拿 AppId 和「应用密钥」。
//   kDandanplayAppId     = 应用的 AppId
//   kDandanplayAppSecret = 应用密钥（密钥 1 或密钥 2 任一即可，仅用于本地签名）
//
// 两者留空时在线弹幕请求不签名（旧公共端点，官方可能拒绝 403）。
const String kDandanplayAppId = '';
const String kDandanplayAppSecret = '';
