// fushi_torrent C ABI bridge implementation（阶段1b：真实下载管线）。
//
// 设计原则：
// - C 层不存**种子**状态：种子按 infohash 每次现查（get_torrents() 线性扫，
//   任务数为个位数，够用且消灭状态同步）。句柄是 ht_session_ctx*，它只拥有
//   lt::session 与**已收割待取的 alert 队列**（见 drain_alerts 的注释：
//   pop_alerts 是破坏性的，队列是它唯一正确的去处，不是可选的缓存）。
// - 出参一律 malloc 的 UTF-8 JSON（手写生成 + 转义，零第三方依赖，
//   不引 GPL/非 BSD 传染）；入参路径一律 UTF-8（libtorrent 原生约定）。
// - 所有入口 try/catch 到边界：C ABI 绝不向 Dart 泄异常。

#include "fushi_torrent.h"

#include <libtorrent/add_torrent_params.hpp>
#include <libtorrent/address.hpp>
#include <libtorrent/alert_types.hpp>
#include <libtorrent/announce_entry.hpp>
#include <libtorrent/bencode.hpp>
#include <libtorrent/create_torrent.hpp>
#include <libtorrent/download_priority.hpp>
#include <libtorrent/error_code.hpp>
#include <libtorrent/extensions.hpp>
#include <libtorrent/ip_filter.hpp>
#include <libtorrent/magnet_uri.hpp>
#include <libtorrent/peer_connection_handle.hpp>
#include <libtorrent/peer_request.hpp>
#include <libtorrent/peer_class.hpp>
#include <libtorrent/read_resume_data.hpp>
#include <libtorrent/portmap.hpp>
#include <libtorrent/session.hpp>
#include <libtorrent/session_params.hpp>
#include <libtorrent/session_stats.hpp>
#include <libtorrent/settings_pack.hpp>
#include <libtorrent/socket.hpp>
#include <libtorrent/torrent_flags.hpp>
#include <libtorrent/torrent_info.hpp>
#include <libtorrent/torrent_status.hpp>
#include <libtorrent/version.hpp>
#include <libtorrent/write_resume_data.hpp>

#include <algorithm>
#include <atomic>
#include <cctype>
#include <chrono>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <cwchar>
#include <filesystem>
#include <fstream>
#include <map>
#include <memory>
#include <set>
#include <mutex>
#include <sstream>
#include <string>
#include <utility>
#include <vector>

#ifdef _WIN32
#include <windows.h>
#endif

namespace {

// ── JSON 输出helpers ────────────────────────────────────────────────

// 把 [s] 以 JSON 字符串字面量（不含引号）追加到 [out]，转义控制字符。
// libtorrent/WinSock 的本地化错误文本不保证是 UTF-8；C ABI 契约要求所有
// 出参都是 UTF-8 JSON，因此无效序列必须在这个统一出口替换，而不能让 Dart
// 因整包 jsonDecode 失败而丢掉 Tracker 列表。
bool is_valid_utf8(const std::string& s) {
  for (std::size_t i = 0; i < s.size();) {
    const unsigned char c = static_cast<unsigned char>(s[i]);
    if (c < 0x80) {
      ++i;
      continue;
    }
    std::size_t width = 0;
    if (c >= 0xc2 && c <= 0xdf) width = 2;
    else if (c >= 0xe0 && c <= 0xef) width = 3;
    else if (c >= 0xf0 && c <= 0xf4) width = 4;
    if (width == 0 || i + width > s.size()) return false;
    for (std::size_t j = 1; j < width; ++j) {
      if ((static_cast<unsigned char>(s[i + j]) & 0xc0) != 0x80) return false;
    }
    const unsigned char second = static_cast<unsigned char>(s[i + 1]);
    if ((c == 0xe0 && second < 0xa0) ||
        (c == 0xed && second >= 0xa0) ||
        (c == 0xf0 && second < 0x90) ||
        (c == 0xf4 && second >= 0x90)) {
      return false;
    }
    i += width;
  }
  return true;
}

#ifdef _WIN32
UINT windows_locale_ansi_code_page() {
  wchar_t code_page[16] = {};
  if (GetLocaleInfoEx(nullptr, LOCALE_IDEFAULTANSICODEPAGE, code_page,
                      16) <= 1) {
    return CP_ACP;
  }
  const long parsed = std::wcstol(code_page, nullptr, 10);
  return parsed > 0 ? static_cast<UINT>(parsed) : CP_ACP;
}

std::string windows_ansi_to_utf8(const std::string& s) {
  if (s.empty()) return {};
  const UINT code_page = windows_locale_ansi_code_page();
  const int wide_size = MultiByteToWideChar(
      code_page, 0, s.data(), static_cast<int>(s.size()), nullptr, 0);
  if (wide_size <= 0) return {};
  std::wstring wide(static_cast<std::size_t>(wide_size), L'\0');
  if (MultiByteToWideChar(code_page, 0, s.data(), static_cast<int>(s.size()),
                          wide.data(), wide_size) <= 0) {
    return {};
  }
  const int utf8_size = WideCharToMultiByte(
      CP_UTF8, 0, wide.data(), wide_size, nullptr, 0, nullptr, nullptr);
  if (utf8_size <= 0) return {};
  std::string utf8(static_cast<std::size_t>(utf8_size), '\0');
  if (WideCharToMultiByte(CP_UTF8, 0, wide.data(), wide_size, utf8.data(),
                          utf8_size, nullptr, nullptr) <= 0) {
    return {};
  }
  return utf8;
}
#endif

void append_json_escaped(std::string& out, const std::string& s) {
  const std::string* input = &s;
#ifdef _WIN32
  std::string normalized;
  if (!is_valid_utf8(s)) {
    normalized = windows_ansi_to_utf8(s);
    if (!normalized.empty()) input = &normalized;
  }
#endif
  const auto replacement = [&out]() { out += "\\ufffd"; };
  for (std::size_t i = 0; i < input->size();) {
    const unsigned char c = static_cast<unsigned char>((*input)[i]);
    if (c >= 0x80) {
      std::size_t width = 0;
      if (c >= 0xc2 && c <= 0xdf) {
        width = 2;
      } else if (c >= 0xe0 && c <= 0xef) {
        width = 3;
      } else if (c >= 0xf0 && c <= 0xf4) {
        width = 4;
      }
      if (width == 0 || i + width > input->size()) {
        replacement();
        ++i;
        continue;
      }
      bool valid = true;
      for (std::size_t j = 1; j < width; ++j) {
        const unsigned char continuation =
            static_cast<unsigned char>((*input)[i + j]);
        if ((continuation & 0xc0) != 0x80) {
          valid = false;
          break;
        }
      }
      const unsigned char second = static_cast<unsigned char>((*input)[i + 1]);
      if ((c == 0xe0 && second < 0xa0) ||
          (c == 0xed && second >= 0xa0) ||
          (c == 0xf0 && second < 0x90) ||
          (c == 0xf4 && second >= 0x90)) {
        valid = false;
      }
      if (!valid) {
        replacement();
        ++i;
        continue;
      }
      out.append(*input, i, width);
      i += width;
      continue;
    }
    const char ascii = static_cast<char>(c);
    ++i;
    switch (ascii) {
      case '"': out += "\\\""; break;
      case '\\': out += "\\\\"; break;
      case '\b': out += "\\b"; break;
      case '\f': out += "\\f"; break;
      case '\n': out += "\\n"; break;
      case '\r': out += "\\r"; break;
      case '\t': out += "\\t"; break;
      default:
        if (static_cast<unsigned char>(c) < 0x20) {
          char buf[8];
          std::snprintf(buf, sizeof(buf), "\\u%04x", c);
          out += buf;
        } else {
          out += ascii;
        }
    }
  }
}

void append_json_str_field(std::string& out, const char* key,
                           const std::string& value) {
  out += '"';
  out += key;
  out += "\":\"";
  append_json_escaped(out, value);
  out += '"';
}

// std::string → malloc 拷贝（Dart 侧用完 ht_free_string 释放）。
char* dup_string(const std::string& s) {
  char* p = static_cast<char*>(std::malloc(s.size() + 1));
  if (p == nullptr) return nullptr;
  std::memcpy(p, s.c_str(), s.size() + 1);
  return p;
}

char* json_error(const std::string& message) {
  std::string out = "{\"ok\":false,";
  append_json_str_field(out, "error", message);
  out += '}';
  return dup_string(out);
}

char* json_ok_id(const std::string& id) {
  std::string out = "{\"ok\":true,";
  append_json_str_field(out, "id", id);
  out += '}';
  return dup_string(out);
}

// ── libtorrent helpers ──────────────────────────────────────────────

// 一条 piece 完成事件（收割后待 ht_poll_piece_events 取走）。
struct PieceEvent {
  std::string id;
  int piece;
};

// piece 事件队列上限（超出丢**最旧**的）。
//
// 必须有上限：生产端只有边下边播/测试才会调 ht_poll_piece_events，而
// ht_save_resume_data 每分钟也会 drain 一次 —— 没有消费者时队列会无限涨。
// 语义与 libtorrent 自身的 alert_queue_size 溢出丢弃一致：piece 事件是
// 「进度提示」，丢了不影响正确性（真相在 ht_torrent_pieces 的位图里）。
constexpr std::size_t kMaxQueuedPieceEvents = 4096;

// 一轮 ht_save_resume_data 同时在飞的 save_resume_data 请求上限（另受
// alert_queue_size / 4 约束，取小者）。理由见 ht_save_resume_data。
constexpr int kMaxResumeInFlight = 500;

// TODO-1961-c：一次异步存储操作（改名 / 移动）的回执槽。
//
// `pending` 是「已发出、还没回执」；`ok` 只有在 `pending == 0` 时才有意义。
// `detail` 成功时装新路径（move）、失败时装引擎给的错误串 —— 失败原因必须原样
// 带回 Dart，不能吞成一个光秃秃的 false（用户要知道是「目标已存在」还是
// 「权限不足」）。
struct StorageOp {
  int pending = 0;
  bool ok = false;
  std::string detail;
  lt::torrent_handle handle;
  int file_index = -1;

  bool arm(lt::torrent_handle target, int index = -1) {
    // 超时只代表调用方不再等，不代表 libtorrent 已取消操作。迟到 alert 在被
    // drain 之前必须继续占着槽；否则下一次调用会把它误认成自己的回执。
    if (pending > 0) return false;
    pending = 1;
    ok = false;
    detail.clear();
    handle = std::move(target);
    file_index = index;
    return true;
  }

  void settle(bool success, std::string message) {
    if (pending <= 0) return;
    pending = 0;
    ok = success;
    detail = std::move(message);
  }
};

// ── BUG-5160：单种子「停上传、续下载」闸（fRmEhU4XIK）──────────────────────
//
// libtorrent 没有 per-torrent 的「零上传」原语。旧实现拿 set_upload_limit(1)
// 冒充，但 per-torrent 限速走的是该种子 peer class 的上传带宽通道，管的是
// 连接上**全部**出向字节：握手（68 B 要排 68 s 预算）、interested、request、
// ut_metadata 都得排队，下载被一起饿死（分享率在下载途中达标的种子永久
// 卡住，限速还随 fastResume 落盘）。set_max_uploads 的 0/-1 都是「不限」。
//
// 正确的位置是 payload 本身：piece 只会作为对 request 的应答发出，所以
// 截停期间不应答对端的 request（含 allowed-fast），控制消息一概不动。
//
// 「不应答」必须是协议意义上的**拒绝**，不能是静默吞掉：被吞的请求在对端
// 仍算在途，对端要等 libtorrent 的 request_timeout（默认 60 s）才放弃重发，
// 解除截停后下载照样卡一分钟（本地对端 / 截停前就连上的对端必现：截停期间
// libtorrent 会照常 unchoke 它们，请求一来就被吞）。所以截停期间：
// - 连接一律保持 choke（截停生效那一刻 choke；之后被 unchoke 的连接在它
//   第一次要块时落回 choke）——
//   choke 本身就是协议里的「别再要了」：不支持 fast 扩展的对端收到 choke
//   即丢弃全部在途请求，支持的对端由 libtorrent 对已排队请求逐个 reject；
//   并把该种子的 unchoke 名额压到 1，免得 choker 把全局上传槽位浪费在只会
//   被拒的连接上；
// - choke 之后仍到来的请求（allowed-fast，或对端没及时看到 choke）由本插件
//   回 BEP 6 reject_request（libtorrent 自己在 choke 状态下会照常供
//   allowed-fast 的块，不能交还给它）。对端收到 reject 会把块退回 picker，
//   被 choke 时还会把该片移出 allowed-fast 集，不会来回打转；
// - 解除那一刻把仍被 choke 着、但对端早已表态 interested 的连接补一次
//   unchoke 机会 —— 尤其是本地对端（ignore_unchoke_slots，choker 不管它们，
//   只在收到 interested 时 unchoke 一次），不补就永远卡在 choked。
// 截停生效时已排在 libtorrent 发送队列里的 allowed-fast 请求仍会被应答
// （peer_connection_handle 不暴露撤回已排队请求的口子），最多几个块。
// 状态只在 libtorrent 网络线程读（peer_plugin 回调），由 FFI 线程写；单个
// atomic<bool> 足矣。
struct UploadGate {
  std::atomic<bool> blocked{false};
};

// 会话级「不给上传」名单（共享 IP 名单订阅）：命中的对端按「单种子停上传」同一套
// 协议动作处理（保持 choke、拒绝请求），连接不断开，仍可从它那里下载。与
// ip_filter 分开：那是行为判定的封禁，断开连接、双向都停。
//
// FFI 线程整份替换，网络线程按代数发现变化后重查自己那一个地址。
class UploadBlocklist {
 public:
  void replace(lt::ip_filter filter) {
    auto next = std::make_shared<const lt::ip_filter>(std::move(filter));
    std::lock_guard<std::mutex> lock(mu_);
    filter_ = std::move(next);
    generation_.fetch_add(1);
  }

  std::uint32_t generation() const { return generation_.load(); }

  bool contains(const lt::address& addr) {
    std::shared_ptr<const lt::ip_filter> filter;
    {
      std::lock_guard<std::mutex> lock(mu_);
      filter = filter_;
    }
    return filter && (filter->access(addr) & lt::ip_filter::blocked) != 0;
  }

 private:
  std::mutex mu_;
  std::shared_ptr<const lt::ip_filter> filter_;
  std::atomic<std::uint32_t> generation_{0};
};

class UploadGatePeerPlugin final : public lt::peer_plugin {
 public:
  UploadGatePeerPlugin(lt::peer_connection_handle pc,
                       std::shared_ptr<UploadGate> gate,
                       std::shared_ptr<UploadBlocklist> blocklist)
      : pc_(std::move(pc)),
        gate_(std::move(gate)),
        blocklist_(std::move(blocklist)),
        applied_(gate_->blocked.load()) {}

  lt::string_view type() const override { return "fushi_upload_gate"; }

  // 握手保留位第 7 字节的 0x04 = 对端支持 fast 扩展（BEP 6），只有这样的
  // 对端认 reject_request（libtorrent 自己的判据同此，见 bt_peer_connection）。
  bool on_handshake(lt::span<char const> reserved_bits) override {
    supports_fast_ = reserved_bits.size() >= 8 && (reserved_bits[7] & 0x04) != 0;
    return true;
  }

  bool on_request(const lt::peer_request& r) override {
    if (!upload_stopped()) return false;
    // 截停中：先把连接落到 choke（已 choke 时是 no-op），再明确拒绝这一条。
    // true = 已处理，libtorrent 不再排这个请求 → 不发 piece。
    keep_choked();
    if (supports_fast_) send_reject(r);
    return true;
  }

  // 边沿触发：截停 / 解除各落实一次，其余时间不碰 choke 状态（每秒强行
  // choke 会与 choker 拉锯：choke 非本地对端会触发 choker 重算、再 unchoke
  // 一个）。截停期间被 choker / 本地对端规则 unchoke 的连接，由 on_request
  // 在它第一次要块时落回 choke。
  void tick() override {
    const bool blocked = upload_stopped();
    if (blocked == applied_) return;
    applied_ = blocked;
    if (pc_.is_disconnecting() || pc_.is_connecting()) return;
    if (blocked) {
      keep_choked();
    } else if (pc_.is_choked() && pc_.is_peer_interested()) {
      pc_.maybe_unchoke_this_peer();
    }
  }

 private:
  // 本连接此刻是否不给上传：整个种子截停，或对端在名单里。
  bool upload_stopped() {
    const std::uint32_t generation = blocklist_->generation();
    if (generation != listed_generation_) {
      listed_generation_ = generation;
      listed_ = blocklist_->contains(pc_.remote().address());
    }
    return listed_ || gate_->blocked.load();
  }

  void keep_choked() {
    if (pc_.is_disconnecting() || pc_.is_connecting() || pc_.in_handshake()) {
      return;
    }
    if (!pc_.is_choked()) pc_.choke_this_peer();
  }

  // BEP 6 reject_request：<len=13><id=16><index><begin><length>，整数大端。
  // 与 libtorrent 自己的 write_reject_request 走同一条 send_buffer（加密层在
  // 它之后），字节完全一致。
  void send_reject(const lt::peer_request& r) {
    char msg[17] = {0, 0, 0, 13, 16};
    const auto put32 = [&msg](int at, std::uint32_t v) {
      msg[at] = char((v >> 24) & 0xff);
      msg[at + 1] = char((v >> 16) & 0xff);
      msg[at + 2] = char((v >> 8) & 0xff);
      msg[at + 3] = char(v & 0xff);
    };
    put32(5, std::uint32_t(static_cast<int>(r.piece)));
    put32(9, std::uint32_t(r.start));
    put32(13, std::uint32_t(r.length));
    pc_.send_buffer(msg, int(sizeof(msg)));
  }

  lt::peer_connection_handle pc_;
  std::shared_ptr<UploadGate> gate_;
  std::shared_ptr<UploadBlocklist> blocklist_;
  std::uint32_t listed_generation_ = 0;  // 0 = 还没下发过名单
  bool listed_ = false;
  bool applied_;  // 本连接已落实的截停状态（边沿触发，免得与 choker 拉锯）
  bool supports_fast_ = false;
};

// torrent_handle → 闸 的登记表。登记与注销都是 O(log N)：种子销毁时由它的
// torrent_plugin 析构**精确**注销自己那一项（HBK-AUDIT-030：旧实现在每次
// new_torrent 里持锁清扫整张表找过期项，同批恢复 N 颗种子累计 O(N²)）。
// torrent_handle 的比较走 weak_ptr::owner_before，种子销毁后键仍可比较。
class UploadGateRegistry {
 public:
  void add(const lt::torrent_handle& h, const std::shared_ptr<UploadGate>& g) {
    std::lock_guard<std::mutex> lock(mu_);
    gates_[h] = g;
  }

  // 只删仍指向 [gate] 的那一项：同一 handle 键不会被别的种子复用，但按值
  // 核对一次，避免误删。
  void remove(const lt::torrent_handle& h, const UploadGate* gate) {
    std::lock_guard<std::mutex> lock(mu_);
    const auto it = gates_.find(h);
    if (it == gates_.end()) return;
    const std::shared_ptr<UploadGate> current = it->second.lock();
    if (!current || current.get() == gate) gates_.erase(it);
  }

  std::shared_ptr<UploadGate> find(const lt::torrent_handle& h) {
    std::lock_guard<std::mutex> lock(mu_);
    const auto it = gates_.find(h);
    return it == gates_.end() ? nullptr : it->second.lock();
  }

  std::size_t size() {
    std::lock_guard<std::mutex> lock(mu_);
    return gates_.size();
  }

 private:
  std::mutex mu_;
  std::map<lt::torrent_handle, std::weak_ptr<UploadGate>> gates_;
};

class UploadGateTorrentPlugin final : public lt::torrent_plugin {
 public:
  UploadGateTorrentPlugin(std::shared_ptr<UploadGate> gate,
                          std::shared_ptr<UploadBlocklist> blocklist,
                          std::weak_ptr<UploadGateRegistry> registry,
                          lt::torrent_handle handle)
      : gate_(std::move(gate)),
        blocklist_(std::move(blocklist)),
        registry_(std::move(registry)),
        handle_(std::move(handle)) {}

  // 种子销毁（移除 / session 析构）→ 注销自己。登记表可能已先于种子析构
  // （session 析构顺序），所以持 weak_ptr。
  ~UploadGateTorrentPlugin() override {
    if (const std::shared_ptr<UploadGateRegistry> registry = registry_.lock()) {
      registry->remove(handle_, gate_.get());
    }
  }

  std::shared_ptr<lt::peer_plugin> new_connection(
      const lt::peer_connection_handle& pc) override {
    return std::make_shared<UploadGatePeerPlugin>(pc, gate_, blocklist_);
  }

 private:
  std::shared_ptr<UploadGate> gate_;
  std::shared_ptr<UploadBlocklist> blocklist_;
  std::weak_ptr<UploadGateRegistry> registry_;
  lt::torrent_handle handle_;
};

// session 级插件：每个种子入 session 时发一个闸，按 torrent_handle 登记，
// FFI 侧按 handle 找到闸翻转。种子销毁 → torrent_plugin 析构 → 注销。
class UploadGatePlugin final : public lt::plugin {
 public:
  std::shared_ptr<lt::torrent_plugin> new_torrent(
      const lt::torrent_handle& h, lt::client_data_t) override {
    auto gate = std::make_shared<UploadGate>();
    registry_->add(h, gate);
    return std::make_shared<UploadGateTorrentPlugin>(
        std::move(gate), blocklist_, registry_, h);
  }

  std::shared_ptr<UploadGate> find(const lt::torrent_handle& h) {
    return registry_->find(h);
  }

  void replace_blocklist(lt::ip_filter filter) {
    blocklist_->replace(std::move(filter));
  }

  // 登记表现有项数（诊断 / 测试：应恒等于 session 里的种子数）。
  std::size_t size() { return registry_->size(); }

 private:
  std::shared_ptr<UploadGateRegistry> registry_ =
      std::make_shared<UploadGateRegistry>();
  std::shared_ptr<UploadBlocklist> blocklist_ =
      std::make_shared<UploadBlocklist>();
};

// session 句柄的真身：拥有 lt::session + 已收割待取的 alert 队列。
//
// TODO-1961-b：为什么必须有队列 —— `pop_alerts` 是**破坏性**的（取走即从
// libtorrent 内部消失）。以前只有 ht_poll_piece_events 一个消费者，它 pop 完
// 把非 piece 的 alert 全丢掉，看起来「无状态」；一旦再有第二个消费者
// （resume data 的完成信号），两个消费者就会互相吃掉对方的事件，且丢失是静默
// 的。正解不是加第二个 pop 点，而是**一个 session 只有一个收割点**
// （[drain_alerts]），收割后按类型分派进各自队列，各 poll 函数只读自己的队列。
struct ht_session_ctx {
  explicit ht_session_ctx(lt::settings_pack sp)
      : ses(std::move(sp)), upload_gate(std::make_shared<UploadGatePlugin>()) {
    // 先于任何 add_torrent 注册（同一网络线程按序执行），每个种子都带闸。
    ses.add_extension(upload_gate);
  }

  lt::session ses;

  // BUG-5160：单种子停上传闸（ht_set_torrent_upload_blocked 翻转）。
  std::shared_ptr<UploadGatePlugin> upload_gate;

  // BUG-5161 / HBK-AUDIT-030：加载时数据不可达而保持暂停的种子（infohash
  // hex）。这些种子的 fast-resume 还没被 libtorrent 核过，此时 save_resume_data
  // 写出的是空位图——把它写回盘就丢掉了原 .resume 里的进度：下次启动若数据
  // 仍不可达，空位图让它照常开跑、在空挂载点上从 0 下载。所以冻结期间
  // ht_save_resume_data 跳过它们，盘上保留原 .resume。用户显式恢复
  // （ht_pause_torrent pause=0）、移动存储成功或移除种子时解冻。
  std::set<std::string> offline_resume_frozen;

  // 已收割待取的 piece 完成事件。
  std::vector<PieceEvent> pieces;

  // 已收割的 resume data（infohash → bencode 后的字节）。
  std::vector<std::pair<std::string, std::vector<char>>> resumes;

  // 已发出 save_resume_data 但尚未收到回执的种子（infohash → handle）。
  //
  // 按种子记账而不是只记个数：libtorrent 的 alert 队列有上限
  // （alert_queue_size，默认 2000），溢出的 alert 被直接丢弃、只留一条
  // alerts_dropped_alert。丢了哪几颗的回执只能从「谁还挂着」推出来，才能
  // 对它们重新发请求；重复回执（原回执其实没丢）也靠它识别并忽略。
  std::map<std::string, lt::torrent_handle> resume_inflight;

  // 本轮 save_resume_data 失败的个数（诊断用，随每轮保存清零）。
  int resume_failed = 0;

  // drain_alerts 见到 alerts_dropped_alert 且其中含 resume 回执时置真，由
  // ht_save_resume_data 消费：把仍挂着的种子重新发一遍（它们的回执可能
  // 正在被丢掉的那批里）。
  bool resume_receipts_dropped = false;

  // TODO-1961-c：改名 / 移动的回执槽。两者都是**异步**的：调用只是把请求排进
  // libtorrent，成没成只能从 file_renamed_alert / file_rename_failed_alert /
  // storage_moved_alert / storage_moved_failed_alert 得知。同一时刻只允许一个
  // 在飞（Dart 侧是同步 FFI 调用，天然串行），故一个槽足够，不必建队列。
  StorageOp rename_op;
  StorageOp move_op;

  // ── TODO-2482：会话统计快照（drain_alerts 收割，ht_session_status 读）──

  // 最近一次 session_stats_alert 的 `dht.dht_nodes`（全部 DHT 实例的路由表
  // 节点之和；-1 = 尚未采样过）。不用 dht_stats_alert：双栈 / 多网卡下
  // libtorrent 每个监听端点各有一个 DHT 实例、各投一条 dht_stats_alert，
  // 逐条赋值会让后到的空实例（如 Teredo IPv6）把 IPv4 的节点数盖成 0。
  int dht_nodes = -1;

  // BUG-5628：listen_succeeded_alert / listen_failed_alert 收割的监听端点，
  // (地址文本, socket_type) → 端口。TCP 与 UDP（uTP + DHT 共用）不一定同
  // 端口：BUG-2023 的 listen-bind 回退补丁在 UDP bind 被拒（Windows UDP
  // 保留段）时只把 UDP 挪到别的端口、TCP 留原端口。session::listen_port()
  // 只给 TCP 口，要拿 UDP 口只能从这里查（ht_session_status 的 udp_port）。
  // 条目只在 listen_failed_alert 时删；ht_apply_session_settings 改
  // listen_interfaces 时整表清空（关旧 socket 不发 alert）。
  std::map<std::pair<std::string, int>, int> listen_ports;

  // 最近一次 session_stats_alert 的累计收发字节（-1 = 尚未采样过）与采样
  // 时刻；相邻两次采样差分出会话级速率（含协议开销，正是「session 级」
  // 想要的口径）。
  std::int64_t last_recv_bytes = -1;
  std::int64_t last_sent_bytes = -1;
  lt::clock_type::time_point last_stats_at{};
  int down_rate = -1;
  int up_rate = -1;

  // 一次端口映射回执（portmap_alert / portmap_error_alert）。
  struct PortMapResult {
    bool ok = false;
    int external_port = 0;
    std::string error;
  };

  // (transport, protocol) → 最近一次回执。error 回执不带协议，protocol 记
  // -1。条目表达「最近状态」：同键覆盖；此外**同 transport 的成功回执会
  // 删掉该 transport 的失败条目**（TODO-2526）—— 失败键 (transport,-1) 与
  // 成功键 (transport,proto) 不同，光靠覆盖清不掉，一次瞬时失败会在详情
  // 页永久残留一条陈旧失败行。
  std::map<std::pair<int, int>, PortMapResult> portmaps;

  // TODO-2526：drain_alerts 收到 file_prio_alert 的累计数。
  // ht_set_file_priority 用它有界等待「文件优先级已在磁盘线程落地」的回执
  // （回执处理里会重放首尾提优），保证函数返回时重放已排队。
  std::uint64_t file_prio_events = 0;

  // BUG-private-torrent-tracker-injection：元数据还没到的种子（磁链）不知道
  // 是不是私有种子（private 标志在 info 字典里），ht_add_trackers 不能先加——
  // 加了就已经向那些 tracker announce 出去了。追加请求先挂在这里（handle →
  // 待加 URL），由 settle_deferred_trackers 在元数据到达后按同一判据处理：
  // 私有种子整批丢弃，公开种子照常追加。
  std::vector<std::pair<lt::torrent_handle, std::vector<std::string>>>
      deferred_trackers;
};

ht_session_ctx* as_ctx(void* session) {
  return static_cast<ht_session_ctx*>(session);
}

// 兼容既有 21 处调用点：它们只要 lt::session*。
lt::session* as_session(void* session) {
  return session == nullptr ? nullptr : &as_ctx(session)->ses;
}

// 种子身份：v1 sha1 优先、纯 v2 用截断 sha256（与 magnet btih 一致）。
// 手写 hex（lt::aux::to_hex 是内部符号，DLL 构建下不导出）。
std::string best_hash_hex(const lt::info_hash_t& ih) {
  static const char kHex[] = "0123456789abcdef";
  const lt::sha1_hash h = ih.get_best();
  std::string out;
  out.reserve(std::size_t(h.size()) * 2);
  for (const char byte : h) {
    const unsigned char b = static_cast<unsigned char>(byte);
    out += kHex[b >> 4];
    out += kHex[b & 0x0f];
  }
  return out;
}

// 首尾 piece 提优公共实现（起播优化，qb firstLastPiecePrio 等价物）。
// **跳过 priority=0（不下载）的文件**：对已跳过文件的首尾块提优等于强制
// 下载用户明确不要的内容（TODO-2526 复核点名的陷阱）。
// 返回 1 = 已应用、0 = 元数据未就绪。
int apply_first_last_boost(lt::torrent_handle& h) {
  std::shared_ptr<const lt::torrent_info> ti = h.torrent_file();
  if (!ti) return 0;
  const lt::file_storage& fs = ti->files();
  const std::int64_t piece_len = ti->piece_length();
  if (piece_len <= 0) return 0;
  const std::vector<lt::download_priority_t> file_prios =
      h.get_file_priorities();
  for (int i = 0; i < ti->num_files(); ++i) {
    const lt::file_index_t idx(i);
    if (std::size_t(i) < file_prios.size() &&
        file_prios[std::size_t(i)] == lt::dont_download) {
      continue;
    }
    const std::int64_t size = fs.file_size(idx);
    if (size <= 0) continue;
    const std::int64_t offset = fs.file_offset(idx);
    const int first = int(offset / piece_len);
    const int last = int((offset + size - 1) / piece_len);
    h.piece_priority(lt::piece_index_t(first), lt::top_priority);
    h.piece_priority(lt::piece_index_t(last), lt::top_priority);
  }
  return 1;
}

// save_resume_data_failed_alert 的记账：按 handle 找回本轮挂着的那一颗。
// 用 handle 相等（owner_before，种子已被移除、handle 失效也能比）而不是
// infohash —— 失效 handle 取不到 infohash。返回 true = 确是本轮挂着的。
bool settle_failed_resume(ht_session_ctx* ctx, const lt::torrent_handle& h) {
  for (auto it = ctx->resume_inflight.begin(); it != ctx->resume_inflight.end();
       ++it) {
    if (it->second == h) {
      ctx->resume_inflight.erase(it);
      return true;
    }
  }
  return false;
}

// BUG-private-torrent-tracker-injection：私有种子（BEP 27，info.private=1）
// 的**唯一**判据。私有种子只许用种子自带的 tracker：给它追加任何外部 tracker
// 都会把 PT 站的种子 / passkey 泄露到公网（PT 站规直接封号）。元数据未就绪时
// 返回 false 不代表「公开」——调用方必须先看 has_metadata（见 ht_add_trackers）。
bool is_private_torrent(const lt::torrent_handle& h) {
  std::shared_ptr<const lt::torrent_info> ti = h.torrent_file();
  return ti != nullptr && ti->priv();
}

bool has_metadata(const lt::torrent_handle& h) {
  return h.torrent_file() != nullptr;
}

// 把 urls 中尚未存在的 tracker 追加到 h，返回新增数。只在确认「元数据已到 +
// 非私有」后调用。
int append_trackers(const lt::torrent_handle& h,
                    const std::vector<std::string>& urls) {
  const std::vector<lt::announce_entry> current = h.trackers();
  std::vector<std::string> known;
  known.reserve(current.size() + urls.size());
  for (const lt::announce_entry& entry : current) known.push_back(entry.url);
  int added = 0;
  for (const std::string& url : urls) {
    if (url.empty()) continue;
    if (std::find(known.begin(), known.end(), url) != known.end()) continue;
    h.add_tracker(lt::announce_entry(url));
    known.push_back(url);
    ++added;
  }
  if (added > 0) h.force_reannounce();
  return added;
}

// 处理挂起的追加请求（见 ht_session_ctx::deferred_trackers）：种子已移除的
// 丢弃；元数据已到的按私有判据决定追加或丢弃；仍在取元数据的继续挂着。
// 由 drain_alerts 与 ht_list_torrents（宿主每 tick 轮询）调用，不依赖 alert。
void settle_deferred_trackers(ht_session_ctx* ctx) {
  auto& pending = ctx->deferred_trackers;
  for (auto it = pending.begin(); it != pending.end();) {
    try {
      if (!it->first.is_valid()) {
        it = pending.erase(it);
        continue;
      }
      if (!has_metadata(it->first)) {
        ++it;
        continue;
      }
      if (!is_private_torrent(it->first)) append_trackers(it->first, it->second);
    } catch (...) {
      // handle 在两次调用之间失效（种子刚被移除）：整条丢弃。
    }
    it = pending.erase(it);
  }
}

// **唯一**的 alert 收割点：pop 一次，按类型分派进 ctx 的各队列，其余丢弃。
// 任何需要 alert 的入口都只调它，绝不自己 pop_alerts（理由见 ht_session_ctx）。
void drain_alerts(ht_session_ctx* ctx) {
  if (ctx == nullptr) return;
  settle_deferred_trackers(ctx);
  std::vector<lt::alert*> alerts;
  ctx->ses.pop_alerts(&alerts);
  for (const lt::alert* a : alerts) {
    // BUG-5628：记下每个监听端点的实际端口（TCP / uTP 分开）。
    if (const auto* ls = lt::alert_cast<lt::listen_succeeded_alert>(a)) {
      ctx->listen_ports[{ls->address.to_string(), int(ls->socket_type)}] =
          ls->port;
      continue;
    }
    if (const auto* lf = lt::alert_cast<lt::listen_failed_alert>(a)) {
      ctx->listen_ports.erase({lf->address.to_string(), int(lf->socket_type)});
      continue;
    }
    if (const auto* pf = lt::alert_cast<lt::piece_finished_alert>(a)) {
      if (pf->handle.is_valid()) {
        // 队列满了先丢最旧的，保证「没有消费者」时占用有上限。
        if (ctx->pieces.size() >= kMaxQueuedPieceEvents) {
          ctx->pieces.erase(ctx->pieces.begin());
        }
        ctx->pieces.push_back(PieceEvent{
            best_hash_hex(pf->handle.info_hashes()), int(pf->piece_index)});
      }
      continue;
    }
    if (const auto* sr = lt::alert_cast<lt::save_resume_data_alert>(a)) {
      // 只收本轮挂着的种子；不在册的是重发后原回执也到了的重复件（或上一轮
      // 超时后的迟到件），落盘一次就够。
      std::string id = best_hash_hex(sr->params.info_hashes);
      if (ctx->resume_inflight.erase(id) > 0) {
        ctx->resumes.emplace_back(std::move(id),
                                  lt::write_resume_data_buf(sr->params));
      }
      continue;
    }
    if (const auto* sf = lt::alert_cast<lt::save_resume_data_failed_alert>(a)) {
      if (settle_failed_resume(ctx, sf->handle)) ctx->resume_failed++;
      continue;
    }
    if (const auto* ad = lt::alert_cast<lt::alerts_dropped_alert>(a)) {
      // 队列溢出：libtorrent 只告诉我们「丢过哪些类型」，不告诉丢了哪颗。
      // 含 resume 回执时交给 ht_save_resume_data 对仍挂着的种子补发。
      if (ad->dropped_alerts.test(
              std::size_t(lt::save_resume_data_alert::alert_type)) ||
          ad->dropped_alerts.test(
              std::size_t(lt::save_resume_data_failed_alert::alert_type))) {
        ctx->resume_receipts_dropped = true;
      }
      continue;
    }
    // TODO-1961-c：改名 / 移动的回执。
    if (const auto* fr = lt::alert_cast<lt::file_renamed_alert>(a)) {
      if (ctx->rename_op.pending > 0 &&
          ctx->rename_op.handle == fr->handle &&
          ctx->rename_op.file_index == int(fr->index)) {
        ctx->rename_op.settle(true, fr->new_name());
      }
      continue;
    }
    if (const auto* rf = lt::alert_cast<lt::file_rename_failed_alert>(a)) {
      if (ctx->rename_op.pending > 0 &&
          ctx->rename_op.handle == rf->handle &&
          ctx->rename_op.file_index == int(rf->index)) {
        ctx->rename_op.settle(false, rf->error.message());
      }
      continue;
    }
    if (const auto* sm = lt::alert_cast<lt::storage_moved_alert>(a)) {
      if (ctx->move_op.pending > 0 && ctx->move_op.handle == sm->handle) {
        ctx->move_op.settle(true, sm->storage_path());
      }
      continue;
    }
    if (const auto* mf = lt::alert_cast<lt::storage_moved_failed_alert>(a)) {
      if (ctx->move_op.pending > 0 && ctx->move_op.handle == mf->handle) {
        ctx->move_op.settle(false, mf->error.message());
      }
      continue;
    }
    // TODO-2482：会话统计（ht_session_status 的数据面）。
    if (const auto* ss = lt::alert_cast<lt::session_stats_alert>(a)) {
      // metric 下标在同一 libtorrent 版本内恒定，查一次缓存住。
      static const int recv_idx = lt::find_metric_idx("net.recv_bytes");
      static const int sent_idx = lt::find_metric_idx("net.sent_bytes");
      // dht_tracker::update_stats_counters 在 post_session_stats 时把它清零
      // 再逐实例累加，天然是跨端点汇总；DHT 关着时不更新（停在旧值），
      // 由 ht_session_status 按 is_dht_running 收口。
      static const int dht_nodes_idx = lt::find_metric_idx("dht.dht_nodes");
      const auto counters = ss->counters();
      if (dht_nodes_idx >= 0 && dht_nodes_idx < int(counters.size())) {
        ctx->dht_nodes = int(counters[dht_nodes_idx]);
      }
      if (recv_idx >= 0 && sent_idx >= 0 &&
          recv_idx < int(counters.size()) && sent_idx < int(counters.size())) {
        const std::int64_t recv = counters[recv_idx];
        const std::int64_t sent = counters[sent_idx];
        const lt::clock_type::time_point now = ss->timestamp();
        if (ctx->last_recv_bytes >= 0) {
          const std::int64_t dt_ms =
              std::chrono::duration_cast<std::chrono::milliseconds>(
                  now - ctx->last_stats_at)
                  .count();
          if (dt_ms > 0) {
            const std::int64_t down =
                (recv - ctx->last_recv_bytes) * 1000 / dt_ms;
            const std::int64_t up = (sent - ctx->last_sent_bytes) * 1000 / dt_ms;
            ctx->down_rate = down > 0 ? int(down) : 0;
            ctx->up_rate = up > 0 ? int(up) : 0;
          }
        }
        ctx->last_recv_bytes = recv;
        ctx->last_sent_bytes = sent;
        ctx->last_stats_at = now;
      }
      continue;
    }
    if (const auto* fp = lt::alert_cast<lt::file_prio_alert>(a)) {
      // TODO-2526：文件优先级在磁盘线程落地后的完成回执。libtorrent 随
      // 落地按新文件优先级重算该文件覆盖的 piece 优先级，会把首尾提优
      // （起播优化）冲掉 —— 收到回执说明重算已发生，在这里重放。
      // 无条件重放（不查「这个种子是否开过 firstLastPiecePrio」）：宿主
      // 所有 add 路径一律开启该开关，桥不为不存在的组合维护 per-torrent
      // 状态；helper 自己会跳过 priority=0 的文件（含刚设为 0 的），
      // 不会强制下载用户已跳过的内容。
      ctx->file_prio_events++;
      if (fp->handle.is_valid()) {
        lt::torrent_handle h = fp->handle;
        apply_first_last_boost(h);
      }
      continue;
    }
    if (const auto* pm = lt::alert_cast<lt::portmap_alert>(a)) {
      // 成功 = 该 transport 的映射已恢复；把它此前的失败条目（键
      // (transport,-1)，见 portmaps 注释）一并清掉，否则永久残留。
      ctx->portmaps.erase({int(pm->map_transport), -1});
      ctx->portmaps[{int(pm->map_transport), int(pm->map_protocol)}] =
          ht_session_ctx::PortMapResult{true, pm->external_port, std::string()};
      continue;
    }
    if (const auto* pe = lt::alert_cast<lt::portmap_error_alert>(a)) {
      // error 回执不带协议，协议位记 -1（JSON 侧导出为空串）。
      ctx->portmaps[{int(pe->map_transport), -1}] =
          ht_session_ctx::PortMapResult{false, 0, pe->error.message()};
      continue;
    }
  }
}

// 等一个异步存储操作落地（或超时）。挂在 wait_for_alert 上，**不** sleep 轮询。
// 返回 true = 已落地（成没成看 op.ok）；false = 超时。
bool await_storage_op(ht_session_ctx* ctx, const StorageOp& op, int timeout_ms) {
  const int budget_ms = timeout_ms > 0 ? timeout_ms : 15000;
  const std::chrono::steady_clock::time_point deadline =
      std::chrono::steady_clock::now() + std::chrono::milliseconds(budget_ms);
  while (op.pending > 0) {
    const std::chrono::steady_clock::time_point now =
        std::chrono::steady_clock::now();
    if (now >= deadline) return false;
    ctx->ses.wait_for_alert(
        std::chrono::duration_cast<lt::time_duration>(deadline - now));
    drain_alerts(ctx);
  }
  return true;
}

// 按小写十六进制 infohash 找种子；找不到返回无效 handle。
lt::torrent_handle find_torrent(lt::session* ses, const char* info_hash) {
  if (ses == nullptr || info_hash == nullptr) return {};
  const std::string want(info_hash);
  for (const lt::torrent_handle& h : ses->get_torrents()) {
    if (h.is_valid() && best_hash_hex(h.info_hashes()) == want) return h;
  }
  return {};
}

const char* state_label(const lt::torrent_status& st) {
  if (st.errc) return "error";
  switch (st.state) {
    case lt::torrent_status::checking_files:
    case lt::torrent_status::checking_resume_data:
      return "checking";
    case lt::torrent_status::downloading_metadata:
      return "metadata";
    case lt::torrent_status::downloading:
      return "downloading";
    case lt::torrent_status::finished:
      return "finished";
    case lt::torrent_status::seeding:
      return "seeding";
    default:
      return "downloading";
  }
}

// 内容根路径：qb 语义 —— 单文件种子 = 文件路径、多文件 = 内容根目录。
// 元数据未就绪返回空串。分隔符统一 '/'（Windows API/Dart 双兼容）。
std::string content_path_of(const lt::torrent_status& st,
                            const lt::torrent_handle& h) {
  std::shared_ptr<const lt::torrent_info> ti = h.torrent_file();
  if (!ti) return std::string();
  std::string root = st.save_path;
  if (!root.empty() && root.back() != '/' && root.back() != '\\') root += '/';
  if (ti->num_files() == 1) {
    return root + ti->files().file_path(lt::file_index_t(0));
  }
  return root + ti->name();
}

// 磁力/.torrent 添加共用尾段：设 save_path/flags、入 session、返回 JSON。
char* add_with_params(lt::session* ses, lt::add_torrent_params params,
                      const char* save_path, int sequential) {
  params.save_path = save_path != nullptr ? save_path : "";
  if (params.save_path.empty()) return json_error("save_path is empty");
  if (sequential != 0) params.flags |= lt::torrent_flags::sequential_download;
  // add 即启动：默认旗标带 paused，起始瞬间会丢弃 connect_peer 且无
  // tracker/DHT 时无从再发现 peer；本引擎的 add 语义就是「开始下载」。
  params.flags &= ~lt::torrent_flags::paused;
  // BUG-1293：upload_mode = 「只上不下」（停止下载）。旧版本误用它表达
  // 「关上传」，用户的 resume/重复 add 参数里可能带着残留，进来一律清掉。
  params.flags &= ~lt::torrent_flags::upload_mode;
  lt::error_code ec;
  lt::torrent_handle h = ses->add_torrent(std::move(params), ec);
  if (ec == lt::errors::duplicate_torrent && h.is_valid()) {
    return json_ok_id(best_hash_hex(h.info_hashes()));
  }
  if (ec) return json_error(ec.message());
  if (!h.is_valid()) return json_error("add_torrent returned invalid handle");
  return json_ok_id(best_hash_hex(h.info_hashes()));
}

}  // namespace

extern "C" {

HT_EXPORT const char* ht_libtorrent_version(void) {
  // lt::version() 返回指向静态存储的 C 字符串，跨 FFI 边界安全、无需释放。
  return lt::version();
}

HT_EXPORT void* ht_session_create(const char* listen_interfaces,
                                  int enable_dht) {
  try {
    lt::settings_pack sp;
    const std::string listen =
        listen_interfaces != nullptr ? listen_interfaces : "";
    // 空串 = 不绑定/监听任何端口（阶段1a 空壳语义，零网络副作用）。
    sp.set_str(lt::settings_pack::listen_interfaces, listen);
    sp.set_bool(lt::settings_pack::enable_dht, enable_dht != 0);
    // 节点获取默认开满（建号设一次即长效——ht_apply_session_settings 的
    // settings_pack 不含这些键，apply_settings 只覆盖出现的键）：
    // 多 tracker 种子（nyaa 普遍带 5~10 个）libtorrent 默认只向同 tier 第一个
    // 应答的 tracker 要 peer 列表，其余全部闲置；双开后逐条 announce，
    // 对齐 qBittorrent 默认。代价是每种子多几个轻量请求。
    sp.set_bool(lt::settings_pack::announce_to_all_trackers, true);
    sp.set_bool(lt::settings_pack::announce_to_all_tiers, true);
    // DHT 引导点默认只有 dht.libtorrent.org 一个：全新安装（无 resume 旧节点）
    // 时它不可达 = 路由表冷启动失败。扩到 qBittorrent 同款清单，任一可达即可。
    sp.set_str(lt::settings_pack::dht_bootstrap_nodes,
               "dht.libtorrent.org:25401,router.bittorrent.com:6881,"
               "router.utorrent.com:6881,dht.transmissionbt.com:6881,"
               "dht.aelitis.com:6881");
    // 发现协议按阶段1b范围保持关闭；后续阶段随设置开放。
    sp.set_bool(lt::settings_pack::enable_lsd, false);
    sp.set_bool(lt::settings_pack::enable_upnp, false);
    sp.set_bool(lt::settings_pack::enable_natpmp, false);
    // piece 完成事件（下载顺序证据/边下边播缓冲）+ 状态/错误告警 +
    // storage（save_resume_data_alert 属此类，TODO-1961-a 的完成信号）。
    // port_mapping：UPnP/NAT-PMP 映射回执（TODO-2482 ht_session_status）。
    sp.set_int(lt::settings_pack::alert_mask,
               lt::alert_category::status | lt::alert_category::error |
                   lt::alert_category::piece_progress |
                   lt::alert_category::storage |
                   lt::alert_category::port_mapping);
    return new ht_session_ctx(std::move(sp));
  } catch (...) {
    return nullptr;
  }
}

HT_EXPORT void ht_session_destroy(void* session) {
  delete as_ctx(session);
}

HT_EXPORT int ht_session_listen_port(void* session) {
  if (session == nullptr) return 0;
  try {
    return int(as_session(session)->listen_port());
  } catch (...) {
    return 0;
  }
}

HT_EXPORT int ht_session_set_rate_limits(void* session, int download_bps,
                                         int upload_bps) {
  if (session == nullptr) return 0;
  try {
    lt::settings_pack sp;
    sp.set_int(lt::settings_pack::download_rate_limit,
               download_bps > 0 ? download_bps : 0);
    sp.set_int(lt::settings_pack::upload_rate_limit,
               upload_bps > 0 ? upload_bps : 0);
    as_session(session)->apply_settings(std::move(sp));
    return 1;
  } catch (...) {
    return 0;
  }
}

// ht_apply_limits / ht_apply_limits_ex 的共用实现。
//
// [limit_local_peers] 为真时，把同一组速率上限套到 libtorrent 的 **local peer
// class**（内置 class id 2，局域网/链路本地/回环 peer 归属它）。这是必须的：
// libtorrent 文档明写「download_rate_limit/upload_rate_limit 设的是 session
// 全局上限，**默认局域网 peer 不受限速**；要让限速也作用于本地 peer，见
// peer-classes」。旧的 settings_pack::local_*_rate_limit /
// ignore_limits_on_local_network 在 2.x 已废弃，peer class 是唯一正规入口。
//
// 为假时把该 class 的上下行上限写回 0（= 不限），即 libtorrent 的出厂默认，
// 从而「关掉开关」能真正还原原始行为，而不是留着上一次的限速。
//
// 注意 set_peer_class() 是**整体覆盖**（无单字段更新），所以必须先
// get_peer_class 拿到现值，只改两个 rate 字段再写回——否则会把 local class
// 的 ignore_unchoke_slots / connection_limit_factor 等默认值一起抹掉。
static int ht_apply_limits_impl(void* session, int download_bps, int upload_bps,
                                int connections_limit, bool limit_local_peers) {
  if (session == nullptr) return 0;
  try {
    const int download_limit = download_bps > 0 ? download_bps : 0;
    const int upload_limit = upload_bps > 0 ? upload_bps : 0;

    lt::settings_pack sp;
    sp.set_int(lt::settings_pack::download_rate_limit, download_limit);
    sp.set_int(lt::settings_pack::upload_rate_limit, upload_limit);
    // <=0 时不动 connections_limit（保持 libtorrent 默认），避免把用户
    // "不限"误设成 0（0 会禁止所有连接）。
    if (connections_limit > 0) {
      sp.set_int(lt::settings_pack::connections_limit, connections_limit);
    }
    lt::session* const ses = as_session(session);
    ses->apply_settings(std::move(sp));

    lt::peer_class_info pci =
        ses->get_peer_class(lt::session::local_peer_class_id);
    pci.download_limit = limit_local_peers ? download_limit : 0;
    pci.upload_limit = limit_local_peers ? upload_limit : 0;
    ses->set_peer_class(lt::session::local_peer_class_id, pci);
    return 1;
  } catch (...) {
    return 0;
  }
}

HT_EXPORT int ht_apply_limits(void* session, int download_bps, int upload_bps,
                              int connections_limit) {
  // 历史入口，语义不变：局域网 peer 不受限速（libtorrent 出厂默认）。
  return ht_apply_limits_impl(session, download_bps, upload_bps,
                              connections_limit, false);
}

HT_EXPORT int ht_apply_limits_ex(void* session, int download_bps,
                                 int upload_bps, int connections_limit,
                                 int limit_local_peers) {
  return ht_apply_limits_impl(session, download_bps, upload_bps,
                              connections_limit, limit_local_peers != 0);
}

HT_EXPORT int ht_apply_memory_settings(void* session, int connections_limit,
                                       int max_queued_disk_bytes,
                                       int send_buffer_watermark,
                                       int max_peerlist_size) {
  if (session == nullptr) return 0;
  try {
    lt::settings_pack sp;
    if (connections_limit > 0) {
      sp.set_int(lt::settings_pack::connections_limit, connections_limit);
    }
    if (max_queued_disk_bytes > 0) {
      sp.set_int(lt::settings_pack::max_queued_disk_bytes,
                 max_queued_disk_bytes);
    }
    if (send_buffer_watermark > 0) {
      sp.set_int(lt::settings_pack::send_buffer_watermark,
                 send_buffer_watermark);
    }
    if (max_peerlist_size > 0) {
      sp.set_int(lt::settings_pack::max_peerlist_size, max_peerlist_size);
    }
    as_session(session)->apply_settings(std::move(sp));
    return 1;
  } catch (...) {
    return 0;
  }
}

// ht_apply_session_settings 的活跃名额入参 → settings_pack 值（见调用处）。
static int active_limit_value(int requested, int key) {
  if (requested > 0) return requested;
  if (requested < 0) return -1;
  return lt::default_settings().get_int(key);
}

HT_EXPORT int ht_apply_session_settings(
    void* session, int listen_port, int enable_dht, int enable_lsd,
    int enable_upnp, int enable_natpmp, int enc_policy, int anonymous_mode,
    int active_downloads, int active_seeds, int max_upload_slots) {
  if (session == nullptr) return 0;
  try {
    ht_session_ctx* const ctx = as_ctx(session);
    lt::settings_pack sp;
    if (listen_port > 0) {
      const std::string port = std::to_string(listen_port);
      const std::string listen = "0.0.0.0:" + port + ",[::]:" + port;
      // BUG-5628：换监听端点时 libtorrent 直接关旧 socket，不发
      // listen_failed_alert，listen_ports 里的旧端点会一直留着。值真变了才
      // 清（没变 libtorrent 不重开 socket、不会再发 listen_succeeded_alert）；
      // 清之前先收割一次，免得队列里旧端点的 succeeded alert 在清空后才
      // 被收割、把旧条目写回来。
      if (ctx->ses.get_settings().get_str(
              lt::settings_pack::listen_interfaces) != listen) {
        drain_alerts(ctx);
        ctx->listen_ports.clear();
      }
      sp.set_str(lt::settings_pack::listen_interfaces, listen);
    }
    sp.set_bool(lt::settings_pack::enable_dht, enable_dht != 0);
    sp.set_bool(lt::settings_pack::enable_lsd, enable_lsd != 0);
    sp.set_bool(lt::settings_pack::enable_upnp, enable_upnp != 0);
    sp.set_bool(lt::settings_pack::enable_natpmp, enable_natpmp != 0);
    // config 0=首选/1=强制/2=禁用 → libtorrent enc_policy 枚举。
    const int policy = enc_policy == 1
        ? lt::settings_pack::pe_forced
        : (enc_policy == 2 ? lt::settings_pack::pe_disabled
                           : lt::settings_pack::pe_enabled);
    sp.set_int(lt::settings_pack::out_enc_policy, policy);
    sp.set_int(lt::settings_pack::in_enc_policy, policy);
    sp.set_bool(lt::settings_pack::anonymous_mode, anonymous_mode != 0);
    // 活跃名额是**状态**不是增量：每次都写全值，热更新才能从任意旧值切回
    // 默认（HBK-AUDIT-020：旧实现 <=0 不写，从「不限 / 10」改回 0 时旧名额
    // 一直用到重启）。>0 原值；0 = libtorrent 默认（取 default_settings，不在
    // 本桥抄常量）；<0 = 不限（libtorrent 读这两项时把负数当 int 最大值）。
    sp.set_int(lt::settings_pack::active_downloads,
               active_limit_value(active_downloads,
                                  lt::settings_pack::active_downloads));
    sp.set_int(lt::settings_pack::active_seeds,
               active_limit_value(active_seeds,
                                  lt::settings_pack::active_seeds));
    if (max_upload_slots > 0) {
      sp.set_int(lt::settings_pack::unchoke_slots_limit, max_upload_slots);
    }
    as_session(session)->apply_settings(std::move(sp));
    return 1;
  } catch (...) {
    return 0;
  }
}

// P2P 代理内部实现——libtorrent 代理设置唯一允许触碰的地方（守卫
// download_http_client_proxy_test.dart 钉此约束），两个导出都只是委托。
// [mode] 0=直连复位；1=全代理：peer 连接 / tracker 请求 / 主机名解析三条链路
// 全部经代理——只代理其中一条会让另外两条从真实出口漏出去；2=混合：tracker
// 请求 + 主机名解析经代理（够到直连不可达的 tracker），peer 连接与 DHT 直连
// （节点获取范围最大；DHT 的直连豁免来自 vcpkg-ports/libtorrent 的本仓补丁，
// 上游会把无 flag 的 UDP 无条件塞进代理）。混合档把真实 IP 暴露给 DHT/peer/
// tracker 网络——它只是连通性工具，不是隐私工具，UI 文案已挑明。HTTP 代理
// 只能承载 TCP，libtorrent 会自行放弃经代理的 uTP/UDP tracker，属于「走代理
// 可能降速」的既知代价。参数非法（mode/type 越界、host 空、port 越界）按直连
// 处理，绝不把 session 留在半配置状态。返回 1 成功 0 失败。
static int apply_proxy_impl(void* session, int proxy_type, const char* host,
                            int port, int mode) {
  if (session == nullptr) return 0;
  try {
    lt::settings_pack sp;
    const bool enabled = (mode == 1 || mode == 2) && proxy_type != 0 &&
                         host != nullptr && host[0] != '\0' && port > 0 &&
                         port <= 65535;
    const bool mixed = enabled && mode == 2;
    if (enabled) {
      sp.set_int(lt::settings_pack::proxy_type,
                 proxy_type == 2 ? lt::settings_pack::socks5
                                 : lt::settings_pack::http);
      sp.set_str(lt::settings_pack::proxy_hostname, host);
      sp.set_int(lt::settings_pack::proxy_port, port);
    } else {
      sp.set_int(lt::settings_pack::proxy_type, lt::settings_pack::none);
      sp.set_str(lt::settings_pack::proxy_hostname, "");
      sp.set_int(lt::settings_pack::proxy_port, 0);
    }
    sp.set_bool(lt::settings_pack::proxy_peer_connections, enabled && !mixed);
    sp.set_bool(lt::settings_pack::proxy_tracker_connections, enabled);
    sp.set_bool(lt::settings_pack::proxy_hostnames, enabled);
    as_session(session)->apply_settings(std::move(sp));
    return 1;
  } catch (...) {
    return 0;
  }
}

// 旧 ABI（保留给老 Dart 层）：带合法代理参数即全代理，type=0 即直连复位。
HT_EXPORT int ht_apply_proxy(void* session, int proxy_type, const char* host,
                             int port) {
  return apply_proxy_impl(session, proxy_type, host, port,
                          proxy_type != 0 ? 1 : 0);
}

// 带档位的 P2P 代理（见 apply_proxy_impl 注释）。[mode] 0=直连 1=全代理
// 2=混合（tracker 经代理、peer/DHT 直连）。返回 1 成功 0 失败。
HT_EXPORT int ht_apply_proxy_mode(void* session, int proxy_type,
                                  const char* host, int port, int mode) {
  return apply_proxy_impl(session, proxy_type, host, port, mode);
}

HT_EXPORT int ht_set_upload_mode(void* session, const char* info_hash,
                                 int upload_enabled) {
  if (session == nullptr) return 0;
  try {
    // BUG-1293：torrent_flags::upload_mode 的 libtorrent 语义是「不再发出任何
    // piece 请求」= 只上不下（磁盘写失败时引擎自己会置它以停止下载保做种），
    // 与旧实现宣称的「只下不上」正好相反 —— 置上它 = 掐死下载。
    // 因此本函数：允许上传时**清除**该 flag（治愈历史 resume/旧版本留下的
    // 残留）；禁止上传时 no-op 恒成功（正确原语是 ht_set_unchoke_slots /
    // ht_pause_torrent，旧 Dart 调进来时宁可继续上传也绝不掐死下载）。
    const bool allow = upload_enabled != 0;
    const auto apply = [allow](lt::torrent_handle h) {
      if (!h.is_valid()) return;
      if (allow) h.unset_flags(lt::torrent_flags::upload_mode);
    };
    const bool all = info_hash == nullptr || info_hash[0] == '\0';
    if (all) {
      for (lt::torrent_handle h : as_session(session)->get_torrents()) {
        apply(h);
      }
      return 1;
    }
    lt::torrent_handle h = find_torrent(as_session(session), info_hash);
    if (!h.is_valid()) return 0;
    apply(h);
    return 1;
  } catch (...) {
    return 0;
  }
}

HT_EXPORT int ht_set_unchoke_slots(void* session, int slots) {
  if (session == nullptr) return 0;
  try {
    lt::settings_pack sp;
    if (slots < 0) {
      sp.set_int(lt::settings_pack::unchoke_slots_limit,
                 lt::default_settings().get_int(
                     lt::settings_pack::unchoke_slots_limit));
    } else {
      // 0 = 不给任何 peer unchoke 槽位 = 会话级停止上传 payload。我们发出的
      // piece 请求是协议消息、不占 unchoke 槽，下载不受影响（BUG-1293 的
      // 「关上传」正确原语；upload_mode 是反的，见 ht_set_upload_mode）。
      sp.set_int(lt::settings_pack::unchoke_slots_limit, slots);
    }
    as_session(session)->apply_settings(std::move(sp));
    return 1;
  } catch (...) {
    return 0;
  }
}

HT_EXPORT int ht_pause_torrent(void* session, const char* info_hash,
                               int pause) {
  if (session == nullptr) return 0;
  try {
    const bool want_pause = pause != 0;
    ht_session_ctx* ctx = as_ctx(session);
    const auto apply = [want_pause, ctx](lt::torrent_handle h) {
      if (!h.is_valid()) return;
      if (want_pause) {
        // auto_managed 的种子会被队列管理器自动 resume，必须先清。
        h.unset_flags(lt::torrent_flags::auto_managed);
        h.pause();
      } else {
        // 用户显式恢复数据离线的种子 = 接受 libtorrent 按现状校验；解冻，
        // 之后的 resume 照常落盘（HBK-AUDIT-030）。
        ctx->offline_resume_frozen.erase(best_hash_hex(h.info_hashes()));
        h.set_flags(lt::torrent_flags::auto_managed);
        h.resume();
      }
    };
    const bool all = info_hash == nullptr || info_hash[0] == '\0';
    if (all) {
      for (lt::torrent_handle h : as_session(session)->get_torrents()) {
        apply(h);
      }
      return 1;
    }
    lt::torrent_handle h = find_torrent(as_session(session), info_hash);
    if (!h.is_valid()) return 0;
    apply(h);
    return 1;
  } catch (...) {
    return 0;
  }
}

HT_EXPORT int ht_set_torrent_upload_blocked(void* session,
                                            const char* info_hash,
                                            int blocked) {
  if (session == nullptr || info_hash == nullptr || info_hash[0] == '\0') {
    return 0;
  }
  try {
    lt::torrent_handle h = find_torrent(as_session(session), info_hash);
    if (!h.is_valid()) return 0;
    // BUG-5160：只拦 payload（见 UploadGate），绝不用 per-torrent 限速 ——
    // 那会连握手 / request 一起饿死，下载随之永久卡住。
    const std::shared_ptr<UploadGate> gate = as_ctx(session)->upload_gate->find(h);
    if (!gate) return 0;
    const bool want = blocked != 0;
    gate->blocked.store(want);
    // 截停期间该种子最多占 1 个 unchoke 名额（0 在 libtorrent 里是「不限」）。
    h.set_max_uploads(want ? 1 : -1);
    return 1;
  } catch (...) {
    return 0;
  }
}

HT_EXPORT char* ht_add_magnet(void* session, const char* magnet_uri,
                              const char* save_path, int sequential) {
  if (session == nullptr) return json_error("session is null");
  if (magnet_uri == nullptr) return json_error("magnet_uri is null");
  try {
    lt::error_code ec;
    lt::add_torrent_params params = lt::parse_magnet_uri(magnet_uri, ec);
    if (ec) return json_error(std::string("bad magnet: ") + ec.message());
    return add_with_params(as_session(session), std::move(params), save_path,
                           sequential);
  } catch (const std::exception& e) {
    return json_error(e.what());
  } catch (...) {
    return json_error("unknown error in ht_add_magnet");
  }
}

HT_EXPORT char* ht_add_torrent_file(void* session, const char* torrent_path,
                                    const char* save_path, int sequential) {
  if (session == nullptr) return json_error("session is null");
  if (torrent_path == nullptr) return json_error("torrent_path is null");
  try {
    lt::error_code ec;
    auto ti = std::make_shared<lt::torrent_info>(std::string(torrent_path), ec);
    if (ec) return json_error(std::string("bad torrent file: ") + ec.message());
    lt::add_torrent_params params;
    params.ti = std::move(ti);
    return add_with_params(as_session(session), std::move(params), save_path,
                           sequential);
  } catch (const std::exception& e) {
    return json_error(e.what());
  } catch (...) {
    return json_error("unknown error in ht_add_torrent_file");
  }
}

HT_EXPORT char* ht_make_torrent(const char* content_path,
                                const char* out_torrent_path) {
  if (content_path == nullptr || out_torrent_path == nullptr) {
    return json_error("content_path/out_torrent_path is null");
  }
  try {
    lt::file_storage fs;
    lt::add_files(fs, content_path);
    if (fs.num_files() == 0) return json_error("no files under content_path");
    lt::create_torrent ct(fs);
    // set_piece_hashes 的第二参是内容父目录（file_storage 内是相对路径）。
    const std::filesystem::path parent =
        std::filesystem::u8path(content_path).parent_path();
    lt::error_code ec;
    lt::set_piece_hashes(ct, parent.u8string(), ec);
    if (ec) return json_error(std::string("hashing failed: ") + ec.message());

    std::vector<char> buf;
    lt::bencode(std::back_inserter(buf), ct.generate());
    std::ofstream out(std::filesystem::u8path(out_torrent_path),
                      std::ios::binary | std::ios::trunc);
    if (!out) return json_error("cannot open out_torrent_path for write");
    out.write(buf.data(), std::streamsize(buf.size()));
    out.close();
    if (!out) return json_error("failed writing torrent file");

    const lt::torrent_info ti(buf, lt::from_span);
    return json_ok_id(best_hash_hex(ti.info_hashes()));
  } catch (const std::exception& e) {
    return json_error(e.what());
  } catch (...) {
    return json_error("unknown error in ht_make_torrent");
  }
}

HT_EXPORT int ht_connect_peer(void* session, const char* info_hash,
                              const char* ip, int port) {
  if (session == nullptr || ip == nullptr || port <= 0 || port > 65535) {
    return 0;
  }
  try {
    lt::torrent_handle h = find_torrent(as_session(session), info_hash);
    if (!h.is_valid()) return 0;
    lt::error_code ec;
    const auto addr = lt::make_address(ip, ec);
    if (ec) return 0;
    // BUG-5628：只给 pex_encryption，**不带 pex_utp**。libtorrent 的默认
    // flags 含 pex_utp，而 update_peer 每次见到 pex_utp 都把该 peer 的
    // supports_utp 重新置 true —— 这会抵消 connect_failed 里「uTP 连不上
    // 就退回 TCP」的回退。[port] 是对方的 TCP 监听口；对方 UDP 被挪到别的
    // 端口时（BUG-2023 回退补丁），调用方每次重复 connect_peer 都把它拉回
    // 去拨一个不存在的 uTP 端点，超时后进 60 s 起步的重连退避，元数据 /
    // 下载就卡死。不带 pex_utp 时新 peer 仍默认先试 uTP，但失败后会正常
    // 落回 TCP，且重复调用不再撤销这次回退。
    h.connect_peer(lt::tcp::endpoint(addr, std::uint16_t(port)),
                   lt::peer_source_flags_t{}, lt::pex_encryption);
    return 1;
  } catch (...) {
    return 0;
  }
}

HT_EXPORT char* ht_list_torrents(void* session) {
  if (session == nullptr) return dup_string("[]");
  try {
    settle_deferred_trackers(as_ctx(session));
    std::string out = "[";
    bool first = true;
    for (const lt::torrent_handle& h : as_session(session)->get_torrents()) {
      if (!h.is_valid()) continue;
      const lt::torrent_status st = h.status();
      if (!first) out += ',';
      first = false;
      out += '{';
      append_json_str_field(out, "id", best_hash_hex(st.info_hashes));
      out += ',';
      append_json_str_field(out, "name", st.name);
      out += ",\"progress\":" + std::to_string(st.progress);
      out += ',';
      append_json_str_field(out, "state", state_label(st));
      out += ',';
      append_json_str_field(out, "save_path", st.save_path);
      out += ',';
      append_json_str_field(out, "content_path", content_path_of(st, h));
      out += ",\"total\":" + std::to_string(st.total_wanted);
      out += ",\"done\":" + std::to_string(st.total_wanted_done);
      // 元数据未就绪时 total_wanted=0，剩余量未知 → -1（Dart 侧不当完成）。
      const std::int64_t left =
          st.has_metadata ? st.total_wanted - st.total_wanted_done
                          : std::int64_t(-1);
      out += ",\"left\":" + std::to_string(left);
      out += ",\"down_rate\":" + std::to_string(st.download_payload_rate);
      out += ",\"up_rate\":" + std::to_string(st.upload_payload_rate);
      // 累计上传/下载字节（做种时长/分享率上限判定，见 Dart 侧 host tick）。
      out += ",\"uploaded\":" + std::to_string(st.all_time_upload);
      out += ",\"downloaded\":" + std::to_string(st.all_time_download);
      out += ",\"num_peers\":" + std::to_string(st.num_peers);
      // TODO-2482 详情批次：连接拆分 + swarm scrape + 引擎侧暂停 + 时长。
      out += ",\"num_seeds\":" + std::to_string(st.num_seeds);
      out += ",\"num_connections\":" + std::to_string(st.num_connections);
      out += ",\"num_complete\":" + std::to_string(st.num_complete);
      out += ",\"num_incomplete\":" + std::to_string(st.num_incomplete);
      const bool paused = bool(st.flags & lt::torrent_flags::paused);
      out += std::string(",\"is_paused\":") + (paused ? "true" : "false");
      out += ",\"active_duration\":" +
             std::to_string(std::int64_t(st.active_duration.count()));
      out += ",\"seeding_duration\":" +
             std::to_string(std::int64_t(st.seeding_duration.count()));
      out += ",\"finished_duration\":" +
             std::to_string(std::int64_t(st.finished_duration.count()));
      out += std::string(",\"has_metadata\":") +
             (st.has_metadata ? "true" : "false");
      out += std::string(",\"is_private\":") +
             (is_private_torrent(h) ? "true" : "false");
      out += std::string(",\"is_finished\":") +
             (st.is_finished ? "true" : "false");
      out += std::string(",\"is_seeding\":") +
             (st.is_seeding ? "true" : "false");
      const bool sequential =
          bool(st.flags & lt::torrent_flags::sequential_download);
      out += std::string(",\"sequential\":") + (sequential ? "true" : "false");
      out += '}';
    }
    out += ']';
    return dup_string(out);
  } catch (const std::exception& e) {
    return json_error(e.what());
  } catch (...) {
    return json_error("unknown error in ht_list_torrents");
  }
}

HT_EXPORT char* ht_torrent_files(void* session, const char* info_hash) {
  if (session == nullptr) return json_error("session is null");
  try {
    lt::torrent_handle h = find_torrent(as_session(session), info_hash);
    if (!h.is_valid()) return json_error("torrent not found");
    std::shared_ptr<const lt::torrent_info> ti = h.torrent_file();
    if (!ti) return json_error("no metadata");
    const std::vector<std::int64_t> done =
        h.file_progress(lt::torrent_handle::piece_granularity);
    std::string out = "{\"ok\":true,\"files\":[";
    const lt::file_storage& fs = ti->files();
    for (int i = 0; i < ti->num_files(); ++i) {
      const lt::file_index_t idx(i);
      if (i > 0) out += ',';
      out += "{\"index\":" + std::to_string(i) + ',';
      append_json_str_field(out, "path", fs.file_path(idx));
      out += ",\"size\":" + std::to_string(fs.file_size(idx));
      const std::int64_t d =
          i < int(done.size()) ? done[std::size_t(i)] : std::int64_t(0);
      out += ",\"done\":" + std::to_string(d);
      out += '}';
    }
    out += "]}";
    return dup_string(out);
  } catch (const std::exception& e) {
    return json_error(e.what());
  } catch (...) {
    return json_error("unknown error in ht_torrent_files");
  }
}

HT_EXPORT char* ht_torrent_pieces(void* session, const char* info_hash) {
  if (session == nullptr) return json_error("session is null");
  try {
    lt::torrent_handle h = find_torrent(as_session(session), info_hash);
    if (!h.is_valid()) return json_error("torrent not found");
    const lt::torrent_status st = h.status();
    if (!st.has_metadata) return json_error("no metadata");
    std::string have;
    have.reserve(std::size_t(st.pieces.size()));
    for (int i = 0; i < st.pieces.size(); ++i) {
      have += st.pieces[lt::piece_index_t(i)] ? '1' : '0';
    }
    std::string out = "{\"ok\":true,\"num_pieces\":";
    out += std::to_string(st.pieces.size());
    out += ",\"have\":\"" + have + "\"}";
    return dup_string(out);
  } catch (const std::exception& e) {
    return json_error(e.what());
  } catch (...) {
    return json_error("unknown error in ht_torrent_pieces");
  }
}

HT_EXPORT char* ht_poll_piece_events(void* session) {
  if (session == nullptr) return dup_string("[]");
  try {
    ht_session_ctx* ctx = as_ctx(session);
    // 收割一次（会把非 piece 的 alert 分派进各自队列，不再静默丢弃），
    // 然后**取走**本队列：取走即清空，语义与改造前逐字节一致。
    drain_alerts(ctx);
    std::vector<PieceEvent> events;
    events.swap(ctx->pieces);
    std::string out = "[";
    bool first = true;
    for (const PieceEvent& e : events) {
      if (!first) out += ',';
      first = false;
      out += "{";
      append_json_str_field(out, "id", e.id);
      out += ",\"piece\":" + std::to_string(e.piece) + '}';
    }
    out += ']';
    return dup_string(out);
  } catch (const std::exception& e) {
    return json_error(e.what());
  } catch (...) {
    return json_error("unknown error in ht_poll_piece_events");
  }
}

HT_EXPORT int ht_set_piece_deadline(void* session, const char* info_hash,
                                    int piece, int deadline_ms) {
  if (session == nullptr || piece < 0) return 0;
  try {
    lt::torrent_handle h = find_torrent(as_session(session), info_hash);
    if (!h.is_valid()) return 0;
    h.set_piece_deadline(lt::piece_index_t(piece), deadline_ms);
    return 1;
  } catch (...) {
    return 0;
  }
}

HT_EXPORT int ht_apply_first_last_priority(void* session,
                                           const char* info_hash) {
  if (session == nullptr) return -1;
  try {
    lt::torrent_handle h = find_torrent(as_session(session), info_hash);
    if (!h.is_valid()) return -1;
    return apply_first_last_boost(h);
  } catch (...) {
    return -1;
  }
}

namespace {

// TODO-2482：把 libtorrent 的 peer flags 重映射成**本桥自定义的稳定位掩码**
// （契约见头文件 ht_torrent_peers 注释）。不直接导出 libtorrent 内部位值：
// 那是实现细节，上游挪位（历史上发生过，如 queued 废弃）会静默改变 wire
// 含义；这里逐位显式点名，桥的契约就钉死了。
std::uint32_t stable_peer_flags(const lt::peer_info& pi) {
  std::uint32_t out = 0;
  const auto put = [&](lt::peer_flags_t bit, int shift) {
    if (pi.flags & bit) out |= std::uint32_t(1) << shift;
  };
  put(lt::peer_info::interesting, 0);
  put(lt::peer_info::choked, 1);
  put(lt::peer_info::remote_interested, 2);
  put(lt::peer_info::remote_choked, 3);
  put(lt::peer_info::supports_extensions, 4);
  put(lt::peer_info::outgoing_connection, 5);
  put(lt::peer_info::handshake, 6);
  put(lt::peer_info::connecting, 7);
  put(lt::peer_info::on_parole, 8);
  put(lt::peer_info::seed, 9);
  put(lt::peer_info::optimistic_unchoke, 10);
  put(lt::peer_info::snubbed, 11);
  put(lt::peer_info::upload_only, 12);
  put(lt::peer_info::endgame_mode, 13);
  put(lt::peer_info::holepunched, 14);
  put(lt::peer_info::utp_socket, 15);
  put(lt::peer_info::ssl_socket, 16);
  put(lt::peer_info::rc4_encrypted, 17);
  put(lt::peer_info::plaintext_encrypted, 18);
  return out;
}

// 同上：peer 来源位掩码（bit4 = fastResume，命名对齐 qb）。
std::uint32_t stable_peer_source(const lt::peer_info& pi) {
  std::uint32_t out = 0;
  const auto put = [&](lt::peer_source_flags_t bit, int shift) {
    if (pi.source & bit) out |= std::uint32_t(1) << shift;
  };
  put(lt::peer_info::tracker, 0);
  put(lt::peer_info::dht, 1);
  put(lt::peer_info::pex, 2);
  put(lt::peer_info::lsd, 3);
  put(lt::peer_info::resume_data, 4);
  put(lt::peer_info::incoming, 5);
  return out;
}

}  // namespace

HT_EXPORT char* ht_torrent_peers(void* session, const char* info_hash) {
  if (session == nullptr) return json_error("session is null");
  try {
    lt::torrent_handle h = find_torrent(as_session(session), info_hash);
    if (!h.is_valid()) return json_error("torrent not found");
    std::vector<lt::peer_info> peers;
    h.get_peer_info(peers);
    std::string out = "{\"ok\":true,\"peers\":[";
    bool first = true;
    for (const lt::peer_info& pi : peers) {
      if (!first) out += ',';
      first = false;
      out += '{';
      append_json_str_field(out, "ip", pi.ip.address().to_string());
      out += ",\"port\":" + std::to_string(pi.ip.port()) + ',';
      // peer_id：20 字节，前 8 字节常是 ASCII 客户端指纹（如 "-XL0012-"）；
      // 不可打印字节转 '.'，黑名单前缀匹配仍成立。
      std::string pid;
      pid.reserve(20);
      for (const char byte : pi.pid) {
        const unsigned char b = static_cast<unsigned char>(byte);
        pid += (b >= 0x20 && b < 0x7f) ? char(b) : '.';
      }
      append_json_str_field(out, "peer_id", pid);
      out += ',';
      append_json_str_field(out, "client", pi.client);
      out += ",\"progress\":" + std::to_string(pi.progress);
      out += ",\"total_upload\":" + std::to_string(pi.total_upload);
      out += ",\"total_download\":" + std::to_string(pi.total_download);
      out += ",\"up_speed\":" + std::to_string(pi.up_speed);
      out += ",\"down_speed\":" + std::to_string(pi.down_speed);
      out += std::string(",\"remote_interested\":") +
             (bool(pi.flags & lt::peer_info::remote_interested) ? "true"
                                                                : "false");
      // TODO-2482：详情页 Peers tab 的 flags/source 稳定位掩码。
      out += ",\"flags\":" + std::to_string(stable_peer_flags(pi));
      out += ",\"source\":" + std::to_string(stable_peer_source(pi));
      out += '}';
    }
    out += "]}";
    return dup_string(out);
  } catch (const std::exception& e) {
    return json_error(e.what());
  } catch (...) {
    return json_error("unknown error in ht_torrent_peers");
  }
}

namespace {

// "a.b.c.d/nn" / "x::y/nn" → 该 CIDR 段的 [first, last] 地址对；解析失败
// 返回 false。前缀缺省当 /32（v4）或 /128（v6）单地址。
bool cidr_range(const std::string& cidr, lt::address& first,
                lt::address& last) {
  std::string ip = cidr;
  int prefix = -1;
  const std::size_t slash = cidr.rfind('/');
  if (slash != std::string::npos) {
    ip = cidr.substr(0, slash);
    try {
      prefix = std::stoi(cidr.substr(slash + 1));
    } catch (...) {
      return false;
    }
  }
  lt::error_code ec;
  const lt::address addr = lt::make_address(ip, ec);
  if (ec) return false;
  if (addr.is_v4()) {
    if (prefix < 0 || prefix > 32) prefix = 32;
    const std::uint32_t base = addr.to_v4().to_uint();
    const std::uint32_t mask =
        prefix == 0 ? 0u : ~std::uint32_t(0) << (32 - prefix);
    first = boost::asio::ip::address_v4(base & mask);
    last = boost::asio::ip::address_v4((base & mask) | ~mask);
    return true;
  }
  if (prefix < 0 || prefix > 128) prefix = 128;
  auto bytes_first = addr.to_v6().to_bytes();
  auto bytes_last = bytes_first;
  for (int i = 0; i < 16; ++i) {
    const int bit_start = i * 8;
    if (prefix <= bit_start) {
      bytes_first[std::size_t(i)] = 0x00;
      bytes_last[std::size_t(i)] = 0xff;
    } else if (prefix < bit_start + 8) {
      const unsigned char mask =
          static_cast<unsigned char>(0xff << (bit_start + 8 - prefix));
      bytes_first[std::size_t(i)] &= mask;
      bytes_last[std::size_t(i)] |= static_cast<unsigned char>(~mask);
    }
  }
  first = boost::asio::ip::address_v6(bytes_first);
  last = boost::asio::ip::address_v6(bytes_last);
  return true;
}

// 换行分隔的 CIDR 列表 → 加进过滤表（命中 = blocked）。空行与解析不了的行跳过。
void add_blocked_cidrs(const char* cidrs, lt::ip_filter& filter) {
  if (cidrs == nullptr) return;
  std::istringstream lines{std::string(cidrs)};
  std::string line;
  while (std::getline(lines, line)) {
    const auto is_space = [](unsigned char c) { return std::isspace(c) != 0; };
    line.erase(line.begin(),
               std::find_if_not(line.begin(), line.end(), is_space));
    line.erase(std::find_if_not(line.rbegin(), line.rend(), is_space).base(),
               line.end());
    lt::address first, last;
    if (!line.empty() && cidr_range(line, first, last)) {
      filter.add_rule(first, last, lt::ip_filter::blocked);
    }
  }
}

}  // namespace

HT_EXPORT int ht_apply_ip_filter(void* session, const char* cidrs) {
  if (session == nullptr) return 0;
  try {
    lt::ip_filter filter;
    add_blocked_cidrs(cidrs, filter);
    as_session(session)->set_ip_filter(filter);
    return 1;
  } catch (...) {
    return 0;
  }
}

HT_EXPORT int ht_set_upload_blocklist(void* session, const char* cidrs) {
  if (session == nullptr) return 0;
  try {
    lt::ip_filter filter;
    add_blocked_cidrs(cidrs, filter);
    as_ctx(session)->upload_gate->replace_blocklist(std::move(filter));
    return 1;
  } catch (...) {
    return 0;
  }
}

HT_EXPORT int ht_remove_torrent(void* session, const char* info_hash,
                                int delete_files) {
  if (session == nullptr) return 0;
  try {
    lt::session* ses = as_session(session);
    lt::torrent_handle h = find_torrent(ses, info_hash);
    if (!h.is_valid()) return 0;
    as_ctx(session)->offline_resume_frozen.erase(
        best_hash_hex(h.info_hashes()));
    ses->remove_torrent(h, delete_files != 0 ? lt::session::delete_files
                                             : lt::remove_flags_t{});
    return 1;
  } catch (...) {
    return 0;
  }
}

HT_EXPORT char* ht_rename_file(void* session, const char* info_hash,
                               int file_index, const char* new_path,
                               int timeout_ms) {
  if (session == nullptr) return json_error("session is null");
  if (new_path == nullptr || *new_path == '\0') {
    return json_error("new_path is empty");
  }
  if (file_index < 0) return json_error("file_index is negative");
  try {
    ht_session_ctx* ctx = as_ctx(session);
    lt::torrent_handle h = find_torrent(&ctx->ses, info_hash);
    if (!h.is_valid()) return json_error("torrent not found");
    if (!h.torrent_file()) return json_error("no metadata");

    // 先把之前可能残留的回执清掉再发，避免读到上一次的结果。
    drain_alerts(ctx);
    if (!ctx->rename_op.arm(h, file_index)) {
      return json_error("previous rename is still pending");
    }
    h.rename_file(lt::file_index_t(file_index), std::string(new_path));
    if (!await_storage_op(ctx, ctx->rename_op, timeout_ms)) {
      return json_error("rename timed out");
    }
    if (!ctx->rename_op.ok) return json_error(ctx->rename_op.detail);
    std::string out = "{\"ok\":true,";
    append_json_str_field(out, "path", ctx->rename_op.detail);
    out += '}';
    return dup_string(out);
  } catch (const std::exception& e) {
    return json_error(e.what());
  } catch (...) {
    return json_error("unknown error in ht_rename_file");
  }
}

HT_EXPORT char* ht_move_storage(void* session, const char* info_hash,
                                const char* new_save_path, int timeout_ms) {
  if (session == nullptr) return json_error("session is null");
  if (new_save_path == nullptr || *new_save_path == '\0') {
    return json_error("new_save_path is empty");
  }
  try {
    ht_session_ctx* ctx = as_ctx(session);
    lt::torrent_handle h = find_torrent(&ctx->ses, info_hash);
    if (!h.is_valid()) return json_error("torrent not found");

    drain_alerts(ctx);
    if (!ctx->move_op.arm(h)) {
      return json_error("previous move is still pending");
    }
    // fail_if_exist：目标已有同名文件就**整体失败**，绝不覆盖用户数据、也绝不
    // 「跳过已存在的、搬走其余的」留下半个内容目录。用户拿到明确错误后自己决定
    // （libtorrent 的默认 always_replace_files 会直接覆盖，对用户数据太危险）。
    h.move_storage(std::string(new_save_path), lt::move_flags_t::fail_if_exist);
    if (!await_storage_op(ctx, ctx->move_op, timeout_ms)) {
      return json_error("move timed out");
    }
    if (!ctx->move_op.ok) return json_error(ctx->move_op.detail);
    // 存储已挪到新位置：旧 .resume 记的离线路径不再是真相（HBK-AUDIT-030）。
    ctx->offline_resume_frozen.erase(best_hash_hex(h.info_hashes()));
    std::string out = "{\"ok\":true,";
    append_json_str_field(out, "path", ctx->move_op.detail);
    out += '}';
    return dup_string(out);
  } catch (const std::exception& e) {
    return json_error(e.what());
  } catch (...) {
    return json_error("unknown error in ht_move_storage");
  }
}

HT_EXPORT char* ht_save_resume_data(void* session, const char* out_dir,
                                    int timeout_ms) {
  if (session == nullptr) return json_error("session is null");
  if (out_dir == nullptr || *out_dir == '\0') {
    return json_error("out_dir is empty");
  }
  try {
    ht_session_ctx* ctx = as_ctx(session);
    std::error_code fs_ec;
    std::filesystem::create_directories(
        std::filesystem::u8path(std::string(out_dir)), fs_ec);

    // BUG-5158：先把 libtorrent 内部队列里积压的 alert 收走。
    //
    // 只有调用方碰到 drain 的入口（本函数、改名 / 移动、piece 事件、会话
    // 状态）时 alert 才被取走；宿主平时每分钟才保存一次，期间 add_torrent /
    // state_changed / torrent_checked / piece_finished 全堆在 libtorrent 里。
    // libtorrent 按优先级给队列上限：normal 满 alert_queue_size（默认 2000）
    // 即丢，high 到 2 倍、critical（save_resume_data_alert 属此档）到 3 倍。
    // 种子一多（加回几千颗就有几千条 add_torrent + 成倍的状态 alert），队列
    // 早已顶到 critical 的上限，本轮回执一到就被丢，一颗都收不到 —— 复现：
    // 加 3000 颗后保存，saved=0 / timed_out=3000，白等满整个超时预算。
    drain_alerts(ctx);

    // 前一轮的残留（超时未收齐）不该算进本轮：清账再发。
    ctx->resumes.clear();
    ctx->resume_inflight.clear();
    ctx->resume_failed = 0;
    ctx->resume_receipts_dropped = false;

    // 待发队列：无元数据的种子（磁力刚加、还没拿到 info dict）存了也无法
    // 重建，libtorrent 会直接回 failed_alert —— 不发，省一轮等待。
    std::vector<lt::torrent_handle> queue;
    for (const lt::torrent_handle& h : ctx->ses.get_torrents()) {
      if (!h.is_valid()) continue;
      if (!h.torrent_file()) continue;
      // 数据离线冻结中：盘上的原 .resume 才是真相，不拿空位图覆盖它。
      if (ctx->offline_resume_frozen.count(best_hash_hex(h.info_hashes())) !=
          0) {
        continue;
      }
      queue.push_back(h);
    }

    // 在飞上限：每颗种子恰好产生一条回执。一口气全发出去时，回执数随种子数
    // 线性涨，超过 critical 档的余量（3 × alert_queue_size 减去同期别的
    // alert）就丢 —— 腾空队列只解决「开局已满」，解决不了「本轮自己挤爆」。
    // 在飞数钉在队列容量的四分之一以内（且 ≤ kMaxResumeInFlight），种子再多
    // 也挤不爆；按回执到达逐颗补发（滑动窗口），总耗时不因分批变长。
    const int queue_cap =
        ctx->ses.get_settings().get_int(lt::settings_pack::alert_queue_size);
    const std::size_t window =
        std::size_t(std::clamp(queue_cap / 4, 1, kMaxResumeInFlight));
    std::size_t next = 0;
    int reissued = 0;
    const auto issue = [](const lt::torrent_handle& h) {
      // save_info_dict：把 info dict 一并写进 resume，重启后磁力种子无需
      // 重新向 DHT/peer 取元数据即可直接续传/做种。
      h.save_resume_data(lt::torrent_handle::save_info_dict);
    };
    const auto top_up = [&]() {
      while (next < queue.size() && ctx->resume_inflight.size() < window) {
        const lt::torrent_handle& h = queue[next++];
        // 发之前种子可能已被移除；失效 handle 取不到 infohash，跳过即可
        // （它也不会再有 resume 可存）。
        if (!h.is_valid()) continue;
        const std::string id = best_hash_hex(h.info_hashes());
        if (!ctx->resume_inflight.emplace(id, h).second) continue;
        issue(h);
      }
    };
    top_up();

    const int budget_ms = timeout_ms > 0 ? timeout_ms : 5000;
    const std::chrono::steady_clock::time_point deadline =
        std::chrono::steady_clock::now() + std::chrono::milliseconds(budget_ms);
    while (!ctx->resume_inflight.empty()) {
      const std::chrono::steady_clock::time_point now =
          std::chrono::steady_clock::now();
      if (now >= deadline) break;
      // 等到有 alert 再收割（而不是 sleep 轮询猜）。返回 nullptr = 本段
      // 时间窗内无 alert，继续判超时。
      ctx->ses.wait_for_alert(
          std::chrono::duration_cast<lt::time_duration>(deadline - now));
      drain_alerts(ctx);
      if (ctx->resume_receipts_dropped) {
        // 队列仍然溢出过（窗口之外的 alert 洪峰），而且丢的里面有 resume
        // 回执：丢的是哪几颗无从得知，唯一确定的是它们都还挂在 inflight
        // 里。对挂着的全部补发一次；原回执若其实没丢，后到的重复件按
        // inflight 去重，不会多写。
        ctx->resume_receipts_dropped = false;
        for (const auto& entry : ctx->resume_inflight) {
          if (!entry.second.is_valid()) continue;
          issue(entry.second);
          reissued++;
        }
      }
      top_up();
    }

    int saved = 0;
    int write_failed = 0;
    for (const std::pair<std::string, std::vector<char>>& entry :
         ctx->resumes) {
      const std::filesystem::path target =
          std::filesystem::u8path(std::string(out_dir)) /
          std::filesystem::u8path(entry.first + ".resume");
      // 原子落盘：先写 .tmp 再 rename，避免断电/崩溃留半个 resume 文件
      // （半个文件会让下次启动整个种子加不回来）。
      const std::filesystem::path tmp =
          std::filesystem::path(target).concat(".tmp");
      {
        std::ofstream os(tmp, std::ios::binary | std::ios::trunc);
        if (!os) {
          write_failed++;
          continue;
        }
        os.write(entry.second.data(),
                 static_cast<std::streamsize>(entry.second.size()));
        if (!os) {
          write_failed++;
          continue;
        }
      }
      std::error_code ren_ec;
      std::filesystem::rename(tmp, target, ren_ec);
      if (ren_ec) {
        write_failed++;
        std::error_code rm_ec;
        std::filesystem::remove(tmp, rm_ec);
        continue;
      }
      saved++;
    }
    const int alert_failed = ctx->resume_failed;
    // 超时 = 发了没等到回执的 + 窗口没轮到、根本没发出去的。
    const int pending_left =
        int(ctx->resume_inflight.size()) + int(queue.size() - next);
    ctx->resumes.clear();
    ctx->resume_inflight.clear();
    ctx->resume_failed = 0;
    ctx->resume_receipts_dropped = false;

    std::string out = "{\"ok\":true,\"saved\":";
    out += std::to_string(saved);
    out += ",\"failed\":";
    out += std::to_string(alert_failed + write_failed);
    out += ",\"timed_out\":";
    out += std::to_string(pending_left);
    out += ",\"reissued\":";
    out += std::to_string(reissued);
    out += '}';
    return dup_string(out);
  } catch (const std::exception& e) {
    return json_error(e.what());
  } catch (...) {
    return json_error("unknown error in ht_save_resume_data");
  }
}

// HBK-AUDIT-030：resume 声称持有的数据此刻是否真的可达。save_path 必须是
// 目录，且（有元数据时）至少一个非空、非 pad 的种子文件在盘上——与 libtorrent
// 自己的 has_any_file 同口径；改过名的文件按 renamed_files 的路径找（相对
// save_path，或绝对路径）。盘 / 网络挂载不在而空挂载点目录还在时，目录检查
// 能过、文件检查不过。没有元数据（理论上不会：持有数据就必然有 info dict）
// 只能以目录为准。
static bool resume_data_reachable(const lt::add_torrent_params& params) {
  std::error_code ec;
  const std::filesystem::path root = std::filesystem::u8path(params.save_path);
  if (!std::filesystem::is_directory(root, ec)) return false;
  if (!params.ti || !params.ti->is_valid()) return true;
  const lt::file_storage& fs = params.ti->files();
  for (const lt::file_index_t i : fs.file_range()) {
    if (fs.pad_file_at(i) || fs.file_size(i) <= 0) continue;
    std::filesystem::path path;
    const auto renamed = params.renamed_files.find(i);
    if (renamed != params.renamed_files.end()) {
      const std::filesystem::path name =
          std::filesystem::u8path(renamed->second);
      path = name.is_absolute() ? name : root / name;
    } else {
      path = std::filesystem::u8path(fs.file_path(i, params.save_path));
    }
    std::error_code file_ec;
    if (std::filesystem::is_regular_file(path, file_ec)) return true;
  }
  return false;
}

HT_EXPORT char* ht_load_resume_dir(void* session, const char* dir) {
  if (session == nullptr) return json_error("session is null");
  if (dir == nullptr || *dir == '\0') return json_error("dir is empty");
  try {
    ht_session_ctx* ctx = as_ctx(session);
    lt::session* ses = &ctx->ses;
    const std::filesystem::path root =
        std::filesystem::u8path(std::string(dir));
    std::error_code exists_ec;
    if (!std::filesystem::exists(root, exists_ec)) {
      // 首次运行没有 resume 目录是正常态，不是错误。
      return dup_string("{\"ok\":true,\"added\":0,\"failed\":0,\"ids\":[]}");
    }
    int added = 0;
    int failed = 0;
    std::string ids;
    std::error_code iter_ec;
    for (const std::filesystem::directory_entry& entry :
         std::filesystem::directory_iterator(root, iter_ec)) {
      if (iter_ec) break;
      if (!entry.is_regular_file()) continue;
      if (entry.path().extension() != ".resume") continue;
      std::ifstream is(entry.path(), std::ios::binary);
      if (!is) {
        failed++;
        continue;
      }
      const std::vector<char> buf((std::istreambuf_iterator<char>(is)),
                                  std::istreambuf_iterator<char>());
      if (buf.empty()) {
        failed++;
        continue;
      }
      lt::error_code ec;
      lt::add_torrent_params params = lt::read_resume_data(buf, ec);
      if (ec) {
        failed++;
        continue;
      }
      // 与 add_with_params 同一语义：本引擎的 add = 「开始跑」。resume 里
      // 存的 paused 旗标必须清掉，否则加回来是暂停态，既不续传也不做种。
      //
      // BUG-5161 例外：resume 声称持有数据、而 save_path 此刻不存在（盘未
      // 挂载 / 网络盘未重连 / 目录被挪走）。照常开跑的话 libtorrent 拒掉
      // fast-resume 后在空路径上全检得 0 片（torrent.cpp on_resume_data_checked
      // → start_checking），周期快照随即把「全长全 0」位图写回 .resume；
      // 而全 0 位图下次加载时无片可核、fast-resume 被直接接受，路径回来也
      // 永不再校验，从 0% 重下。保持暂停（并清 auto_managed，免得队列管理
      // 器自动 resume）则不会开始全检，期间写出的是空位图，下次路径可达时
      // libtorrent 对已有文件做全量校验，进度原样找回。
      //
      // HBK-AUDIT-030：只看 save_path 目录在不在不够——盘 / 网络挂载不在时
      // 空挂载点目录往往还在。判据改成「真实数据可达」：resume 持有数据时，
      // 至少要有一个种子文件在盘上（与 libtorrent has_any_file 同口径）。
      // 不可达的种子还要冻结 resume（见 ht_session_ctx::offline_resume_frozen），
      // 否则暂停期间写出的空位图会在下次启动时把它重新放出来。
      const bool holds_data =
          !params.have_pieces.none_set() ||
          bool(params.flags & lt::torrent_flags::seed_mode);
      const bool data_offline =
          holds_data && !resume_data_reachable(params);
      if (data_offline) {
        params.flags |= lt::torrent_flags::paused;
        params.flags &= ~lt::torrent_flags::auto_managed;
      } else {
        params.flags &= ~lt::torrent_flags::paused;
      }
      // BUG-1293：旧版本把「关上传」误写成置 upload_mode（实际语义是停止
      // 下载），已升级用户的 resume 里可能带着残留 flag，加载时一律治愈。
      params.flags &= ~lt::torrent_flags::upload_mode;
      // BUG-5160：旧版本单种子停上传用 set_upload_limit(1)，随 fastResume 落盘
      // 后种子一加载就饿死。本桥没有任何 per-torrent 限速功能（限速只走会话
      // 级 ht_apply_limits），所以 resume 里的单种子限速一律是那条 bug 的残留，
      // 清掉；截停意图由宿主首轮 sweep 经 ht_set_torrent_upload_blocked 重下。
      params.upload_limit = -1;
      lt::error_code add_ec;
      lt::torrent_handle h = ses->add_torrent(std::move(params), add_ec);
      if ((add_ec && add_ec != lt::errors::duplicate_torrent) ||
          !h.is_valid()) {
        failed++;
        continue;
      }
      const std::string id = best_hash_hex(h.info_hashes());
      if (data_offline) {
        ctx->offline_resume_frozen.insert(id);
      } else {
        ctx->offline_resume_frozen.erase(id);
      }
      if (added > 0) ids += ',';
      ids += '"';
      append_json_escaped(ids, id);
      ids += '"';
      added++;
    }
    std::string out = "{\"ok\":true,\"added\":";
    out += std::to_string(added);
    out += ",\"failed\":";
    out += std::to_string(failed);
    out += ",\"ids\":[" + ids + "]}";
    return dup_string(out);
  } catch (const std::exception& e) {
    return json_error(e.what());
  } catch (...) {
    return json_error("unknown error in ht_load_resume_dir");
  }
}

// ── TODO-2482：任务详情批次 ─────────────────────────────────────────

HT_EXPORT char* ht_torrent_trackers(void* session, const char* info_hash) {
  if (session == nullptr) return json_error("session is null");
  try {
    lt::torrent_handle h = find_torrent(as_session(session), info_hash);
    if (!h.is_valid()) return json_error("torrent not found");
    const std::vector<lt::announce_entry> trackers = h.trackers();
    std::string out = "{\"ok\":true,\"trackers\":[";
    bool first = true;
    for (const lt::announce_entry& ae : trackers) {
      if (!first) out += ',';
      first = false;
      // 逐 endpoint（多网卡）× 协议（v1/v2）聚合：working 取「任一成功」、
      // fails/scrape 取最大、错误文本取首个非空 —— 详情页要的是「这个
      // tracker 整体好不好使」，不是逐 socket 的调试细节。
      bool working = false;
      bool updating = false;
      int fails = 0;
      int scrape_complete = -1;
      int scrape_incomplete = -1;
      int scrape_downloaded = -1;
      std::string last_error;
      std::string message;
      for (const lt::announce_endpoint& ep : ae.endpoints) {
        for (const lt::protocol_version v :
             {lt::protocol_version::V1, lt::protocol_version::V2}) {
          const lt::announce_infohash& ih = ep.info_hashes[v];
          // start_sent = 至少成功 announce 过一次；无错且不在失败计数中
          // 才算「当前工作」。从未联系过的协议槽（纯 v1 种子的 v2 槽）
          // start_sent 恒 false，自然不计入。
          if (ih.start_sent && ih.fails == 0 && !ih.last_error) working = true;
          if (ih.updating) updating = true;
          fails = std::max(fails, int(ih.fails));
          scrape_complete = std::max(scrape_complete, ih.scrape_complete);
          scrape_incomplete = std::max(scrape_incomplete, ih.scrape_incomplete);
          scrape_downloaded = std::max(scrape_downloaded, ih.scrape_downloaded);
          if (last_error.empty() && ih.last_error) {
            last_error = ih.last_error.message();
          }
          if (message.empty()) message = ih.message;
        }
      }
      out += '{';
      append_json_str_field(out, "url", ae.url);
      out += ",\"tier\":" + std::to_string(int(ae.tier));
      out += std::string(",\"working\":") + (working ? "true" : "false");
      out += std::string(",\"updating\":") + (updating ? "true" : "false");
      out += ",\"fails\":" + std::to_string(fails);
      out += ',';
      append_json_str_field(out, "last_error", last_error);
      out += ',';
      append_json_str_field(out, "message", message);
      out += ",\"scrape_complete\":" + std::to_string(scrape_complete);
      out += ",\"scrape_incomplete\":" + std::to_string(scrape_incomplete);
      out += ",\"scrape_downloaded\":" + std::to_string(scrape_downloaded);
      out += '}';
    }
    out += "]}";
    return dup_string(out);
  } catch (const std::exception& e) {
    return json_error(e.what());
  } catch (...) {
    return json_error("unknown error in ht_torrent_trackers");
  }
}

HT_EXPORT int ht_add_trackers(void* session, const char* info_hash,
                              const char* tracker_urls) {
  if (session == nullptr || info_hash == nullptr || tracker_urls == nullptr) {
    return -1;
  }
  try {
    ht_session_ctx* ctx = as_ctx(session);
    lt::torrent_handle h = find_torrent(&ctx->ses, info_hash);
    if (!h.is_valid()) return -1;

    std::vector<std::string> urls;
    std::string input(tracker_urls);
    std::size_t start = 0;
    while (start <= input.size()) {
      const std::size_t end = input.find('\n', start);
      std::string url = input.substr(
          start, end == std::string::npos ? std::string::npos : end - start);
      if (!url.empty() && url.back() == '\r') url.pop_back();
      if (!url.empty() && std::find(urls.begin(), urls.end(), url) == urls.end()) {
        urls.push_back(std::move(url));
      }
      if (end == std::string::npos) break;
      start = end + 1;
    }

    // 判据见 is_private_torrent。元数据未到 = 还不知道私有与否，绝不先加：
    // 挂起，元数据到了再判（settle_deferred_trackers）。
    if (!has_metadata(h)) {
      for (auto& entry : ctx->deferred_trackers) {
        if (entry.first == h) {
          for (std::string& url : urls) {
            if (std::find(entry.second.begin(), entry.second.end(), url) ==
                entry.second.end()) {
              entry.second.push_back(std::move(url));
            }
          }
          return HT_TRACKERS_DEFERRED;
        }
      }
      ctx->deferred_trackers.emplace_back(h, std::move(urls));
      return HT_TRACKERS_DEFERRED;
    }
    if (is_private_torrent(h)) return HT_TRACKERS_PRIVATE;
    return append_trackers(h, urls);
  } catch (...) {
    return -1;
  }
}

// BUG-2950：运行期补 DHT 节点。fake-ip DNS（Clash TUN 等）下建号时的引导点
// 主机名全被解析成 198.18.x.x 假地址，路由表永远 0 节点；Dart 侧经 DoH 拿到
// 真实 IP 后从这里直接喂给 DHT（lt::session::add_dht_node，不改建号时的
// 引导点设置）。[nodes] 以 \n 分隔，每行 "host:port"（IPv4 / 主机名，IPv6
// 写成 "[addr]:port"），port 必须在 1..65535，非法行跳过。返回成功添加的
// 条数（>=0）；session 为空或抛异常返回 -1。
HT_EXPORT int ht_add_dht_nodes(void* session, const char* nodes) {
  if (session == nullptr) return -1;
  if (nodes == nullptr) return 0;
  try {
    lt::session* ses = as_session(session);
    int added = 0;
    const std::string input(nodes);
    std::size_t start = 0;
    while (start <= input.size()) {
      const std::size_t end = input.find('\n', start);
      std::string line = input.substr(
          start, end == std::string::npos ? std::string::npos : end - start);
      while (!line.empty() &&
             std::isspace(static_cast<unsigned char>(line.back()))) {
        line.pop_back();
      }
      while (!line.empty() &&
             std::isspace(static_cast<unsigned char>(line.front()))) {
        line.erase(line.begin());
      }
      const std::size_t colon = line.rfind(':');
      if (colon != std::string::npos && colon > 0 &&
          colon + 1 < line.size()) {
        std::string host = line.substr(0, colon);
        const std::string port_text = line.substr(colon + 1);
        if (host.size() >= 2 && host.front() == '[' && host.back() == ']') {
          host = host.substr(1, host.size() - 2);
        }
        bool digits = port_text.size() <= 5;
        for (const char c : port_text) {
          if (c < '0' || c > '9') digits = false;
        }
        const int port = digits ? std::atoi(port_text.c_str()) : 0;
        if (!host.empty() && port > 0 && port <= 65535) {
          ses->add_dht_node(std::make_pair(host, port));
          ++added;
        }
      }
      if (end == std::string::npos) break;
      start = end + 1;
    }
    return added;
  } catch (...) {
    return -1;
  }
}

HT_EXPORT char* ht_get_file_priorities(void* session, const char* info_hash) {
  if (session == nullptr) return json_error("session is null");
  try {
    lt::torrent_handle h = find_torrent(as_session(session), info_hash);
    if (!h.is_valid()) return json_error("torrent not found");
    if (!h.torrent_file()) return json_error("no metadata");
    const std::vector<lt::download_priority_t> priorities =
        h.get_file_priorities();
    std::string out = "{\"ok\":true,\"priorities\":[";
    for (std::size_t i = 0; i < priorities.size(); ++i) {
      if (i > 0) out += ',';
      out += std::to_string(int(static_cast<std::uint8_t>(priorities[i])));
    }
    out += "]}";
    return dup_string(out);
  } catch (const std::exception& e) {
    return json_error(e.what());
  } catch (...) {
    return json_error("unknown error in ht_get_file_priorities");
  }
}

HT_EXPORT char* ht_get_piece_priorities(void* session, const char* info_hash) {
  if (session == nullptr) return json_error("session is null");
  try {
    lt::torrent_handle h = find_torrent(as_session(session), info_hash);
    if (!h.is_valid()) return json_error("torrent not found");
    if (!h.torrent_file()) return json_error("no metadata");
    const std::vector<lt::download_priority_t> priorities =
        h.get_piece_priorities();
    std::string out = "{\"ok\":true,\"priorities\":[";
    for (std::size_t i = 0; i < priorities.size(); ++i) {
      if (i > 0) out += ',';
      out += std::to_string(int(static_cast<std::uint8_t>(priorities[i])));
    }
    out += "]}";
    return dup_string(out);
  } catch (const std::exception& e) {
    return json_error(e.what());
  } catch (...) {
    return json_error("unknown error in ht_get_piece_priorities");
  }
}

HT_EXPORT int ht_set_file_priority(void* session, const char* info_hash,
                                   int file_index, int priority) {
  if (session == nullptr || file_index < 0 || priority < 0 || priority > 7) {
    return 0;
  }
  try {
    lt::torrent_handle h = find_torrent(as_session(session), info_hash);
    if (!h.is_valid()) return 0;
    std::shared_ptr<const lt::torrent_info> ti = h.torrent_file();
    if (!ti) return 0;
    if (file_index >= ti->num_files()) return 0;
    ht_session_ctx* ctx = as_ctx(session);
    const std::uint64_t seen = ctx->file_prio_events;
    h.file_priority(lt::file_index_t(file_index),
                    lt::download_priority_t(std::uint8_t(priority)));
    // TODO-2526：libtorrent 2.x 的文件优先级经**磁盘线程**异步落地，随后
    // 才重算该文件覆盖的 piece 优先级、把首尾提优（起播优化）冲掉；完成
    // 回执是 file_prio_alert，drain_alerts 收到它时重放提优（那是「重算
    // 已发生」的唯一可靠信号 —— 写完立即重放会先落地、再被重算覆盖，
    // 实测顺序如此）。这里有界等待回执，保证本函数返回时重放已排队，
    // 不依赖调用方之后是否轮询某个会收割 alert 的入口。
    //
    // 预算 1s 而不是更长：正常回执毫秒级；但 libtorrent 契约（alert_types
    // 的 file_prio_alert 注释）写明磁盘操作**失败时不发本 alert**、改发
    // file_error_alert —— 该路径必吃满预算，而本调用跑在 UI isolate 上，
    // 长预算就是长冻结（BUG-1285 同型教训）。超时本就非致命：优先级已
    // 写入，重放由后续任意收割（详情页秒级轮询）兜底。
    //
    // 释放条件是**全局**计数器 file_prio_events，不按种子配对：多种子并发
    // 改优先级时 A 的回执会提前放行 B 的调用 —— 后果与超时路径相同（B 的
    // 重放由后续 drain 兜底），且 Dart 侧同 isolate 同步 FFI 天然串行，
    // 不为不存在的并发建 per-torrent 回执簿。
    const std::chrono::steady_clock::time_point deadline =
        std::chrono::steady_clock::now() + std::chrono::milliseconds(1000);
    while (ctx->file_prio_events == seen) {
      const std::chrono::steady_clock::time_point now =
          std::chrono::steady_clock::now();
      if (now >= deadline) break;
      ctx->ses.wait_for_alert(
          std::chrono::duration_cast<lt::time_duration>(deadline - now));
      drain_alerts(ctx);
    }
    return 1;
  } catch (...) {
    return 0;
  }
}

HT_EXPORT char* ht_session_status(void* session) {
  if (session == nullptr) return json_error("session is null");
  try {
    ht_session_ctx* ctx = as_ctx(session);
    // 发出统计请求（回执异步）后只收割已到的 alert —— 本函数**不等待**
    // （同步等会卡 UI isolate）。dht_nodes 首轮 -1、下一轮即有值；速率要到
    // **第三轮**才有值：首轮回执未到、第二轮收割到首个采样只够建基线，
    // 第三轮才差分得出（契约见头文件）。
    ctx->ses.post_session_stats();
    drain_alerts(ctx);
    const lt::settings_pack sp = ctx->ses.get_settings();
    const bool dht_running = ctx->ses.is_dht_running();
    std::string out = "{\"ok\":true";
    const int tcp_port = int(ctx->ses.listen_port());
    out += ",\"listen_port\":" + std::to_string(tcp_port);
    // BUG-5628：与 listen_port 同一监听地址上的 UDP（uTP / DHT）端口；
    // 尚未收到 listen alert 或该地址没有 UDP 监听时为 0。
    int udp_port = 0;
    for (const auto& [key, port] : ctx->listen_ports) {
      if (key.second != int(lt::socket_type_t::tcp) || port != tcp_port) {
        continue;
      }
      const auto it = ctx->listen_ports.find(
          {key.first, int(lt::socket_type_t::utp)});
      if (it != ctx->listen_ports.end()) {
        udp_port = it->second;
        break;
      }
    }
    out += ",\"udp_port\":" + std::to_string(udp_port);
    out += std::string(",\"dht_running\":") +
           (dht_running ? "true" : "false");
    // DHT 关着时指标不再更新，报 0 而不是残留的旧节点数（-1 仍表示未采样）。
    const int dht_nodes =
        (!dht_running && ctx->dht_nodes > 0) ? 0 : ctx->dht_nodes;
    out += ",\"dht_nodes\":" + std::to_string(dht_nodes);
    out += std::string(",\"lsd_enabled\":") +
           (sp.get_bool(lt::settings_pack::enable_lsd) ? "true" : "false");
    out += std::string(",\"upnp_enabled\":") +
           (sp.get_bool(lt::settings_pack::enable_upnp) ? "true" : "false");
    out += std::string(",\"natpmp_enabled\":") +
           (sp.get_bool(lt::settings_pack::enable_natpmp) ? "true" : "false");
    // HBK-AUDIT-030 诊断：上传闸登记表项数（应恒等于种子数）与数据离线
    // 冻结 resume 的种子数。
    out += ",\"upload_gates\":" + std::to_string(ctx->upload_gate->size());
    out += ",\"offline_resume_frozen\":" +
           std::to_string(ctx->offline_resume_frozen.size());
    out += ",\"active_downloads\":" +
           std::to_string(sp.get_int(lt::settings_pack::active_downloads));
    out += ",\"active_seeds\":" +
           std::to_string(sp.get_int(lt::settings_pack::active_seeds));
    // 本桥建 session 一律带默认插件（含 ut_pex），无运行时开关。
    out += ",\"pex_enabled\":true";
    out += ",\"down_rate\":" + std::to_string(ctx->down_rate);
    out += ",\"up_rate\":" + std::to_string(ctx->up_rate);
    out += ",\"port_mappings\":[";
    bool first = true;
    for (const auto& entry : ctx->portmaps) {
      if (!first) out += ',';
      first = false;
      const int transport = entry.first.first;
      const int protocol = entry.first.second;
      out += '{';
      append_json_str_field(
          out, "transport",
          transport == int(lt::portmap_transport::upnp) ? "upnp" : "natpmp");
      out += ',';
      const char* proto_label =
          protocol == int(lt::portmap_protocol::tcp)
              ? "tcp"
              : (protocol == int(lt::portmap_protocol::udp) ? "udp" : "");
      append_json_str_field(out, "protocol", proto_label);
      out += ",\"external_port\":" + std::to_string(entry.second.external_port);
      out += std::string(",\"ok\":") + (entry.second.ok ? "true" : "false");
      out += ',';
      append_json_str_field(out, "error", entry.second.error);
      out += '}';
    }
    out += "]}";
    return dup_string(out);
  } catch (const std::exception& e) {
    return json_error(e.what());
  } catch (...) {
    return json_error("unknown error in ht_session_status");
  }
}

HT_EXPORT void ht_free_string(char* s) {
  std::free(s);
}

}  // extern "C"
