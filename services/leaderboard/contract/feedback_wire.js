// app 与反馈 Worker 共享的反馈线协议常量：**唯一来源**。
//
// Worker 直接 import 本文件（src/feedback.js 把它展开进 FEEDBACK_LIMITS，再加服务端独有的限额）；
// app 侧的 `packages/fushi_engine/lib/feedback/feedback_wire.g.dart` 由
// `node services/leaderboard/scripts/gen_dart_wire.mjs` 从本文件生成（生成结果入库），
// test/wire_contract.test.js 断言入库的生成文件与本文件一致——改了这里不重新生成，Worker 测试就红。
//
// 只收客户端也必须知道的值（本机先拦住服务端必然 400 / 413 / 415 的形状）。服务端独有的限额
// （每 IP 提交频率、AI 总结字数、附件保留期、CI 批量上限……）留在 feedback.js，不进这里：
// 进了就会生成到 app 里，以后改它们被迫跟着发 app 版本。
//
// 本文件不 import 任何东西：Worker（wrangler/esbuild）、vitest、裸 node 脚本都直接加载它。

const HOUR = 60 * 60 * 1000;

/**
 * 共享常量。键名就是两端的名字：Dart 侧同名；以 `Ms` 结尾的毫秒数在 Dart 侧生成为去掉 `Ms` 的
 * `Duration`；数组生成为 `Set<String>`。
 */
export const FEEDBACK_WIRE = Object.freeze({
  titleMax: 120,
  bodyMax: 8000,
  contactMax: 200,
  replyMax: 4000,
  devNoteMax: 8000,
  screenshots: 3,
  screenshotMaxBytes: 1536 * 1024,
  screenshotMaxSide: 8192,
  screenshotMaxPixels: 40_000_000,
  logMaxBytes: 2 * 1024 * 1024,
  statusBatch: 50,
  attachWindowMs: 7 * 24 * HOUR,
  videoMaxBytes: 100 * 1000 * 1000,
  videoSlot: 'v0',
  files: 3,
  fileMaxBytes: 100 * 1000 * 1000,
  fileBytesPerIpDay: 100 * 1024 * 1024,
  minePageMax: 50,
  dailyQuotaError: 'upload_quota_daily',
  fileExtensions: Object.freeze([
    'txt', 'md', 'markdown', 'rst', 'org', 'log', 'srt', 'ass', 'ssa', 'vtt', 'lrc', 'json', 'csv', 'tsv',
    'mokuro', 'dsl', 'm3u', 'm3u8',
    'epub', 'mobi', 'azw', 'azw3', 'pdf', 'cbz', 'zip', 'cbr', 'rar', 'cb7', '7z', 'mdx', 'mdd',
    'mp3', 'mp2', 'mpa', 'aac', 'm4a', 'm4b', 'alac', 'flac', 'ogg', 'oga', 'opus', 'wav', 'w64', 'aiff', 'aif', 'aifc',
    'ape', 'wv', 'tak', 'tta', 'mpc', 'dsf', 'dff', 'ac3', 'eac3', 'ec3', 'mka', 'caf', 'wma',
    'mp4', 'm4v', 'mov', 'mkv', 'webm', 'avi', 'ts', 'm2ts', 'mts', 'flv', 'wmv', 'mpg', 'mpeg', 'vob', 'ogv', 'rmvb', 'rm',
  ]),
});

/**
 * 附件槽位名：由上面的个数**只派生这一次**。上传校验（feedback.js / feedback_files.js）、各处读附件的
 * 路由（反馈人 / 开发者签名接口 / 反馈 JSON API / 网页处理台）与 app 侧生成的 Dart（logSlot /
 * screenshotSlot / fileSlot / isFileSlot）都从这里拼，不再各写 `s[0-2]` / `f[0-2]`——契约改了个数，
 * 收与取两侧一起变（BUG-5493 那类「上传收下、读取 404」写不出来）。槽位名只含小写字母与数字，
 * 可直接拼进正则（test/wire_contract.test.js 断言）。
 */
export const FEEDBACK_SLOTS = Object.freeze({
  log: 'log',
  screenshots: Object.freeze(Array.from({ length: FEEDBACK_WIRE.screenshots }, (_, i) => `s${i}`)),
  video: FEEDBACK_WIRE.videoSlot,
  files: Object.freeze(Array.from({ length: FEEDBACK_WIRE.files }, (_, i) => `f${i}`)),
});

/** 全部附件槽位（日志、截图、视频、样本文件）。 */
export const FEEDBACK_ATTACHMENT_SLOTS = Object.freeze([
  FEEDBACK_SLOTS.log,
  ...FEEDBACK_SLOTS.screenshots,
  FEEDBACK_SLOTS.video,
  ...FEEDBACK_SLOTS.files,
]);

/**
 * 槽位集合的正则源串：一个捕获组 `(a|b|…)`，拼进路由正则用。
 * @param {readonly string[]} slots
 * @returns {string}
 */
export function slotGroupSource(slots) {
  return `(${slots.join('|')})`;
}

/**
 * 整串只匹配 slots 之一的正则。
 * @param {readonly string[]} slots
 * @returns {RegExp}
 */
export function slotRegExp(slots) {
  return new RegExp(`^${slotGroupSource(slots)}$`);
}

/** 每个共享常量的说明（生成进 Dart 的文档注释；测试断言每个键都有一条）。 */
export const FEEDBACK_WIRE_DOCS = Object.freeze({
  titleMax: '标题最长字数。',
  bodyMax: '正文最长字数。',
  contactMax: '联系方式最长字数。',
  replyMax: '一条追加说明 / 回复的最长字数。',
  devNoteMax: '开发者批改的最长字数。',
  screenshots: '每条反馈最多几张截图（槽位名见 screenshotSlot）。',
  screenshotMaxBytes: '单张截图字节上限。',
  screenshotMaxSide: '截图单边像素上限；超了服务端回 415 `bad_image_dimensions`，永远传不上去。',
  screenshotMaxPixels: '截图总像素上限。',
  logMaxBytes: '日志附件（gzip 后）字节上限。',
  statusBatch: '`POST /v1/feedback/status` 一批最多几条。',
  attachWindowMs:
    '提交后还能补传附件的时长。提交时网络中断留在本机待传区的附件由 app 自动补传，窗口要盖住「几天没开 app」；'
    + '超了服务端回 403 `attach_window_closed`，本机字节随之丢弃（#9XCCWWj6qw：24 小时时截图因此永久丢失）。',
  videoMaxBytes:
    '视频附件（槽位 videoSlot，每条反馈最多一个）上限：100 MB（十进制 1e8 字节）。取十进制是因为请求体进 '
    + 'Worker 前先过 Cloudflare 边缘的请求体上限（Free / Pro 100 MB，没写进制），1e8 在两种口径下都过得去。'
    + '客户端原件不超过它就原样上传，超了才压缩。',
  videoSlot: '视频附件的槽位名。',
  files: '样本文件附件（字幕 / 书 / 音视频原件 / 词典 / Markdown……，槽位名见 fileSlot）个数上限。',
  fileMaxBytes: '单个样本文件上限：100 MB（十进制，与视频同口径）。',
  fileBytesPerIpDay:
    '每个上传 IP 每天（UTC 日窗口）样本文件总字节上限：100 MiB（录屏另有一份额度，两者互不挤占，'
    + '拍板台 left3660）。撰写页选的文件合计超过它时先提醒。',
  minePageMax: '「我的反馈」账户列表（`GET /v1/feedback/mine`）每页条数上限。',
  dailyQuotaError: '大附件（视频 / 样本文件）撞上每 IP 每天字节额度时服务端回的错误码（HTTP 429）。',
  fileExtensions:
    '样本文件扩展名白名单（小写、不带点）；服务端另按扩展名核对文件头魔数（feedback_files.js FILE_EXTENSIONS）。',
});
