// CI 走 `--config Release`，MSVC 在该配置下定义 NDEBUG，裸 assert 会被整条编译掉，
// 于是这个测试无论断言对不对都恒绿——与 BUG-1157「零测试执行伪装成通过」同一族。
// 必须在任何 include 之前撤销它。守卫：tests/assert_liveness_guard_test.py
#undef NDEBUG

#include <fstream>
#include <sstream>
#include <string>
#include <vector>

#include "luna_text_selector.h"

std::vector<std::string> Split(const std::string& value) {
  std::vector<std::string> fields;
  std::stringstream stream(value);
  std::string field;
  while (std::getline(stream, field, '\t')) fields.push_back(field);
  return fields;
}

int main(int argc, char** argv) {
  {
    if (!fushi_voice_hook::LunaTextRequiresExactThreadContext("typemoon") ||
        !fushi_voice_hook::LunaTextRequiresExactThreadContext(
            "GetGlyphOutlineA") ||
        !fushi_voice_hook::LunaTextRequiresExactThreadContext(
            "GetGlyphOutlineW") ||
        !fushi_voice_hook::LunaTextRequiresExactThreadContext("TextOutA") ||
        !fushi_voice_hook::LunaTextRequiresExactThreadContext("ExtTextOutW") ||
        !fushi_voice_hook::LunaTextRequiresExactThreadContext("DrawTextA") ||
        !fushi_voice_hook::LunaTextRequiresExactThreadContext(
            "MultiByteToWideChar") ||
        !fushi_voice_hook::LunaTextRequiresExactThreadContext(
            "GdipDrawString") ||
        !fushi_voice_hook::LunaTextRequiresExactThreadContext(
            "UserHook0", L"HQN@0:GDI32.dll:GetGlyphOutlineA") ||
        !fushi_voice_hook::LunaTextRequiresExactThreadContext(
            "UserHook0", L"HS4@0:gdi32full.dll:TextOutA") ||
        !fushi_voice_hook::LunaTextRequiresExactThreadContext(
            "UserHook0", L"H@0:d3dx9_43.dll:D3DXCreateFontA") ||
        fushi_voice_hook::LunaTextRequiresExactThreadContext(
            "EmbedKrkrZ", L"HB0@4A1C30:krkr.exe") ||
        fushi_voice_hook::LunaTextRequiresExactThreadContext(
            "SiglusEngine", L"HSN4@77A0:SiglusEngine.exe") ||
        fushi_voice_hook::LunaTextRequiresExactThreadContext(
            "UserHook0", L"HSX0:0@512BF:WA2.exe") ||
        fushi_voice_hook::LunaTextRequiresExactThreadContext(
            "CustomDll", L"H@1234:myengine.dll") ||
        fushi_voice_hook::LunaTextRequiresExactThreadContext(nullptr)) {
      return 52;
    }
  }
  {
    const std::wstring escaped =
        L"first\\nsecond\u00a5nthird\uffe5nfourth\\r\\nfifth%r"
        L"#ff8A00;\u30b3\u30b9\u30d7\u30ec%p-1;\u2500%p;\u2500";
    const std::wstring normalized =
        fushi_voice_hook::LunaNormalizeMagesControls(
            escaped.c_str(), static_cast<int>(escaped.size()), true);
    if (normalized !=
        L"first\nsecond\nthird\nfourth\nfifth\n\u30b3\u30b9\u30d7\u30ec\u2500\u2500") {
      return 49;
    }
    if (fushi_voice_hook::LunaNormalizeMagesControls(
            escaped.c_str(), static_cast<int>(escaped.size()), false) !=
        escaped) {
      return 50;
    }
    const std::wstring malformed =
        L"literal%text #ff8G00;kept #12345;kept %p-;kept";
    if (fushi_voice_hook::LunaNormalizeMagesControls(
            malformed.c_str(), static_cast<int>(malformed.size()), true) !=
        malformed) {
      return 51;
    }
  }
  // BUG-2705：EmbedKrkrZ 的「P P T」粘性尾巴（千恋＊万花光盘版原版：T = 当前循环音效标签）。
  {
    using fushi_voice_hook::LunaPairedTailTracker;
    const std::wstring tail = L"■自動車（車内／走行）";
    const std::wstring line1 = L"「あっ、はい。なんですか？」";
    const std::wstring line2 = L"「お客さんってば」";
    const std::wstring legit =
        L"わかったわかった、もう行くよ";
    auto len_of = [](LunaPairedTailTracker& t, uint64_t thread, const char* hook,
                     const std::wstring& s) {
      return t.NormalizedLength(thread, hook, s.c_str(), static_cast<int>(s.size()));
    };
    LunaPairedTailTracker tracker;
    // 尾巴先单独出现：原样放行。
    if (len_of(tracker, 7, "EmbedKrkrZ", tail) != static_cast<int>(tail.size())) return 60;
    // 此后每句 `P P T` 折成 P。
    if (len_of(tracker, 7, "EmbedKrkrZ", line1 + line1 + tail) !=
        static_cast<int>(line1.size())) {
      return 61;
    }
    if (len_of(tracker, 7, "EmbedKrkrZ", line2 + line2 + tail) !=
        static_cast<int>(line2.size())) {
      return 62;
    }
    // 完整成对的行不受影响，也不覆盖已记的尾巴。
    if (len_of(tracker, 7, "EmbedKrkrZ", line2 + line2) != static_cast<int>(line2.size())) {
      return 63;
    }
    if (len_of(tracker, 7, "EmbedKrkrZ", line1 + line1 + tail) !=
        static_cast<int>(line1.size())) {
      return 64;
    }
    // 尾巴不等于本线程上一条独立文本：合法叠句原样放行（不吞用户的字）。
    LunaPairedTailTracker fresh;
    if (len_of(fresh, 7, "EmbedKrkrZ", legit) != static_cast<int>(legit.size())) return 65;
    // 线程隔离：线程 7 的尾巴不作用于线程 8。
    if (len_of(tracker, 8, "EmbedKrkrZ", line1 + line1 + tail) !=
        static_cast<int>((line1 + line1 + tail).size())) {
      return 66;
    }
    // 不做成对折叠的 hook 面完全不受影响（跨引擎负向）。
    LunaPairedTailTracker other;
    if (len_of(other, 9, "SiglusEngine", tail) != static_cast<int>(tail.size()) ||
        len_of(other, 9, "SiglusEngine", line1 + line1 + tail) !=
            static_cast<int>((line1 + line1 + tail).size())) {
      return 67;
    }
    // 尾巴换了（新音效）之后，旧尾巴不再被剥。
    const std::wstring tail2 = L"■雨（小雨）";
    if (len_of(tracker, 7, "EmbedKrkrZ", tail2) != static_cast<int>(tail2.size())) return 68;
    if (len_of(tracker, 7, "EmbedKrkrZ", line1 + line1 + tail) !=
        static_cast<int>((line1 + line1 + tail).size())) {
      return 69;
    }
    if (len_of(tracker, 7, "EmbedKrkrZ", line1 + line1 + tail2) !=
        static_cast<int>(line1.size())) {
      return 70;
    }
    // 音效循环中途才附着（从没见过独立的 T）：第一条原样放行，连续第二条以同一尾巴结尾、
    // 正文不同 → 确认粘尾并剥掉，之后照常剥。
    LunaPairedTailTracker attached;
    if (len_of(attached, 7, "EmbedKrkrZ", line1 + line1 + tail) !=
        static_cast<int>((line1 + line1 + tail).size())) {
      return 71;
    }
    if (len_of(attached, 7, "EmbedKrkrZ", line2 + line2 + tail) !=
        static_cast<int>(line2.size())) {
      return 72;
    }
    if (len_of(attached, 7, "EmbedKrkrZ", line1 + line1 + tail) !=
        static_cast<int>(line1.size())) {
      return 73;
    }
    // 同一句叠句连着出现两次（正文相同）不是粘尾证据：原样放行。
    LunaPairedTailTracker repeated;
    if (len_of(repeated, 7, "EmbedKrkrZ", legit) != static_cast<int>(legit.size()) ||
        len_of(repeated, 7, "EmbedKrkrZ", legit) != static_cast<int>(legit.size())) {
      return 74;
    }
    // 两句叠句的尾巴不同：原样放行。
    const std::wstring legit2 = L"はいはい、今行きます";
    LunaPairedTailTracker distinct;
    if (len_of(distinct, 7, "EmbedKrkrZ", legit) != static_cast<int>(legit.size()) ||
        len_of(distinct, 7, "EmbedKrkrZ", legit2) != static_cast<int>(legit2.size())) {
      return 75;
    }
    // 不做成对折叠的 hook 面，连续同尾也不受影响（跨引擎负向）。
    LunaPairedTailTracker siglus;
    if (len_of(siglus, 9, "SiglusEngine", line1 + line1 + tail) !=
            static_cast<int>((line1 + line1 + tail).size()) ||
        len_of(siglus, 9, "SiglusEngine", line2 + line2 + tail) !=
            static_cast<int>((line2 + line2 + tail).size())) {
      return 76;
    }
  }
  // CatSystem2 EmbedCS2: every message arrives twice on the same thread
  // 0.2–0.4 s apart (measured); only the immediate repeat is dropped.
  {
    using fushi_voice_hook::LunaImmediateRepeatFilter;
    const std::wstring line = L"「性的なトラブルですね？」";
    const std::wstring name = L"幸";
    const std::wstring next = L"「う。挨拶すればいいってものじゃないのよ？」";
    auto repeat = [](LunaImmediateRepeatFilter& f, uint64_t thread,
                     const char* hook, const std::wstring& text,
                     uint64_t at) {
      return f.IsRepeat(thread, hook, text.c_str(),
                        static_cast<int>(text.size()), at);
    };
    LunaImmediateRepeatFilter filter;
    // dialogue thread (ctx2=1) and name thread (ctx2=2), measured timing.
    if (repeat(filter, 1, "EmbedCS2", line, 200950) ||
        repeat(filter, 2, "EmbedCS2", name, 200950) ||
        !repeat(filter, 1, "EmbedCS2", line, 201220) ||
        !repeat(filter, 2, "EmbedCS2", name, 201220) ||
        repeat(filter, 1, "EmbedCS2", next, 204550) ||
        !repeat(filter, 1, "EmbedCS2", next, 204810)) {
      return 77;
    }
    // The same line shown again after a click (> window) is kept.
    if (repeat(filter, 1, "EmbedCS2", next, 206000)) return 78;
    // Another thread with the same text is not a repeat.
    if (repeat(filter, 3, "EmbedCS2", next, 206010)) return 79;
    // Cross-engine negative: other hooks keep every event.
    LunaImmediateRepeatFilter other;
    if (repeat(other, 1, "CatSystem2", line, 1000) ||
        repeat(other, 1, "CatSystem2", line, 1100) ||
        repeat(other, 1, "EmbedKrkrZ", line, 1200) ||
        repeat(other, 1, "EmbedKrkrZ", line, 1300) ||
        repeat(other, 1, nullptr, line, 1400) ||
        repeat(other, 1, nullptr, line, 1500)) {
      return 80;
    }
    // A clock that went backwards never counts as a repeat; Reset forgets.
    LunaImmediateRepeatFilter clock;
    if (repeat(clock, 1, "EmbedCS2", line, 5000) ||
        repeat(clock, 1, "EmbedCS2", line, 4000)) {
      return 81;
    }
    clock.Reset();
    if (repeat(clock, 1, "EmbedCS2", line, 4100)) return 82;
  }
  if (argc != 2) return 1;
  const std::wstring single_line =
      L"\u300c\u6c17\u3092\u4ed8\u3051\u307e\u3059\u3063\u3002"
      L"\u3042\u308a\u304c\u3068\u3046\u3054\u3056\u3044\u307e\u3059\u3063\u300d";
  const std::wstring duplicated_line = single_line + single_line;
  const int normalized_length =
      fushi_voice_hook::LunaNormalizedTextLengthForHook(
          "EmbedKrkrZ", duplicated_line.c_str(),
          static_cast<int>(duplicated_line.size()));
  if (normalized_length != static_cast<int>(single_line.size()) ||
      std::wstring(duplicated_line.c_str(),
                   duplicated_line.c_str() + normalized_length) != single_line) {
    return 4;
  }
  if (fushi_voice_hook::LunaTextIsArtifact(duplicated_line.c_str(),
                                             normalized_length)) {
    return 5;
  }

  // TYPEMOON/HUNEX's top toolbar can concatenate multiple independently
  // doubled descriptions into one output event.  The same structural fold as
  // EmbedKrkrZ must be applied before both preview and lane publication; no
  // localized toolbar string is special-cased by production code.
  {
    const std::wstring previous_scene =
        L"\u524d\u306e\u30b7\u30fc\u30f3\u3001\u9078\u629e\u80a2\u307e\u3067\u30b8\u30e3\u30f3\u30d7\u3057\u307e\u3059";
    const std::wstring rewind =
        L"\u62bc\u3057\u3066\u3044\u308b\u9593\u3001\u65e9\u623b\u3057\u3057\u307e\u3059";
    const std::wstring quick_save =
        L"\u30af\u30a4\u30c3\u30af\u30bb\u30fc\u30d6\u3092\u884c\u3044\u307e\u3059";
    const std::wstring paired_toolbar =
        previous_scene + previous_scene + rewind + rewind + quick_save +
        quick_save;
    const int typemoon_length =
        fushi_voice_hook::LunaNormalizedTextLengthForHook(
            "typemoon", paired_toolbar.c_str(),
            static_cast<int>(paired_toolbar.size()));
    if (typemoon_length != static_cast<int>(previous_scene.size()) ||
        std::wstring(paired_toolbar.c_str(),
                     paired_toolbar.c_str() + typemoon_length) !=
            previous_scene ||
        fushi_voice_hook::LunaTextIsArtifact(paired_toolbar.c_str(),
                                             typemoon_length)) {
      return 53;
    }

    // Ordinary TYPEMOON dialogue, including a legitimate repeated prefix with
    // an unmatched tail, must remain intact.
    const std::wstring ordinary_dialogue =
        L"\u308f\u304b\u3063\u305f\u308f\u304b\u3063\u305f\u3001\u3067\u3082\u4eca\u306f\u623b\u308c\u306a\u3044\u3002";
    if (fushi_voice_hook::LunaNormalizedTextLengthForHook(
            "typemoon", ordinary_dialogue.c_str(),
            static_cast<int>(ordinary_dialogue.size())) !=
        static_cast<int>(ordinary_dialogue.size())) {
      return 54;
    }

    // The fold remains hook-scoped.  Other engines keep an identical byte
    // shape verbatim, so the TYPEMOON fix cannot alter their previews/lanes.
    if (fushi_voice_hook::LunaNormalizedTextLengthForHook(
            "OtherEngine", paired_toolbar.c_str(),
            static_cast<int>(paired_toolbar.size())) !=
        static_cast<int>(paired_toolbar.size())) {
      return 55;
    }
  }

  const int other_engine_length =
      fushi_voice_hook::LunaNormalizedTextLengthForHook(
          "OtherEngine", duplicated_line.c_str(),
          static_cast<int>(duplicated_line.size()));
  if (other_engine_length != static_cast<int>(duplicated_line.size()) ||
      !fushi_voice_hook::LunaTextIsArtifact(duplicated_line.c_str(),
                                             other_engine_length)) {
    return 6;
  }

  const std::wstring per_character_artifact = L"AABBCC";
  const int artifact_length =
      fushi_voice_hook::LunaNormalizedTextLengthForHook(
          "EmbedKrkrZ", per_character_artifact.c_str(),
          static_cast<int>(per_character_artifact.size()));
  if (artifact_length != static_cast<int>(per_character_artifact.size())) {
    return 7;
  }
  if (!fushi_voice_hook::LunaTextIsArtifact(
          per_character_artifact.c_str(), artifact_length)) {
    return 8;
  }

  // BUG-2897：CatSystem2 2016 版真机里有声台词「…………」【少女】被旧判据（相邻相等
  // ≥30%）当逐字双写丢弃，三句语音因此配不到文本。停顿 / 延长符号本就成串书写，
  // 不能算双写证据；但同一行真被逐字双写时仍须拦下。
  const std::wstring ellipsis_line = L"「\x2026\x2026\x2026\x2026」【少女】";
  const std::wstring dash_line = L"あーーーっ！\x2015\x2015\x2015\x2015";
  const std::wstring pause_only = L"\x2026\x2026\x2026\x2026";
  for (const std::wstring* clean : {&ellipsis_line, &dash_line, &pause_only}) {
    if (fushi_voice_hook::LunaTextIsArtifact(
            clean->c_str(), static_cast<int>(clean->size()))) {
      return 91;
    }
  }
  std::wstring ellipsis_doubled;
  for (wchar_t c : ellipsis_line) ellipsis_doubled.append(2, c);
  if (!fushi_voice_hook::LunaTextIsArtifact(
          ellipsis_doubled.c_str(),
          static_cast<int>(ellipsis_doubled.size()))) {
    return 92;
  }
  const std::wstring ellipsis_whole_double = ellipsis_line + ellipsis_line;
  if (!fushi_voice_hook::LunaTextIsArtifact(
          ellipsis_whole_double.c_str(),
          static_cast<int>(ellipsis_whole_double.size()))) {
    return 93;
  }

  // BUG-1175：带 ruby 的台词被 KiriKiriZ 分别以 base（汉字）和 ruby（假名）两种形式
  // 送进同一 hook 面，叠上完整行双写后收到的是 `A A B B A A`。整串既不是二倍重复
  // （前半 AAB != 后半 BAA），也不是等长游程伪影，旧实现整串放行 → 一句话出现六遍。
  std::wstring ruby_variant = single_line;
  ruby_variant[1] = L'り';  // 同长度的注音变体（模拟「李空」→「りく」）
  if (ruby_variant == single_line) return 20;
  const std::wstring ruby_double_write = single_line + single_line +
                                         ruby_variant + ruby_variant +
                                         single_line + single_line;
  const int ruby_normalized =
      fushi_voice_hook::LunaNormalizedTextLengthForHook(
          "EmbedKrkrZ", ruby_double_write.c_str(),
          static_cast<int>(ruby_double_write.size()));
  if (ruby_normalized != static_cast<int>(single_line.size()) ||
      std::wstring(ruby_double_write.c_str(),
                   ruby_double_write.c_str() + ruby_normalized) != single_line) {
    return 21;
  }
  // 折叠只对 EmbedKrkrZ 生效，其它引擎的同形串必须原样保留。
  if (fushi_voice_hook::LunaNormalizedTextLengthForHook(
          "OtherEngine", ruby_double_write.c_str(),
          static_cast<int>(ruby_double_write.size())) !=
      static_cast<int>(ruby_double_write.size())) {
    return 22;
  }
  // 正常台词（无重复开头）绝不能被折叠。
  if (fushi_voice_hook::LunaNormalizedTextLengthForHook(
          "EmbedKrkrZ", single_line.c_str(),
          static_cast<int>(single_line.size())) !=
      static_cast<int>(single_line.size())) {
    return 23;
  }

  // BUG-1175 负向：合法叠句开头 + 后面跟正文，**绝不允许折叠**。
  // 旧的「开头二倍就截掉后面全部」判据会把这两句静默腰斩成「わかった」/「ありがとう」，
  // 而残句短到过不了伪影门，会被当干净行写进环。
  {
    // 「わかったわかった、もう行くよ」
    const std::wstring doubled_prefix_line =
        L"\u308f\u304b\u3063\u305f\u308f\u304b\u3063\u305f"
        L"\u3001\u3082\u3046\u884c\u304f\u3088";
    if (fushi_voice_hook::LunaNormalizedTextLengthForHook(
            "EmbedKrkrZ", doubled_prefix_line.c_str(),
            static_cast<int>(doubled_prefix_line.size())) !=
        static_cast<int>(doubled_prefix_line.size())) {
      return 29;
    }
    // 「ありがとうありがとう、本当に助かった」
    const std::wstring thanks_line =
        L"\u3042\u308a\u304c\u3068\u3046\u3042\u308a\u304c\u3068\u3046"
        L"\u3001\u672c\u5f53\u306b\u52a9\u304b\u3063\u305f";
    if (fushi_voice_hook::LunaNormalizedTextLengthForHook(
            "EmbedKrkrZ", thanks_line.c_str(),
            static_cast<int>(thanks_line.size())) !=
        static_cast<int>(thanks_line.size())) {
      return 30;
    }
    // 正向：真正的整串双写仍必须能折（否则 EmbedKrkrZ 原症状回来）。
    const std::wstring folded_prefix = doubled_prefix_line + doubled_prefix_line;
    if (fushi_voice_hook::LunaNormalizedTextLengthForHook(
            "EmbedKrkrZ", folded_prefix.c_str(),
            static_cast<int>(folded_prefix.size())) !=
        static_cast<int>(doubled_prefix_line.size())) {
      return 31;
    }
  }

  // BUG-1159：手动/记忆选定线程后，同一 hook 面（同 addr+ctx2+hookcode，ctx 不同）的
  // 其余调用路径必须继续放行，否则剧情一换调用路径整段台词就被丢弃。
  //
  // 这里用**真实引擎参数**驱动生产实现 LunaTextFaceIdFrom / LunaTextThreadIdFrom，
  // 不手捏 face 常量——手捏常量只能证明比较运算符能用，证不了分面规则对。
  {
    const uint32_t pid = 4242;
    // 引擎 A：KiriKiriZ。同一 hook 面、同 split 分类，两个不同调用点（ctx）。
    const wchar_t* krkr_code = L"HB0@4A1C30:krkr.exe";
    const char* krkr_name = "EmbedKrkrZ";
    const uint64_t krkr_addr = 0x4a1c30ull;
    const uint64_t selected_thread = fushi_voice_hook::LunaTextThreadIdFrom(
        pid, krkr_addr, 0x18ff20ull, 0, krkr_code, krkr_name);
    const uint64_t sibling_thread = fushi_voice_hook::LunaTextThreadIdFrom(
        pid, krkr_addr, 0x18fe40ull, 0, krkr_code, krkr_name);
    const uint64_t krkr_face = fushi_voice_hook::LunaTextFaceIdFrom(
        pid, krkr_addr, 0, krkr_code, krkr_name);
    if (selected_thread == sibling_thread) return 32;

    // 引擎 B：SiglusEngine——另一个 hook 面（不同 addr + hookcode + hookname）。
    const wchar_t* siglus_code = L"HSN4@77A0:SiglusEngine.exe";
    const char* siglus_name = "SiglusEngine";
    const uint64_t siglus_addr = 0x77a0ull;
    const uint64_t siglus_thread = fushi_voice_hook::LunaTextThreadIdFrom(
        pid, siglus_addr, 0x18ff20ull, 0, siglus_code, siglus_name);
    const uint64_t siglus_face = fushi_voice_hook::LunaTextFaceIdFrom(
        pid, siglus_addr, 0, siglus_code, siglus_name);
    if (krkr_face == siglus_face) return 33;

    // 同一 addr 上的 split H 码：ctx2 是引擎声明的语义分类（角色名 vs 正文），
    // 必须继续分面，否则角色名会混进正文流。
    const wchar_t* split_code = L"HBN8*0@4A1C30:krkr.exe";
    const uint64_t split_body_face = fushi_voice_hook::LunaTextFaceIdFrom(
        pid, krkr_addr, 0x1ull, split_code, krkr_name);
    const uint64_t split_name_face = fushi_voice_hook::LunaTextFaceIdFrom(
        pid, krkr_addr, 0x2ull, split_code, krkr_name);
    if (split_body_face == split_name_face) return 34;
    const uint64_t split_body_thread = fushi_voice_hook::LunaTextThreadIdFrom(
        pid, krkr_addr, 0x18ff20ull, 0x1ull, split_code, krkr_name);
    const uint64_t split_name_thread = fushi_voice_hook::LunaTextThreadIdFrom(
        pid, krkr_addr, 0x18fe40ull, 0x2ull, split_code, krkr_name);

    fushi_voice_hook::LunaTextSelector face_selector;
    if (!face_selector.AcceptsLine(selected_thread, false, selected_thread,
                                   krkr_face)) {
      return 35;  // 选定线程自己当然要放行
    }
    if (!face_selector.AcceptsLine(sibling_thread, false, selected_thread,
                                   krkr_face)) {
      return 36;  // 同 hook 面、不同 ctx → 必须放行（本 bug 的核心回归点）
    }
    // 跨引擎负向：另一个引擎的行绝不能被并进选定线程。
    if (face_selector.AcceptsLine(siglus_thread, false, selected_thread,
                                  siglus_face)) {
      return 37;
    }
    // split H 码负向：同 addr、同 hookcode，仅 ctx2 不同（角色名）→ 必须挡掉。
    fushi_voice_hook::LunaTextSelector split_selector;
    if (!split_selector.AcceptsLine(split_body_thread, false, split_body_thread,
                                    split_body_face)) {
      return 38;
    }
    if (split_selector.AcceptsLine(split_name_thread, false, split_body_thread,
                                   split_name_face)) {
      return 39;
    }
    if (face_selector.AcceptsLine(sibling_thread, true, selected_thread,
                                  krkr_face)) {
      return 40;  // 伪影门在选择之前，放宽粒度不得让伪影漏进来
    }
  }
  {
    // face 未知（调用方给 0）时退回精确 thread_id 匹配，与旧实现语义一致。
    fushi_voice_hook::LunaTextSelector legacy_selector;
    if (legacy_selector.AcceptsLine(1002, false, 1001, 0)) {
      return 41;
    }
  }
  {
    // BUG-1159 跨会话恢复路径：未选择阶段的行不进文本环，只靠 NoteFace 单独登记。
    // 只要选定线程本会话出过预览行，即使它一行都没通过准入判定，兄弟线程也必须能被认回。
    fushi_voice_hook::LunaTextSelector restore_selector;
    const uint64_t remembered = 5001, sibling = 5002, face = 909;
    restore_selector.NoteFace(remembered, face);
    if (restore_selector.FaceOf(remembered) != face) return 42;
    if (!restore_selector.AcceptsLine(sibling, false, remembered, face)) {
      return 43;
    }
    // Reset 必须一并清掉 face 表，否则换游戏后旧 face 会幽灵放行。
    restore_selector.Reset();
    if (restore_selector.FaceOf(remembered) != 0) return 44;
  }
  {
    // BUG-1193 / v12 核心：**没有显式选择就一行都不发布**，无论这行多干净、也无论
    // 之前那条 hook 表现多好。旧实现在这里会自动锁定赢家并放行，正是它把用户锁死在
    // 猜错的线程上。这条是防"自动选线程"以任何形式悄悄回归的守卫。
    fushi_voice_hook::LunaTextSelector no_auto;
    for (int i = 0; i < 16; ++i) {
      // 反复喂同一条线程的干净行——旧实现累计到阈值就会 primed 并放行。
      if (no_auto.AcceptsLine(7001, false, 0, 4242)) return 45;
    }
    // 另一条线程同样不得被自动选中。
    if (no_auto.AcceptsLine(7002, false, 0, 4243)) return 46;
    // 用户显式选定之后才开始发布。
    if (!no_auto.AcceptsLine(7001, false, 7001, 4242)) return 47;
    // face 登记必须在"未选择"阶段就已发生，否则用户选定后第一批兄弟线程会被漏掉。
    if (no_auto.FaceOf(7002) != 4243) return 48;
  }

  std::ifstream input(argv[1]);
  if (!input) return 2;
  fushi_voice_hook::LunaTextSelector selector;
  std::string line;
  int row = 0;
  while (std::getline(input, line)) {
    if (line.empty() || line[0] == '#') continue;
    ++row;
    const auto fields = Split(line);
    // v12 起 hook_code 不参与准入判定（自动赢家已退役），fixture 随之去掉该列——
    // 留一个没人读的列只会让下一个读者以为它还有意义。
    if (fields.size() != 4) return 10 + row;
    const std::wstring text(fields[2].begin(), fields[2].end());
    const bool actual = selector.AcceptsLine(
        std::stoull(fields[0]),
        fushi_voice_hook::LunaTextIsArtifact(text.c_str(),
                                               static_cast<int>(text.size())),
        std::stoull(fields[1]));
    if (actual != (fields[3] == "1")) return 100 + row;
  }
  return row == 8 ? 0 : 3;
}
