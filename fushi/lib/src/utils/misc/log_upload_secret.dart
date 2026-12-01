// 真值文件（本地，.gitignore 忽略，绝不提交）。
// 模板见 log_upload_secret.example.dart。
// 端点含随机密钥路径前缀（ROUTE_PREFIX），裸域名访问一律 404。
const String kLogUploadEndpoint =
    'https://logs.wrds.xyz/ec70ba12423faf232c57/api/logs';
const String kLogUploadToken =
    '2215dac4afb806a1858b9149038270c7786f2eb31d90498d5fde3f068ec46e8e';
