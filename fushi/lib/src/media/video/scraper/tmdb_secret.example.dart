// 模板（入库，只放空默认值）。真值文件是同目录的 `tmdb_secret.dart`：被 .gitignore
// 忽略、从不入库。缺它时 fushi/tool/gen_i18n.dart（fushi/tool/baked_secrets.dart）
// 从本模板生成——bootstrap、heavy.dart、git 钩子、CI 都会跑，fresh clone 照常可编译。
// 本机要用真值：直接改那份生成文件，不需要任何 git 命令；CI 由
// .github/actions/provide-baked-secrets 写入同一路径。
// 本模板里的字符串必须保持为空：tool/git_hooks/secret_guard.sh 拒绝非空值入库。
//
// 内置 TMDB API key（v3 auth），让封面 / 元数据刮削开箱即用。取值规则在
// tmdb_default_key.dart 的 resolveTmdbApiKey（用户自填优先）。
// 真值来源：https://www.themoviedb.org/settings/api → Developer Plan（免费，非商业）
//   - 应用名称：Fushi；使用类型按实际分发面选 Desktop / Mobile Application
//   - 拿「API 密钥」那一串 32 位十六进制（v3 auth），不是 v4 读访问令牌
// ⚠️ 使用本 key 附带 TMDB Terms of Use 的署名义务（见「关于」页署名区）。
//
// 留空时 TMDB 源自动降级为「未配置」，其余数据源照常工作。
const String kBuiltinTmdbApiKey = '';
