/// 宿主自己发出的网页 / 图片请求冒充的桌面 Chrome UA。
///
/// 按 `dart:io` 默认 UA（`Dart/x (dart:io)`）出去会被查 UA 的站点与图床拒掉。
const String kDesktopChromeUserAgent =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36';
