## BUG-6180 · system-tts-fallback-fixed-filename
- **报告**：2026-12-15（用户：PR #5244 审查）
- **真实性**：✅ 真 bug。单词音频的系统语音兜底每次都写同一个文件 `<outputDir>/tts_term_audio.wav`（`fushi/lib/src/creator/mining_tts_fallback.dart` 旧 `kSystemTtsTermAudioFileName` 与 `_synthesizeAtSourceSpeed` 的 system 分支）：两个不同词并发合成会互相覆盖；上一个词还在播放时合成下一个词，会改写正在播放 / 已交给调用方的文件（Windows 上写被播放器打开的文件还会失败）；变速产物 `tts_term_audio_x<倍速>` 同理每次重做、同样撞名。查词（`lookup_audio_playback.dart` `synthesizeLookupTtsFallback`）、制卡（`local_audio_enhancement.dart`，旧实现放支持目录）、复习卡字段编辑器与复习卡 TTS 四个调用点都受影响。
- **[x] ① 已修复** — 系统语音与朗读声音预设走同一条路：经全应用共用的 `TtsAudioCache`（键 = `systemTtsFallbackAudioIdentity`（`system_word_fallback` + 语言 + 平台）+ 文字），系统语音写缓存给的独占 `.part` 临时文件、由缓存校验后原子发布；产物复制成 `tts_term_<键前 16 位>.<扩展名>`（先写临时名再改名，同名同大小直接复用、不覆盖正在播放的文件）；同一产物路径 / 同一个词的在途请求合并成一个 Future（`_onceByPath`），变速产物同样按键复用。缓存按 LRU 淘汰、产物在登记过的临时区（制卡改用 `miningTtsTemp`，不再写支持目录），生命周期由既有清理负责。
- **[x] ② 已加自动化测试** — `fushi/test/creator/mining_tts_fallback_test.dart`：不同词并发合成各写各的文件且内容互不串、合成下一个词时已交出的文件字节不变；同一个词并发只调一次系统语音、拿到同一文件，再要命中缓存；同一文字不同语言是两份音频；变速产物按缓存键复用。
- **备注**：系统语音的缓存键不含「系统实际挑中的声音」（那由系统按语言决定、拿不到），用户在系统设置里换了某语言的默认声音后，已缓存的词要等缓存淘汰或在存储页清缓存才换声——与有声书「系统语音」预设的缓存口径一致。
