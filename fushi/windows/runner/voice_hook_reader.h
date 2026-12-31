#ifndef RUNNER_VOICE_HOOK_READER_H_
#define RUNNER_VOICE_HOOK_READER_H_

#include <windows.h>

#include <cstdint>
#include <functional>
#include <memory>
#include <string>
#include <vector>

// v15 游戏内查词通道要往 Dart 投 hit / input，并接 Dart 的 galLookup* 调用。
// 只取三个最小头（MethodChannel 本身留在 .cpp 里），避免把整套通道模板拉进来。
#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_call.h>
#include <flutter/method_result.h>

// galgame 一键制卡 C 阶段（docs/specs/galgame-mining）—— fushi.exe **读侧** native。
//
// 隔离红线：注入进游戏、装 XAudio2/DirectSound hook 的代码全在独立组件
// 独立仓库 hibiki-hook（injector + hook DLL），会被杀软报毒，**绝不进 fushi.exe**。
// 本 reader 只做一件被杀软视为无害的事：按名 [OpenFileMappingW] 打开那个组件建好的**共享内存**，
// 读环形缓冲里 hook 抓到的干净语音 PCM。它是 A 阶段 [AudioLoopbackCapture] 的引擎-hook 版对偶：
// 同样「开一路 → 需要时取最近 N 毫秒」，只是数据源从本进程 WASAPI 换成跨进程共享内存。
//
// 单读者、无锁：hook DLL 是唯一写者（单写 write_pos/total_written），host 只读，读到的量至多
// 滞后一个音频包，对「抓最近一句语音」无害（契约见 voice_hook_ipc.h）。
namespace fushi {

// 从共享内存 header 读出的语音格式 + 状态。[ok] 仅当映射有效、契约匹配、hook 已填格式时为 true。
struct VoiceHookStatus {
  int ipc_protocol_version = 0;
  int luna_bridge_abi_version = 0;
  int luna_vendored_version = 0;
  int sample_rate = 0;
  int channels = 0;
  int bits_per_sample = 0;
  bool is_float = false;
  bool hooked = false;       // hook DLL 是否已注入并安装钩子（proof-of-life）
  bool calibrating = false;  // 是否处于校准模式（识别 voice callsite 中）
  bool text_hooked = false;  // 文本 hook 是否已装（v2）
  bool audio_hooks_ready = false;  // 首轮音频导出 hook 探测是否已完成
  bool raw_voice_ready = false;  // 游戏资源逐句音频 hook 已就绪（可无 PCM 格式）
  bool ok = false;           // 映射有效且格式已就绪（音频格式已填）
  // v13 文本分道的两个容量事实。必须一路带到 UI/诊断：道用尽的症状（某些线程的台词
  // 就是不来）与 v13 要根治的 256 槽挤压完全同形，没有这两个数，真机上分不出
  // 「分道没生效」和「道不够用」。
  int64_t text_lane_recycles = 0;   // 回收过多少次最久未写的非选定道
  int64_t text_lane_overflows = 0;  // 连可回收的道都没有、只能丢弃的行数
  // v16 injected WASAPI loopback capture policy. These words describe only
  // the capture worker lifecycle; they never pause or mute game playback.
  uint32_t native_loopback_requested = 0;
  uint32_t native_loopback_request_seq = 0;
  uint32_t native_loopback_state = 0;
  uint32_t native_loopback_applied_seq = 0;
  // 两个 XAudio2 诊断字的原样快照。**必须原样带出来**：它们是引擎侧唯一的可分型
  // 事实（第二个字里是 SGRE 家族/锚点、Leaf 身份哈希、结构门断在哪一组）。
  // 只在 host 内部用第一个字算 raw_voice_ready，等于写点有了、读点一个没有——
  // 真机上「为什么这台机器整场降级 Loopback」就只剩猜。
  uint32_t xaudio_diagnostics = 0;
  uint32_t xaudio_diagnostics2 = 0;
};

// [VoiceHookReader::Open] 失败的**结构化原因**。
//
// 这四条出口（pid 非法 / OpenFileMapping 失败 / MapViewOfFile 失败 / 契约不匹配）旧实现
// 一律 `return VoiceHookStatus{}` 全零，上层只拿得到「打不开」一个比特，于是 UI 只能说
// 「捕获通道无法打开，请重启 Fushi」——而这几种原因的处置**完全不同**：
//   - 映射不存在：helper 没建好会话，重启 app 无用，要重开游戏；
//   - 拒绝访问：游戏跑在更高完整性级别（多为管理员权限启动），要以管理员运行 Fushi；
//   - 契约不匹配：helper 与本体版本不一致，重启多少次都不会好，必须更新/重装 helper。
// 原因是在 `return` 那一刻丢掉的，任何下游文案层补丁都救不回来（同 BUG-1142 的教训）。
enum class VoiceHookOpenError {
  kNone = 0,
  kInvalidPid,         // pid 为 0（调用方没有有效目标）
  kMappingNotFound,    // OpenFileMappingW ERROR_FILE_NOT_FOUND：helper 未建会话/pid 不符
  kAccessDenied,       // OpenFileMappingW ERROR_ACCESS_DENIED：目标完整性级别更高
  kMappingOpenFailed,  // OpenFileMappingW 其它 win32 失败
  kMapViewFailed,      // 映射打开了但 MapViewOfFile 失败
  kProtocolMismatch,   // 映射有效但契约五字段不符（helper 与本体版本漂开）
};

// [VoiceHookReader::Open] 的完整结局：状态 + 失败原因 + 一手事实。
//
// [detail] 是**纯事实**的 ASCII 摘要（win32 错误码 / 映射名 / 双方版本对照），不做任何解释，
// 供 Dart 侧原样附进用户可见诊断——「一次就能确诊」靠的是它，不是猜。
struct VoiceHookOpenResult {
  VoiceHookStatus status;
  VoiceHookOpenError error = VoiceHookOpenError::kNone;
  uint32_t win32_error = 0;
  std::string detail;

  bool ok() const { return error == VoiceHookOpenError::kNone; }
};

// [VoiceHookOpenError] → 机器可读 token（Dart 侧据此归类，跨语言契约的唯一名字）。
const char* VoiceHookOpenErrorToken(VoiceHookOpenError error);

// 一条 hook 文本事件（台词行或 Luna 线程发现，v10 文本环）。
struct VoiceHookText {
  uint64_t seq = 0;           // 单调序号
  uint64_t timestamp_ms = 0;  // hook 写入时刻（GetTickCount64）
  std::string utf8;           // UTF-8 文本
  uint64_t thread_id = 0;     // 会话内稳定 Hook 线程 id
  // hook「面」id（不含 ctx）。v13 把选定线程的过滤从采集期挪到消费期，消费方要按 hook 面
  // 放行（同一 hook 面换调用点 ctx 会变、thread_id 随之变，精确匹配会丢整段台词 —— BUG-1159），
  // 判据必须用 native 算好的这个值，不能在 Dart 侧照抄一遍哈希。
  uint64_t face_id = 0;
  uint64_t thread_address = 0;
  uint64_t thread_context = 0;
  uint64_t thread_context2 = 0;
  uint32_t process_id = 0;
  uint32_t source_kind = 0;
  uint32_t event_kind = 0;
  uint32_t event_flags = 0;
  std::string hook_name;
  std::string hook_code;
};

// 一条线程的预览快照（v12 线程预览区）。与 [VoiceHookText] 的关键差别：预览按 thread_id
// 寻址、每线程恒一条，**不受线程选择门控影响**——未被选中的线程也有预览，这正是选择器
// 能像 LunaTranslator 那样展示全部候选的来源。
struct VoiceHookThreadPreview {
  uint64_t thread_id = 0;
  uint64_t seq = 0;             // 该槽最近一次写入的全局序号
  uint64_t timestamp_ms = 0;
  uint64_t line_count = 0;      // 累计行数（含被过滤/门控丢弃的），跨会话记忆恢复的消歧依据
  uint64_t artifact_count = 0;  // 其中判为重复伪影的行数
  uint32_t event_flags = 0;     // bit0 = 最近这行是伪影
  std::string utf8;             // 预览文本
};

// 一条**活跃语音源**（source voice / DS buffer）的元数据快照（[ListAudioTracks] 产出）。游戏常有
// 多条并行流式源（BGM/语音/SE 各一条），本结构供 app UI 列「音轨列表」让用户手动选/排除语音源
// （自动能量选源可能误选 BGM，见 GrabUtterance）。所有量取自 ts_ms 附近环形窗口内该源的 clip。
struct VoiceTrackInfo {
  uint64_t source_ptr = 0;    // 源指针（会话内稳定；跨启动会变——UI 侧宜落创建顺序/格式签名）
  int sample_rate = 0;
  int channels = 0;
  int bits_per_sample = 0;
  bool is_float = false;
  uint64_t avg_bytes = 0;     // **环内**该源每段平均字节数（缓冲规模，代理该源是否持续流式）
  double avg_energy = 0.0;    // 文本时刻窗 [ts-150,ts+450] 平均能量（16-bit 平均绝对幅值；非 16-bit=-1）
  int order_index = 0;        // **环内**按首次出现（clip seq 升序）排的创建顺序，0-based
  int clip_count = 0;         // **环内**该源的总段数——注意不是「当前这句附近」，恒 >= 1
  // 文本时刻窗 [ts-150,ts+450] 内该源的段数。avg_energy 的 -1 有两义（窗内没段 /
  // 非 16-bit 算不了能量），拿它判「此刻这条轨响没响」会把非 16-bit 的可用轨也误判成
  // 静音；本字段与位深无关，是该判断的唯一正确依据（BUG-1165）。
  int clip_count_at_cue = 0;
};

// ══ v15 游戏内查词通道（KiriKiri/KAGEX，仅 Windows）══════════════════════════════
//
// 注入进游戏的代码只做几何传感、位图落地、输入转发；分词/查词/排版/
// 卡片像素全部由 host 的 Fushi popup 离屏合成。本 reader 是 host 侧三条通道的读写端：
//   hit   : hook → host，单槽 latest-wins（[PollLookupHit]）
//   input : hook → host，环（[PollLookupInputs] + [SetLookupInputSink]）
//   frame : host → hook，双缓冲（[WriteLookupFrame] / [WriteLookupDismiss]）

// 一次命中：光标落在字幕的哪个字符上。坐标/尺寸都是 primaryLayer 坐标系。
struct VoiceHookLookupHit {
  uint64_t seq = 0;       // 单调；host 据此判新，也是回投帧的对号
  std::string line_utf8;  // **整行**台词，不截断（制卡要整句）
  uint32_t provider_kind = 0;
  uint32_t provider_id = 0;
  // 单位是 **UTF-16 code unit**，不是 UTF-8 字节、不是 code point（契约钉死在
  // voice_hook_ipc.h 的 LookupHitSlot 上）。两端天然都是 UTF-16——注入侧 TJS 的
  // tjs_char 是 wchar_t，Dart 的 String 下标也是 UTF-16 code unit——所以本 reader
  // **原样透传，绝不换算**：在这里做任何"顺手转成字节下标"都会让日文行整体偏移。
  // line_utf8 用 UTF-8 只是因为它要跨 C ABI，不影响本字段的单位。
  uint32_t char_index = 0;
  uint32_t source_length = 0;  // 命中 source cluster 的 UTF-16 code units
  uint32_t char_count = 0;  // 本行 UTF-16 code unit 数（自洽校验）
  uint64_t text_generation = 0;
  uint64_t geometry_generation = 0;
  uint32_t coordinate_space = 0;
  uint32_t writing_mode = 0;
  int32_t glyph_x = 0;      // 命中字形矩形
  int32_t glyph_y = 0;
  int32_t glyph_w = 0;
  int32_t glyph_h = 0;
  int32_t view_w = 0;   // primaryLayer 尺寸；host 据此定位与钳制卡片
  int32_t view_h = 0;
  // 本次命中这一刻游戏窗口的客户区物理尺寸（0 = 量不到）。
  //
  // 与 view_* 的区别是**域**：coordinate_space==ClientPhysicalPixels 时两者
  // 相等；KiriKiri（PrimaryLayer）放大运行时 view 是引擎画布、远小于客户区。
  // 卡片是屏幕空间的真实窗口、尺寸是屏幕物理像素，所以它的尺寸上界只能按客户区
  // 算。这一对随每条 hit 现量现报，host 侧因此不需要任何会话级缓存，也就没有
  // 「本局第一次查词还不知道」和「玩家中途全屏↔窗口化后读到旧值」这两个坑
  // （BUG-2066）。**不是**跨进程 IPC 字段：注入侧不知道也不该知道窗口尺寸，
  // 这是 runner 在本进程用 GetClientRect 量出来的。
  int32_t client_w = 0;
  int32_t client_h = 0;
  bool submit = false;  // true=点击提交，false=悬停预览
  // 查词耗时链的两个跨进程时刻，单位都是 QPC 微秒（与 Dart Timeline.now 同一时钟）：
  // hook 发布这条 hit 的时刻（IPC v26 槽字段），和 runner 把它投给 Dart 的时刻。
  // 0 = 没量到。只用于诊断，不参与任何判定。
  uint64_t publish_qpc_us = 0;
  uint64_t dispatch_qpc_us = 0;
};

// 一条落在卡片矩形内、要喂回离屏 WebView2 的输入事件。坐标已是**卡片局部**坐标。
struct VoiceHookLookupInput {
  uint64_t seq = 0;
  int32_t x = 0;
  int32_t y = 0;
  uint32_t kind = 0;  // voice_hook_ipc.h 的 kLookupInput*
  int32_t wheel = 0;
  uint32_t keys = 0;
};

// 一帧卡片的**非像素**元数据（像素由 [WriteLookupFrame] 的位图参数带）。
struct VoiceHookLookupPresent {
  uint64_t seq = 0;  // 对应哪次 hit；过期帧由注入侧丢弃
  int32_t anchor_x = 0;  // 卡片左上角，primaryLayer 坐标（避让与钳制由 host 决定）
  int32_t anchor_y = 0;
  uint32_t highlight_start = 0;  // 字幕高亮起始字符下标
  uint32_t highlight_len = 0;    // 高亮字符数（0=不高亮）
};

// v19 游戏内查词准入快照（hook → host）。回答的是「本会话到底能不能游戏内查词，
// 不能的话卡在哪一步」，而不是「投帧成功了吗」——后者是 [VoiceHookLookupError]。
//
// 与 lookup_enabled **正交**：准入由注入侧的 adapter registry 汇总上报，开关关着时
// 照样有值（此时通常停在 kLookupAdmissionIdentityAccepted）。设置页据此决定要不要
// 把「游戏内查词」开关灰掉并说明原因。
struct VoiceHookLookupAdmission {
  // fushi_voice_hook::kLookupAdmission* 单值（**不是位或**）。0 = 还不知道
  // （helper 没起来 / 没上报）——绝不能当成"不支持"，见 voice_hook_ipc.h。
  uint32_t state = 0;
  // 当前游戏主 exe 的小写十六进制 SHA-256；只有 kLookupAdmissionIdentityRejected
  // 时保证有值。空串 = 本次没算出 / 不适用。
  std::string executable_sha256;
};

// 查词通道的**结构化**失败原因。和 [VoiceHookOpenError] 同一条纪律：原因是在
// `return` 那一刻丢掉的，下游文案层补不回来。尤其 kNoRegion——它专指「helper 是
// v14 以前的版本 / 本会话没有查词区」，处置是更新 helper，与"没开开关"完全不同。
enum class VoiceHookLookupError {
  kNone = 0,
  kNotOpen,          // 共享内存没打开（没有 galgame 会话）
  kNoRegion,         // 映射有效但无查词区（旧 injector；HasLookupRegion 为假）
  kNotEnabled,       // lookup_enabled==0：host 自己关着，投帧没有消费者
  kNoCaptureSource,  // 没接像素源（SetLookupCaptureRequest 未接线）
  kCaptureFailed,    // 离屏 WebView2 取帧失败
  kCaptureCancelled, // 新 present/dismiss 已作废这次异步取帧
  kInputFailed,      // composition WebView2 不可用或 SendMouseInput 失败
  kCaptureSuppressBusy,     // 已有一笔截图抑制正在等游戏线程确认
  kCaptureSuppressTimeout,  // 游戏线程未在有界时间内确认卡片已隐藏
  kFrameRejected,    // 帧不过 IsLookupFrameSane（宽/高/pitch/字节数自相矛盾）
  kControlRejected,  // host→hook control seqlock 无法发布或 payload 非法
  kGeometrySnapshotConflicted,  // 本拍没有采到一致的 registry 状态，不是 provider=None
};

// [VoiceHookLookupError] → 机器可读 token（Dart 侧据此归类，跨语言契约的唯一名字）。
const char* VoiceHookLookupErrorToken(VoiceHookLookupError error);

// 投帧结局：失败原因 + 真正落进共享内存的尺寸 + 是否被字节预算钳制过。
// [clamped] 必须一路带到上层：卡片被切掉一截和卡片正常显示在用户眼里差别巨大，
// 静默钳制会把"卡片下半截没了"变成查不出原因的玄学。
struct VoiceHookLookupWriteResult {
  VoiceHookLookupError error = VoiceHookLookupError::kNone;
  bool clamped = false;
  uint32_t width = 0;
  uint32_t height = 0;
  uint32_t pitch = 0;

  bool ok() const { return error == VoiceHookLookupError::kNone; }
};

// 无像素控制帧的发布结局。publish_seq 是 host→hook 的事务身份；MethodChannel 只有等
// lookup_frame_applied_seq 追到这个值，才可把 capture-suppress 回给 Dart 当截图屏障。
struct VoiceHookLookupPublishResult {
  VoiceHookLookupError error = VoiceHookLookupError::kNone;
  uint64_t publish_seq = 0;

  bool ok() const { return error == VoiceHookLookupError::kNone; }
};

// v19 通用裸左击输入盾状态。mask/flag 数值与 voice_hook_ipc.h 的
// kLookupShieldSurface* / kLookupShieldStatus* 完全一致；runner 只透传，不在第二处
// 复制枚举。request_seq==applied_seq 仅表示当前请求已由 hook 侧确认，release 请求还
// 额外受每个输入面的 down/up/tail 锁存门控。
struct VoiceHookLookupShieldStatus {
  VoiceHookLookupError error = VoiceHookLookupError::kNone;
  uint32_t request_seq = 0;
  uint32_t applied_seq = 0;
  uint32_t owner_kind = 0;
  uint64_t target_hwnd = 0;
  uint64_t transaction_id = 0;
  uint32_t active_buttons = 0;
  bool allow_risk = false;
  uint32_t required_mask = 0;
  uint32_t ready_mask = 0;
  uint32_t observed_mask = 0;
  uint32_t fault_mask = 0;
  uint32_t status_flags = 0;

  bool ok() const { return error == VoiceHookLookupError::kNone; }
  bool acknowledged() const {
    return ok() && request_seq != 0 && request_seq == applied_seq;
  }
};

// v25 game-stream target-process sampled input status. This is independent from
// lookup_shield and is used by runner GameStreamInput to fail closed unless the
// injected target process has sampled the exact request generation.
struct VoiceHookGameStreamInputStatus {
  VoiceHookLookupError error = VoiceHookLookupError::kNone;
  uint32_t request_seq = 0;
  uint32_t applied_seq = 0;
  uint64_t target_hwnd = 0;
  uint64_t transaction_id = 0;
  uint64_t deadline_tick_ms = 0;
  uint32_t active_buttons = 0;
  uint32_t status = 0;
  uint32_t observed_buttons = 0;

  bool ok() const { return error == VoiceHookLookupError::kNone; }
  bool acknowledged() const {
    return ok() && request_seq != 0 && request_seq == applied_seq;
  }
};

// Coherent geometry-registry snapshot used by host-side auto arbitration.
// lookup_diag is advisory and is not part of provider identity/lifecycle.
struct VoiceHookLookupGeometryStatus {
  VoiceHookLookupError error = VoiceHookLookupError::kNone;
  uint32_t provider_kind = 0;
  uint32_t provider_id = 0;
  uint32_t provider_status = 0;
  uint32_t lookup_diag = 0;
  uint64_t generation = 0;
  uint64_t text_generation = 0;

  bool ok() const { return error == VoiceHookLookupError::kNone; }
};

// 单例：整个进程一路引擎-hook 读取。所有方法可从 UI 线程调用，绝不抛异常（全 HRESULT/句柄校验）。
class VoiceHookReader {
 public:
  static VoiceHookReader& Instance();

  // 按目标游戏 [pid] 打开 injector 建好的共享内存并校验契约（幂等：已打开同 pid 直接返回状态）。
  // 打开成功但 hook 尚未填格式时 status.ok=false、hooked 可能仍为 false（调用方轮询等 hooked/ok），
  // 此时 [VoiceHookOpenResult::error] 仍是 kNone——**「映射打开了」与「hook 就绪了」是两件事**。
  // 打不开时 error 说明是哪一种打不开，detail 带上 win32 码 / 映射名 / 双方版本对照。
  VoiceHookOpenResult Open(uint32_t pid);

  // 当前已打开共享映射所属的游戏 PID；未打开返回 0。游戏内 composition surface
  // 用它找真实客户区，避免把 primaryLayer 坐标误当成桌面坐标。
  uint32_t CurrentPid();

  // 读当前 header 状态（格式/hooked/calibrating）。未打开返回 ok=false。
  VoiceHookStatus Status();

  // Publish allow/deny to the injected capture worker. The shared IPC helper
  // writes requested first and request_seq last; Dart waits on Status until
  // applied_seq/state acknowledge the corresponding lifecycle boundary.
  // Returns 0 when no compatible mapping is open.
  uint32_t RequestNativeLoopbackPolicy(bool allow);

  // 把「最近 [back_ms] 毫秒」的语音 PCM 拷进 [out]（帧对齐，环形回绕处理）。缓冲不足则返回现有
  // 全部。未打开 / hook 未就绪 / 无数据时 [out] 清空、返回 ok=false。
  VoiceHookStatus GrabRecent(int back_ms, std::vector<uint8_t>& out);

  // 当前文本事件总数（text_write_count）；未打开返回 0。Dart 侧记住 last，取 (last, count]。
  uint64_t TextWriteCount();

  // 取序号在 (from_seq, text_write_count] 区间的文本事件（供 Dart 喂 texthooker/线程目录）。最多
  // 回最近 kTextSlotCount 个（更旧的已被覆盖）。未打开 / 无新事件时 [out] 空。
  void PollText(uint64_t from_seq, std::vector<VoiceHookText>& out);

  // 取全部已认领线程的预览快照（v12）。这是**全量快照**而非增量：预览槽按 thread_id 寻址、
  // 每线程恒一条，没有"漏读就丢"的问题，故不需要游标。返回 thread_preview_write_count 供
  // 调用方判断"有没有变"以跳过整区扫描；未打开 / 契约不匹配时 [out] 空并返回 0。
  uint64_t PollThreadPreviews(std::vector<VoiceHookThreadPreview>& out);

  // 选择 Luna 文本线程：0 = 清除选择（v12 起清除后文本环恒空，不再回到自动选择），
  // 非 0 写入共享 header 让 injector 只发布该线程。映射未打开或契约不匹配返回 false。
  bool SelectTextThread(uint64_t thread_id);

  // **按句取语音**：找时间戳与 [ts_ms] 最近（且差 <= [tolerance_ms]）的语音 clip，把它那段 PCM
  // 从音频环形拷进 [out]（clip 已被环形覆盖则跳过）。找不到则 [out] 空、返回 ok=false。
  // 这是「该句的语音」自动选取——替代手动波形选区。
  //   - [target_source] 非 0：只考虑该源的 clip（用户手动选定的语音轨）。
  //   - [exclude_sources]：这些源的 clip 一律跳过（用户标记的 BGM）。本方法是
  //     [GrabUtterance] 的兜底，兜底若不认排除集，用户排除的 BGM 会从这里绕回制卡
  //     ——两个入口必须遵守同一份选轨/排除契约。
  VoiceHookStatus GrabClipNear(uint64_t ts_ms, uint64_t tolerance_ms,
                               uint64_t target_source,
                               const std::vector<uint64_t>& exclude_sources,
                               std::vector<uint8_t>& out);

  // **按句取「整句」语音**（[GrabClipNear] 的整句版，替代 ~125ms 碎片）：游戏多条 source voice
  // 并行流式，一次 SubmitSourceBuffer 只 ~60-136ms。本方法把同一 [source_ptr] 源在 [下界,
  // ts_ms+kUtteranceMaxForwardMs（30s）；有 end_ts_ms 时收到下一句] 的所有段逐段从环形拼接、去首尾静音，产出整句 PCM 到 [out]。
  //   - [target_source] 非 0：**直接用该源**（用户手动选定的语音轨），跳过能量自动选源。
  //   - [target_source] 为 0：按能量自动选语音源（说话前静音、文本时刻突然有能量者），并排除
  //     [exclude_sources] 里的源（用户标记的 BGM）。自动选源在真机上可能误选 BGM，故提供手动。
  // 找不到语音源 / 段全被环形覆盖 / 无数据则 [out] 空、返回 ok=false（调用方回退 GrabClipNear）。
  // 算法真相源：独立仓库 hibiki-hook 的 `tools/ring_probe.cpp` 的 DumpUtterance（已真机验证）。
  //
  // [end_ts_ms] 非 0 时把窗口右界收到 `min(ts_ms + 6000, end_ts_ms)`（BUG-1475）：
  // 收敛因「下一句到达」而收手时要补最后一次 grab，把已进环但还没被读走的那
  // ≤250ms 拿回来；但**绝不能**因此把下一句的段拼进上一句——那正是 BUG-1109
  // 当初刻意用「下一句到达即封口」防住的东西。上界由调用方传下一句的时间戳。
  VoiceHookStatus GrabUtterance(uint64_t ts_ms, uint64_t target_source,
                                const std::vector<uint64_t>& exclude_sources,
                                std::vector<uint8_t>& out,
                                uint64_t end_ts_ms = 0);

  // 枚举 [ts_ms] 附近环形窗口内的**活跃语音源**及其元数据（格式/平均缓冲/近窗平均能量/创建顺序），
  // 供 app UI 显示「音轨列表」让用户手动选/排除语音源（[GrabUtterance] 的 target/exclude）。
  // 未打开 / 无 clip 时 [out] 空。
  void ListAudioTracks(uint64_t ts_ms, std::vector<VoiceTrackInfo>& out);

  // 解除映射、释放句柄。幂等。不杀 injector 子进程（那由 Dart 侧管理）。
  void Close();

  // ── v15 游戏内查词通道 ─────────────────────────────────────────────────────
  //
  // 取一帧离屏卡片位图（**BGRA8 / 直通非预乘 alpha / 自顶向下 / pitch 恒正**，格式
  // 真相源是 voice_hook_ipc.h 的 v14 查词区注释）。签名与
  // [GlobalLookupWindow::BgraFrameCallback] 逐字一致，接线端只需把 max_* 原样转过去，
  // 不做任何语义转换。
  using LookupCaptureCallback = std::function<void(
      bool ok, bool clamped, const std::vector<uint8_t>& bgra, uint32_t width,
      uint32_t height, uint32_t pitch)>;
  using LookupCaptureRequest = std::function<void(
      uint32_t max_width, uint32_t max_height, LookupCaptureCallback done)>;
  // 已渲染 WebView2 的零拷贝呈现主路。返回 true 表示 composition HWND 已直接贴到
  // 游戏客户区；false 时调用方保留 CapturePreview 位图回退。
  // glyph_* 是命中字形在**游戏画布**坐标系的矩形。卡片在直连路径上保持自身物理像素，
  // 不随画布缩放，所以贴附要以字形为基准在屏幕空间重排；anchor_* 只在字形缺失时回退。
  using LookupDirectPresenter = std::function<bool(
      int32_t anchor_x, int32_t anchor_y, uint32_t card_width,
      uint32_t card_height, uint32_t view_width, uint32_t view_height,
      int32_t glyph_x, int32_t glyph_y, uint32_t glyph_w, uint32_t glyph_h,
      uint32_t* out_client_width, uint32_t* out_client_height,
      int32_t* out_root_client_x, int32_t* out_root_client_y)>;
  // 把一条游戏侧转发来的输入喂给离屏 WebView2（接
  // [GlobalLookupWindow::InjectLookupInput]）。
  using LookupInputSink = std::function<bool(uint32_t kind, int32_t x,
                                              int32_t y, int32_t wheel,
                                              uint32_t keys)>;
  using LookupGeometryStatusSink =
      std::function<void(const VoiceHookLookupGeometryStatus& status)>;

  // 建事件出口（host→Dart）并起轮询泵。**必须在平台线程调用**：泵用的是一个
  // HWND_MESSAGE 消息窗 + WM_TIMER，它的 WndProc 因此跑在平台线程的消息循环上——
  // MethodChannel::InvokeMethod 和 WebView2 的 SendMouseInput 都只能在这个线程上调。
  // 轮询共享内存本身是几百字节的读，放平台线程不会阻塞消息循环（不是"阻塞等待"，
  // 只是每 16ms 一次的定长扫描）。
  //
  // 事件走 **既有的** `app.fushi.reader/gal_hook_text` 通道（Dart 侧
  // GalHookTextOverlayChannel 已在那条通道上分发 onGalLookupHit / onGalLookupInput）。
  // 🔴 本方法只建 InvokeMethod 用的通道对象，**绝不 SetMethodCallHandler**：同名通道
  // 在 messenger 里只有一个 handler 槽位，注册就会顶掉 flutter_window 已有的
  // gal_hook_text 处理器，把浮窗的全部方法（show/hide/updateText/…）一起弄坏。
  // Dart→runner 那半边走 [TryHandleLookupMethodCall] 挂到既有处理器的分发链上。
  //
  // 幂等：重复 attach 只换 messenger。传 nullptr 等价于 [DetachLookupChannel]。
  void AttachLookupChannel(flutter::BinaryMessenger* messenger);
  void DetachLookupChannel();

  // Dart→runner 的 galLookup* 方法（setEnabled / bitmap present / highlight /
  // dismiss / capture-suppress / input）。
  // 由 flutter_window 既有的 gal_hook_text 处理器在自己的分发链**最前面**调一次：
  //   if (fushi::VoiceHookReader::Instance().TryHandleLookupMethodCall(call, result))
  //     return;
  // 返回 true = 本调用已被消费（result 已应答，且已被移走）；false = 不是查词方法，
  // result 原封不动，按原路继续。
  bool TryHandleLookupMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>& result);

  // 接直接 composition 呈现 / 位图回退 / 输入落点。三者都在平台线程上被调用。
  // direct 不可用且 capture 未接线时 galLookupPresent 返回 kNoCaptureSource（而不是
  // 投一张空帧假装成功），输入事件仍会上报 Dart。
  //
  // 输入注入是 **Dart 驱动**的：泵把 input 上报成 onGalLookupInput，Dart 决定要不要
  // 喂（卡片没显示时就不该喂），再经 galLookupInput 落到这个 sink。泵**不**自己直接
  // 喂——两处都喂就是每个事件注入两次，鼠标会被判成双击、滚轮会翻倍。
  void SetLookupDirectPresenter(LookupDirectPresenter presenter);
  void SetLookupCaptureRequest(LookupCaptureRequest request);
  void SetLookupInputSink(LookupInputSink sink);
  void SetLookupGeometryStatusSink(LookupGeometryStatusSink sink);

  // 本会话是否真有查词区（HasLookupRegion）。false = 旧 injector / 旧会话；查词
  // 三个方法一律返回 kNoRegion 而不是崩或静默无效。
  bool HasLookupChannel();

  // 不做任何写入，只回报「现在投帧会不会成功、不成功是哪一种」。
  // 取帧要走一整轮 PNG 编解码，为一个根本投不出去的会话做这件事既浪费，又会把真正
  // 的原因（旧 helper / 开关关着）掩盖成"取帧失败"——所以先探闸再取帧。
  VoiceHookLookupError PeekLookupGate(bool require_enabled);

  // host→hook 开关（header->lookup_enabled）。开启时同时起/停轮询定时器。
  VoiceHookLookupError SetLookupEnabled(bool enabled);

  // v21 几何所有权控制。它与 lookup_enabled 分离：attached_ready 可让
  // attached_calibrated 成为 registry 的 host-owned offer；native_input_allowed
  // 则只在风险准入通过后允许当前 native owner 吞掉游戏点击。injected
  // generic shield 继续运行。payload 先写、request_seq 最后发布。
  //
  // 这是发布 admission 字的唯一入口：允许位随 mode/attached_ready 一起写，
  // 不再有第二个只写允许位的方法（两个入口=两份台账，谁后写谁赢）。
  VoiceHookLookupError SetLookupGeometryAdmission(
      uint32_t mode, bool attached_ready, bool native_input_allowed,
      uint32_t* request_seq, uint32_t* applied_seq);


  // 发布 v19 输入盾事务。|target| 必须属于当前已打开的游戏 PID；begin 固定传
  // active_buttons=kLookupShieldButtonLeft，matching up/cancel 以同一 transaction_id
  // 再发布 active_buttons=0。payload 先写、request_seq 最后写由共享 helper 保证。
  // 返回 0 表示当前没有兼容映射或目标 HWND 不属于会话。
  uint32_t PublishLookupShieldTransaction(uint32_t owner_kind, HWND target,
                                          uint64_t transaction_id,
                                          uint32_t active_buttons,
                                          bool allow_risk);

  // Platform-thread preflight for the attached WH_MOUSE_LL fast path. It binds
  // one already-validated game HWND to the current mapping. The hook callback
  // then uses TryPublishLookupShieldTransaction: try_lock, no HWND queries and
  // one shared-memory CAS only. A busy writer/reader returns 0 immediately.
  bool PrepareLookupShieldTarget(HWND target);

  // BUG-2136：引擎层原点一次性自动求解。
  //
  // 注入侧发布本行在**层空间**的包围盒，这里抓一帧 |game| 客户区、量出同一行的墨迹框，
  // 二维平移求出 origin 并回传给注入侧。origin 是每作常量，因此只在「注入侧已经发过行、
  // 而本会话还没解出过」时跑一次；客户区尺寸变了会重解（缩放变了，实测框也变了）。
  // 解不出来就什么都不发布——注入侧照旧 fail-closed 退回贴合层。
  // 返回 true 表示本次真的发布了一个新原点。
  bool TrySolveAndPublishLookupLayerOrigin(HWND game);
  uint32_t TryPublishLookupShieldTransaction(uint32_t owner_kind, HWND target,
                                             uint64_t transaction_id,
                                             uint32_t active_buttons,
                                             bool allow_risk);

  // BUG-2613 — 覆盖窗口左键事务（owner=Popup）的回调安全发布：WH_MOUSE_LL 专用，
  // try_lock + 单次 CAS、不做 HWND 查询，写者忙即返回 0 让调用方 fail-open。
  // |down|=true 发布 active_buttons=Left，false 发布同一 transaction_id 的 release。
  // |game| 由登记点在窗口线程按会话 pid 解出（见 SetOverlayClickShieldGameResolver）。
  uint32_t TryPublishOverlayClickShieldTransaction(HWND game,
                                                   uint64_t transaction_id,
                                                   bool down);
  // BUG-7004 — 非覆盖窗口的新一次左键 down 到来时，撤销上一笔已结束 Popup 事务
  // 的 transaction_id（写 transaction_id=0、active_buttons=0），避免游戏还没来得
  // 及采样时把随后的真实游戏点击误判成上一次覆盖窗口快击的余波。仅在槽位仍持有
  // 该笔已结束的 Popup 事务时写入；回调安全（映射寿命共享锁 + 单次 CAS）。
  uint32_t TryClearCompletedOverlayClickShieldTransaction(
      HWND game, uint64_t completed_transaction_id);
  // BUG-2613 — 覆盖窗口事务的 release 发布失败后问：这笔事务是否已成孤儿——
  // gate 已关（会话结束）或请求槽已被别的 owner / 事务接管。true = 调用方放弃
  // 事务（fail-open）；false = 只是写者忙（或 try_lock 没拿到），保留待重试。
  // 同样是回调安全：try_lock + 一次快照读，不做 HWND 查询。
  bool OverlayClickShieldTransactionOrphaned(HWND game,
                                             uint64_t transaction_id);

  // 同一拍读取 coherent request + hook 状态，供 attached 工作台显示
  // verified/partial/known-uncovered/faulted 与琥珀色 risk 标记。
  VoiceHookLookupShieldStatus LookupShieldStatus();
  VoiceHookLookupGeometryStatus LookupGeometryStatus();
  // Publish a bounded remote held-button mask for target-process sampled input.
  // |target| must belong to the currently opened mapping PID. The injected side
  // may apply it only while the same HWND is foreground and alive. Returns 0
  // when no compatible mapping is open or the HWND is not session-bound.
  uint32_t PublishGameStreamInput(HWND target, uint64_t transaction_id,
                                  uint32_t active_buttons,
                                  uint64_t deadline_tick_ms);
  VoiceHookGameStreamInputStatus GameStreamInputStatus();
  // 本会话是否有一段协议匹配的共享内存（查词区可以没有）。准入上报只需要这个，
  // 不需要查词区——「本引擎没做查词传感器」正是必须能报出来的那一类会话。
  bool HasSession();

  // 有**新**准入快照（lookup_admission_seq 相对上次消费变过；新段开出来后的第一拍
  // 也算）时填 [out] 并返回 true。seq==0 如实报成 kLookupAdmissionUnknown，绝不
  // 伪造成"不支持"。
  bool PollLookupAdmission(VoiceHookLookupAdmission* out);

  // 有**新** hit（lookup_hit_count 变过且 seq 前进）时填 [out] 并返回 true。
  // 读法：先读 seq → 读 payload → 复查 seq 未变，变了就重读（单写单读
  // latest-wins 的标准纪律，与 clip / 线程预览槽同一套）。
  bool PollLookupHit(VoiceHookLookupHit* out);

  // 取输入环里游标之后的全部事件（被环覆盖的那段直接跳过，不假装补齐）。
  void PollLookupInputs(std::vector<VoiceHookLookupInput>& out);

  // 把一张已取好的位图（BGRA8 / 直通 alpha / 自顶向下 / pitch 恒正）投进共享内存。
  //
  // 槽下标是契约的一部分：元数据槽与像素块**同用** `seq % lookup_frame_count`。
  // 不许用自己的轮转计数器放元数据、再用 seq%N 放像素——注入侧按同一个下标读，对不上
  // 就全量拒帧，而症状（卡片永远不出现）和「host 压根没投帧」完全同形，真机上分不开。
  //
  // 写序：ready=0 → 像素 → 元数据 → seq → ready=1 → lookup_frame_count_written++。
  // 字节超预算时**按行裁掉尾部**并置 result.clamped，而不是投一张越界帧出去。
  VoiceHookLookupWriteResult WriteLookupFrame(
      const VoiceHookLookupPresent& meta, const uint8_t* bgra, uint32_t width,
      uint32_t height, uint32_t pitch);

  // 投一帧 width=height=0 的**空帧**让注入侧收卡。空帧是 IsLookupFrameSane 之外的
  // 显式哨兵（那个函数按定义拒绝 0 宽高），故这里不过它那道闸。
  // ⚠️ 注入侧当前尚无这条分支，空帧会被两道过滤挡下——细节与 file:line 见 .cpp 实现处。
  VoiceHookLookupError WriteLookupDismiss(uint64_t seq);

  // 卡片已由 host 的直连窗口呈现：让注入侧收掉残留的位图卡，并画上 [meta] 里被查整词的
  // 高亮区间（kLookupFrameDirectSurface）。与 dismiss 身份分离——这笔查词仍开着。
  VoiceHookLookupError WriteLookupDirectSurface(
      const VoiceHookLookupPresent& meta);

  // 制卡截图专用的临时隐藏帧。它与 dismiss 身份分离：不会推进游戏侧 Esc fence，下一张
  // full frame 即恢复。这里只负责发布并返回 publish_seq；异步等待 hook 的下一帧确认由
  // MethodChannel 泵完成，调用方不可把本函数返回当成“游戏画面已经干净”。
  VoiceHookLookupPublishResult WriteLookupCaptureSuppress(uint64_t seq);

  // 读 hook 在游戏线程完成 hide/update、并跨过下一次 continuous callback 后回写的确认序。
  VoiceHookLookupError ReadLookupFrameAppliedSeq(uint64_t* out);

 private:
  VoiceHookReader() = default;
  ~VoiceHookReader();
  VoiceHookReader(const VoiceHookReader&) = delete;
  VoiceHookReader& operator=(const VoiceHookReader&) = delete;
};

}  // namespace fushi

#endif  // RUNNER_VOICE_HOOK_READER_H_
