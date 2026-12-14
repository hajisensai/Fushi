// 模板（入库，只放空默认值）。真值文件是同目录的 `google_oauth_secret.dart`：被 .gitignore
// 忽略、从不入库。缺它时 fushi/tool/gen_i18n.dart（fushi/tool/baked_secrets.dart）
// 从本模板生成——bootstrap、heavy.dart、git 钩子、CI 都会跑，fresh clone 照常可编译。
// 本机要用真值：直接改那份生成文件，不需要任何 git 命令；CI 由
// .github/actions/provide-baked-secrets 写入同一路径。
// 本模板里的字符串必须保持为空：tool/git_hooks/secret_guard.sh 拒绝非空值入库。
//
// 真值来源：Google Cloud Console → 凭据 → 「Hibiki Desktop」（桌面应用类型）
// 的 client secret。Google 把桌面 client secret 视为非机密，它会编译进 app；
// 不入库只为消除扫描告警 + 让轮换后的值不再被公开。留空时桌面端 Google Drive
// 登录在授权前就报「未配置」（GoogleDriveAuth.desktopCredentialsConfigured）。
const String kGoogleOAuthClientSecret = '';
