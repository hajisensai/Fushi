/// 有声书「图片暂停」（播放时遇到插图自动暂停 N 秒）的取值规则。
///
/// 这是一个**全局**设置（拍板台 SKqOPc00k6，所有者 2026-12-09 选 a：所有书共用、
/// 不再有逐书覆盖），真相源是偏好键 `audiobook_pause_on_image_sec`
/// （`kAudiobookImagePauseSecPref`）。此前按书存在
/// `audiobook_playback_settings.image_pause_sec` 列里，该列已冻结：不再读写，只由
/// `PreferencesRepository.settleAudiobookImagePauseGlobal` 在全局键还没写过时取一次
/// 最近改过的那本书的值来接续。
library;

/// 出厂默认：0 = 关（所有者 2026-10-31 拍板「默认关」）。
const int kAudiobookImagePauseSecDefault = 0;

/// 停留秒数上限（BUG-3891：步进器可自定义秒数，原先只有 0/5/10/15 四档）。
const int kAudiobookImagePauseSecMax = 60;

/// 从「关」打开时的初始秒数（所有者 2026-10-31：默认关，打开默认 5 秒）。
const int kAudiobookImagePauseOnSec = 5;

/// 把任意存值规整进 `0..`[kAudiobookImagePauseSecMax]。
int normalizeAudiobookImagePauseSec(int sec) =>
    sec.clamp(0, kAudiobookImagePauseSecMax);

/// 步进器从 [current] 调到 [next] 时实际落下的值：关着时往上调一档直接到
/// [kAudiobookImagePauseOnSec]，开着时照常 ±1 秒，减到 0 即关。
int audiobookImagePauseStepped(int current, int next) =>
    normalizeAudiobookImagePauseSec(
      current == 0 && next > 0 ? kAudiobookImagePauseOnSec : next,
    );
