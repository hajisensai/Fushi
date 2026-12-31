# Unified native e2e/guard harness for the fushidicts C++ engine (TODO-578).
#
# Until now the tests under native/fushidicts/tests/ were each built by hand via
# a per-test run_*.bat; the root CMakeLists never aggregated them, so CI never
# ran a single native test. This file registers every test as a ctest case that
# links the *real* fushidicts static library (add_subdirectory of the engine,
# exactly like the production build pulls in glaze / zstd / libdeflate /
# unordered_dense). One `ctest` run gates them all on Linux/macOS/Windows.
#
# Configure + run (Linux/macOS, C++23 needs g++-14 or AppleClang):
#   cmake -S native/fushidicts/tests -B <build> -G Ninja
#   ctest --test-dir <build> --output-on-failure
# Windows: tests/run_all.bat (drives vcvars64 + this CMakeLists + ctest).
#
# The legacy run_*.bat scripts are kept untouched as a manual fallback.
cmake_minimum_required(VERSION 3.22.1)
project(fushidicts_tests LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 23)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

# Reuse the real fushidicts static library (and its bundled static deps) exactly
# as the production FFI/JNI shared libraries link it. `${FUSHI_ROOT}` is the
# engine root one level up from tests/.
get_filename_component(FUSHI_ROOT "${CMAKE_CURRENT_SOURCE_DIR}/.." ABSOLUTE)
add_subdirectory(${FUSHI_ROOT} fushidicts_build)

enable_testing()

# Test sources self-include some headers by bare name from fushidicts_src/
# subdirs (word_scan.hpp / text_processor.hpp) or as "zip/zip.hpp" rooted at
# fushidicts_src/. The engine's static lib does not export those internal dirs
# publicly, so add them per-test below. All symbols still come from `fushidicts`.
set(FUSHI_SRC "${FUSHI_ROOT}/fushidicts_src")

# add_fushi_test(<name> <source.cpp> [extra include dirs...])
#   - links the real fushidicts static lib
#   - applies MSVC /utf-8 so the UTF-8 fixture/comment bytes survive code page
#     936 (GBK) decoding on Windows runners
#   - registers a ctest case named <name>
function(add_fushi_test name source)
  add_executable(${name} "${CMAKE_CURRENT_SOURCE_DIR}/${source}")
  target_link_libraries(${name} PRIVATE fushidicts)
  target_include_directories(${name} PRIVATE ${ARGN})
  if(MSVC)
    target_compile_options(${name} PRIVATE /utf-8 /Zc:__cplusplus /permissive-)
  endif()
  add_test(NAME ${name} COMMAND ${name})
endfunction()

# --- Pure in-memory guards (no import/query; header-only or single subsystem) ---
# word_scan / text_processor include their header bare -> point at the subdir.
add_fushi_test(word_scan_test word_scan_test.cpp
    "${FUSHI_SRC}/scan"
    "${FUSHI_ROOT}/fushidicts_external/utfcpp/source")
add_fushi_test(text_processor_test text_processor_test.cpp
    "${FUSHI_SRC}/text_processor"
    "${FUSHI_ROOT}/fushidicts_external/utfcpp/source")
# FFI 边界异常闸门覆盖守卫：扫 fushidicts_ffi.cpp 源码，确认每个导出都经过
# ffi_guard*。漏掉闸门的后果是异常逃出 extern "C" → std::terminate → 进程静默
# 消失（用户侧：「转圈转一半 app 自己退出，没有报错」），人工 review 兜不住。
# 走统一的 add_fushi_test 注册（多链一个静态库换来「不会掉出清单守卫」）；
# 源码路径用编译期宏传入，别依赖 ctest 的工作目录。
add_fushi_test(ffi_guard_coverage_test ffi_guard_coverage_test.cpp)
target_compile_definitions(ffi_guard_coverage_test PRIVATE
    "FUSHI_FFI_SOURCE=\"${FUSHI_ROOT}/fushidicts_ffi.cpp\"")
# zip64 includes "zip/zip.hpp" -> root at fushidicts_src/.
add_fushi_test(zip64_central_dir_test zip64_central_dir_test.cpp
    "${FUSHI_SRC}")

# --- import + query e2e (include "fushidicts/<x>.hpp" from the public include) ---
# The public include dir is already PUBLIC on the fushidicts target, so these
# need no extra include dirs.
add_fushi_test(kanji_import_query_test kanji_import_query_test.cpp)
add_fushi_test(dict_name_uaf_e2e_test dict_name_uaf_e2e_test.cpp)
add_fushi_test(media_import_query_test media_import_query_test.cpp)
# BUG-4013: 词典映射按文件身份进程内共享（重载期 shadow 引擎不再把整套词典的虚拟
# 地址翻倍），media.bin 不映射、按请求定位读。
add_fushi_test(shared_mapping_test shared_mapping_test.cpp "${FUSHI_SRC}")
# BUG-4013: 32 位进程的 blobs.bin 窗口映射与整份映射逐字节同结果（含跨窗口、超窗口
# 堆读、LRU 压到 1 个窗口时的持续淘汰）。
add_fushi_test(blob_window_test blob_window_test.cpp "${FUSHI_SRC}")
# BUG-4013: 偏移表 count 超出文件剩余字节时判坏表、不读（32 位窗口模式下按 count
# 申请堆缓冲会 bad_alloc 穿过 FFI 直接 abort）。
add_fushi_test(offset_list_bounds_test offset_list_bounds_test.cpp "${FUSHI_SRC}")
# BUG-4013: 窗口模式下超过一个窗口步长的视图读进堆，堆读长度来自磁盘（glossary /
# meanings 的 u32 大小、偏移表 count），封顶 blob_file::kMaxHeapViewBytes，坏长度不再
# 申请「文件剩余全部」。
add_fushi_test(blob_heap_view_cap_test blob_heap_view_cap_test.cpp "${FUSHI_SRC}")
# Re-zipping an extracted dictionary wraps every entry in one directory; the
# importer must address entries by their dictionary-relative name so such an
# archive imports identically (media keys included), while an archive spanning
# two top-level directories stays unrecognised. Also pins the macOS Finder
# shapes (__MACOSX/ + .DS_Store), nested wrappers and directory-marker entries.
add_fushi_test(zip_wrapper_directory_test zip_wrapper_directory_test.cpp)
# BUG-3277: names carried in the Info-ZIP Unicode Path extra (0x7075) -- an
# archive without bit 11 stores Shift-JIS raw names and the real UTF-8 name
# there; media must be keyed by the UTF-8 name. Includes "zip/zip.hpp".
add_fushi_test(zip_unicode_path_extra_test zip_unicode_path_extra_test.cpp
    "${FUSHI_SRC}")
add_fushi_test(freq_pitch_import_query_test freq_pitch_import_query_test.cpp)
add_fushi_test(freq_pitch_merge_query_test freq_pitch_merge_query_test.cpp)
# BUG-1304: the two tests above drive DictionaryQuery::query(); this one drives
# Lookup::lookup(), the path the app actually calls and the one whose freq/pitch
# enrichment moved out of query_raw().
add_fushi_test(lookup_freq_pitch_enrichment_test lookup_freq_pitch_enrichment_test.cpp)
# BUG-1303: damaged hash.table must not hang (unbounded probe) or read OOB.
# A hang here is a frozen app, so cap the case well under the ctest default.
add_fushi_test(hash_truncated_table_guard_test hash_truncated_table_guard_test.cpp)
set_tests_properties(hash_truncated_table_guard_test PROPERTIES TIMEOUT 60)
add_fushi_test(ipa_import_query_test ipa_import_query_test.cpp)
# BUG-2152: enrich_pitch flattens every meta record of one dict into ONE
# PitchEntry, so a headword split across entries repeats the same notation.
# Covers both accumulators (ipa transcriptions + pitch accents) and pins the
# negative half (distinct notations all survive, in dictionary order).
add_fushi_test(pitch_duplicate_notation_test pitch_duplicate_notation_test.cpp)
# 上游同步批4：v2 格式阶梯（.fushidicts_2）——kanji stats 追加段读回、marker
# 拒载语义、bloom 截断置空降级（d4183d4 size 校验）、zstd 训练字典往返。
add_fushi_test(format_v2_upstream_sync_test format_v2_upstream_sync_test.cpp)
# Simple dicts (MDX/StarDict/DSL) store rules="*" so filter_by_pos keeps them
# for inflected-form lookups; pins pos_to_conditions("*")==~0 + the stored rule.
add_fushi_test(simple_dict_deinflection_test simple_dict_deinflection_test.cpp)
# BUG-2148: ko.json 整表用 Hangul 兼容字母书写，不拆字则韩语 450 条 transform 一条
# 都点不着火（查 부드러운 只降级到 부）。拆字预处理 + 合字后处理互为逆变换，端到端
# 钉住 부드러운 -> 부드럽다 且 matched 回报原始预合成串（字幕高亮长度吃它）。
add_fushi_test(korean_hangul_lookup_test korean_hangul_lookup_test.cpp
    "${FUSHI_SRC}/text_processor"
    "${FUSHI_ROOT}/fushidicts_external/utfcpp/source")
# 原文振假名参与排序：同匹配长度内 ruby 读音吻合者居首、截断前生效。
add_fushi_test(ruby_reading_lookup_test ruby_reading_lookup_test.cpp
    "${FUSHI_SRC}/scan"
    "${FUSHI_ROOT}/fushidicts_external/utfcpp/source")
# 中文查词简体 → 繁體回落：开关门控、原形保留、端到端命中繁體词条。
add_fushi_test(chinese_simp_trad_lookup_test chinese_simp_trad_lookup_test.cpp
    "${FUSHI_SRC}/text_processor"
    "${FUSHI_ROOT}/fushidicts_external/utfcpp/source")
# 按请求排除词典（LookupOptions::excluded_dictionaries）：被排除词典的释义 / 频率 /
# 音调都不出现、不占 max_results 名额、不影响排序；空选项逐字不变。
add_fushi_test(excluded_dictionaries_lookup_test excluded_dictionaries_lookup_test.cpp)
# index.json 的 sourceLanguage / targetLanguage 写回导入输出目录（app / 服务端从输出目录读
# 语言给词典管理按语言分组）；不带语言的源输出逐字节不变，非字符串 / 空串当缺席。
add_fushi_test(index_language_roundtrip_test index_language_roundtrip_test.cpp)
# BUG-6454：Yomitan 各 bank 与 index.json 里的 JSON 转义（\uXXXX、\"、\/）入库前解码，
# 写回输出 index.json 时只转义一次。
add_fushi_test(yomitan_json_escapes_test yomitan_json_escapes_test.cpp "${FUSHI_SRC}")
# BUG-1665: an MDX @@@LINK= redirect entry (definition bytes copied from its
# lemma at import) must collapse into the lemma at lookup time, so the popup
# header / mined Anki term is the dictionary form, not the inflected surface.
add_fushi_test(mdx_redirect_lemma_lookup_test mdx_redirect_lemma_lookup_test.cpp)

# BUG-2056: 英文缩合形/所有格的**闭环** e2e。扫描层把 don’t 整词送进来只是半条链；
# en.json 的撇号规则与词典条目键都是 ASCII，U+2019 又没有 NFKC 兼容分解，所以还得
# 靠 text_processor 的撇号归一才查得到。真 en.json 路径经 argv 传入（不依赖 cwd）。
add_executable(en_apostrophe_lookup_test
    "${CMAKE_CURRENT_SOURCE_DIR}/en_apostrophe_lookup_test.cpp")
target_link_libraries(en_apostrophe_lookup_test PRIVATE fushidicts)
target_include_directories(en_apostrophe_lookup_test PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}")
if(MSVC)
  target_compile_options(en_apostrophe_lookup_test PRIVATE /utf-8 /Zc:__cplusplus /permissive-)
endif()
add_test(NAME en_apostrophe_lookup_test
         COMMAND en_apostrophe_lookup_test
                 "${FUSHI_ROOT}/../../fushi/assets/transforms/en.json")

# BUG-6202: 软连字符 / 行末连字符断词 / 空白串的 e2e（text_processor 的 reflow_spaced_text
# + word_scan 的 is_word_internal）。真 en.json 路径经 argv 传入。
add_executable(en_reflow_lookup_test
    "${CMAKE_CURRENT_SOURCE_DIR}/en_reflow_lookup_test.cpp")
target_link_libraries(en_reflow_lookup_test PRIVATE fushidicts)
target_include_directories(en_reflow_lookup_test PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}")
if(MSVC)
  target_compile_options(en_reflow_lookup_test PRIVATE /utf-8 /Zc:__cplusplus /permissive-)
endif()
add_test(NAME en_reflow_lookup_test
         COMMAND en_reflow_lookup_test
                 "${FUSHI_ROOT}/../../fushi/assets/transforms/en.json")

# 英语词形变化闭环：不规则形（真 en_irregular.json）+ 整本无词性的 Yomitan 词典
# 靠 term_rules.flag 把空 rules 当通配，带词性的词典 Yomitan 语义不变。
add_executable(en_inflection_lookup_test
    "${CMAKE_CURRENT_SOURCE_DIR}/en_inflection_lookup_test.cpp")
target_link_libraries(en_inflection_lookup_test PRIVATE fushidicts)
target_include_directories(en_inflection_lookup_test PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}")
if(MSVC)
  target_compile_options(en_inflection_lookup_test PRIVATE /utf-8 /Zc:__cplusplus /permissive-)
endif()
add_test(NAME en_inflection_lookup_test
         COMMAND en_inflection_lookup_test
                 "${FUSHI_ROOT}/../../fushi/assets/transforms/en.json"
                 "${FUSHI_ROOT}/../../fushi/assets/transforms/en_irregular.json")

# BUG-6171：短语动词宾语插入的边界（宾语词数上限、动词头 / 宾语排除词表、句读标点）。
# 真 en.json + en_irregular.json。
add_executable(en_interposed_object_lookup_test
    "${CMAKE_CURRENT_SOURCE_DIR}/en_interposed_object_lookup_test.cpp")
target_link_libraries(en_interposed_object_lookup_test PRIVATE fushidicts)
target_include_directories(en_interposed_object_lookup_test PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}")
if(MSVC)
  target_compile_options(en_interposed_object_lookup_test PRIVATE /utf-8 /Zc:__cplusplus /permissive-)
endif()
add_test(NAME en_interposed_object_lookup_test
         COMMAND en_interposed_object_lookup_test
                 "${FUSHI_ROOT}/../../fushi/assets/transforms/en.json"
                 "${FUSHI_ROOT}/../../fushi/assets/transforms/en_irregular.json")

# 否定缩约当短语首词（wasn't around → be around）与它带出的三类噪声。真变形表。
add_executable(en_negative_contraction_phrase_lookup_test
    "${CMAKE_CURRENT_SOURCE_DIR}/en_negative_contraction_phrase_lookup_test.cpp")
target_link_libraries(en_negative_contraction_phrase_lookup_test PRIVATE fushidicts)
target_include_directories(en_negative_contraction_phrase_lookup_test PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}")
if(MSVC)
  target_compile_options(en_negative_contraction_phrase_lookup_test PRIVATE /utf-8 /Zc:__cplusplus /permissive-)
endif()
add_test(NAME en_negative_contraction_phrase_lookup_test
         COMMAND en_negative_contraction_phrase_lookup_test
                 "${FUSHI_ROOT}/../../fushi/assets/transforms/en.json"
                 "${FUSHI_ROOT}/../../fushi/assets/transforms/en_irregular.json")

# 印地语（hi / 天城文）词形还原、正字法变体（nukta / 鼻音 / chandrabindu / joiner）、
# 复合动词（conjunct verbs）与噪声护栏闭环。真 hi.json 路径经 argv 传入。
add_executable(hi_inflection_lookup_test
    "${CMAKE_CURRENT_SOURCE_DIR}/hi_inflection_lookup_test.cpp")
target_link_libraries(hi_inflection_lookup_test PRIVATE fushidicts)
target_include_directories(hi_inflection_lookup_test PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}")
if(MSVC)
  target_compile_options(hi_inflection_lookup_test PRIVATE /utf-8 /Zc:__cplusplus /permissive-)
endif()
add_test(NAME hi_inflection_lookup_test
         COMMAND hi_inflection_lookup_test
                 "${FUSHI_ROOT}/../../fushi/assets/transforms/hi.json"
                 "${FUSHI_ROOT}/../../fushi/assets/transforms/ar.json"
                 "${FUSHI_ROOT}/../../fushi/assets/transforms/de.json"
                 "${FUSHI_ROOT}/../../fushi/assets/transforms/en.json"
                 "${FUSHI_ROOT}/../../fushi/assets/transforms/es.json"
                 "${FUSHI_ROOT}/../../fushi/assets/transforms/ja.json")

# 反馈 WIZUEQx1fY：标了语言的词典只接受本语言变形表的还原链（Our 不再被阿尔巴尼亚语
# -ur 还原成 O），排序里变形链长先于预处理步数（My 不再排出 M 在 my 前面）。真变形表。
add_executable(dictionary_language_gate_lookup_test
    "${CMAKE_CURRENT_SOURCE_DIR}/dictionary_language_gate_lookup_test.cpp")
target_link_libraries(dictionary_language_gate_lookup_test PRIVATE fushidicts)
target_include_directories(dictionary_language_gate_lookup_test PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}")
if(MSVC)
  target_compile_options(dictionary_language_gate_lookup_test PRIVATE /utf-8 /Zc:__cplusplus /permissive-)
endif()
add_test(NAME dictionary_language_gate_lookup_test
         COMMAND dictionary_language_gate_lookup_test
                 "${FUSHI_ROOT}/../../fushi/assets/transforms/en.json"
                 "${FUSHI_ROOT}/../../fushi/assets/transforms/en_irregular.json"
                 "${FUSHI_ROOT}/../../fushi/assets/transforms/sq.json"
                 "${FUSHI_ROOT}/../../fushi/assets/transforms/la.json")

# BUG-3212：关西方言「うた → った」不得跨词吞掉「ため / たび」的「た」（真 ja.json）。
add_executable(ja_kansai_ta_boundary_test
    "${CMAKE_CURRENT_SOURCE_DIR}/ja_kansai_ta_boundary_test.cpp")
target_link_libraries(ja_kansai_ta_boundary_test PRIVATE fushidicts)
target_include_directories(ja_kansai_ta_boundary_test PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}")
if(MSVC)
  target_compile_options(ja_kansai_ta_boundary_test PRIVATE /utf-8 /Zc:__cplusplus /permissive-)
endif()
add_test(NAME ja_kansai_ta_boundary_test
         COMMAND ja_kansai_ta_boundary_test
                 "${FUSHI_ROOT}/../../fushi/assets/transforms/ja.json")

# 2026-11 上游功能同步：片假名中点 / 片假名词边界 / くって / 歴史的仮名遣い / -やしない（真 ja.json）。
add_executable(ja_upstream_sync_lookup_test
    "${CMAKE_CURRENT_SOURCE_DIR}/ja_upstream_sync_lookup_test.cpp")
target_link_libraries(ja_upstream_sync_lookup_test PRIVATE fushidicts)
target_include_directories(ja_upstream_sync_lookup_test PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}")
if(MSVC)
  target_compile_options(ja_upstream_sync_lookup_test PRIVATE /utf-8 /Zc:__cplusplus /permissive-)
endif()
add_test(NAME ja_upstream_sync_lookup_test
         COMMAND ja_upstream_sync_lookup_test
                 "${FUSHI_ROOT}/../../fushi/assets/transforms/ja.json")

# 批量分词：与旧 Dart 逐位置最长匹配循环（原样转写为参考实现）逐位一致（真 ja.json）。
add_executable(tokenize_batch_test
    "${CMAKE_CURRENT_SOURCE_DIR}/tokenize_batch_test.cpp")
target_link_libraries(tokenize_batch_test PRIVATE fushidicts)
target_include_directories(tokenize_batch_test PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}")
if(MSVC)
  target_compile_options(tokenize_batch_test PRIVATE /utf-8 /Zc:__cplusplus /permissive-)
endif()
add_test(NAME tokenize_batch_test
         COMMAND tokenize_batch_test
                 "${FUSHI_ROOT}/../../fushi/assets/transforms/ja.json")

# HBK-AUDIT-007：C ABI 入口 fushidicts_tokenize 按显式字节长度处理整段，正文里的
# U+0000 不截断。内核测试（上一条）抓不到 FFI 边界，所以把 fushidicts_ffi.cpp 直接
# 编进本测试、经真实导出符号调用；它直接调 zstd 流式 API，需同链 libzstd_static。
add_executable(tokenize_ffi_nul_test
    "${CMAKE_CURRENT_SOURCE_DIR}/tokenize_ffi_nul_test.cpp"
    "${FUSHI_ROOT}/fushidicts_ffi.cpp")
target_link_libraries(tokenize_ffi_nul_test PRIVATE fushidicts libzstd_static)
target_include_directories(tokenize_ffi_nul_test PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}")
if(MSVC)
  target_compile_options(tokenize_ffi_nul_test PRIVATE /utf-8 /Zc:__cplusplus /permissive-)
endif()
add_test(NAME tokenize_ffi_nul_test
         COMMAND tokenize_ffi_nul_test
                 "${FUSHI_ROOT}/../../fushi/assets/transforms/ja.json")

# 「我库里的例句」倒排键：C ABI 入口 fushidicts_corpus_terms 给出词典形（日语 / 英语同一条
# 代码，真 ja.json / en.json / en_irregular.json）、UTF-16 位置、未命中拉丁词整串跳过。
add_executable(corpus_terms_ffi_test
    "${CMAKE_CURRENT_SOURCE_DIR}/corpus_terms_ffi_test.cpp"
    "${FUSHI_ROOT}/fushidicts_ffi.cpp")
target_link_libraries(corpus_terms_ffi_test PRIVATE fushidicts libzstd_static)
target_include_directories(corpus_terms_ffi_test PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}")
if(MSVC)
  target_compile_options(corpus_terms_ffi_test PRIVATE /utf-8 /Zc:__cplusplus /permissive-)
endif()
add_test(NAME corpus_terms_ffi_test
         COMMAND corpus_terms_ffi_test
                 "${FUSHI_ROOT}/../../fushi/assets/transforms/ja.json"
                 "${FUSHI_ROOT}/../../fushi/assets/transforms/en.json"
                 "${FUSHI_ROOT}/../../fushi/assets/transforms/en_irregular.json")

# HBK-AUDIT-009：句柄引用计数（retain / release / 退役式 destroy）与读写锁，用真线程
# 验证：借用期间退役不销毁、最后一次 release 才销毁且只销毁一次、重载与 add_*_dict
# 和在飞分词并发时结果都正确。同样经真实导出符号，所以编进 fushidicts_ffi.cpp。
find_package(Threads REQUIRED)
add_executable(handle_lifecycle_concurrency_test
    "${CMAKE_CURRENT_SOURCE_DIR}/handle_lifecycle_concurrency_test.cpp"
    "${FUSHI_ROOT}/fushidicts_ffi.cpp")
target_link_libraries(handle_lifecycle_concurrency_test PRIVATE fushidicts libzstd_static Threads::Threads)
target_include_directories(handle_lifecycle_concurrency_test PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}")
if(MSVC)
  target_compile_options(handle_lifecycle_concurrency_test PRIVATE /utf-8 /Zc:__cplusplus /permissive-)
endif()
add_test(NAME handle_lifecycle_concurrency_test
         COMMAND handle_lifecycle_concurrency_test
                 "${FUSHI_ROOT}/../../fushi/assets/transforms/ja.json")
# 并发回归（锁丢了、退役语义退回直接 delete）常表现为崩溃或死等，给一个有界超时。
set_tests_properties(handle_lifecycle_concurrency_test PROPERTIES TIMEOUT 120)

# BUG-3261：汉字 + 假名混写（棚にあげる → 棚に上げる）经读音通路命中。
add_executable(ja_mixed_orthography_lookup_test
    "${CMAKE_CURRENT_SOURCE_DIR}/ja_mixed_orthography_lookup_test.cpp")
target_link_libraries(ja_mixed_orthography_lookup_test PRIVATE fushidicts)
target_include_directories(ja_mixed_orthography_lookup_test PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}")
if(MSVC)
  target_compile_options(ja_mixed_orthography_lookup_test PRIVATE /utf-8 /Zc:__cplusplus /permissive-)
endif()
add_test(NAME ja_mixed_orthography_lookup_test
         COMMAND ja_mixed_orthography_lookup_test
                 "${FUSHI_ROOT}/../../fushi/assets/transforms/ja.json")

# 联合过滤器（hash/union_filter.hpp）：一条缓存行判「键可能在哪几本词典里」。纯加速
# 结构，验的是不改结果：无假阴性、坏缓存文件被拒并重建、有 / 无过滤器时真词典上的
# lookup / query 逐字段相同、add_dict 后作废、后台构建最终就绪。
add_executable(union_filter_test
    "${CMAKE_CURRENT_SOURCE_DIR}/union_filter_test.cpp")
target_link_libraries(union_filter_test PRIVATE fushidicts Threads::Threads)
target_include_directories(union_filter_test PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}" "${FUSHI_SRC}")
if(MSVC)
  target_compile_options(union_filter_test PRIVATE /utf-8 /Zc:__cplusplus /permissive-)
endif()
add_test(NAME union_filter_test
         COMMAND union_filter_test
                 "${FUSHI_ROOT}/../../fushi/assets/transforms/ja.json")

# 键索引（hash/key_index.hpp，key.index）：无假阴性、枚举完整、大小在预期内、
# 装不进 / 坏文件被拒。
add_executable(key_index_test
    "${CMAKE_CURRENT_SOURCE_DIR}/key_index_test.cpp")
target_link_libraries(key_index_test PRIVATE fushidicts)
target_include_directories(key_index_test PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}" "${FUSHI_SRC}")
if(MSVC)
  target_compile_options(key_index_test PRIVATE /utf-8 /Zc:__cplusplus /permissive-)
endif()
add_test(NAME key_index_test COMMAND key_index_test)

# BUG-2853：Yomitan 词典自带变形（`[formOf, [rule...]]` 重定向记录）在 lookup 里被跟随。
add_executable(yomitan_redirect_lookup_test
    "${CMAKE_CURRENT_SOURCE_DIR}/yomitan_redirect_lookup_test.cpp")
target_link_libraries(yomitan_redirect_lookup_test PRIVATE fushidicts)
target_include_directories(yomitan_redirect_lookup_test PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}")
if(MSVC)
  target_compile_options(yomitan_redirect_lookup_test PRIVATE /utf-8 /Zc:__cplusplus /permissive-)
endif()
add_test(NAME yomitan_redirect_lookup_test
         COMMAND yomitan_redirect_lookup_test
                 "${FUSHI_ROOT}/../../fushi/assets/transforms/en.json")

# BUG-6199：跟随重定向遵守去变形规则与逐行 rules（wty non-lemma 行：lying → light year、
# running → rin），不带 rule 的重定向排在原样命中之后。读真 en.json。
add_executable(redirect_row_rules_lookup_test
    "${CMAKE_CURRENT_SOURCE_DIR}/redirect_row_rules_lookup_test.cpp")
target_link_libraries(redirect_row_rules_lookup_test PRIVATE fushidicts)
target_include_directories(redirect_row_rules_lookup_test PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}")
if(MSVC)
  target_compile_options(redirect_row_rules_lookup_test PRIVATE /utf-8 /Zc:__cplusplus /permissive-)
endif()
add_test(NAME redirect_row_rules_lookup_test
         COMMAND redirect_row_rules_lookup_test
                 "${FUSHI_ROOT}/../../fushi/assets/transforms/en.json")

# BUG-6955（反馈 61jL1CRwc6）：多变形路径命中同一词头时合并各路径存活释义并择优保留主
# trace（乗り越えられます / 耐えられない / students / books / 走れ / 行け / 反例 食べれ）。
add_executable(multi_path_deinflect_merge_test
    "${CMAKE_CURRENT_SOURCE_DIR}/multi_path_deinflect_merge_test.cpp")
target_link_libraries(multi_path_deinflect_merge_test PRIVATE fushidicts)
target_include_directories(multi_path_deinflect_merge_test PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}")
if(MSVC)
  target_compile_options(multi_path_deinflect_merge_test PRIVATE /utf-8 /Zc:__cplusplus /permissive-)
endif()
add_test(NAME multi_path_deinflect_merge_test
         COMMAND multi_path_deinflect_merge_test
                 "${FUSHI_ROOT}/../../fushi/assets/transforms/ja.json"
                 "${FUSHI_ROOT}/../../fushi/assets/transforms/en.json")

# BUG-6053：键比较规则 mdx_keys.flag 每种格式导入都写，存量补记按来源门控（Yomitan 不推断）。
add_fushi_test(mdx_key_rules_source_gate_test mdx_key_rules_source_gate_test.cpp
    "${CMAKE_CURRENT_SOURCE_DIR}" "${FUSHI_SRC}")

# BUG-6821：DSL 一张卡片的多个词头各自可查，词头与释义里的反斜杠转义还原。
add_fushi_test(dsl_headwords_test dsl_headwords_test.cpp)

# --- TODO-892: malformed-DEFLATE / null-decompressor / breadcrumb guards ---
# zip_malformed_deflate_test includes <libdeflate.h> (to forge a real deflate
# stream) + "zip/zip.hpp" + the public importer header. fushidicts links
# libdeflate_static PRIVATE, so its include dir is not propagated transitively;
# add FUSHI_SRC (for zip/zip.hpp) and the libdeflate dir explicitly.
add_fushi_test(zip_malformed_deflate_test zip_malformed_deflate_test.cpp
    "${FUSHI_SRC}"
    "${FUSHI_ROOT}/fushidicts_external/libdeflate")
# BUG-927: a legitimate high-compression yomitan bank (ratio > the old 1100:1
# cap) must NOT be rejected; the guard is now an absolute-size bound. Pins the
# now-public zip_uncompressed_size_in_range() boundary + an end-to-end inflate.
add_fushi_test(zip_high_ratio_bank_test zip_high_ratio_bank_test.cpp
    "${FUSHI_SRC}"
    "${FUSHI_ROOT}/fushidicts_external/libdeflate")
# BUG-727: MDX Encrypted="2" key-block-info must be unscrambled (RIPEMD-128 +
# rolling XOR) before inflate. Builds a self-contained encrypted MDX fixture
# and asserts the reader recovers its entries. Needs mdx_reader.hpp (mdx/ is an
# internal subdir) and libdeflate (to compress the fixture's blocks).
add_fushi_test(mdx_encrypted_keyinfo_test mdx_encrypted_keyinfo_test.cpp
    "${FUSHI_SRC}/mdx"
    "${FUSHI_ROOT}/fushidicts_external/libdeflate")
# BUG-729 Phase B: import_mdx inlines a sibling <base>.css as the dict styles.css.
# Builds a real on-disk MDX (mdx_fixture.hpp) + sibling .css and asserts it lands.
add_fushi_test(simple_dict_css_test simple_dict_css_test.cpp
    "${FUSHI_ROOT}/fushidicts_external/libdeflate")
# The stylesheet is named by the entries' own <link>, which need not match the
# .mdx stem ("NLT（話し言葉）.mdx" + "NLT.css"); the stem-named sibling is only
# the fallback, and a ../ href must not escape the dictionary directory.
add_fushi_test(mdx_linked_css_name_test mdx_linked_css_name_test.cpp
    "${FUSHI_ROOT}/fushidicts_external/libdeflate")
# styles.css 第一行的「已内联样式表」标记：导入写出被内联的 <link> 名字，弹窗据此跳过
# 这些 <link>（散 css 不在媒体库，去取只会 404）；存量词典由 ensure 补写（排除媒体库
# 里有的名字），非简单词典不动。C ABI fushidicts_ensure_inlined_stylesheets 经真实导出
# 符号调，所以编进 fushidicts_ffi.cpp。
add_executable(mdx_inlined_stylesheets_marker_test
    "${CMAKE_CURRENT_SOURCE_DIR}/mdx_inlined_stylesheets_marker_test.cpp"
    "${FUSHI_ROOT}/fushidicts_ffi.cpp")
target_link_libraries(mdx_inlined_stylesheets_marker_test PRIVATE fushidicts libzstd_static Threads::Threads)
target_include_directories(mdx_inlined_stylesheets_marker_test PRIVATE
    "${CMAKE_CURRENT_SOURCE_DIR}" "${FUSHI_ROOT}/fushidicts_external/libdeflate")
if(MSVC)
  target_compile_options(mdx_inlined_stylesheets_marker_test PRIVATE /utf-8 /Zc:__cplusplus /permissive-)
endif()
add_test(NAME mdx_inlined_stylesheets_marker_test COMMAND mdx_inlined_stylesheets_marker_test)
# A headword may own several records: @@@LINK= resolves to all of them, and the
# <link> stylesheet scan skips leading records that carry no <link> (moopoint
# Monokakido MDX: search stubs ahead of the real article under the same key).
add_fushi_test(mdx_duplicate_key_redirect_test mdx_duplicate_key_redirect_test.cpp
    "${FUSHI_SRC}/mdx"
    "${FUSHI_ROOT}/fushidicts_external/libdeflate")
# MdxBuilder's "Title (No HTML code allowed)" placeholder means "no title":
# untitled .mdx files import under their file stems instead of colliding.
add_fushi_test(mdx_placeholder_title_test mdx_placeholder_title_test.cpp
    "${FUSHI_ROOT}/fushidicts_external/libdeflate")
# Scripts referenced by a bare <script src> sit next to the .mdx, not in the
# .mdd; they must join the media store so assets have ONE fetch-by-name channel.
add_fushi_test(mdx_sibling_script_media_test mdx_sibling_script_media_test.cpp
    "${FUSHI_ROOT}/fushidicts_external/libdeflate")
# BUG-2147: 同理的另外两路 —— 条目 <img src> 与样式表 url() 点名的松散兄弟文件
# （剑桥发音词典的 sound.png / cdoicons.woff，该词典没有 .mdd）此前一个都不收，
# 发音按钮渲染成 0×0 破图、点不着。
add_fushi_test(mdx_loose_asset_media_test mdx_loose_asset_media_test.cpp
    "${FUSHI_ROOT}/fushidicts_external/libdeflate")
# BUG-3234: an MDict inside a zip (and any .mdd) is extracted and mounted
# without holding the member / media companion in RAM -- peak private commit of
# a child import is bounded on Windows -- and the low_ram mode Android/iOS run
# in imports the same yomitan dictionary as the wide default.
add_fushi_test(import_memory_bound_test import_memory_bound_test.cpp
    "${FUSHI_SRC}"
    "${FUSHI_ROOT}/fushidicts_external/libdeflate")
if(WIN32)
  target_link_libraries(import_memory_bound_test PRIVATE psapi)
endif()
# Phase A: MDD (MDX media companion) parses byte-exact and auto-mounts into the
# dict as media.bin/idx; get_media_file returns the bytes by normalized path.
add_fushi_test(mdd_media_import_test mdd_media_import_test.cpp
    "${FUSHI_SRC}/mdx"
    "${FUSHI_ROOT}/fushidicts_external/libdeflate")
# Real .mdd writers emit `<Library_Data … Encoding="">` with UTF-16LE keys;
# defaulting that empty attribute to UTF-8 lost the entire media companion
# (fonts/images/audio/scripts) while the import still reported success.
add_fushi_test(mdd_empty_encoding_test mdd_empty_encoding_test.cpp
    "${FUSHI_SRC}/mdx"
    "${FUSHI_ROOT}/fushidicts_external/libdeflate")
# MDX records are inflated one block at a time (streaming import), so a record
# can straddle a block boundary and a @@@LINK= target can live in a different
# block than the redirect. Every other fixture emits a single record block and
# cannot reach those paths.
add_fushi_test(mdx_streaming_blocks_test mdx_streaming_blocks_test.cpp
    "${FUSHI_SRC}/mdx"
    "${FUSHI_ROOT}/fushidicts_external/libdeflate")
# MDict 1.2-era containers keep the first/last key copies in key block info
# unterminated; reading them with the v2 terminator drifted every block meta and
# failed the whole import with "record block info overflow" (qC77I6m6CK).
add_fushi_test(mdx_v1_container_test mdx_v1_container_test.cpp
    "${FUSHI_SRC}/mdx"
    "${FUSHI_ROOT}/fushidicts_external/libdeflate")
# BUG-6453：声明 GBK / Big5 等编码、内容不是 UTF-8 的 .mdx 导入要失败并说明编码，不能
# 把原始字节当 UTF-8 入库还报成功；内容本来就是合法 UTF-8（纯 ASCII）的照常导入。
add_fushi_test(mdx_legacy_encoding_test mdx_legacy_encoding_test.cpp
    "${FUSHI_ROOT}/fushidicts_external/libdeflate")
# import_breadcrumb_test includes "util/import_breadcrumb.hpp" rooted at
# fushidicts_src/.
add_fushi_test(import_breadcrumb_test import_breadcrumb_test.cpp
    "${FUSHI_SRC}")
# BUG-2952: the importer must end with an ImportResult, never a dead process
# (map_rw block reservation vs SIGBUS on a full disk, exception boundary,
# per-entry kanji tolerance). Includes hash/ and memory/ rooted at fushidicts_src/.
add_fushi_test(import_failure_boundary_test import_failure_boundary_test.cpp
    "${FUSHI_SRC}"
    "${FUSHI_ROOT}/fushidicts_external/utfcpp/source")
# Source-scan guard: walk fushidicts_src/ and require a null check after every
# libdeflate_alloc_decompressor(). The source root is passed on argv so the
# test does not depend on the runtime cwd.
add_executable(decompressor_null_guard_test
    "${CMAKE_CURRENT_SOURCE_DIR}/decompressor_null_guard_test.cpp")
if(MSVC)
  target_compile_options(decompressor_null_guard_test PRIVATE /utf-8 /Zc:__cplusplus /permissive-)
endif()
add_test(NAME decompressor_null_guard_test
         COMMAND decompressor_null_guard_test "${FUSHI_SRC}")

# win_utf8_import_test and dict_name_lifetime_test take external dictionary
# directories / pre-built zips on argv (no self-contained fixture), so they are
# NOT auto-registered as no-arg ctest cases. dict_name_uaf_e2e_test below is the
# self-contained, fixture-driven successor that covers the same BUG-052 path.

# key.index / type 3 meta 记录 / 存量词典原地升级（hash/dict_index.hpp、json/meta_record.hpp、
# fushidicts/upgrade.hpp）：旧式 / 旧式+升级 / 新式三种状态 lookup、query、query_kanji
# 逐字段相同（有无联合过滤器、混装）；核对记录上的键（假候选、A 指向 B 的记录）；
# 升级幂等、遗留临时文件 / 孤儿 blobs3.bin、key.index 损坏回退、引擎装着词典时升级。
# C ABI 入口 fushidicts_upgrade_dictionary 经真实导出符号调，所以编进 fushidicts_ffi.cpp。
add_executable(dict_upgrade_test
    "${CMAKE_CURRENT_SOURCE_DIR}/dict_upgrade_test.cpp"
    "${FUSHI_ROOT}/fushidicts_ffi.cpp")
target_link_libraries(dict_upgrade_test PRIVATE fushidicts libzstd_static Threads::Threads)
target_include_directories(dict_upgrade_test PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}" "${FUSHI_SRC}")
if(MSVC)
  target_compile_options(dict_upgrade_test PRIVATE /utf-8 /Zc:__cplusplus /permissive-)
endif()
add_test(NAME dict_upgrade_test
         COMMAND dict_upgrade_test
                 "${FUSHI_ROOT}/../../fushi/assets/transforms/ja.json")

# 词典翻阅（spec docs/specs/2026-12-10-mdx-browse-mode.md 第 1 批）：
# headword_fold_test —— 折叠规则 fold v1 的规则表（text_processor.hpp 裸名 include）；
# headword_index_test —— headwords.index 构建 / 读取 / 补建 / 失效 + HeadwordBrowser 检索、
#   窗口、定位、分段、取记录，经真实导出符号走一遍 C ABI（编进 fushidicts_ffi.cpp）；
# headword_index_memory_test —— 构建期内存上限（Windows 子进程峰值私有提交）。
add_fushi_test(headword_fold_test headword_fold_test.cpp
    "${FUSHI_SRC}/text_processor"
    "${FUSHI_ROOT}/fushidicts_external/utfcpp/source")
add_executable(headword_index_test
    "${CMAKE_CURRENT_SOURCE_DIR}/headword_index_test.cpp"
    "${FUSHI_ROOT}/fushidicts_ffi.cpp")
target_link_libraries(headword_index_test PRIVATE fushidicts libzstd_static Threads::Threads)
target_include_directories(headword_index_test PRIVATE
    "${CMAKE_CURRENT_SOURCE_DIR}" "${FUSHI_SRC}" "${FUSHI_ROOT}/fushidicts_external/libdeflate")
if(MSVC)
  target_compile_options(headword_index_test PRIVATE /utf-8 /Zc:__cplusplus /permissive-)
endif()
add_test(NAME headword_index_test COMMAND headword_index_test)
add_fushi_test(headword_index_memory_test headword_index_memory_test.cpp
    "${FUSHI_SRC}"
    "${FUSHI_ROOT}/fushidicts_external/libdeflate")
if(WIN32)
  target_link_libraries(headword_index_memory_test PRIVATE psapi)
endif()

# Every test executable, including the ones declared without add_fushi_test,
# links terminate_report.cpp: an exception escaping main() prints itself instead
# of ending a Release MSVC run with 0xc0000409 and no output.
get_property(_fushi_targets DIRECTORY PROPERTY BUILDSYSTEM_TARGETS)
foreach(_target IN LISTS _fushi_targets)
  get_target_property(_type ${_target} TYPE)
  if(_type STREQUAL "EXECUTABLE")
    target_sources(${_target} PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/terminate_report.cpp")
  endif()
endforeach()
