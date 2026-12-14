// 模板（入库，只放空默认值）。真值文件是同目录的 `acoustid_secret.dart`：被 .gitignore
// 忽略、从不入库。缺它时 fushi/tool/gen_i18n.dart（fushi/tool/baked_secrets.dart）
// 从本模板生成——bootstrap、heavy.dart、git 钩子、CI 都会跑，fresh clone 照常可编译。
// 本机要用真值：直接改那份生成文件，不需要任何 git 命令；CI 由
// .github/actions/provide-baked-secrets 写入同一路径。
// 本模板里的字符串必须保持为空：tool/git_hooks/secret_guard.sh 拒绝非空值入库。
//
// AcoustID 应用 API key（应用身份，不是用户个人凭据）。设置里用户自填的 key 优先
// （resolveMusicAcoustidApiKey）；两者都空时音乐指纹识别不可用。
const String kBuiltinAcoustidApiKey = '';
