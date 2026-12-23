/// 有声书播放条（[AudiobookPlayBar] / [AudiobookMiniPlayer]）自带的传输键。
///
/// 用户在布局编辑器里把其中几颗单独摆进底栏时，那几颗按用户摆的位置画，播放条不再画
/// 自己的那一份（拍板 CfPoi106am-layout）；没单独摆的照旧由播放条画。
enum AudiobookBarKey { previous, playPause, next, follow }
