## BUG-6876 · 两个人一起说的台词在群唱气泡里只有一个首字头像
- **报告**：2026-12-25（用户：「宮城・仙台」一起说的台词显示一个「宮」字头像，应该换成两个人的头像）
- **真实性**：✅ 真 bug。选角表把合声记成一个连起来的角色名（「宮城・仙台」「海望+渚」），`fushi/lib/src/media/audiobook/visualizer/audiobook_lyric_timeline.dart` 的 `AudiobookSpeakerIndex.of` 把它当成一个独立的人发编号，没人给这个编号设过头像，`cappella_scene.dart` 就按首字画
- **[x] ① 已修复** — `castJointMembers`（`packages/fushi_engine/lib/tts/cast/series_cast.dart`）把合声拆成角色表里的每个人，说话人索引带上成员编号，群唱在同一个头像位里画每个人的头像（最多 4 张），点哪张看哪张大图。每一段都得是另一个认识的人才拆，「ジョン・スミス」这类人名不受影响；用户给合声单独设了头像时仍用那张。同类一并修：章节主角按合声里的每个人计数、主角选项不再列合声（`TtsCast.leadsOf` / `membersOf`），合声里全是主角时气泡在主角一侧，合声没单独配声音时用里面第一个配了声音的人（有声书与漫画配音，`CastVoiceAssignment.resolveOver`）
- **[x] ② 已加自动化测试** — `fushi/test/media/audiobook/visualizer/audiobook_lyric_timeline_test.dart`（合声组）、`fushi/test/media/music/visualizer/modes/cappella_visualizer_test.dart`（头像位布局、绘制与点击）、`packages/fushi_engine/test/tts/tts_cast_test.dart`（合声组：主角与声音）
- **备注**：用真实头像离屏渲染过 1～4 人的头像位；没有在运行中的 app 里打开原书复测
