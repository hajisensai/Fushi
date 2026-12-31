## BUG-7030 · 音乐分析：一处退出会取消别处正在等的分析
- **报告**：2026-12-31（代码审查发现，非用户上报）
- **真实性**：✅ 真 bug（在服务层测试复现）。`fushi/lib/src/media/music/analysis/music_audio_analysis_service.dart` 是全应用一份，旧的 `cancelExcept` 却按调用方自己的名单取消全部任务，一个使用者退出会取消别的使用者还在等的分析。目前只有歌词页一个使用类，两个歌词页实例交替时才会碰到，未在界面上复现。同一处还有两个竞态：取消没落地时又要同一首，会停在「没分析」（已复现）；刚请求就退出，之后仍会排上去白算。
- **[x] ① 已修复** — 服务记下每个使用者各要哪几首（`analyze` / `prefetch` 必须带 `owner`），`retainOnly` 只改自己的名单，没有任何使用者还要的才取消；取消落地与排队前都按同一判据再核一次。旧接口删除。
- **[x] ② 已加自动化测试** — `fushi/test/media/music/analysis/music_audio_analysis_service_test.dart` 的三条「BUG-7030」。
- **备注**：旧接口已无调用方，新使用者（如将来的智能衔接）接入时直接带自己的 owner。
