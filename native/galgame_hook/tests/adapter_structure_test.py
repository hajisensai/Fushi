#!/usr/bin/env python3
"""Static guard for the P1 adapter boundary."""

from __future__ import annotations

import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


class AdapterStructureTest(unittest.TestCase):
    def test_cmvs_install_success_is_independent_of_trampoline(self) -> None:
        adapters = ROOT / "hook" / "adapters"
        adapter = self._strip_comments((adapters / "cmvs_adapter.inc").read_text(encoding="utf-8"))
        runtime = self._strip_comments((adapters / "cmvs_lookup.inc").read_text(encoding="utf-8"))
        for signature in (
            "bool lookup_sensor_available() const",
            "fushi_voice_hook::LookupAdmissionReport lookupAdmission() const override",
        ):
            body = self._function_body(adapter, signature)
            self.assertIn("g_cmvs_hook_installation.enabled()", body)
            self.assertNotIn("g_cmvs_frame_original", body)
        tick = self._function_body(runtime, "void ProcessCmvsLookupTick()")
        self.assertIn("!g_cmvs_hook_installation.enabled()", tick)
        self.assertNotIn("g_cmvs_frame_original", tick)
        install = self._function_body(runtime, "bool InstallCmvsLookup()")
        self.assertIn("g_cmvs_hook_installation.Install(HookFn,", install)
        self.assertNotIn("if (g_cmvs_frame_original)", install)

    def test_cmvs_voice_lane_is_structural_and_game_thread_light(self) -> None:
        """BUG-2932：CMVS 逐句语音只认引擎组加载器返回的语音组 Ogg。

        * 站点只由主映像异常目录 + 结构判据解析：不读哈希 / 文件名 / 标题。
        * 游戏线程（detour → QueueCmvsVoice）只做判定与有界拷贝：不落盘、不写日志。
        * worker 先过 Ogg 页完整性再 WriteVoiceOggAt，写成功后才置资源已发布位；
          kResourceAudio 只在语音层已武装时宣告。
        """
        adapters = ROOT / "hook" / "adapters"
        core = self._strip_comments((adapters / "cmvs_voice_core.h").read_text(encoding="utf-8"))
        lane = self._strip_comments((adapters / "cmvs_voice.inc").read_text(encoding="utf-8"))
        adapter = self._strip_comments((adapters / "cmvs_adapter.inc").read_text(encoding="utf-8"))
        for forbidden in ("sha256", "matchesexecutable", "getmodulefilename",
                          "realive", "chronoclock", "icsn"):
            self.assertNotIn(forbidden, core.lower())
            self.assertNotIn(forbidden, lane.lower())
        queue = self._function_body(lane, "void QueueCmvsVoice(")
        for forbidden in ("HookLogLine", "WriteVoiceOggAt", "CreateFile", "CompleteOggBytes"):
            self.assertNotIn(forbidden, queue)
        for required in ("IsVoiceGroup", "IsVoiceMemberName", "HasOggHead", "kMaxMemberBytes"):
            self.assertIn(required, queue)
        worker = self._function_body(lane, "void ProcessCmvsVoiceTask(")
        self.assertLess(worker.index("CompleteOggBytes"), worker.index("WriteVoiceOggAt"))
        # 宿主只凭这一位把会话从引擎 PCM 环切到逐句资源配对；漏了它文件照写、配对照旧走 PCM。
        self.assertLess(worker.index("WriteVoiceOggAt"),
                        worker.index("kXAudioDiagGameResourcePublished"))
        self.assertNotIn("kXAudioDiagGameResourcePublished", queue)
        install = self._function_body(lane, "bool TryHookCmvsVoice()")
        self.assertIn("FindGroupLoaderSites", install)
        capabilities = self._function_body(
            adapter, "fushi_voice_hook::AdapterCapability capabilities() const override")
        self.assertIn("CmvsVoiceArmed()", capabilities)
        self.assertIn("AdapterCapability::kResourceAudio", capabilities)

    def test_cmvs_shift_is_owned_before_native_keyboard_consumption(self) -> None:
        source = self._strip_comments((ROOT / "hook/adapters/cmvs_lookup.inc").read_text(encoding="utf-8"))
        consumer = self._function_body(source, "void __fastcall CmvsInputDetour(")
        self.assertIn("OwnsReadyProvider", consumer)
        self.assertIn("AtomicLoadPreview64(&g_header->selected_text_thread_id)", consumer)
        self.assertIn("g_cmvs_shift_target.thread", consumer)
        self.assertIn("CmvsTargetStillLive(target)", consumer)
        self.assertLess(consumer.index("MaskCmvsShift(input)"), consumer.rindex("g_cmvs_input_original(input, a, b)"))
        tick = self._function_body(source, "void ProcessCmvsLookupTick()")
        self.assertNotIn("GetAsyncKeyState", tick)
        pending = self._function_body(source, "void ProcessPendingCmvsShift(")
        self.assertIn("SameShiftTarget(request.target, current)", pending)
        self.assertIn("PublishCmvsShiftTarget(request.target, frame)", pending)
        self.assertNotIn("raw_frame", pending)

    def test_artemis_lookup_is_structural_bounded_and_input_gated(self) -> None:
        """Artemis 查词：站点只来自结构签名，detour 有界，点击吞掉受宿主准入门控。

        * 站点：`ResolveSites` 只走唯一签名 + 结构交叉验证（工厂 → 构造 → 字形
          vtable → 绘制槽、Input::Update、光标映射），不读哈希/文件名/标题；
          任何一条不唯一或缺失都 fail closed、不装钩子。
        * 不碰 LunaHook 的构造函数站点：钩的是工厂，构造只拿来解析 vtable。
        * 游戏线程 detour 只做有界拷贝：不做文件 IO、不写日志、不发 IPC hit。
        * 吞点击：仅在新按下时判 eligible，且 eligible 必须过 NativeInputAllowed、
          护盾、前台与字形命中；hit 由 worker 在 OfferReady 之后发布。
        """
        adapters = ROOT / "hook" / "adapters"
        core = self._strip_comments(
            (adapters / "artemis_lookup_core.h").read_text(encoding="utf-8")
        )
        runtime = self._strip_comments(
            (adapters / "artemis_lookup.inc").read_text(encoding="utf-8")
        )
        adapter = self._strip_comments(
            (adapters / "artemis_adapter.inc").read_text(encoding="utf-8")
        )
        self.assertIn('#include "artemis_lookup.inc"', adapter)
        resolve = self._function_body(core, "inline SiteResult ResolveSites(")
        for required in (
            "FindGlyphFactory(image, &factory)",
            "case FactoryScan::kAmbiguous:\n      return SiteResult::kFactoryMissing;",
            "IsReadOnlyDataImageAddress",
            "MatchesGlyphForwarder(image, draw, 0x18u)",
            "MatchesGlyphForwarder(image, sibling, 0x10u)",
            "FindInputUpdate(image)",
            "if (update == 0u) return SiteResult::kUpdateMissing;",
            "FindUniquePatternInExecutableSections(image, cursor_pattern)",
        ):
            self.assertIn(required, resolve)
        # 工厂 / Input::Update 的结构扫描各自只认唯一命中，第二个候选即 fail closed；
        # 构造函数仍从工厂里的 call rel32 解码，不靠固定偏移。
        factory = self._function_body(core, "inline FactoryScan FindGlyphFactory(")
        self.assertIn("if (++count > 1u) return FactoryScan::kAmbiguous;", factory)
        match = self._function_body(core, "inline bool MatchFactoryAt(")
        self.assertIn("DecodeRel32CallTarget", match)
        update = self._function_body(core, "inline uintptr_t FindInputUpdate(")
        self.assertIn("(found != 0u && found != entry)) return 0u;", update)
        for forbidden in ("Sha256", "GetModuleFileName", "amanatu", "0x18d260"):
            self.assertNotIn(forbidden, resolve)
            self.assertNotIn(forbidden.lower(), core.lower())

        install = self._function_body(runtime, "bool InstallArtemisLookup()")
        self.assertIn("InstallArtemisHooksBatched(rt.sites)", install)
        self.assertIn("SiteResult::kResolved", install)
        # LunaHook owns the glyph constructor; only the factory, the draw slot
        # and Input::Update are detoured, in one MinHook transaction.
        batch = self._function_body(runtime, "bool InstallArtemisHooksBatched(")
        for target in ("sites.glyph_factory", "sites.glyph_draw", "sites.input_update"):
            self.assertIn(target, batch)
        self.assertNotIn("glyph_ctor", batch)
        self.assertIn("MH_ApplyQueued()", batch)
        self.assertNotIn("HookFn(", batch)

        for detour in (
            "void* __fastcall ArtemisGlyphFactoryDetour(",
            "void RecordArtemisDrawnGlyph(",
            "uint64_t __fastcall ArtemisInputUpdateDetour(",
            "void ClaimArtemisLeftButton(",
            "void PublishArtemisFrame(",
            "void ObserveArtemisTap(",
            "LRESULT CALLBACK ArtemisTapHookProc(",
        ):
            body = self._function_body(runtime, detour)
            for forbidden in (
                "CreateFile",
                "WriteFile",
                "ArtemisLookupLog",
                "PublishHit",
                "OfferReady",
                "ReadSelectedLookupText",
                "std::wstring",
                "new ",
                "malloc",
            ):
                self.assertNotIn(forbidden, body, f"{detour} {forbidden}")

        claim = self._function_body(runtime, "void ClaimArtemisLeftButton(")
        self.assertIn("!rt.claim.owned && value == artemis_lookup::kKeyStatePressed", claim)
        self.assertIn("DecideLeftButton", claim)
        self.assertIn("++rt.sampled_presses", claim)
        press = self._function_body(runtime, "bool ArtemisPressEligible(")
        self.assertIn("ArtemisPointEligible(window, cursor, submit)", press)
        eligible = self._function_body(runtime, "bool ArtemisPointEligible(")
        for required in (
            "NativeInputAllowed",
            "kLookupGeometryProviderIdArtemis",
            "ArtemisShieldActive(game)",
            "GetForegroundWindow() != game",
            "window != model.window",
            "HitTestModel",
        ):
            self.assertIn(required, eligible)
        # 触摸点按（BUG-2856）：系统把它提升成亚帧 WM_LBUTTONDOWN/UP，逐帧采样看不到。
        # 消息层只在 down 武装、up 处同一套准入门复核后提交；采样器在中间见过按下
        # 就归 claim 所有，消息本身原样放行（只观察不吞）。
        tap = self._function_body(runtime, "void ObserveArtemisTap(")
        for required in (
            "!rt.claim.owned",
            "ArtemisPointEligible(",
            "artemis_lookup::ArmTap(&rt.tap, eligible, rt.sampled_presses",
            "artemis_lookup::ReleaseTap(&rt.tap, rt.sampled_presses, eligible",
            "GetCurrentThreadId() != rt.game_thread",
        ):
            self.assertIn(required, tap)
        hook_proc = self._function_body(runtime, "LRESULT CALLBACK ArtemisTapHookProc(")
        self.assertIn("wparam == PM_REMOVE", hook_proc)
        self.assertIn("CallNextHookEx(nullptr, code, wparam, lparam)", hook_proc)
        release = self._function_body(core, "inline bool ReleaseTap(")
        self.assertIn("armed.sampled == sampled", release)
        shutdown = self._function_body(runtime, "void ShutdownArtemisLookup()")
        self.assertIn("ReleaseArtemisTapHook()", shutdown)
        tick = self._function_body(runtime, "void ProcessArtemisLookupTick()")
        self.assertLess(
            tick.index("g_geometry_provider_registry.OfferReady"),
            tick.index("ReadLatestArtemisSubmit"),
        )
        publish = self._function_body(runtime, "bool PublishArtemisLookupHit(")
        self.assertIn("submit.generation != model.generation", publish)
        registry = (ROOT / "hook" / "geometry_provider_registry.h").read_text(
            encoding="utf-8"
        )
        gated = registry[
            registry.index("kLookupGeometryNativeInputGatedProviders[]") :
        ]
        gated = gated[: gated.index("};")]
        self.assertIn("kLookupGeometryProviderIdArtemis", gated)

    @staticmethod
    def _siglus_source() -> str:
        adapters = ROOT / "hook" / "adapters"
        source = (adapters / "siglus_lookup.inc").read_text(encoding="utf-8")
        for name in ("siglus_lookup_input_diagnostics.inc", "siglus_lookup_click_target.inc",
                     "siglus_lookup_worker.inc", "siglus_lookup_click_policy.inc"):
            marker = f'#include "{name}"'
            if source.count(marker) != 1:
                raise AssertionError(f"Siglus production {name} must be included once")
            source = source.replace(marker, (adapters / name).read_text(encoding="utf-8"))
        return source

    @staticmethod
    def _strip_comments(source: str) -> str:
        """剥掉 `//` 行注释与 `/* */` 块注释。

        「顺序 / 不存在」类断言必须先剥：注释里出现同一个标识符会先被 index 命中，
        把守卫变成恒真或恒假（本仓反复踩过的坑）。
        """
        out = []
        i = 0
        n = len(source)
        while i < n:
            if source.startswith("//", i):
                j = source.find("\n", i)
                i = n if j < 0 else j
            elif source.startswith("/*", i):
                j = source.find("*/", i + 2)
                i = n if j < 0 else j + 2
            else:
                out.append(source[i])
                i += 1
        return "".join(out)

    @staticmethod
    def _member_body(source: str, signature: str) -> str:
        """按大括号配平取成员函数体（含签名）。

        **不要**改回「从签名往后取固定长度窗口」：这些成员是挨着定义的，窗口一溢出
        就会读到下一个函数，断言恒真。
        """
        at = source.index(signature)
        open_at = source.index("{", at)
        depth = 0
        for i in range(open_at, len(source)):
            if source[i] == "{":
                depth += 1
            elif source[i] == "}":
                depth -= 1
                if depth == 0:
                    return source[at : i + 1]
        raise AssertionError("unbalanced body for " + signature)

    def test_main_worker_only_uses_registry(self) -> None:
        source = (ROOT / "hook" / "dll_main.cpp").read_text(encoding="utf-8")
        # 行数预算防的是「引擎逻辑重新爬回 dll_main」——真正的判据是下面那三条
        # （必须经 registry、不得出现 TryHook）。系统头 include 与其解释注释不属于
        # 它要挡的东西，但也算行；上界随之从 700 抬到 720，判据本身不变。
        #
        # 不要改回「数总行数」：系统头 include、空行与解释注释都不是它要挡的东西，
        # 却一样计入总行。上界因此被反复顶破而一路抬（700 -> 720），每次都只是改数字；
        # BUG-2016 那次直接是两行 #include 把 719 推到 721，把 develop 打红。只改数字
        # 等于拆守卫：阈值跟着噪声漂，真正要挡的引擎逻辑反而有了越来越大的余地。
        # 改成只量代码行（剔注释、去空行、去 #include），量的就是判据本身想拦的那东西。
        code_lines = [
            line
            for line in self._strip_comments(source).splitlines()
            if line.strip() and not line.lstrip().startswith("#include")
        ]
        self.assertLess(len(code_lines), 520)
        self.assertIn("AdapterRegistry registry;", source)
        self.assertIn("registry.InstallStartupAdapters();", source)
        self.assertIn("registry.Poll();", source)
        self.assertNotIn("TryHook", source)

    def test_kirikiri_voice_enqueue_rejects_non_audio_payloads(self) -> None:
        # Both named-storage detours funnel through this one function; plugin-level
        # encrypted archive members (hashed physical names, ciphertext bytes) must be
        # dropped here by container magic, before a task slot is claimed.
        source = self._strip_comments(
            (ROOT / "hook/adapters/kirikiri_adapter.inc").read_text(encoding="utf-8"))
        body = self._function_body(source, "void EnqueueKirikiriVoiceResourceOwned(")
        gate = "fushi_voice_hook::KirikiriVoicePayloadExtension(data, len) == nullptr"
        self.assertIn(gate, body)
        self.assertLess(body.index(gate), body.index("g_kirikiri_voice_tasks[i]"))
        # COM IStream openers (the import stub and the TVPCreateStream convergence
        # point, BUG-2887) share one reader that funnels into the same gate.
        self.assertIn("EnqueueKirikiriVoiceResourceOwned(",
                      self._function_body(source, "void CaptureKirikiriVoiceIStream("))
        self.assertIn("CaptureKirikiriVoiceIStream(",
                      self._function_body(
                          source, "IStream* __stdcall Detour_TVPCreateIStreamStub("))
        self.assertIn("EnqueueKirikiriVoiceResourceOwned(",
                      self._function_body(
                          source,
                          "TjsBinaryStream* __fastcall Detour_TVPCreateBinaryStream("))

    def test_kirikiri_textrender_without_bound_instance_falls_back_to_classic(self) -> None:
        # BUG-2708: a TextRender plugin that is not bound to any message-layer instance
        # (KAGEX CustomMessageLayer, Senren Banka) must not leave the sensor with class-only
        # wrappers that never capture; the message layers get the classic processCh capture.
        source = (ROOT / "hook/adapters/kirikiri_adapter.inc").read_text(encoding="utf-8")
        sweep_start = source.index("global.fushiLookupSweepLayerRenderers = function()")
        sweep = source[sweep_start:source.index("global.fushiLookupFindGetRenderPatch", sweep_start)]
        # Never enumerate members (throwing getters crash the game, BUG-2116).
        self.assertNotIn("Dictionary.assign", sweep)
        self.assertNotIn(".assign(", sweep)
        self.assertIn("typeof layer[fields[f]] != \"Object\"", sweep)
        self.assertIn("global.fushiLookupPatchRendererInstance(renderer)", sweep)
        self.assertIn("return found;", sweep)
        # The msgwin plugin path keeps precedence; the fallback runs only without it.
        fallback = source[source.index("installStage = 32;"):source.index("installStage = 33;") + 200]
        self.assertIn("if(global.fushiLookupSweepLayerRenderers() == 0)", fallback)
        self.assertIn("global.fushiLookupClassicSource = global.fushiLookupClassicSource | 1;", fallback)
        self.assertIn("global.fushiLookupSweepClassicLayers();", fallback)
        # Re-sweep on KAG stable/run edges so re-created layers are covered too.
        refresh = source[source.index("global.fushiLookupRefreshCaptureBridges = function()"):]
        refresh = refresh[:refresh.index("};")]
        self.assertIn("global.fushiLookupSweepLayerRenderers();", refresh)

    def test_kirikiri_inert_msgwin_plugin_falls_back_to_classic(self) -> None:
        # BUG-2721: PARQUET (2021) registers kag.renderMsgwinPlugin but getRender returns
        # void on every line and renders stays empty; the text is drawn by the MessageLayer.
        # The install-time either/or dispatch must not strand such a build on the msgwin
        # branch. The criterion is the plugin's observed behaviour (never timing), and the
        # demotion is reversible once getRender yields a real render.
        source = (ROOT / "hook/adapters/kirikiri_adapter.inc").read_text(encoding="utf-8")
        demote = source[source.index("global.fushiLookupDemoteInertMsgwin = function()"):]
        demote = demote[:demote.index("global.fushiLookupRestoreActiveMsgwin = function()")]
        self.assertIn("!global.fushiLookupMsgwinVoidSeen || global.fushiLookupMsgwinYielded", demote)
        self.assertIn("renders.count > 0)", demote)
        self.assertIn("global.fushiLookupMsgwinDemoteExit = 4;", demote)
        self.assertIn("if(global.fushiLookupSweepLayerRenderers() == 0)", demote)
        self.assertIn("global.fushiLookupClassicSource = global.fushiLookupClassicSource | 1;", demote)
        restore = source[source.index("global.fushiLookupRestoreActiveMsgwin = function()"):]
        restore = restore[:restore.index("};")]
        self.assertIn("global.fushiLookupClassicSource & ~1", restore)
        # Observation lives in the getRender wrapper, after the game's own call.
        wrapper = source[source.index("global.fushiLookupMakeGetRenderWrapper = function(owner)"):]
        wrapper = wrapper[:wrapper.index("global.fushiLookupInstallGetRenderBridge = function()")]
        self.assertLess(wrapper.index("(original incontextof this)(...)"),
                        wrapper.index("global.fushiLookupMsgwinVoidSeen = true;"))
        self.assertIn("global.fushiLookupRestoreActiveMsgwin();", wrapper)
        # Checked on every capture-bridge refresh (KAG run edge), which does not depend on
        # geometry having been captured; the sentence-surface refresh would be circular.
        refresh = source[source.index("global.fushiLookupRefreshCaptureBridges = function()"):]
        refresh = refresh[:refresh.index("};")]
        self.assertIn("global.fushiLookupDemoteInertMsgwin();", refresh)
        sweep = source[source.index("global.fushiLookupSweepLayerRenderers = function()"):]
        sweep = sweep[:sweep.index("return found;")]
        self.assertIn("!global.fushiLookupMsgwinInert) return 0;", sweep)
        # Classic instance wrappers capture only while bit 0 is on, so a restored msgwin
        # build never has two geometry sources.
        classic = source[source.index("global.fushiLookupPatchClassicLayer = function(layer)"):]
        classic = classic[:classic.index("global.fushiLookupSweepClassicLayers = function()")]
        self.assertEqual(classic.count("if((global.fushiLookupClassicSource & 1) != 0)"), 2)

    def test_launch_runs_loader_init_gate_before_injection(self) -> None:
        # The primary thread initialises TLS-callback executables itself, but only when the
        # KiriKiri launch profile (XP3 archive signature beside the exe; no title/hash/exe
        # name) declares the gate. Owner 2026-09-26: every non-KiriKiri exe keeps the
        # pre-gate launch timing, so the gate must never be admitted by PE structure alone.
        source = self._strip_comments(
            (ROOT / "injector/injector_main.cpp").read_text(encoding="utf-8"))
        launch = self._function_body(source, "int RunLaunch(")
        self.assertIn("ReadPeLaunchLayout(exe)", launch)
        self.assertIn(
            "fushi_voice_hook::SelectKirikiriLaunchProfile(LooksLikeKirikiriRuntime(exe))",
            launch)
        admission = "ShouldUseLoaderInitGate(\n            pe_layout, true, kirikiri_profile.loader_init_gate)"
        self.assertIn(admission, launch)
        # Exactly one admission site, and no PE-structure-only (two-argument) admission.
        self.assertEqual(launch.count("ShouldUseLoaderInitGate("), 1)
        self.assertNotIn("ShouldUseLoaderInitGate(pe_layout, true)", source)
        self.assertLess(launch.index("SelectKirikiriLaunchProfile("),
                        launch.index("ShouldUseLoaderInitGate("))
        self.assertLess(launch.index("ReadPeLaunchLayout(exe)"),
                        launch.index("ShouldUseLoaderInitGate("))
        self.assertLess(launch.index("RunLoaderInitGate("), launch.index("RunInjection("))
        gate_condition = launch[:launch.index("ShouldUseLoaderInitGate(")]
        for guard in ("launched_suspended", "!resumed_before_discovery",
                      "!delayed_attach", "!follow_children"):
            self.assertIn(guard, gate_condition[-400:])
        # The KiriKiri judgment is the structural XP3 archive signature from the profile
        # header, not a title / exe-name / hash table.
        kirikiri = self._function_body(source, "bool LooksLikeKirikiriRuntime(")
        self.assertIn("fushi_voice_hook::DirectoryLooksLikeKirikiri(", kirikiri)
        self.assertIn('L"*.xp3"', kirikiri)
        self.assertNotIn("Sha256File", kirikiri)
        self.assertNotIn("ExecutableBaseName", kirikiri)
        signature = (ROOT / "include/kirikiri_launch_signature.h").read_text(encoding="utf-8")
        self.assertIn("'X', 'P', '3', 0x0D, 0x0A, 0x20, 0x0A, 0x1A, 0x8B, 0x67, 0x01", signature)
        gate_header = self._strip_comments(
            (ROOT / "include/loader_init_gate.h").read_text(encoding="utf-8"))
        should = self._function_body(gate_header, "inline bool ShouldUseLoaderInitGate(")
        self.assertIn("engine_profile_requests_gate", should)
        # BUG-1192: a SteamStub exe falling back to a direct launch must say so.
        steam_fallback = launch[launch.index("RunSteamLaunch("):launch.index("creation_flags")]
        self.assertIn("pe_layout.steam_stub", steam_fallback)
        gate = self._function_body(source, "LoaderInitGateOutcome RunLoaderInitGate(")
        # Original entry bytes are restored on the reached path ...
        reached = gate[gate.index("if (reached) {"):]
        reached = reached[:reached.index("}")]
        self.assertIn("restore();", reached)
        self.assertIn("return Outcome::kParkedAtEntry;", reached)
        # ... but once the image rewrote its own entry (in-place unpacker) the gate must not
        # suspend the primary thread (it may hold the loader lock mid TLS callback: a remote
        # LoadLibraryW would then deadlock), must not write the entry back, must not touch
        # the page protection, and hands the game over as an already running process.
        rewritten = gate[gate.index("if (entry_rewritten) {"):gate.index("if (reached) {")]
        for forbidden in ("SuspendThread(", "restore();", "WriteProcessMemory(",
                          "VirtualProtectEx("):
            self.assertNotIn(forbidden, rewritten)
        self.assertIn("return Outcome::kLeftRunning;", rewritten)
        self.assertNotIn("continuing with the process initialised", gate)
        # The rewrite probe runs while the thread is running (before it is suspended for the
        # IP check), so leaving the loop there leaves it running.
        loop = gate[gate.index("while (GetTickCount64() - idle_since < kGateTimeoutMs)"):
                    gate.index("if (entry_rewritten) {")]
        self.assertLess(loop.index("entry_rewritten = true;"), loop.index("SuspendThread(thread)"))
        # A timeout never parks the thread mid-initialisation either: it is resumed and the
        # game attached as a running process.
        tail = gate[gate.index("const bool alive = WaitForSingleObject(process, 0) == WAIT_TIMEOUT;"):]
        self.assertIn("ResumeThread(thread);", tail)
        self.assertTrue(tail.rstrip().endswith("return Outcome::kLeftRunning;\n}")
                        or tail.rstrip().endswith("return Outcome::kLeftRunning;\r\n}"))
        # RunLaunch then takes the running-process attach path: no post-injection resume
        # (the injector no longer owns a suspended primary thread) and no kill on readiness
        # timeout.
        running = self._function_body(launch, "if (loader_gate_left_running)")
        self.assertIn("resumed_before_discovery = true;", running)
        self.assertIn("WaitForReadyGameWindow(pi.hProcess, pi.dwProcessId, 20000)", running)
        self.assertNotIn("TerminateProcess(", running)
        self.assertLess(launch.index("if (loader_gate_left_running) {"),
                        launch.index("MustResumeAfterInjection("))
        # Time spent on visible UI (a TLS-callback notice waiting for OK) is not a
        # timeout, and the host is told so it pauses its own ready budget.
        self.assertIn("ProcessHasVisibleTopLevelWindow(pid)", gate)
        self.assertIn("if (ui_visible) idle_since = now;", gate)
        self.assertIn('"WAIT pid=%lu reason=%s\\n"', gate)

    def test_luca_x64_language_count_is_read_per_message(self) -> None:
        # The count global is zero until the engine boots; a launch-time
        # injection must not turn that zero into a final site rejection.
        source = (ROOT / "hook" / "adapters" / "luca_adapter.inc").read_text(
            encoding="utf-8")
        resolve = self._function_body(source, "bool ResolveLucaSites()")
        self.assertIn("rt.record_count_source =", resolve)
        self.assertNotIn("rt.record_count == 0u", resolve)
        self.assertNotIn("rt.record_count > luca::kMaxMessageRecords", resolve)
        reader = self._function_body(source, "uint32_t ReadLucaMessageRecordCount()")
        self.assertIn("luca::X64AdmittedRecordCount(count)", reader)

    def test_luca_owns_its_text_lane_and_fences_luna(self) -> None:
        # LucaSystem joins the native text-owner handshake: Pending before
        # Ready, NativeOwned once the MESSAGE lane is hooked (Luna never
        # starts, so its unrelated generic threads never appear), LunaAllowed
        # on a final rejection or a failed startup.
        worker = self._function_body(
            self._strip_comments(
                (ROOT / "hook" / "dll_main.cpp").read_text(encoding="utf-8")),
            "DWORD WINAPI HookWorker(")
        self.assertLess(worker.index("InitializeNativeTextOwner(g_header,"),
                        worker.index("registry.native_text_candidate()"))
        self.assertLess(worker.index("registry.native_text_candidate()"),
                        worker.index("SignalReady"))
        registry = self._strip_comments(
            (ROOT / "hook" / "adapter_registry.inc").read_text(encoding="utf-8"))
        candidate = self._function_body(
            registry, "bool native_text_candidate() const")
        self.assertIn("siglus_.probe()", candidate)
        self.assertIn("luca_.probe()", candidate)
        fail = self._function_body(registry, "void FailNativeTextStartup()")
        self.assertIn("siglus_.FailTextStartup();", fail)
        self.assertIn("luca_.FailTextStartup();", fail)
        # Siglus runs InstallText on every process; on another engine's
        # Pending owner it must neither hook nor settle anything.
        siglus_install = self._function_body(registry, "void InstallText()")
        self.assertLess(siglus_install.index("!probe()"),
                        siglus_install.index("TryHookSiglusExactText"))
        siglus_fail = self._function_body(registry, "void FailTextStartup()")
        self.assertLess(siglus_fail.index("if (!probe()) return;"),
                        siglus_fail.index("CompleteNativeTextOwner"))
        luca = self._strip_comments(
            (ROOT / "hook" / "adapters" / "luca_adapter.inc").read_text(
                encoding="utf-8"))
        adapter = luca[luca.index("class LucaAdapter final"):]
        settle = self._function_body(adapter, "void SettleTextOwner()")
        self.assertLess(settle.index("LucaTextOwnerDecision()"),
                        settle.index("CompleteNativeTextOwner(g_header, true, false)"))
        self.assertIn("CompleteNativeTextOwner(g_header, false, false)", settle)
        install = self._function_body(adapter, "bool install() override")
        self.assertLess(install.index("InstallLucaText()"),
                        install.index("SettleTextOwner();"))
        pending = self._function_body(adapter, "void ProcessPendingEvents()")
        self.assertLess(pending.index("InstallLucaText()"),
                        pending.index("SettleTextOwner();"))
        luca_fail = self._function_body(adapter, "void FailTextStartup()")
        self.assertIn("CompleteNativeTextOwner(g_header, false, false)", luca_fail)
        # Ownership follows structural evidence, not the retry window: the
        # decision reads the first scan's result, never the window/elapsed time.
        decision = self._function_body(
            luca, "luca::TextOwnerDecision LucaTextOwnerDecision()")
        self.assertIn("luca::DecideTextOwner(g_luca.scanned, g_luca.site_result,",
                      decision)
        self.assertNotIn("kLucaSiteRetryWindowMs", decision)
        self.assertNotIn("g_luca.resolved", decision)
        install_text = self._function_body(luca, "bool InstallLucaText()")
        self.assertLess(install_text.index("ResolveLucaSites()"),
                        install_text.index("rt.scanned = true;"))

    def test_every_adapter_is_an_independent_include(self) -> None:
        source = (ROOT / "hook" / "dll_main.cpp").read_text(encoding="utf-8")
        adapters = {
            "unity_adapter.inc": "Unity IL2CPP AudioClip",
            "windows_audio_adapter.inc": "IXAudio2SourceVoice",
            "siglus_adapter.inc": "SiglusEngine OVK",
            "kirikiri_adapter.inc": "KiriKiri",
            "renpy_adapter.inc": "Ren'Py",
            "text_render_adapter.inc": "grab dialogue text",
            "loopback_adapter.inc": "WASAPI loopback",
        }
        for filename, marker in adapters.items():
            path = ROOT / "hook" / "adapters" / filename
            self.assertTrue(path.is_file(), filename)
            self.assertIn(marker, path.read_text(encoding="utf-8"))
            self.assertIn(f'#include "adapters/{filename}"', source)

    def test_v19_geometry_publishers_use_registry_lifecycle(self) -> None:
        adapter_root = ROOT / "hook" / "adapters"
        publishers = []
        for path in sorted(adapter_root.rglob("*")):
            if not path.is_file() or path.suffix.lower() not in {
                ".c",
                ".cc",
                ".cpp",
                ".cxx",
                ".h",
                ".hpp",
                ".inc",
            }:
                continue
            source = path.read_text(encoding="utf-8")
            if "g_geometry_provider_registry.PublishHit" not in source:
                continue
            publishers.append(path.relative_to(adapter_root).as_posix())
            lifecycle_source = source
            if path.name == "hunex_gge_lookup_runtime.inc":
                # 该 runtime 是 HUNEX adapter 的纯 include 单元；provider 的
                # OfferReady/Retire 由包含它的 adapter worker/teardown 持有。
                owner = (adapter_root / "hunex_gge_adapter.inc").read_text(
                    encoding="utf-8"
                )
                self.assertIn('#include "hunex_gge_lookup_runtime.inc"', owner)
                lifecycle_source += owner
            if path.name == "siglus_lookup_worker.inc":
                owner = (adapter_root / "siglus_lookup.inc").read_text(encoding="utf-8")
                self.assertIn('#include "siglus_lookup_worker.inc"', owner)
                lifecycle_source += owner
            self.assertIn(
                "g_geometry_provider_registry.OfferReady", lifecycle_source
            )
            self.assertIn("g_geometry_provider_registry.Retire", lifecycle_source)

        self.assertEqual(21, len(publishers), publishers)
        self.assertIn("system4_lookup.inc", publishers)
        self.assertIn("softpal_lookup.inc", publishers)
        self.assertIn("luca_lookup.inc", publishers)
        self.assertIn("luca_x64_lookup.inc", publishers)
        self.assertIn("kogado_hy_lookup.inc", publishers)
        self.assertIn("artemis_lookup.inc", publishers)
        self.assertIn("yuris_lookup.inc", publishers)
        self.assertIn("malie_lookup.inc", publishers)
        self.assertIn("fvp_lookup.inc", publishers)
        self.assertIn("bgi_lookup.inc", publishers)
        self.assertIn("unity_mono_lookup.inc", publishers)
        self.assertIn("cmvs_lookup.inc", publishers)
        self.assertIn("hunex_gge_lookup_runtime.inc", publishers)
        self.assertIn("smash_fzmedia_lookup.inc", publishers)

        leaf = (ROOT / "hook" / "adapters" / "leaf_aquaplus_adapter.inc").read_text(
            encoding="utf-8"
        )
        leaf_publication = self._function_body(leaf, "bool PublishLeafLookupHit(")
        self.assertIn(
            "publication.geometry_generation = payload.geometry_generation;",
            leaf_publication,
        )
        self.assertNotIn(
            "publication.geometry_generation = payload.sentence_epoch;",
            leaf_publication,
        )

    def test_geometry_publishers_declare_an_admitted_coordinate_space(self) -> None:
        """每个几何发布者的坐标域必须是被 host 直连路径认过的两种之一。

        host 的直连覆盖窗（fushi/windows/runner/gal_direct_card_geometry.h）把
        `view` 按等比缩放 + 居中映射到游戏客户区，再以字形矩形贴附卡片。该映射的正确性
        建立在一条**跨仓约定**上：

          * ClientPhysicalPixels 的发布者，view 必须就是客户区 —— 此时 scale 恒为 1、
            信箱边为 0，映射退化成恒等变换，与放开 1:1 闸门之前逐像素相同；
          * PrimaryLayer 的发布者（目前只有 KiriKiri），view 是引擎画布 —— 正是需要
            那次缩放的那一个。

        若将来有适配器发布 LayoutLocal（IPC 枚举允许，见 voice_hook_ipc.h 的
        IsPublicationSane 上界），它的坐标既不是客户区也不是画布，host 仍会照着上面
        两条之一去缩放，症状是「卡片贴在离谱的位置」，而三边都不报错。本守卫让这种
        新增在**编译期之外的最早时刻**变红，逼调用方回来改 host 的映射，而不是等真机。
        """
        adapter_root = ROOT / "hook" / "adapters"
        admitted = {
            "kLookupCoordinateSpaceClientPhysicalPixels",
            "kLookupCoordinateSpacePrimaryLayer",
        }
        seen: dict[str, str] = {}
        for path in sorted(adapter_root.rglob("*.inc")):
            source = self._strip_comments(path.read_text(encoding="utf-8"))
            if "g_geometry_provider_registry.PublishHit" not in source:
                continue
            name = path.relative_to(adapter_root).as_posix()
            marker = "publication.coordinate_space ="
            at = source.find(marker)
            self.assertNotEqual(-1, at, f"{name} 必须显式声明 coordinate_space")
            tail = source[at + len(marker) : at + len(marker) + 200]
            spaces = [c for c in admitted if c in tail]
            self.assertEqual(
                1,
                len(spaces),
                f"{name} 的 coordinate_space 不在 host 直连路径认过的集合里：{tail.strip()[:80]}",
            )
            seen[name] = spaces[0]

        self.assertEqual(21, len(seen), seen)
        self.assertEqual(
            "kLookupCoordinateSpaceClientPhysicalPixels", seen["system4_lookup.inc"]
        )
        self.assertEqual(
            "kLookupCoordinateSpaceClientPhysicalPixels", seen["softpal_lookup.inc"]
        )
        self.assertEqual(
            "kLookupCoordinateSpaceClientPhysicalPixels", seen["luca_lookup.inc"]
        )
        self.assertEqual(
            "kLookupCoordinateSpaceClientPhysicalPixels", seen["luca_x64_lookup.inc"]
        )
        self.assertEqual(
            "kLookupCoordinateSpaceClientPhysicalPixels", seen["fvp_lookup.inc"]
        )
        self.assertEqual(
            "kLookupCoordinateSpaceClientPhysicalPixels",
            seen["kogado_hy_lookup.inc"],
        )
        self.assertEqual(
            "kLookupCoordinateSpaceClientPhysicalPixels", seen["bgi_lookup.inc"]
        )
        self.assertEqual(
            "kLookupCoordinateSpaceClientPhysicalPixels", seen["malie_lookup.inc"]
        )
        self.assertEqual("kLookupCoordinateSpaceClientPhysicalPixels", seen["cmvs_lookup.inc"])
        self.assertEqual(
            "kLookupCoordinateSpaceClientPhysicalPixels", seen["unity_mono_lookup.inc"]
        )
        self.assertEqual(
            "kLookupCoordinateSpaceClientPhysicalPixels", seen["artemis_lookup.inc"]
        )
        # PrimaryLayer 是唯一需要 host 做画布→客户区缩放的域；它多一个成员就意味着
        # 多一个引擎走那条缩放路径，必须连同 host 的映射与其单测一起复核。
        primary = sorted(
            n for n, c in seen.items() if c == "kLookupCoordinateSpacePrimaryLayer"
        )
        self.assertEqual(["kirikiri_adapter.inc"], primary, seen)

    def test_sgre_lookup_uses_game_parsed_draw_state(self) -> None:
        source = (
            ROOT / "hook" / "adapters" / "sgre_lookup.inc"
        ).read_text(encoding="utf-8")
        anchors = (
            ROOT / "hook" / "adapters" / "sgre_anchors.h"
        ).read_text(encoding="utf-8")
        detour = source.split("void __fastcall SgreTextDrawDetour", 1)[1]
        detour = detour.split("bool InstallSgreLookupSensor", 1)[0]
        snapshot = detour.index("CaptureSgreLookupDrawState(text_surface)")
        original = detour.index("g_sgre_text_draw_original(text_surface)")
        self.assertLess(snapshot, original)
        # The measured draw boundary lives in the known-build table; the hook
        # site itself reads the resolved anchor set and never a raw constant.
        self.assertIn("kSgreTextDrawRva", anchors)
        self.assertIn("kSgreScenarioTextVtableRva", anchors)
        self.assertIn("kSgreKnownBuilds", anchors)
        install = source.split("bool InstallSgreLookupSensor", 1)[1]
        install = install.split("bool ReadLatestSgreLookupCapture", 1)[0]
        self.assertNotIn("kSgreTextDrawRva", install)
        self.assertNotIn("kSgreScenarioTextVtableRva", install)
        self.assertIn("g_sgre_anchors.text_draw.rva", install)
        self.assertIn("g_sgre_anchors.scenario_text_vtable.rva", install)
        self.assertLess(
            install.index("!g_sgre_anchors.lookup_sensor_available()"),
            install.index("g_sgre_anchors.text_draw.rva"),
        )
        self.assertIn("kSgreDrawVisibleGlyphsOffset", source)
        self.assertIn("kSgreGlyphCharacterOffset", source)
        self.assertIn("kSgreGlyphDrawXOffset", source)
        self.assertIn("kSgreGlyphDrawYOffset", source)
        self.assertIn("MatchesSgreScenarioDrawMetrics", source)
        self.assertNotIn("g_sgre_text_layout_original", source)
        self.assertNotIn("LunaNormalizeMagesControls", source)
        self.assertNotIn("kLookupDiagLunaKnownHookReady", source)

    def test_sgre_lookup_inc_call_sites_use_the_tested_helpers(self) -> None:
        """`.inc` 里的调用点没有任何 CTest 编译单元覆盖，只能源码守。

        `tests/sgre_adapter_test.cpp` 只 include `sgre_lookup.h`，所以
        `SgreLookupHitTextGeneration` / `SgreScenarioLineHeightForClient` 这两个
        纯函数本身是真跑过的；把它们**接进** `sgre_lookup.inc` 的那两行却在任何
        翻译单元之外——BUG-2085 / BUG-2083 的整条修复回退掉，ctest 照样全绿。
        """
        source = (
            ROOT / "hook" / "adapters" / "sgre_lookup.inc"
        ).read_text(encoding="utf-8")

        # BUG-2085 — 点击载荷的 text_generation 必须是「精确文本那一行的行序号」，
        # 不是查词捕获计数器；退回 capture_generation 就等于制卡永远配不上句子。
        publish = self._function_body(
            source, "bool PublishSgreLookupHit(uint64_t capture_generation"
        )
        self.assertIn(
            "publication.text_generation = fushi_voice_hook::"
            "SgreLookupHitTextGeneration(",
            publish,
        )
        self.assertNotIn(
            "publication.text_generation = capture_generation", publish
        )

        # BUG-2083 — 台词面判据的期望行高必须按实时客户区算（设计 40 x 渲染缩放）；
        # 钉成 0 会让门退回自洽带，1080p 窗口下的误判正是这条 bug 的原样。
        copy_draw = self._function_body(
            source, "SgreLookupCaptureResult CopySgreLookupDrawState("
        )
        self.assertIn(
            "expected_line_height = fushi_voice_hook::"
            "SgreScenarioLineHeightForClient(",
            copy_draw,
        )
        self.assertIn("MatchesSgreScenarioDrawMetrics", copy_draw)
        self.assertIn(
            "capture->layout_glyph_count = static_cast<uint32_t>(glyph_count);",
            copy_draw,
        )

        # BUG-2892 — 渲染器先排好整句、再抬可见字数做打字机效果；只有整句显示完才是
        # 一条台词。门一丢，「聞か」「聞かれ」这些逐字前缀就各自成了文本通道的一行。
        capture = self._function_body(
            source, "void CaptureSgreLookupDrawState(void* text_surface)"
        )
        gate = capture.index("IsSgreScenarioLineFullyRevealed(")
        publish_text = capture.index(
            "PublishSgreExactText(snapshot, text_surface, first_glyph_tick)"
        )
        self.assertLess(gate, publish_text)
        self.assertEqual(capture.count("PublishSgreExactText("), 1)

        # BUG-4206 — 每一帧（含打字前缀）都要先记场景页，发布时的文本时间戳是该页
        # 首个字形出现的时刻，不是整句显示完的时刻；语音按页绑定 textseq 靠的就是它。
        observe = capture.index("ObserveSgreScenarioPage(snapshot)")
        self.assertLess(observe, gate)
        publish_fn = self._function_body(
            source, "uint64_t PublishSgreExactText(const SgreLookupCapture& snapshot,"
        )
        self.assertIn("write.timestamp_ms = first_glyph_tick;", publish_fn)
        self.assertIn(
            "g_sgre_scenario_pages.MarkPublished(published, GetTickCount64());",
            publish_fn,
        )

        # BUG-4206 — 资源语音必须按场景页绑定 textseq 再落盘，等待由 HookWorker
        # 每轮推进、有界收束；绕过绑定直接按播放时刻写无标记文件就回到了这条 bug。
        adapter = (
            ROOT / "hook" / "adapters" / "sgre_adapter.inc"
        ).read_text(encoding="utf-8")
        handle = self._function_body(
            adapter, "bool HandleSgreCompressedResource("
        )
        self.assertIn("TryPublishSgreVoice(&voice", handle)
        self.assertNotIn("WriteVoiceOggAt(", handle)
        try_publish = self._function_body(
            adapter, "bool TryPublishSgreVoice(SgrePendingVoice* voice"
        )
        self.assertIn("ResolveSgreVoicePage(", try_publish)
        self.assertIn("voice->voice_tick, text_event_id);", try_publish)
        # BUG-4206 审查 — 等页的语音不能被丢：队列满淘汰最旧一条、adapter 收尾都按
        # 当下已知的页做最终裁决再落盘（所属页已发布仍带 textseq），不直接 clear。
        self.assertIn("/*final_pass=*/true);", handle)
        shutdown = self._member_body(adapter, "void shutdown() override")
        self.assertIn("FlushSgrePendingVoices();", shutdown)
        self.assertNotIn("g_sgre_pending_voices.clear()", shutdown)
        flush = self._function_body(adapter, "void FlushSgrePendingVoices()")
        self.assertLess(
            flush.index("TryPublishSgreVoice(&voice, /*final_pass=*/true);"),
            flush.index("g_sgre_pending_voices.clear();"),
        )
        pump = self._member_body(adapter, "void ProcessPendingEvents()")
        self.assertLess(
            pump.index("ProcessSgrePendingVoices();"),
            pump.index("if (!probe() || !g_sgre_anchors_resolved) return;"),
        )

        # BUG-2087 审查缺陷 D — 两个高亮窗都是 WS_EX_TOPMOST。悬浮分支靠 game_point
        # 自带前台判据，词高亮分支必须显式带上同一个 game_foreground，否则卡片弹出后
        # Alt+Tab 走开，高亮窗会一直盖在别的应用上。
        tick = self._function_body(source, "void ProcessSgreLookupTick()")
        self.assertIn("const bool game_foreground = GetForegroundWindow() == game;", tick)
        self.assertIn("game_foreground && point_window != nullptr", tick)
        self.assertIn("if (game_foreground && popup_visible &&", tick)

    def test_exact_lookup_clicks_revalidate_logical_generation(self) -> None:
        sgre = (
            ROOT / "hook" / "adapters" / "sgre_lookup.inc"
        ).read_text(encoding="utf-8")
        siglus = self._siglus_source()

        sgre_up = self._function_body(sgre, "SgreGetDeviceStateDetour(")
        self.assertIn("SgreLookupPayloadMatchesPublishedTarget", sgre_up)
        sgre_worker = self._function_body(sgre, "void ProcessSgreLookupTick()")
        self.assertLess(
            sgre_worker.index("ReadLatestSgreLookupCapture"),
            sgre_worker.index("ReadLatestSgreLookupClickSubmit"),
        )
        self.assertLess(
            sgre_worker.index("g_geometry_provider_registry.OfferReady"),
            sgre_worker.index("ReadLatestSgreLookupClickSubmit"),
        )
        self.assertLess(
            sgre_worker.index("ReadLatestSgreLookupClickSubmit"),
            sgre_worker.index("PublishSgreLookupClickPayload(click_event.payload)"),
        )
        sgre_publish = self._function_body(
            sgre, "bool PublishSgreLookupClickPayload("
        )
        self.assertIn("IsSgreLookupPayloadCurrent(payload)", sgre_publish)
        self.assertIn("payload.logical_generation", sgre_publish)
        self.assertNotIn("payload.capture_seq", sgre_publish)

        siglus_up = self._function_body(siglus, "FilterSiglusLookupLeftButtonSample(")
        self.assertIn("SiglusLookupPayloadMatchesPublishedTarget", siglus_up)
        wrappers = (ROOT / "hook" / "adapters" / "siglus_lookup_input.inc").read_text(encoding="utf-8")
        for name in ("Detour_SiglusGetKeyState(", "Detour_SiglusGetKeyboardState("):
            self.assertIn("FilterSiglusLookupLeftButtonSample", self._function_body(wrappers, name))
        siglus_publish = self._function_body(
            siglus, "SiglusLookupSubmissionResult TryPublishSiglusLookupPayload("
        )
        self.assertEqual(siglus_publish.count("payload, required_glyph_seq, awaiting_glyph_seq, rejection)"), 2)
        siglus_capture = self._function_body(
            siglus, "void ConsumeSiglusLookupCaptures()"
        )
        self.assertIn("UpdateSiglusLookupLayout", siglus_capture)
        layout_header = (ROOT / "hook" / "adapters" / "siglus_lookup.h").read_text(
            encoding="utf-8"
        )
        layout = self._function_body(layout_header, "inline bool UpdateSiglusLookupLayout(")
        self.assertIn("SameSiglusLookupGeometry", layout)
        self.assertIn("NextSiglusLookupLogicalGeneration", layout)
        self.assertIn("matched_end != captures.count", layout)

    def test_siglus_click_acknowledgement_waits_for_capture_frontier(self) -> None:
        source = self._strip_comments(self._siglus_source())
        tick = self._function_body(source, "void ProcessSiglusLookupTick()")
        self.assertLess(tick.index("ConsumeSiglusLookupCaptures();"),
                        tick.index("ProcessSiglusLookupClickSubmissions();"))
        submit = self._function_body(source, "bool ProcessSiglusLookupClickSubmissions() {")
        self.assertIn("ReadNextSiglusLookupClickSubmit", submit)
        self.assertIn("g_siglus_lookup_glyph_processed_seq < g_siglus_lookup_waiting_glyph_seq", submit)
        self.assertLess(submit.index("TryPublishSiglusLookupPayload("),
                        submit.index("g_siglus_lookup_click_processed_seq = click_seq"))
        waiting = self._function_body(submit, "if (result == SiglusLookupSubmissionResult::kAwaitingCapture)")
        self.assertNotIn("g_siglus_lookup_click_processed_seq =", waiting)
        check = self._function_body(source, "SiglusLookupSubmissionResult CheckSiglusLookupSubmission(")
        self.assertIn("IsSiglusLookupPayloadEligible(payload, rejection)", check)
        self.assertIn("g_siglus_lookup_glyph_processed_seq < required_glyph_seq", check)
        queue = self._function_body(source, "void QueueSiglusLookupClickSubmit(")
        self.assertLess(queue.index("event->release_glyph_seq"),
                        queue.index("InterlockedExchange64(&event->seq, static_cast<LONG64>(next))"))
        self.assertIn("click_event.release_glyph_seq", submit)
        eligible = self._function_body(source, "bool IsSiglusLookupPayloadEligible(")
        self.assertIn("IsSiglusLookupLayoutSubmissionCurrent", eligible)
        self.assertIn("latest_text != g_siglus_lookup_text_processed_seq", eligible)
        test = (ROOT / "tests" / "siglus_lookup_worker_test.cpp").read_text(encoding="utf-8")
        self.assertIn('#include "../hook/adapters/siglus_lookup_worker.inc"', test)
        self.assertIn('#include "../hook/adapters/siglus_lookup_text_snapshot.inc"', test)

    def test_siglus_split_redraw_preserves_only_committed_lifetime(self) -> None:
        siglus = self._strip_comments(
            self._siglus_source()
        )
        tick = self._function_body(siglus, "void ProcessSiglusLookupTick()")
        self.assertIn("if (g_siglus_lookup_layout.line_has_complete_layout &&", tick)
        self.assertLess(tick.index("GetClientRect(game, &client)"),
                        tick.index("if (!IsSiglusLookupCaptureReadyForInput())"))
        self.assertLess(tick.index("ConsumeSiglusLookupShiftSample("),
                        tick.index("if (!IsSiglusLookupCaptureReadyForInput())"))
        self.assertLess(tick.index("if (!IsSiglusLookupCaptureReadyForInput())"),
                        tick.index("PublishSiglusLookupClickTarget("))
        capture_ready = self._function_body(siglus, "bool IsSiglusLookupCaptureReadyForInput()")
        self.assertIn("g_siglus_lookup_layout.current_valid", capture_ready)
        self.assertIn("g_siglus_lookup_unpublished_glyph_frontier == 0", capture_ready)
        self.assertIn("client.right <= client.left", tick)
        self.assertIn("client.bottom <= client.top", tick)
        self.assertIn("g_siglus_lookup_layout_window != game", tick)
        self.assertGreaterEqual(tick.count("ResetSiglusLookupRuntimeLayout();"), 4)
        cursor_failure = self._function_body(tick, "if (!GetCursorPos(&cursor))")
        self.assertIn("InvalidateSiglusLookupClickTarget();", cursor_failure)
        self.assertNotIn("Retire(", cursor_failure)
        captures = self._function_body(siglus, "void ConsumeSiglusLookupCaptures()")
        changed_line = self._function_body(captures, "if (!same || leaves_selection)")
        self.assertIn("ResetSiglusLookupLayout", changed_line)
        self.assertIn(".Retire(", changed_line)
        self.assertIn("InvalidateSiglusLookupClickTarget();", captures)
        reserved = self._function_body(
            captures, "if (g_siglus_lookup_glyph_processed_seq != latest)")
        self.assertIn("InvalidateSiglusLookupCurrentLayout", reserved)
        self.assertIn("if (glyph_appended)", reserved)
        self.assertIn("g_siglus_lookup_unpublished_glyph_frontier = latest", reserved)
        self.assertIn("InvalidateSiglusLookupClickTarget();", reserved)
        reset = self._function_body(siglus, "void ResetSiglusLookupRuntimeLayout()")
        self.assertIn("ClearSiglusLookupGlyphCapture", reset)
        self.assertIn("ResetSiglusLookupLayout", reset)
        pending = self._function_body(siglus, "bool SiglusLookupPayloadMatchesPublishedTarget(")
        self.assertIn("payload.snapshot_epoch != target.snapshot_epoch", pending)
        self.assertIn("RejectSiglusLookupPress(diagnostic, Reason::kPendingEpoch)", pending)
        current = self._function_body(siglus, "bool IsSiglusLookupPayloadEligible(")
        self.assertIn("IsSiglusLookupLayoutSubmissionCurrent", current)

    def test_siglus_lookup_preserves_committed_text_event_identity(self) -> None:
        text = self._strip_comments(
            (ROOT / "hook" / "adapters" / "text_render_adapter.inc").read_text(
                encoding="utf-8"))
        writer = self._function_body(text, "uint64_t WriteTextRingEntryLocked(")
        self.assertIn("return fushi_voice_hook::WriteTextLaneEvent(", writer)
        native = self._function_body(text, "uintptr_t __fastcall Detour_SiglusExactText(")
        self.assertLess(native.index("text_event_id = WriteTextRingEntryLocked("),
                        native.index("ObserveSiglusLookupExactText("))
        self.assertIn("g_siglus_text_function_rva, text_event_id,", native)
        self.assertNotIn("text_write_count", native)
        siglus = self._strip_comments(
            self._siglus_source())
        luna = self._function_body(siglus, "void ConsumeSiglusLookupLunaScenarioText()")
        self.assertIn("candidate.identity = {global_seq, slot->thread_id}", luna)
        self.assertIn("newest.text_units, newest.identity", luna)
        self.assertNotIn("text_write_count", luna)
        hit = self._function_body(siglus, "bool PublishSiglusLookupHit(")
        self.assertIn("publication.text_generation = payload.text_identity.event_id", hit)
        self.assertIn("publication.geometry_generation = payload.geometry_generation", hit)
        self.assertNotIn("publication.text_generation = payload.geometry_generation", hit)
        current = self._function_body(siglus, "bool IsSiglusLookupPayloadEligible(")
        self.assertIn("payload.text_identity, g_siglus_lookup_text_identity", current)
        pending = self._function_body(siglus, "bool SiglusLookupPayloadMatchesPublishedTarget(")
        self.assertIn("payload.text_identity, target.text_identity", pending)
        capture = self._function_body(siglus, "void ConsumeSiglusLookupCaptures()")
        identity = self._function_body(capture, "if (identity_changed)")
        self.assertIn("InvalidateSiglusLookupCurrentLayout", identity)
        self.assertIn("InvalidateSiglusLookupClickTarget", identity)

    def test_siglus_unsupported_new_text_retires_previous_lookup(self) -> None:
        adapters = ROOT / "hook" / "adapters"
        siglus = self._strip_comments(
            self._siglus_source())
        self.assertIn('#include "siglus_lookup_text_snapshot.inc"', siglus)
        capture = self._function_body(siglus, "void ConsumeSiglusLookupCaptures()")
        self.assertIn("ReadLatestSiglusLookupText(&text_snapshot, &text_seq)", capture)
        self.assertIn("text_snapshot.text_units != 0", capture)
        changed = self._function_body(capture, "if (!same || leaves_selection)")
        self.assertIn("g_siglus_lookup_active_line_units = text_snapshot.text_units", changed)
        # A new dialogue occurrence ends a choice screen before the body swap.
        self.assertIn("g_siglus_lookup_selection_active && (identity_changed || !same)",
                      capture)
        self.assertLess(capture.index("const bool leaves_selection"),
                        capture.index("if (!same || leaves_selection)"))
        self.assertIn("ResetSiglusLookupLayout", changed)
        self.assertIn("InvalidateSiglusLookupClickTarget", changed)
        self.assertIn("g_geometry_provider_registry.Retire", changed)
        tick = self._function_body(siglus, "void ProcessSiglusLookupTick()")
        self.assertLess(tick.index("ConsumeSiglusLookupCaptures()"),
                        tick.index("ProcessSiglusLookupClickSubmissions("))

    def test_siglus_choice_click_is_left_to_the_engine(self) -> None:
        # BUG-2768: on the choice screen a click picks the choice. Every plain
        # click path must go through the claim reader; Shift keeps the plain one.
        adapters = ROOT / "hook" / "adapters"
        siglus = self._strip_comments(self._siglus_source())
        transaction = self._strip_comments(
            (adapters / "siglus_lookup_message_transaction.inc").read_text(
                encoding="utf-8"))
        claims = self._function_body(siglus, "bool SiglusLookupLineClaimsClicks()")
        self.assertIn("return !g_siglus_lookup_selection_active;", claims)
        publish = self._function_body(siglus, "void PublishSiglusLookupClickTarget(")
        self.assertIn("g_siglus_lookup_click_target.claims_clicks = claims_clicks ? 1u : 0u;",
                      publish)
        tick = self._function_body(siglus, "void ProcessSiglusLookupTick()")
        self.assertIn("SiglusLookupLineClaimsClicks()", tick)
        self.assertIn("ReadSiglusLookupClickTarget(&target)", tick)  # Shift
        claim_reader = self._function_body(
            siglus, "bool ReadSiglusLookupClickClaimTarget(")
        self.assertIn("copy->claims_clicks == 1", claim_reader)
        for name, source in (
            ("FilterSiglusLookupLeftButtonSample",
             self._function_body(siglus, "SHORT FilterSiglusLookupLeftButtonSample(")),
            ("ConsumeSiglusLookupInputMessage",
             self._function_body(siglus, "bool ConsumeSiglusLookupInputMessage(")),
            ("message transaction", transaction),
        ):
            with self.subTest(path=name):
                self.assertIn("ReadSiglusLookupClickClaimTarget(", source)
                self.assertNotIn("ReadSiglusLookupClickTarget(", source)

    def test_exact_engine_signatures_are_portable_unique_and_fail_closed(
        self,
    ) -> None:
        adapter_root = ROOT / "hook" / "adapters"
        common = (adapter_root / "exact_lookup_signature.h").read_text(
            encoding="utf-8"
        )
        sgre = (adapter_root / "sgre_lookup.inc").read_text(encoding="utf-8")
        sgre_anchors = (adapter_root / "sgre_anchors.h").read_text(
            encoding="utf-8"
        )
        sgre_profile = (adapter_root / "sgre_profile.h").read_text(
            encoding="utf-8"
        )
        leaf = (adapter_root / "leaf_aquaplus_adapter.inc").read_text(
            encoding="utf-8"
        )
        leaf_profile = (adapter_root / "leaf_aquaplus_profile.h").read_text(
            encoding="utf-8"
        )
        siglus = self._siglus_source()
        siglus_header = (adapter_root / "siglus_lookup.h").read_text(
            encoding="utf-8"
        )

        self.assertIn("FindUniquePatternInExecutableSections", common)
        self.assertIn("FindUniqueRipRelativePatternInExecutableSections", common)
        self.assertIn("FindUniqueAbsolute32PatternInExecutableSections", common)
        self.assertIn("return {nullptr, 2u};", common)

        sgre_gate = self._function_body(
            sgre, "bool IsSgreResolvedStructureMatched("
        )
        for required in (
            "ResolveSgreAnchorsGuarded",
            "ValidateSgreLookupAnchorStructure",
            "ValidateSgreDirectInputAnchorStructure",
        ):
            self.assertIn(required, sgre_gate)
        for required in (
            "kSgreScenarioTextVtableSignature",
            "kSgreScenarioTextVtableCorroborationSignature",
            "kSgreDirectInputMouseDeviceSignature",
            "kSgreDirectInputMouseDeviceCorroborationSignature",
            "FindSgreContainingFunctionBegin",
        ):
            self.assertIn(required, sgre_anchors)
        # Uniqueness must cover the complete PE section table. A fixed-capacity
        # view may reject an oversized image, but it must never silently omit
        # later executable sections from ambiguity detection.
        self.assertIn("count > kSgreImageMaxSections", sgre_profile)
        self.assertNotIn(
            "view->section_count < kSgreImageMaxSections", sgre_profile
        )

        # Leaf admission is the structural proof, never the executable digest:
        # the measured digest only feeds diagnostics and a self-check.
        leaf_autoprofile = (adapter_root / "leaf_aquaplus_autoprofile.h").read_text(
            encoding="utf-8"
        )
        leaf_gate = self._function_body(
            leaf, "bool MeasureLeafAquaplusIdentityExclusive() {"
        )
        for required in (
            "ProveLeafStructure",
            "kPristineFile",
            "LeafExecutableCodeLooksPacked",
            "ProveLeafRuntimeImageGuarded",
            "kLeafRuntimeRescanWindowMs",
            "LeafIdentityRetryWindowExhausted",
        ):
            self.assertIn(required, leaf_gate)
        self.assertNotIn("MatchesLeafAquaplusProfile(", leaf)
        self.assertIn("LeafImageSource::kRuntimeImage", leaf)
        prove = self._function_body(
            leaf_autoprofile, "inline bool ProveLeafStructure("
        )
        for required in (
            "DeriveLeafAnchors",
            "ResolveLeafProfile",
            "LeafProfileSectionRolesValid",
        ):
            self.assertIn(required, prove)
        for required in (
            "FindUniquePatternInExecutableSections",
            "MatchesRel32CallEndingAt",
            "MatchesAbsoluteIndirectCallEndingAt",
            "MatchesRegisterIndirectCallEndingAt",
            "kEmbedHookOffsetFromAnchor",
            "HasGlyphStateCopyBeforeCall",
            "HasTwoArgumentFramelessReturnAfter",
        ):
            self.assertIn(required, leaf_autoprofile)
        self.assertIn("kTextTraversalEntryMask", leaf_profile)
        self.assertIn("kTextTraversalCookieOperandOffset", leaf_profile)
        self.assertNotIn("0x30, 0x16, 0x4d, 0x00", leaf_profile.lower())

        siglus_gate = self._function_body(
            siglus, "bool IsSiglusExactBinaryStructureMatched("
        )
        for required in (
            "FindUniquePatternInExecutableSections",
            "MatchesRel32CallEndingAt",
            "MatchesExecutableCallEndingAt",
            "glyph.count == 1u",
            "input.count == 1u",
        ):
            self.assertIn(required, siglus_gate)
        self.assertIn("kGlyphLayoutEntryPattern", siglus_header)
        self.assertIn("kAnemoiInputMessageEntryPattern", siglus_header)
        self.assertIn("kSprbInputMessageEntryPattern", siglus_header)

        for source in (
            common,
            sgre,
            sgre_anchors,
            leaf,
            leaf_profile,
            leaf_autoprofile,
            siglus,
            siglus_header,
        ):
            self.assertNotIn("D:\\", source)
            self.assertNotIn("C:\\", source)

    def test_siglus_family_admission_owns_text_entry_and_runtime_dimensions(self) -> None:
        adapters = ROOT / "hook" / "adapters"
        source = self._strip_comments(
            self._siglus_source()
        )
        resolver = self._function_body(source, "bool ResolveSiglusLiveFamily(")
        for required in (
            "OpenSiglusLoadedImage",
            "ResolveSiglusFamilyProfile", "ResolveSiglusNativeFamilyProfile",
            "HasUniqueSiglusLookupFamily", "luna_matched, native_matched, legacy_matched",
            "ResolveSiglusLegacyGlyphSites", "siglus_legacy_input::Resolve",
            "siglus_legacy_live::ReadSnapshot", "ResolveConfigSlot",
            "siglus_legacy_owner::Resolve",
            "ResolveNativeConfigSlot", "ReadSiglusDesignSize",
            'GetProcAddress(user32, "GetKeyState")',
        ):
            self.assertIn(required, resolver)
        admission = self._function_body(source, "bool IsSiglusLookupProfileMatched()")
        self.assertIn("ResolveSiglusLiveFamily", admission)
        self.assertIn("SameSiglusMeasuredAnchors", admission)
        # 选项调用点是可选锚点：已测 profile 为 0（没测）时不得否决现场解析值，
        # 否则已测作品只要 exe 里也有选项签名，整条台词查词就被拒（BUG-2712）。
        anchors = self._function_body(source, "bool SameSiglusMeasuredAnchors(")
        self.assertIn("rhs.selection_glyph_return_rva == 0 ||", anchors)
        self.assertNotIn("profile = g_siglus_measured_profile", admission)
        install = self._function_body(source, "bool InstallSiglusLookupSensor()")
        self.assertIn("width != profile->viewport_width", install)
        self.assertIn("height != profile->viewport_height", install)
        self.assertIn("RevokeSiglusSampledInputShieldReady", install)
        text = self._strip_comments(
            (adapters / "text_render_adapter.inc").read_text(encoding="utf-8")
        )
        text_install = self._function_body(text, "bool TryHookSiglusExactText()")
        self.assertIn("!resolved && IsSiglusLookupIdentityUndecided()", text_install)
        self.assertIn("profile->exact_text_rva", text_install)
        self.assertLess(text_install.index("profile->exact_text_rva"),
                        text_install.index("FindExactTextFunctionOffset"))
        registry = self._strip_comments(
            (ROOT / "hook" / "adapter_registry.inc").read_text(encoding="utf-8")
        )
        siglus_adapter = registry.split("class SiglusAdapter final", 1)[1].split(
            "class UnityIl2CppAdapter final", 1
        )[0]
        install_text = self._member_body(siglus_adapter, "void InstallText()")
        self.assertIn("!complete && IsSiglusLookupIdentityUndecided()",
                      install_text)
        self.assertIn("CompleteNativeTextOwner", install_text)
        pending = self._member_body(siglus_adapter, "void ProcessPendingEvents()")
        self.assertIn("if (text_pending_) InstallText();", pending)
        self.assertNotIn("lookup_enabled", pending)

    def test_native_text_ownership_fences_every_luna_start(self) -> None:
        worker_source = self._strip_comments(
            (ROOT / "hook" / "dll_main.cpp").read_text(encoding="utf-8")
        )
        worker = self._function_body(worker_source, "DWORD WINAPI HookWorker(")
        self.assertLess(worker.index("InitializeNativeTextOwner"),
                        worker.index("SignalReady"))
        self.assertIn("registry.FailNativeTextStartup();", worker)
        ready_failure = self._function_body(worker, "if (!SignalReady(")
        self.assertIn("AtomicStoreShared32(&g_header->hooked, 0u)", ready_failure)
        self.assertLess(ready_failure.index("&g_header->hooked, 0u"),
                        ready_failure.index("registry.FailNativeTextStartup();"))
        self.assertLess(ready_failure.index("registry.FailNativeTextStartup();"),
                        ready_failure.index("return 1;"))
        injector = self._strip_comments(
            (ROOT / "injector" / "injector_main.cpp").read_text(encoding="utf-8")
        )
        run = self._function_body(injector, "int RunInjection(")
        start = self._function_body(run, "auto maybe_start_luna =")
        self.assertEqual(run.count("InitLunaHook("), 1)
        self.assertLess(start.index("ShouldAttempt"), start.index("InitLunaHook("))
        self.assertIn("ReadNativeTextOwner(header)", start)
        self.assertNotIn("Sleep(", start)
        guarded = self._function_body(run, "auto init_guarded_luna =")
        self.assertIn("maybe_start_luna();", guarded)
        hold = run[run.index("if (hold) {"):]
        self.assertEqual(hold.count("maybe_start_luna();"), 2)
        text = self._strip_comments(
            (ROOT / "hook" / "adapters" / "text_render_adapter.inc").read_text(
                encoding="utf-8")
        )
        install = self._function_body(text, "bool InstallSiglusExactTextAt(")
        self.assertLess(install.index("HookFn("),
                        install.index("g_siglus_exact_text_installed = true"))
        self.assertIn("g_orig_SiglusExactText == nullptr", install)

    def test_hunex_lookup_exact_provider_stays_fail_closed_and_registry_owned(
        self,
    ) -> None:
        source = (
            ROOT / "hook" / "adapters" / "hunex_gge_adapter.inc"
        ).read_text(encoding="utf-8")
        runtime = (
            ROOT / "hook" / "adapters" / "hunex_gge_lookup_runtime.inc"
        ).read_text(encoding="utf-8")
        scanner = self._function_body(source, "bool ScanHunexGgeRuntimeAnchors()")
        for required in (
            "IMAGE_SCN_MEM_EXECUTE",
            "draw_count != 1u",
            "glyph_count != 1u",
            "key_poller_count != 1u",
            "input_pump_count != 1u",
            "raw_glyph_calls == 2u",
            "raw_poller_calls == 1u",
            "imported_async_key_state != exported_async_key_state",
        ):
            self.assertIn(required, scanner)
        self.assertIn('#include "hunex_gge_lookup_runtime.inc"', source)
        self.assertIn("g_geometry_provider_registry.OfferReady", source)
        self.assertIn("g_geometry_provider_registry.Retire", source)
        self.assertIn("g_geometry_provider_registry.PublishHit", runtime)
        self.assertIn("kLookupGeometryProviderIdHunexGge", source)
        self.assertIn("kLookupGeometryProviderIdHunexGge", runtime)
        capabilities = self._function_body(
            source,
            "fushi_voice_hook::AdapterCapability capabilities() const override",
        )
        self.assertIn("AdapterCapability::kText", capabilities)
        self.assertIn("AdapterCapability::kResourceAudio", capabilities)

    def test_native_loopback_is_policy_gated_and_generation_owned(self) -> None:
        registry = (ROOT / "hook" / "adapter_registry.inc").read_text(
            encoding="utf-8"
        )
        worker = (
            ROOT / "hook" / "adapters" / "loopback_adapter.inc"
        ).read_text(encoding="utf-8")
        ipc = (ROOT / "include" / "voice_hook_ipc.h").read_text(
            encoding="utf-8"
        )

        loopback_class = registry.split("class LoopbackAdapter", 1)[1]
        loopback_class = loopback_class.split("class AdapterRegistry", 1)[0]
        install = loopback_class.split("bool install() override", 1)[1]
        install = install.split("AdapterCapability capabilities", 1)[0]
        self.assertIn("PollPolicy();", install)
        self.assertNotIn("CreateThread", install)
        self.assertEqual(loopback_class.count("CreateThread("), 1)
        self.assertIn("NativeLoopbackRequestMatches", loopback_class)
        self.assertIn("control_.request_seq", loopback_class)
        self.assertIn("NativeLoopbackWorkerFailureApplies", loopback_class)
        self.assertIn(
            "WaitForSingleObject(thread_, 0) == WAIT_OBJECT_0",
            loopback_class,
        )
        self.assertIn("WaitForSingleObject(thread_, INFINITE)", loopback_class)

        # The worker independently gates every COM startup stage and binds to
        # the request generation, so rapid allow->deny->allow cannot reuse it.
        self.assertIn("NativeLoopbackWorkerMayCapture", worker)
        self.assertIn("!LbShouldStop(control)", worker)
        initialize = worker.index("client->Initialize(")
        self.assertLess(
            worker.rindex("kLoopbackDiagInitializeAttempted", 0, initialize),
            initialize,
        )
        self.assertIn("client->Stop();", worker)
        self.assertLess(worker.index("client->Stop();"), worker.index("client->Release();"))

        for field in (
            "native_loopback_requested",
            "native_loopback_request_seq",
            "native_loopback_state",
            "native_loopback_applied_seq",
        ):
            self.assertIn(field, ipc)

        injector = (ROOT / "injector" / "injector_main.cpp").read_text(
            encoding="utf-8"
        )
        run_injection = injector.split("int RunInjection(", 1)[1]
        run_injection = run_injection.split("bool IsSiglusExecutable", 1)[0]
        after_policy_publish = run_injection.split(
            "const uint32_t native_loopback_request_seq", 1
        )[1]
        # Every error exit after allow authority can exist must revoke it before
        # releasing the mapping. The first path is publication failure itself
        # and calls the non-lambda helper directly.
        cursor = 0
        while True:
            failure = after_policy_publish.find("return FailWith", cursor)
            if failure < 0:
                break
            prefix = after_policy_publish[max(0, failure - 900) : failure]
            self.assertTrue(
                "revoke_loopback_before_failure();" in prefix
                or "RevokeNativeLoopbackForFailure(" in prefix,
                prefix,
            )
            cursor = failure + 1
        self.assertIn(
            "if (!loopback_stopped_on_failure)", injector
        )
        self.assertIn(
            "LaunchedProcessDisposition::kTerminate", injector
        )

    def test_xaudio_preload_capture_keeps_lifecycle_and_capacity_guards(
        self,
    ) -> None:
        adapter = (
            ROOT / "hook" / "adapters" / "windows_audio_adapter.inc"
        ).read_text(encoding="utf-8")
        main = (ROOT / "hook" / "dll_main.cpp").read_text(encoding="utf-8")

        # The SGRE regression was a four-slot ADPCM queue plus a wall-clock
        # expiry. Bursty preloads must use the byte-bounded arena, and pending
        # ownership is invalidated by the XAudio2 lifecycle instead of time.
        self.assertNotIn("kXAudioAdpcmJobCount = 4", adapter)
        self.assertNotIn("kPendingXAudioClipMaxAgeMs", adapter)
        for marker in (
            "kXAudioCaptureJobCount = 1024",
            "kXAudioCaptureArenaBytes = 32u * 1024u * 1024u",
            "kXAudioCapturePageBytes = 16u * 1024u",
            "ReserveXAudioCapturePages",
            "ReleaseXAudioCapturePages",
        ):
            self.assertIn(marker, adapter)

        submit = adapter.split("Detour_SubmitSourceBuffer", 1)[1]
        submit = submit.split("Detour_CreateSourceVoice", 1)[0]
        self.assertLess(
            submit.index("PrepareXAudioCaptureJob("),
            submit.index("OriginalHookForVtableSlot<SubmitSourceBuffer_t>"),
        )
        self.assertLess(
            submit.index("OriginalHookForVtableSlot<SubmitSourceBuffer_t>"),
            submit.index("PublishXAudioCaptureJob("),
        )
        self.assertNotIn("g_orig_SubmitSourceBuffer", main)
        self.assertNotIn("g_orig_FlushSourceBuffers", main)
        self.assertIn("g_submit_source_buffer_originals", main)
        self.assertIn("g_flush_source_buffers_originals", main)
        self.assertIn("originals.Lookup(VtableSlot(com_obj, idx))", main)
        # 先发布 trampoline 再启用 hook：反过来的话 detour 已经在跑、original 还没
        # 登记，正是这次要根治的崩溃形态。范围必须收在 codec 专用的那个安装函数体内
        # ——dll_main.cpp 里还有一条普通 HookFn 路径（它用 g_hooked_fns 去重、根本
        # 不碰 registry），全文件 index() 会先撞上那条路径的 MH_EnableHook(target)，
        # 让这条断言在实现完全正确时也失败。
        registry_installer = main.split(
            "bool HookFnWithOriginalRegistry(", 1
        )[1].split("\n}\n", 1)[0]
        self.assertIn("originals->Publish(target, trampoline)", registry_installer)
        self.assertLess(
            registry_installer.index("originals->Publish(target, trampoline)"),
            registry_installer.index("MH_EnableHook(target)"),
        )
        # 发布成功但启用失败时必须把已登记的 trampoline 撤掉，否则 registry 会留下
        # 一条指向已移除 hook 的 original。
        self.assertIn("originals->Erase(target, trampoline)", registry_installer)
        failed = submit.split("if (FAILED(hr))", 1)[1]
        failed = failed.split("return hr;", 1)[0]
        self.assertIn("ReleaseXAudioCaptureJob(staged)", failed)

        for index, detour in (
            ("kIdxFlushSourceBuffers", "Detour_FlushSourceBuffers"),
            ("kIdxDestroyVoice", "Detour_DestroyVoice"),
        ):
            self.assertIn(index, main)
            self.assertIn(detour, adapter)
            self.assertIn(f"VtableSlot(*ppSourceVoice, {index})", adapter)
        self.assertIn("kIdxCommitChanges", main)
        self.assertIn("Detour_CommitChanges", adapter)
        self.assertIn("VtableSlot(x, kIdxCommitChanges)", adapter)

        for diagnostic in (
            "kXAudioDiagDescriptorExhausted",
            "kXAudioDiagArenaExhausted",
            "kXAudioDiagStaleInvalidated",
            "kXAudioDiagCommitObserved",
        ):
            self.assertIn(diagnostic, adapter)

    def test_xaudio_trace_is_fixed_exported_and_remotely_read(self) -> None:
        trace = (ROOT / "include" / "xaudio_trace.h").read_text(
            encoding="utf-8"
        )
        adapter = (
            ROOT / "hook" / "adapters" / "windows_audio_adapter.inc"
        ).read_text(encoding="utf-8")
        main = (ROOT / "hook" / "dll_main.cpp").read_text(encoding="utf-8")
        probe = (ROOT / "tools" / "ring_probe.cpp").read_text(encoding="utf-8")

        self.assertIn("FushiXAudioTraceV1", main)
        self.assertIn("__declspec(dllexport)", main)
        for marker in (
            "sizeof(XAudioTraceFormat) == 244",
            "sizeof(XAudioTraceEvent) == 376",
            "sizeof(XAudioTraceSlot) == 384",
            "offsetof(XAudioTraceBuffer, slots) == 40",
            "kXAudioTraceCapacity = 2048",
            "InterlockedCompareExchange(&slot->writing, 1, 0)",
            "InterlockedIncrement64(&trace->dropped_busy)",
        ):
            self.assertIn(marker, trace)
        wma_capture = trace.split("inline void CaptureXAudioTraceWma", 1)[1]
        wma_capture = wma_capture.split(
            "inline void CaptureXAudioTraceFormat", 1
        )[0]
        self.assertIn(
            "source->pDecodedPacketCumulativeBytes == nullptr",
            wma_capture,
        )
        self.assertIn("source->PacketCount == 0", wma_capture)
        self.assertIn("source->pDecodedPacketCumulativeBytes[0]", wma_capture)
        self.assertIn(
            "source->pDecodedPacketCumulativeBytes[source->PacketCount - 1u]",
            wma_capture,
        )
        for forbidden in (
            "CreateFile",
            "ReadFile",
            "WriteFile",
            "Sleep(",
            "WaitForSingleObject",
            "std::mutex",
            "EnterCriticalSection",
            "malloc(",
            "new ",
            "printf(",
            "fprintf(",
            "OutputDebugString",
            "HookLog",
        ):
            self.assertNotIn(forbidden, wma_capture)
        publisher = trace.split("inline uint64_t PublishXAudioTraceEvent", 1)[1]
        publisher = publisher.split("}  // namespace", 1)[0]
        self.assertLess(publisher.index("std::memcpy"), publisher.rindex(
            "InterlockedExchange64"
        ))
        for forbidden in (
            "CreateFile",
            "ReadFile",
            "WriteFile",
            "Sleep(",
            "WaitForSingleObject",
            "std::mutex",
            "EnterCriticalSection",
            "malloc(",
            "new ",
            "printf(",
            "fprintf(",
            "fopen(",
            "OutputDebugString",
            "HookLog",
        ):
            self.assertNotIn(forbidden, publisher)

        for kind in (
            "kCreate",
            "kSubmit",
            "kStart",
            "kStop",
            "kFlush",
            "kDestroy",
            "kCommit",
            "kWorkerWait",
            "kWorkerPublish",
            "kWorkerInvalidate",
        ):
            self.assertIn(f"XAudioTraceEventKind::{kind}", adapter)

        for marker in (
            "--dump-xaudio-trace",
            "TH32CS_SNAPMODULE | TH32CS_SNAPMODULE32",
            "IMAGE_OPTIONAL_HEADER32",
            "IMAGE_OPTIONAL_HEADER64",
            "ResolveRemotePeExportRva",
            "ReadProcessMemory",
            "sequence_before == expected",
            "sequence_after == expected",
        ):
            self.assertIn(marker, probe)
        main_body = probe.split("int main(int argc, char** argv)", 1)[1]
        self.assertLess(main_body.index("--dump-xaudio-trace"),
                        main_body.index("OpenFileMappingW"))

    def test_leaf_d3d_trace_is_numeric_exported_and_remotely_read(self) -> None:
        trace = (ROOT / "include" / "leaf_d3d_trace.h").read_text(
            encoding="utf-8"
        )
        main = (ROOT / "hook" / "dll_main.cpp").read_text(encoding="utf-8")
        adapter = (
            ROOT / "hook" / "adapters" / "leaf_aquaplus_adapter.inc"
        ).read_text(encoding="utf-8")
        probe = (ROOT / "tools" / "ring_probe.cpp").read_text(encoding="utf-8")

        self.assertIn(
            'extern "C" __declspec(dllexport) alignas(8)\n'
            "    fushi_voice_hook::LeafD3DTraceBuffer "
            "FushiLeafD3DTraceV1 = {};",
            main,
        )
        for marker in (
            "sizeof(LeafD3DTraceEvent) == 96",
            "sizeof(LeafD3DTraceSlot) == 104",
            "offsetof(LeafD3DTraceBuffer, slots) == 168",
            "kLeafD3DTraceCapacity = 2048",
            "input_poller_owner_tid",
            "input_poller_conflicts",
            "input_poller_last_conflict_tid",
            "primary_quad_candidates",
            "alternate_quad_candidates",
        ):
            self.assertIn(marker, trace)

        event = trace.split("struct alignas(8) LeafD3DTraceEvent", 1)[1]
        event = event.split("};", 1)[0]
        for forbidden in (
            "char ",
            "wchar_t",
            "void*",
            "std::",
            "payload",
        ):
            self.assertNotIn(forbidden, event)
        self.assertNotIn("code_unit", event)
        self.assertNotIn("packed_cp932", trace)
        self.assertIn("uint32_t match_reserved = 0;", event)
        declarations = [
            line.strip() for line in event.splitlines() if " = " in line
        ]
        self.assertTrue(declarations)
        self.assertTrue(
            all(
                declaration.startswith(("uint64_t ", "uint32_t ", "float "))
                for declaration in declarations
            )
        )

        for marker in (
            "--dump-leaf-d3d-trace",
            "FindRemoteLeafD3DTrace",
            "kLeafD3DTraceExportName",
            "LeafD3DTraceHeaderSnapshot",
            "ReadRemoteExact",
            "ReadProcessMemory",
            "writing_before == 0",
            "sequence_before == expected",
            "sequence_after == expected",
            "Leaf D3D trace export exceeds remote module bounds",
        ):
            self.assertIn(marker, probe)
        main_body = probe.split("int main(int argc, char** argv)", 1)[1]
        self.assertLess(
            main_body.index("--dump-leaf-d3d-trace"),
            main_body.index("OpenFileMappingW"),
        )
        for marker in (
            "ClaimLeafInputPollerThread",
            "ReleaseDeadLeafInputPollerOwner",
            "LeafAquaplusConflictingPollerMustConsume",
            "LeafAquaplusTailRequestIsOrphaned",
        ):
            self.assertIn(marker, adapter)
        # 🔴 争用是当前状态，不是一次性闩。admitted poller 区间是 374 字节的 RVA
        # 区间，任意二级线程碰一次就置位；只要没有清除边，整个进程剩余生命周期查词
        # 全废、用户只看到「点了没反应」。所以判据必须每 tick 用单调冲突计数的增量
        # 重算，且 owner 死了要能回收，否则「去掉闩」等于没去。
        tick = adapter.split("void ProcessLeafAquaplusLookupTick()", 1)[1].split(
            "\n}\n", 1
        )[0]
        self.assertIn("poller_conflicts != g_leaf_lookup_seen_poller_conflicts", tick)
        self.assertIn("g_leaf_lookup_seen_poller_conflicts = poller_conflicts;", tick)
        self.assertIn("ReleaseDeadLeafInputPollerOwner();", tick)
        self.assertIn("input_poller_contended", tick)
        self.assertNotIn(
            "g_leaf_input_poller_conflicted",
            adapter,
            "争用不得再退回没有清除边的一次性闩",
        )
        shutdown = adapter.split("void shutdown() override {", 1)[1].split(
            "\n  }\n", 1
        )[0]
        for marker in (
            "g_leaf_input_poller_owner_tid.store(0",
            "input_poller_contended",
            "g_leaf_lookup_seen_poller_conflicts =",
        ):
            self.assertIn(marker, shutdown, "shutdown 必须把争用账本清干净")
        detour = adapter.split(
            "SHORT WINAPI Detour_LeafGetAsyncKeyState", 1
        )[1].split("HRESULT STDMETHODCALLTYPE Detour_LeafSetTexture", 1)[0]
        self.assertLess(
            detour.index("if (admitted_poller && !poller_owner)"),
            detour.index("AdvanceLeafAquaplusSampledInputTail"),
        )
        self.assertIn(
            "poller=owner:%u,conflicts:%u,last_conflict:%u,contended:%u",
            probe,
        )
        self.assertNotIn("code_unit=", probe)
        for marker in (
            "Detour_LeafTextTraversal",
            "Detour_LeafRasterDraw",
            "profile->text_traversal_rva",
            "profile->raster_draw_rva",
            "profile->raster_glyph_return_rva",
            "profile->raster_packed_cp932_stack_offset",
            "PublishLeafPrivateTraversal",
            "CutLeafPrivateTraversalCommittedSequence",
            "NormalizeLeafAquaplusLookupText",
        ):
            self.assertIn(marker, adapter)
        for forbidden in (
            "DescribeLeafGlyph",
            "Detour_LeafGlyphDraw",
            "glyph_code_unit_offset",
            "glyph_record_stride",
        ):
            self.assertNotIn(forbidden, adapter)
        stage = adapter.split(
            "bool StageLeafLookupPrivateTraversal", 1
        )[1].split("bool BuildLeafLookupGeometryFromCandidate", 1)[0]
        for marker in (
            "AreLeafAquaplusMatchedGlyphDrawsPrimary",
            "captured.draw_format",
            "captured.caller_rva",
            "captured.vertex_stride",
            "captured.fvf",
            "profile->quad_draw_return_rva",
            "profile->quad_vertex_stride",
            "profile->quad_fvf",
        ):
            self.assertIn(marker, stage)
        self.assertNotIn("alternate_quad_draw_return_rva", stage)
        self.assertNotIn("alternate_quad_vertex_stride", stage)
        self.assertNotIn("alternate_quad_fvf", stage)
        self.assertLess(
            stage.index("AreLeafAquaplusMatchedGlyphDrawsPrimary"),
            stage.index("wchar_t decoded"),
        )
        selected_consumer = adapter.split(
            "void ConsumeLeafLookupSelectedText", 1
        )[1].split("void ConsumeLeafLookupPrivateTraversals", 1)[0]
        for marker in (
            "newest_selected_event_seq",
            "ClassifyLeafAquaplusSelectedLineEvent",
            "selected_exact_line",
            "payload_shape_valid",
            "g_leaf_text_processed_seq = newest_selected_event_seq",
            "normalized_units == 0",
        ):
            self.assertIn(marker, selected_consumer)
        self.assertGreaterEqual(
            selected_consumer.count(
                "InvalidateLeafLookupSentence(g_leaf_active_line_units != 0)"
            ),
            2,
        )
        invalid_payload_branch = selected_consumer.split(
            "if (newest_disposition !=", 1
        )[1].split("wchar_t normalized", 1)[0]
        self.assertLess(
            invalid_payload_branch.index("InvalidateLeafLookupSentence"),
            invalid_payload_branch.index("return;"),
        )
        normalization_failure_branch = selected_consumer.split(
            "if (!fushi_voice_hook::NormalizeLeafAquaplusLookupText", 1
        )[1].split("const uint32_t normalized_count", 1)[0]
        self.assertLess(
            normalization_failure_branch.index("InvalidateLeafLookupSentence"),
            normalization_failure_branch.index("return;"),
        )

        private_publisher = adapter.split(
            "bool PublishLeafPrivateTraversal", 1
        )[1].split("void PublishLeafD3DTraceTraversal", 1)[0]
        committed_cut = adapter.split(
            "uint64_t CutLeafPrivateTraversalCommittedSequence", 1
        )[1].split("void InvalidateLeafLookupSentence", 1)[0]
        for body in (private_publisher, committed_cut):
            self.assertIn(
                "InterlockedCompareExchange(&g_leaf_private_traversal_writer, 1, 0)",
                body,
            )
            self.assertIn(
                "InterlockedExchange(&g_leaf_private_traversal_writer, 0)", body
            )

        invalidate = adapter.split("void InvalidateLeafLookupSentence", 1)[
            1
        ].split("void ConsumeLeafLookupSelectedText", 1)[0]
        committed_cut_index = invalidate.index(
            "CutLeafPrivateTraversalCommittedSequence()"
        )
        self.assertLess(
            committed_cut_index,
            invalidate.index("memset(g_leaf_active_line"),
        )
        self.assertLess(committed_cut_index, invalidate.index("if (advance_epoch)"))

    def test_registry_exposes_module_notification_seam(self) -> None:
        source = (ROOT / "hook" / "adapter_registry.inc").read_text(
            encoding="utf-8"
        )
        for engine_id in (
            "xaudio2_directsound",
            "siglus",
            "unity_il2cpp",
            "kirikiri_z",
            "renpy_ffmpeg",
        ):
            self.assertIn(f'return "{engine_id}";', source)
        self.assertIn("DispatchNewModules();", source)
        self.assertIn("onModuleLoaded(entry.szModule);", source)

    def test_lookup_admission_converges_on_a_settled_module_table(self) -> None:
        """收敛闸必须是「模块表稳定了」，不能是「扫过一次」。

        `modules_seeded_` 在注入完成的第 1 拍就成立，而 KiriKiri / Ren'Py / Unity
        的 probe 全是迟到信号（KiriKiri 要等第一句有声台词把 wuvorbis.dll 拉进来）。
        拿它当收敛闸 = 对着唯一已发布查词的引擎自信地说「本引擎没做查词」。
        """
        source = (ROOT / "hook" / "adapter_registry.inc").read_text(
            encoding="utf-8"
        )
        publish = self._member_body(source, "void PublishLookupAdmissionSummary()")
        # 先剥注释：下面那条 assertNotIn 查的是标识符，而这段代码的解释性注释里
        # 就写着 modules_seeded_ —— 不剥的话守卫恒红（本仓「顺序守卫必剥注释」）。
        publish_code = self._strip_comments(publish)
        self.assertIn("module_settle_.settled(", publish_code)
        self.assertNotIn("modules_seeded_", publish_code)

        dispatch = self._member_body(source, "void DispatchNewModules()")
        dispatch_code = self._strip_comments(dispatch)
        self.assertIn("module_settle_.OnScanCompleted(", dispatch_code)
        # 快照失败的早返回必须排在 OnScanCompleted 之前：那是「没观测到」，不是
        # 「观测到没变」，混同会让连续失败的进程假装自己稳定了。
        self.assertLess(
            dispatch_code.index("if (snapshot == INVALID_HANDLE_VALUE) return;"),
            dispatch_code.index("module_settle_.OnScanCompleted("),
        )

    def test_engine_unsupported_carries_the_host_executable_digest(self) -> None:
        """判成「不支持或未识别」时必须附上 exe 摘要，否则那句承诺是空的。

        这一档的定义就是**没有任何 adapter 认领**，各家私有摘要缓冲（Leaf/Siglus）
        在那一刻全部够不着——所以只能读共享槽。少了这一步，用户报上来的只有
        「用不了」，我们这边一点可查的东西都没有。
        """
        source = (ROOT / "hook" / "adapter_registry.inc").read_text(
            encoding="utf-8"
        )
        publish = self._strip_comments(
            self._member_body(source, "void PublishLookupAdmissionSummary()")
        )
        gate = publish.index("kLookupAdmissionEngineUnsupported")
        # 摘要必须写在收敛那一支里面，而不是函数别处顺手填一下。
        self.assertIn("HostExecutableSha256Hex()", publish[gate:])

        # 共享槽必须真有人填：Leaf 的 profile 解析对任何 x86 游戏都会跑到，是这个槽
        # 在「谁都没认领」场合仍然满着的唯一来源。它要是改回只写自己的私有缓冲，
        # 上面那句就恒发空串——而空串是合法值，测不出来。
        leaf = (
            ROOT / "hook" / "adapters" / "leaf_aquaplus_adapter.inc"
        ).read_text(encoding="utf-8")
        self.assertIn("PublishHostExecutableSha256(", self._strip_comments(leaf))

    def test_leaf_admission_does_not_claim_identity_rejected(self) -> None:
        """Leaf 报不出 IdentityRejected —— 它的 probe() 本身就是 hash 门。

        registry 只对 `probe()` 成立的 adapter 问话，而 Leaf 的
        `probe() == IsLeafAquaplusProfileMatched()`：身份不符时它根本不会被问到，
        写在那里的分支永远走不到，却会让人以为「白2 换个发行版会显示身份被拒」。
        真实去向是「没人认领 → 模块表稳定后收敛成 EngineUnsupported」。
        对照 Siglus：probe() 是 IsSiglusEngine()，与 hash 门是两回事，它那条是活的。
        """
        leaf = (
            ROOT / "hook" / "adapters" / "leaf_aquaplus_adapter.inc"
        ).read_text(encoding="utf-8")
        admission = self._strip_comments(
            self._member_body(
                leaf,
                "fushi_voice_hook::LookupAdmissionReport lookupAdmission() const override",
            )
        )
        self.assertNotIn("kLookupAdmissionIdentityRejected", admission)

        siglus = self._siglus_source()
        siglus_admission = self._strip_comments(
            self._member_body(
                siglus,
                "fushi_voice_hook::LookupAdmissionReport SiglusLookupAdmission()",
            )
        )
        self.assertIn("kLookupAdmissionIdentityRejected", siglus_admission)

    def test_sgre_admission_reports_identity_rejected_with_digest(self) -> None:
        """SGRE 与 Leaf 相反：IdentityRejected 是活路径，且必须带 exe 摘要。

        Leaf 的 `probe()` 就是它的 hash 门，身份不符时 registry 根本不问它，
        所以那条分支写了也走不到（见上一条）。SGRE 改成家族探测之后
        （`MatchesSgreFamily`：exe 旁边有没有 voice_body.bin），精确 hash 只用来
        挑量好的锚点——「是这个游戏、但这个 build 的查词锚点连签名扫描都没解出来」
        因此成了可达且**终局**的状态：传感器永远装不上。

        协议规定这一档「lookup_executable_sha256 必须已填」，所以摘要格式化也一并钉住：
        报成 IdentityAccepted 会让用户一直等一个不会到来的门，摘要留空则让他连版本
        都报不出来。
        """
        adapter = (
            ROOT / "hook" / "adapters" / "sgre_adapter.inc"
        ).read_text(encoding="utf-8")
        admission = self._strip_comments(
            self._member_body(
                adapter,
                "fushi_voice_hook::LookupAdmissionReport lookupAdmission() const override",
            )
        )
        self.assertIn("kLookupAdmissionIdentityRejected", admission)
        self.assertIn("FormatSha256Hex", admission)
        self.assertIn("g_sgre_executable_sha256", admission)
        # 终局判据必须是「锚点已解析且传感器锚点没解出来」，不能退化成
        # 「传感器还没装上」——后者在 install() 之前恒真，会把等门期误报成拒绝。
        self.assertIn("g_sgre_anchors_resolved", admission)
        self.assertIn("lookup_sensor_available()", admission)

    def test_unity_text_adapter_supports_legacy_ui_text(self) -> None:
        source = (
            ROOT / "hook" / "adapters" / "unity_adapter.inc"
        ).read_text(encoding="utf-8")
        self.assertIn(
            'class_from_name(image, "UnityEngine.UI", "Text")', source
        )
        self.assertIn(
            'FindIl2CppMethod(ui_text_class, "set_text", text_params, 1)',
            source,
        )
        self.assertIn("Detour_UnityUiTextSetText", source)
        # 文本道身份（hook_code / hook_name）只在 IL2CPP 访问层写一次，
        # 文本 detour 与查词候选共用同一份。
        self.assertIn("uil2cpp::kLaneUiTextSetText", source)
        lanes = (
            ROOT / "hook" / "adapters" / "unity_il2cpp_api.h"
        ).read_text(encoding="utf-8")
        self.assertIn('L"UnityEngine.UI.Text.set_text"', lanes)
        self.assertIn(
            "tmp_text_ready || ui_text_ready || text_mesh_ready ||",
            source,
        )
        self.assertLess(
            source.index("const bool text_hooks_ready"),
            source.index("bool any = audio_ready"),
        )
        for diagnostic in (
            "kDiagUnityTextScanReady",
            "kDiagUnityUiTextClassFound",
            "kDiagUnityUiTextMethodFound",
            "kDiagUnityUiTextHookReady",
            "kDiagUnityTextMeshClassFound",
            "kDiagUnityTextMeshMethodFound",
            "kDiagUnityTextMeshHookReady",
        ):
            self.assertIn(diagnostic, source)
        self.assertIn(
            'class_from_name(image, "UnityEngine", "TextMesh")', source
        )
        self.assertIn('L"UnityEngine.TextMesh.set_text(glyphs)"', source)
        self.assertIn("void FlushUnityTextMeshLine()", source)
        # 引擎级行为判据，不得退回按 exe 名 / 哈希开逐字形重组。
        self.assertIn("g_unity_glyph_batch_detector.Observe(chars, source_length)", source)
        self.assertNotIn("Sasasa", source)
        text_mesh_body = source.split("void RecordUnityTextMesh", 1)[1]
        text_mesh_body = text_mesh_body.split("void RecordUnityVoiceResourceEvent", 1)[0]
        self.assertNotIn("GetModuleFileNameW", text_mesh_body)
        self.assertIn("g_unity_text_mesh_reassembler.ShouldTerminate(c, true)", source)
        # 判定期的单字形只进影子缓冲、不作为组件线程的独立行发布（否则宿主自动选线
        # 可能先选中一个锁存后再也不出字的组件线程）；只有 kComponentText /
        # kRevokedComponentText 两条路走整串组件线程。
        hold = text_mesh_body.split("case Route::kHoldGlyph:", 1)[1]
        hold = hold.split("break;", 1)[0]
        self.assertIn("g_unity_text_mesh_reassembler.Append(chars[0]);", hold)
        self.assertNotIn("publish_component_text", hold)
        self.assertNotIn("RecordUnityTmpText", hold)
        self.assertEqual(2, text_mesh_body.count("publish_component_text = true;"))
        self.assertEqual(1, text_mesh_body.count("RecordUnityTmpText("))
        # v13: text capture is no longer gated on the selected thread. Each
        # component writes its own lane, so a chatty one cannot squeeze the
        # others out; dropping a non-selected component's line here would mean
        # the user can never recover it after switching components.
        self.assertNotIn("IsExactTextThreadSelected", source)
        self.assertIn("kNativeThreadPreviewStart", source)
        # The selected thread is still read for preview-slot recycling: the
        # selected component must never be the one evicted from the preview
        # table.
        self.assertIn("candidate->thread_id == selected", source)
        text_mesh = source.split("void RecordUnityTextMesh", 1)[1]
        text_mesh = text_mesh.split("void RecordUnityVoiceResourceEvent", 1)[0]
        self.assertNotIn("GetTickCount64", text_mesh)
        self.assertNotIn("c == L'\\r'", text_mesh)
        self.assertNotIn("c == L'\\n'", text_mesh)
        self.assertIn('"Unity TextMesh line"', source)
        dll = (ROOT / "hook" / "dll_main.cpp").read_text(encoding="utf-8")
        shutdown = dll.split(
            "// 收尾在工作线程里做（不在 loader lock 中）", 1
        )[1]
        self.assertLess(
            shutdown.index("FlushUnityTextMeshLine();"),
            shutdown.index("g_capture_enabled = false;"),
        )

    def test_unity_mono_text_hooks_are_gated_and_detours_stay_light(self) -> None:
        adapter = (
            ROOT / "hook" / "adapters" / "unity_mono_adapter.inc"
        ).read_text(encoding="utf-8")
        install = adapter.split("void TryInstallManagedTextHooks()", 1)[1]
        # 身份门 → 运行时模块 → 可见窗口 → API 完整 → 根域 → attach → 解析，严格先后。
        order = [
            "if (!installed_) return;",
            "FindLoadedUnityMonoRuntime()",
            "HasCurrentProcessTopLevelWindow()",
            "LoadUnityMonoEmbeddingApi(runtime)",
            "api.get_root_domain()",
            "MonoAttachedThreadScope managed_thread(api, domain)",
            "ResolveUnityMonoTextMethods(api)",
            "PlanUnityMonoTextHooks(resolution)",
            "api.compile_method(",
            "HookFnEx(code[index]",
        ]
        positions = [install.index(marker) for marker in order]
        self.assertEqual(positions, sorted(positions))
        # attach 作用域在 HookFn 之前结束（MH_EnableHook 挂起全部线程，不以托管线程身份做）。
        scope = install.split("MonoAttachedThreadScope managed_thread", 1)[1]
        scope = scope.split("text_done_ = true;", 1)[0]
        self.assertNotIn("HookFn(", scope)
        self.assertNotIn("HookFnEx(", scope)
        # 字符串 accessor 在第一个 hook 生效前就位。
        self.assertLess(
            install.index("g_unity_mono_string_chars = api.string_chars;"),
            install.index("HookFnEx(code[index]"),
        )
        # 安装摘要日志只在 HookWorker 的安装路径上（detour 里没有日志）。
        self.assertIn("unity-mono-text: plan=", install)
        # 有界重试：预算耗尽即停。
        self.assertIn("kMaxResolveAttempts", install)
        self.assertIn("kUnityMonoFlagResolveExhausted", install)
        # detour 与记录函数只做有界视图 + 共用发布；不 attach / 编译 / 取址 / IO / 等待。
        detours = adapter.split("void RecordUnityMonoText(", 1)[1]
        detours = detours.split("struct UnityMonoDetourBinding", 1)[0]
        for forbidden in (
            "thread_attach",
            "compile_method",
            "runtime_invoke",
            "GetProcAddress",
            "LoadLibrary",
            "CreateFile",
            "Sleep(",
            "WaitFor",
            "EnumWindows",
            "HookFn(",
        ):
            self.assertNotIn(forbidden, detours, forbidden)
        self.assertIn("ReadMonoStringBounded(", detours)
        self.assertIn("RecordUnityTextChars(", detours)
        # Mono 托管签名没有 IL2CPP 的尾随 MethodInfo*。
        self.assertNotIn("const void* method", detours)
        self.assertEqual(detours.count("FUSHI_MONO_MANAGED_CALL Detour_"), 7)
        self.assertNotIn("UmLookupLog(", detours)
        # TMP 1.x：SetText(string) 转调 SetText(string,bool)，内层不重复发布。
        single = detours.split("Detour_UnityMonoTmpSetTextSingle(", 1)[1]
        self.assertIn("++g_unity_mono_tmp_single_depth;", single)
        self.assertIn("--g_unity_mono_tmp_single_depth;", single)
        pair = detours.split("Detour_UnityMonoTmpSetTextBool(", 1)[1]
        pair = pair.split("Detour_UnityMonoTmpSetTextSingle(", 1)[0]
        self.assertIn("g_unity_mono_tmp_single_depth > 0", pair)
        # Fungus 整句先剥框架自己的 {...} 标记，再走共用发布入口。
        self.assertIn("StripFungusTextTags(", detours)
        # IL2CPP 与 Mono 共用同一发布入口，过滤口径不分叉。
        unity = (
            ROOT / "hook" / "adapters" / "unity_adapter.inc"
        ).read_text(encoding="utf-8")
        tmp = unity.split("bool RecordUnityTmpText(", 1)[1]
        tmp = tmp.split("void FlushUnityTextMeshLine()", 1)[0]
        self.assertIn("RecordUnityTextChars(", tmp)
        registry = (
            ROOT / "hook" / "adapter_registry.inc"
        ).read_text(encoding="utf-8")
        self.assertIn("unity_mono_.ProcessPendingEvents();", registry)
        dll = (ROOT / "hook" / "dll_main.cpp").read_text(encoding="utf-8")
        self.assertLess(
            dll.index('#include "adapters/unity_mono_text.h"'),
            dll.index("namespace {"),
        )

    def test_unity_resource_observation_is_not_gated_by_pcm_helpers(self) -> None:
        source = (
            ROOT / "hook" / "adapters" / "unity_adapter.inc"
        ).read_text(encoding="utf-8")
        capture = source.split("void CaptureUnityAudioClip", 1)[1]
        capture = capture.split("void ProcessUnityAudioEvent", 1)[0]
        self.assertIn("EnqueueUnityAudioClip(source, clip);", capture)
        self.assertNotIn("RecordUnityVoiceResourceEvent", capture)
        self.assertNotIn("g_il2cpp_runtime_invoke", capture)
        process = source.split("void ProcessUnityAudioEvent", 1)[1]
        process = process.split("void ProcessPendingUnityAudioEvents()", 1)[0]
        self.assertLess(
            process.index("RecordUnityVoiceResourceEvent(event.clip, event.timestamp_ms);"),
            process.index("const bool pcm_helpers_ready"),
        )
        registry = (
            ROOT / "hook" / "adapter_registry.inc"
        ).read_text(encoding="utf-8")
        self.assertIn("unity_.ProcessPendingEvents();", registry)
        install = source.split("bool TryHookUnityIl2CppAudio()", 1)[1]
        # 守的是「先解析 resource 方法（get_clip），再解析 PCM 方法（GetData）」这个顺序，
        # 不是解析用的辅助函数叫什么名字。锚点只取 (类, "方法名", 参数个数) 这段实参：
        # 解析器曾从 class_get_method 换成 FindIl2CppMethodByParamCount，顺序不变量原封
        # 不动，守卫却因为把旧辅助函数名写死进字面量而红了，且红在与本不变量无关的地方。
        self.assertLess(
            install.index('(source_class, "get_clip", 0)'),
            install.index('(clip_class, "GetData", 2)'),
        )
        self.assertLess(
            install.index("pcm_helpers_ready ="),
            install.index("kDiagUnityIl2CppHooksReady"),
        )
        self.assertLess(
            install.index("kDiagUnityHooksDeferredUntilWindow"),
            install.index('GetProcAddress(game, "il2cpp_domain_get")'),
        )
        self.assertLess(
            install.index("kDiagUnityHooksDeferredUntilWindow"),
            install.index("kDiagUnityIl2CppHooksReady"),
        )
        self.assertLess(
            install.index("kDiagUnityHooksDeferredUntilWindow"),
            install.index("bool tmp_text_ready"),
        )
        self.assertIn("HasCurrentProcessTopLevelWindow()", source)
        for diagnostic in (
            "kDiagUnityAudioClassFound",
            "kDiagUnityAudioResourceMethodsFound",
            "kDiagUnityAudioPcmMethodsFound",
            "kDiagUnityAudioPlaybackMethodFound",
            "kDiagUnityAudioPlaybackHookReady",
            "kDiagUnityHooksDeferredUntilWindow",
        ):
            self.assertIn(diagnostic, source)

    def test_unity_extracted_wav_is_committed_to_the_primary_audio_ring(self) -> None:
        injector = (ROOT / "injector" / "injector_main.cpp").read_text(
            encoding="utf-8"
        )
        parser = injector.split("bool ReadUnityWavePcm", 1)[1]
        parser = parser.split("uint64_t UnityClipSourceId", 1)[0]
        self.assertIn('memcmp(riff, "RIFF", 4)', parser)
        self.assertIn('memcmp(riff + 8, "WAVE", 4)', parser)
        self.assertIn("(std::min)(data_size, max_bytes)", parser)
        self.assertIn("retained -= retained % result->block_align", parser)
        commit = injector.split("bool CommitUnityWavePcm", 1)[1]
        commit = commit.split("bool ExtractUnityVoice", 1)[0]
        self.assertIn("InterlockedExchangeAdd64", commit)
        self.assertIn("header->total_written", commit)
        self.assertIn("header->clip_write_count", commit)
        self.assertIn("header->clip_region_offset", commit)
        self.assertIn("clip->timestamp_ms = event.timestamp_ms", commit)
        self.assertIn("clip->seq = index + 1", commit)
        self.assertLess(
            commit.index("MemoryBarrier();"),
            commit.index("clip->seq = index + 1"),
        )
        extraction = injector.split("bool ExtractUnityVoice", 1)[1]
        extraction = extraction.split("void ProcessUnityVoiceEvents", 1)[0]
        self.assertIn(
            "extracted && CommitUnityWavePcm(header, event, output)",
            extraction,
        )

    def test_generated_adapters_have_compile_and_lifecycle_registration_seams(self) -> None:
        main = (ROOT / "hook" / "dll_main.cpp").read_text(encoding="utf-8")
        registry = (ROOT / "hook" / "adapter_registry.inc").read_text(encoding="utf-8")
        self.assertIn('#include "generated/profile_includes.inc"', main)
        self.assertIn('#include "generated/adapter_includes.inc"', main)
        for name in ("startup", "module", "shutdown", "fields"):
            path = ROOT / "hook" / "generated" / f"adapter_{name}.inc"
            self.assertTrue(path.is_file())
            self.assertIn(f'#include "generated/adapter_{name}.inc"', registry)

    def test_renpy_decode_callback_only_queues_bounded_copies(self) -> None:
        source = (ROOT / "hook" / "adapters" / "renpy_adapter.inc").read_text(
            encoding="utf-8"
        )
        callback = source.split("int __cdecl Detour_avcodec_decode_audio4", 1)[1]
        callback = callback.split("// -- detour: avformat_close_input", 1)[0]
        self.assertIn("EnqueueRenpyFrame(avctx, frame);", callback)
        for forbidden in (
            "EnterCriticalSection",
            "CreateFile",
            "WriteFile",
            "malloc",
            "Sleep",
            "WaitForSingleObject",
        ):
            self.assertNotIn(forbidden, callback)
        enqueue = source.split("void EnqueueRenpyFrame", 1)[1]
        enqueue = enqueue.split("void ProcessRenpyPcmEvent", 1)[0]
        self.assertIn("TryEnterCriticalSection", enqueue)
        self.assertIn("InterlockedCompareExchange", enqueue)
        self.assertIn("memcpy", enqueue)
        self.assertIn("kRenpyPcmEventBytes", enqueue)

    def test_renpy_runtime_is_versioned_and_follows_game_children(self) -> None:
        adapter = (ROOT / "hook" / "adapters" / "renpy_adapter.inc").read_text(
            encoding="utf-8"
        )
        registry = (ROOT / "hook" / "adapter_registry.inc").read_text(
            encoding="utf-8"
        )
        injector = (ROOT / "injector" / "injector_main.cpp").read_text(
            encoding="utf-8"
        )
        self.assertIn("ParseFfmpegModuleName", registry)
        self.assertNotIn('GetModuleHandleW(L"avformat-54.dll")', adapter)
        self.assertIn("g_renpy_avformat_major == 54", adapter)
        self.assertIn("LooksLikeRenpyRuntime", injector)
        self.assertIn("WaitForGameChildProcess", injector)
        self.assertIn('a == L"--follow-child-processes"', injector)

    def test_siglus_ovk_capture_requires_successful_export(self) -> None:
        # BUG-2341: source validation cannot stand in for successful disk IO.
        source = (ROOT / "hook" / "adapters" / "siglus_voice_export.inc").read_text(
            encoding="utf-8"
        )
        worker = self._function_body(source, "void ProcessSiglusVoiceTask(")
        committed = self._function_body(
            worker,
            "if (WriteVoiceOggAt(ogg, entry.byte_len, storage.c_str(), task->tick_ms,",
        )
        for flag in ("kDiagSiglusVoiceDumped", "kDiagVisualArtsOvkCaptured"):
            self.assertEqual(worker.count(flag), 1)
            self.assertIn(flag, committed)
        # Failed export still releases source bytes and the archive handle.
        self.assertNotIn("return", committed)
        for cleanup in ("free(ogg);", "free(index);", "g_orig_CloseHandle(file);"):
            self.assertIn(cleanup, worker)
            self.assertNotIn(cleanup, committed)
            self.assertGreater(worker.index(cleanup), worker.index(committed))

    def test_siglus_ovk_export_uses_archive_member_identity(self) -> None:
        source = self._strip_comments(
            (ROOT / "hook" / "adapters" / "siglus_voice_export.inc").read_text(
                encoding="utf-8"))
        worker = self._function_body(source, "void ProcessSiglusVoiceTask(")
        self.assertIn("BuildOvkVoiceStorageName(base, entry)", worker)
        self.assertIn("storage.c_str()", worker)
        self.assertNotIn("entry.sample_count", worker)

    def test_siglus_message_audio_requires_proved_source_and_committed_identity(self) -> None:
        adapters = ROOT / "hook" / "adapters"
        export = self._strip_comments((adapters / "siglus_voice_export.inc").read_text(encoding="utf-8"))
        worker = self._function_body(export, "void ProcessSiglusVoiceTask(")
        self.assertLess(worker.index("IsSiglusMessageTextInstalled()"), worker.index("g_orig_CreateFileW("))
        self.assertLess(worker.index("IsSiglusMessageVoiceOwned()"), worker.index("g_orig_CreateFileW("))
        queue = self._function_body(
            self._strip_comments((adapters / "siglus_adapter.inc").read_text(encoding="utf-8")),
            "void QueueSiglusVoice(")
        self.assertIn("IsSiglusMessageVoiceOwned()", queue)
        for required in ("task->proved_source", "entry.byte_len == task->source_length",
                         "SameSiglusArchiveFile(identity_before, identity_after)",
                         "ValidateSiglusMessageVoiceTask(*task, revision, entry)",
                         "task->exported = true"):
            self.assertIn(required, worker)
        # A voice-proved identity outranks the silent lane's following line.
        flat_worker = " ".join(worker.split())
        self.assertIn("task->text_event_id != 0 ? task->text_event_id : task->following_text_event_id",
                      flat_worker)
        self.assertIn("task->tick_ms, marker))", flat_worker)
        adapter = self._strip_comments((adapters / "siglus_adapter.inc").read_text(encoding="utf-8"))
        # The silent lane samples its own lane and the global seq at the read,
        # never the host selection, and holds the task until its line or expiry.
        self.assertIn("SiglusMessageLaneThreadId()", queue)
        self.assertIn("&g_header->text_write_count", queue)
        follow = self._function_body(adapter, "bool ResolveSiglusFollowingText(")
        self.assertIn("CollectLaneCandidates(task->following_lane_id, candidates)", follow)
        self.assertNotIn("CollectSelectedLaneCandidates", follow)
        self.assertIn("kSiglusFollowingTextWindowMs", follow)
        self.assertIn("task->following_baseline_seq", follow)
        drain = self._function_body(adapter, "void ProcessSiglusVoiceTasks(")
        self.assertLess(drain.index("ResolveSiglusFollowingText("), drain.index("ProcessSiglusVoiceTask("))
        self.assertIn("InterlockedExchange(&g_siglus_tasks[i].state, 2);", drain)
        source = self._strip_comments((adapters / "siglus_message_voice.inc").read_text(encoding="utf-8"))
        resource = self._function_body(source, "uint64_t ObserveSiglusMessageResource(")
        for required in ("GetFinalPathNameByHandleW", "component != expected_key / 100000u",
                         "entry.member_id != expected_key % 100000u",
                         "ValidateUniqueVoiceMemberIndex", "HashSiglusMemberIndex",
                         "archive->index_digest != digest", "archive->invalid = true"):
            self.assertIn(required, resource)
        capture = self._strip_comments((adapters / "siglus_message_capture.inc").read_text(encoding="utf-8"))
        publish = self._function_body(capture, "void ProcessSiglusMessageTextTasks()")
        self.assertIn("&committed_tick_ms", publish)
        self.assertIn("IsSiglusMessageVoiceMappingProved()", publish)
        self.assertIn("QueueSiglusMessageVoice(event_id, task.voice_key, committed_tick_ms)", publish)
        for name in ("ObserveSiglusMessageEntry(", "ObserveSiglusMessageScenario("):
            callback = self._function_body(capture, name)
            for forbidden in ("WriteTextRingEntryLocked", "WriteVoiceOggAt", "EnterCriticalSection", "CreateFile", "malloc("):
                self.assertNotIn(forbidden, callback)

    def test_siglus_native_message_ownership_precedes_plain_fallback(self) -> None:
        adapters = ROOT / "hook" / "adapters"
        render = self._strip_comments(
            (adapters / "text_render_adapter.inc").read_text(encoding="utf-8"))
        install = self._function_body(render, "bool TryHookSiglusExactText()")
        native = install[install.index("kNativeEcxTextUnion"):]
        attempt = native.index("TryHookSiglusMessageText();")
        blocked = native.index("IsSiglusMessageTextOwnershipBlocked()")
        stop = native.index("return true;", blocked)
        fallback = native.index("InstallSiglusExactTextAt(")
        self.assertLess(attempt, blocked)
        self.assertLess(blocked, stop)
        self.assertLess(stop, fallback)
        capture = self._strip_comments(
            (adapters / "siglus_message_capture.inc").read_text(encoding="utf-8"))
        for name in ("ObserveSiglusNativeMessageEntry(",
                     "ObserveSiglusNativeMessageText(", "QueueSiglusMessageText("):
            callback = self._function_body(capture, name)
            for forbidden in ("WriteTextRingEntryLocked", "EnterCriticalSection",
                              "WriteVoiceOggAt", "CreateFile", "malloc("):
                self.assertNotIn(forbidden, callback)

    def test_reallive_shared_ovk_path_does_not_claim_engine_identity(self) -> None:
        adapter = (ROOT / "hook" / "adapters" / "reallive_adapter.inc").read_text(
            encoding="utf-8"
        )
        siglus = (ROOT / "hook" / "adapters" / "siglus_adapter.inc").read_text(
            encoding="utf-8"
        )
        self.assertIn("MatchesRealliveProfile", adapter)
        self.assertNotIn("VisualArtsOvkObserved", adapter)
        install = siglus.split("bool TryHookSiglusOvk()", 1)[1]
        self.assertNotIn("kDiagVisualArtsOvkHooksReady", install)
        remember = siglus.split("void RememberSiglusOvk", 1)[1]
        remember = remember.split("void ForgetSiglusOvk", 1)[0]
        self.assertIn("kDiagVisualArtsOvkHooksReady", remember)

    def test_reallive_nwk_publishes_visual_arts_voice_ready_only_when_armed(
        self,
    ) -> None:
        """NWK 导出的 .wav 要能配对，宿主必须看到 VisualArts 语音归档就绪位；
        但共享 broker 对任何进程都会登记 .nwk，所以这一位必须挂在身份门后。"""
        adapter = self._strip_comments(
            (ROOT / "hook" / "adapters" / "reallive_adapter.inc").read_text(
                encoding="utf-8"
            )
        )
        remember = self._function_body(adapter, "void RememberRealliveNwk(")
        self.assertIn("kDiagVisualArtsOvkHooksReady", remember)
        self.assertLess(remember.index("g_reallive_capture_armed"),
                        remember.index("kDiagVisualArtsOvkHooksReady"))
        # 解码出的 WAV 不是源条目的同字节载荷，不得冒认 Captured。
        self.assertNotIn("kDiagVisualArtsOvkCaptured", adapter)
        self.assertNotIn("kXAudioDiagGameResourcePublished", adapter)

    def test_catsystem2_lookup_is_structural_and_callbacks_stay_bounded(
        self,
    ) -> None:
        """CatSystem2 查词：站点只来自结构；游戏线程 / 消息线程回调不做 IO。"""
        core = self._strip_comments(
            (ROOT / "hook" / "adapters" / "catsystem2_lookup_core.h").read_text(
                encoding="utf-8"
            )
        )
        runtime = self._strip_comments(
            (ROOT / "hook" / "adapters" / "catsystem2_lookup.inc").read_text(
                encoding="utf-8"
            )
        )
        for forbidden in ("sha256", "bcrypt", "grisaia", "getmodulefilename",
                          "cs2.exe", "cs2_open"):
            self.assertNotIn(forbidden, core.lower())
            self.assertNotIn(forbidden, runtime.lower())
        # Both layout proofs walk the GetGlyphOutlineA chain and the capture
        # imports; the dispatcher only chooses between them and publishes the
        # sites of a complete proof.
        resolve = self._function_body(core, "inline SiteResult ResolveSites(")
        self.assertIn("ResolveAdjacentPageSites(", resolve)
        self.assertIn("ResolveTargetedRenderSites(", resolve)
        self.assertIn("if (result == SiteResult::kResolved) *sites = found;",
                      resolve)
        for variant in ("inline SiteResult ResolveAdjacentPageSites(",
                        "inline SiteResult ResolveTargetedRenderSites("):
            body = self._function_body(core, variant)
            for proof in ("CallsTarget(", "FindAgreeingCallTarget(",
                          "imports.set_capture", "imports.release_capture",
                          "imports.window_from_point"):
                self.assertIn(proof, body, variant)
        self.assertIn("ProveCharImage(", self._function_body(
            core, "inline SiteResult ResolveAdjacentPageSites("))
        targeted = self._function_body(
            core, "inline SiteResult ResolveTargetedRenderSites(")
        self.assertIn("FindVirtualCharImage(", targeted)
        # Window / renderer field offsets come from the proving code (cs2
        # 2.6.1.90 moved them); ClearPage is the body-parsed candidate called
        # through the window's renderer field, tie-broken by the reveal loop.
        self.assertIn("FindClearPageT(", targeted)
        self.assertIn("found->layout = layout;", targeted)
        clear = self._function_body(core, "inline bool FindClearPageT(")
        for proof in ("ParseClearPageT(", "AnyCallTargets(", "CallerAlsoCalls("):
            self.assertIn(proof, clear)
        for field in ("layout.page_width", "layout.page_height",
                      "layout.work_image", "layout.window_renderer",
                      "layout.window_screen"):
            self.assertIn(field, runtime)
        # Every proven text-window class is hooked with its own layout (the
        # VS2013 cs2 2.6.1.90 build draws dialogue through a second class).
        self.assertIn("for (size_t c = 0u; c < class_count; ++c)", targeted)
        self.assertIn("ProveRenderCharT(", targeted)
        self.assertIn("g_cs2_lookup.sites.classes[K].layout", runtime)
        self.assertIn("AppendCs2ClassSites<1u>(", runtime)
        self.assertIn("ProveCharImage(", self._function_body(
            core, "inline bool FindVirtualCharImage("))
        # Detours: bounded copies only; logging / file IO stays on the worker.
        for name in ("int __fastcall Cs2ClearDetour(",
                     "int __fastcall Cs2RenderDetour(",
                     "int __fastcall Cs2RenderTargetDetour(",
                     "LRESULT __stdcall Cs2InputExtraDetour(",
                     "bool Cs2ClaimSwallows(",
                     "Cs2PressGate Cs2PressGateFor(",
                     "void RecordCs2Render(",
                     "int __fastcall Cs2UpdateDetour(",
                     "LRESULT __stdcall Cs2InputDetour(",
                     "bool Cs2PressEligible("):
            body = self._function_body(runtime, name)
            for forbidden in ("Cs2LookupLog(", "CreateFile", "WriteFile",
                              "malloc(", "std::wstring", "PublishHit("):
                self.assertNotIn(forbidden, body, name)
        # The claim never skips the host's native-input admission.
        eligible = self._function_body(runtime,
                                       "Cs2PressGate Cs2PressGateFor(")
        self.assertIn("Cs2PressGateFor(",
                      self._function_body(runtime, "bool Cs2PressEligible("))
        self.assertIn("NativeInputAllowed(", eligible)
        # Press lparam is in the window's own DPI space (2016 builds are
        # DPI-aware): the model measures "logical" under that context, never
        # under an assumed-unaware one.
        build = self._function_body(runtime, "bool BuildCs2Model(")
        self.assertIn("GetWindowDpiAwarenessContext(game)", build)
        self.assertNotIn("DPI_AWARENESS_CONTEXT_UNAWARE", build)
        self.assertIn("Cs2ShieldActive(", eligible)
        self.assertIn("GetForegroundWindow()", eligible)

    def test_catsystem2_engine_voice_is_structural_bounded_and_decrypts_nothing(
        self,
    ) -> None:
        """CatSystem2 引擎通道语音：站点只来自结构；只拷引擎自己解密后交给解码器的明文。

        * 站点：kcBigFile::Read 转发器（参数顺序）→ ReadEntry 序言（参数绑寄存器）→
          明文路径块（条目字段 + SetFilePointer / ReadFile 导入槽），任一缺失或不唯一
          fail closed；不读哈希 / 文件名 / 标题，不实现任何解密或密钥推导。
        * 游戏线程（ReadEntry detour，主线程 + 音频流线程）只做字段读、表查找、有界
          拷贝与入队：不分配、不做文件 IO、不写日志、不转码、不查文件名。
        * worker 才做句柄分类（GetFinalPathNameByHandleW）、Ogg 页 CRC 校验与落盘；
          落盘必须经过 DecideMember 判定；就绪位只在语音归档真被登记后置位，引擎通道
          不冒认「与源条目同字节」的 Captured 位（明文不是归档里存的字节）。
        * 两条通道互斥：索引通道认领的归档永不进引擎通道。
        """
        adapters = ROOT / "hook" / "adapters"
        core = self._strip_comments(
            (adapters / "catsystem2_voice_core.h").read_text(encoding="utf-8")
        )
        adapter = self._strip_comments(
            (adapters / "catsystem2_adapter.inc").read_text(encoding="utf-8")
        )
        for forbidden in ("sha256", "bcrypt", "grisaia", "getmodulefilename",
                          "cs2.exe", "cs2_open", "blowfish", "__key__"):
            self.assertNotIn(forbidden, core.lower())
        engine_lane = adapter[adapter.index("constexpr LONG kCs2FlagIndexLane"):
                              adapter.index("bool TryHookCatSystem2PcmVoice()")]
        for forbidden in ("sha256", "grisaia", "blowfish", "__key__",
                          "isencryptionkey"):
            self.assertNotIn(forbidden, engine_lane.lower())
        resolve = self._function_body(core, "inline VoiceSiteResult ResolveVoiceSites(")
        # Structural proof shared by codegens (BUG-2931): the forwarder shape,
        # then the plain-path block named by its flag, clamp, imports and lea.
        for proof in ("FindForwarder(image)", "DecodeRel32CallTarget",
                      "MatchesPlainBlock(image, code, at, imports",
                      "blocks != 1u"):
            self.assertIn(proof, resolve)
        block = self._function_body(core, "inline bool MatchesPlainBlock(")
        for proof in ("IsArchiveFlagOffset(disp)", "HasArchiveHandleLoad(",
                      "imports.set_file_pointer", "imports.read_file",
                      "0x8du, 0x14u, entry"):
            self.assertIn(proof, block)
        self.assertIn("OperandNamesSlot(",
                      self._function_body(core, "inline size_t FindImportCall("))
        hook = self._function_body(adapter, "bool TryHookCatSystem2EngineVoice()")
        self.assertIn("ResolveVoiceSites(image, imports, &sites)", hook)
        self.assertIn('FindImportSlotRva(\n        image, "kernel32.dll", "SetFilePointer")',
                      hook)
        self.assertLess(hook.index("ResolveVoiceSites("), hook.index("HookFn("))
        # Game threads: bounded field reads, table lookups and chunk copies.
        for name in ("int32_t __fastcall Cs2ReadEntryDetour(",
                     "bool ProbeCs2VoiceRead(",
                     "bool AdmitCs2UnclassifiedRead(",
                     "void QueueCs2VoiceBytes(",
                     "bool Cs2ChunkPending(",
                     "void NoteCatSystem2UnknownArchive(",
                     "void ForgetCatSystem2EngineArchive(HANDLE handle) {"):
            body = self._function_body(adapter, name)
            for forbidden in ("Cs2LookupLog(", "CreateFile", "WriteFile",
                              "WriteVoiceOggAt(", "malloc(", "calloc(",
                              "std::wstring", "GetFinalPathNameByHandle",
                              "MultiByteToWideChar", "EnterCriticalSection",
                              "DecideMember(", "ScanOggPages("):
                self.assertNotIn(forbidden, body, name)
        detour = self._function_body(adapter, "int32_t __fastcall Cs2ReadEntryDetour(")
        self.assertLess(detour.index("ProbeCs2VoiceRead("),
                        detour.index("g_cs2_read_entry_original("))
        self.assertLess(detour.index("g_cs2_read_entry_original("),
                        detour.index("QueueCs2VoiceBytes("))
        self.assertIn("PlausibleRead(", detour)
        # Worker owns classification, verification and publication.
        classify = self._function_body(adapter, "void ClassifyCatSystem2UnknownArchives()")
        self.assertIn("GetFinalPathNameByHandleW(", classify)
        self.assertIn("HasCatSystem2PcmArchiveName(path)", classify)
        self.assertIn("!IsCatSystem2IndexLaneHandle(handle)", classify)
        settle = self._function_body(adapter, "void SettleCs2Member(")
        self.assertLess(settle.index("DecideMember("), settle.index("PublishCs2Member("))
        # A settled key lives until the next voice is published (BUG-2896):
        # only publication advances the generation, a rejected member just
        # records it, and release asks the core rule instead of a timer.
        self.assertIn("settled_generation = ++g_cs2_publish_generation", settle)
        self.assertIn("settled_generation = g_cs2_publish_generation;", settle)
        self.assertEqual(settle.count("++g_cs2_publish_generation"), 1)
        self.assertLess(settle.index("settled_generation = g_cs2_publish_generation;"),
                        settle.index("PublishCs2Member("))
        process = self._function_body(adapter, "void ProcessCatSystem2EngineVoice()")
        self.assertIn("SettledMemberKeyEnded(", process)
        self.assertNotIn("kCs2MemberRepeatMs", adapter)
        publish = self._function_body(adapter, "void PublishCs2Member(")
        self.assertIn("WriteVoiceOggAt(", publish)
        self.assertIn("BuildVoiceStorageName(", publish)
        self.assertNotIn("kDiagCatSystem2PcmVoiceCaptured", engine_lane)
        # Ready only after a voice archive is really registered on the lane.
        remember = self._function_body(
            adapter,
            "void RememberCatSystem2EngineArchive(HANDLE handle, const wchar_t* path) {")
        self.assertLess(remember.index("g_cs2_engine_armed"),
                        remember.index("RememberTrackedHandle("))
        self.assertLess(remember.index("RememberTrackedHandle("),
                        remember.index("kDiagCatSystem2PcmHooksReady"))
        # Lanes are exclusive: an index-lane archive never reaches the engine lane.
        route = self._function_body(adapter, "void RememberCatSystem2Pcm(")
        self.assertLess(route.index("FindCatSystem2ArchiveByPath(path)"),
                        route.index("RememberCatSystem2EngineArchive(handle, path)"))
        # Text binding direction keys on Luna's hook identity only.
        order = self._function_body(core, "inline LineOrder SelectedLineOrder(")
        self.assertIn('"EmbedCS2"', order)
        bind = self._function_body(adapter, "bool ResolveCatSystem2VoiceText(")
        self.assertIn("ResolvePrecedingSelectedText(", bind)
        self.assertIn("ResolveFollowingSelectedText(", bind)
        self.assertIn("SelectedLineOrder(hook_name)", bind)

    def test_bgi_lookup_is_structural_and_callbacks_stay_bounded(self) -> None:
        """BGI 文本道 + 查词：站点只来自结构；游戏线程 / 消息线程回调不做 IO / 转码 / 分配。"""
        core = self._strip_comments(
            (ROOT / "hook" / "adapters" / "bgi_lookup_core.h").read_text(
                encoding="utf-8"
            )
        )
        runtime = self._strip_comments(
            (ROOT / "hook" / "adapters" / "bgi_lookup.inc").read_text(
                encoding="utf-8"
            )
        )
        adapter = self._strip_comments(
            (ROOT / "hook" / "adapters" / "bgi_ethornell_adapter.inc").read_text(
                encoding="utf-8"
            )
        )
        for forbidden in ("sha256", "bcrypt", "eustia", "senmomo", "august",
                          "getmodulefilename", "bgi.exe"):
            self.assertNotIn(forbidden, core.lower())
            self.assertNotIn(forbidden, runtime.lower())
        # The Impl is proven through the anchored layout's vtable slot, and the
        # owner class through its own drawable / display functions.
        resolve = self._function_body(core, "inline SiteResult ResolveSites(")
        for proof in ("ResolveImpl(", "ResolveExVtable(", "ResolveScreenTables("):
            self.assertIn(proof, resolve)
        vtable = self._function_body(core, "inline SiteResult ResolveExVtable(")
        for proof in ("FindAnchorRvas(", "EnclosingFunction(", "layout_slot_disp",
                      "IsVtableRva("):
            self.assertIn(proof, vtable)
        # The anchor may only be split by a flag-neutral `mov r32,imm32` that
        # leaves al alone; a vtable outside read-only data must be all code
        # pointers up to the layout slot.
        anchor = self._function_body(core, "inline bool AnchorAt(")
        for proof in ("ShapeAt(at, end, kAnchor)", "0xb8u", "0xbcu"):
            self.assertIn(proof, anchor)
        table = self._function_body(core, "inline bool IsVtableRva(")
        self.assertIn("IsDataRva(", table)
        self.assertIn("IsExecutableRva(image, function", table)
        screen = self._function_body(core, "inline SiteResult ResolveScreenTables(")
        self.assertIn("PlausibleScreenTables(", screen)
        owner = self._function_body(core, "bool DecodeOwnerAbi(")
        for proof in ("DecodeDrawable(", "DecodeTerm(", "best_function"):
            self.assertIn(proof, owner)
        # Game-thread capture and message-thread claim: bounded copies only.
        for name in ("void CaptureBgiText(",
                     "int __fastcall BgiImplThisDetour(",
                     "int __stdcall BgiImplStdDetour(",
                     "LRESULT CALLBACK BgiWndProcDetour(",
                     "bool BgiPressEligible("):
            body = self._function_body(runtime, name)
            for forbidden in ("BgiLookupLog(", "CreateFile", "WriteFile",
                              "malloc(", "std::wstring", "PublishHit(",
                              "MultiByteToWideChar", "WriteTextLaneEvent",
                              "Sleep("):
                self.assertNotIn(forbidden, body, name)
        # Conversion and lane publication stay on the worker.
        worker = self._function_body(runtime, "void ProcessBgiTextEvent(")
        self.assertIn("MultiByteToWideChar", worker)
        self.assertIn("PublishBgiTextLine(", worker)
        # The claim never skips the host's native-input admission.
        eligible = self._function_body(runtime, "bool BgiPressEligible(")
        self.assertIn("NativeInputAllowed(", eligible)
        self.assertIn("BgiShieldActive(", eligible)
        self.assertIn("GetForegroundWindow()", eligible)
        self.assertIn("BgiOwnerMatchesModel(", eligible)
        # A swallowed press is published (or its drop logged) before any gate
        # of the tick can return: the game never saw it.
        tick = self._function_body(runtime, "void ProcessBgiLookupTick(")
        self.assertLess(tick.index("ReadLatestBgiSubmit("),
                        tick.index("TryHookBgiWindow("))
        self.assertEqual(1, tick.count("ReadLatestBgiSubmit("))
        publish = self._function_body(runtime, "bool PublishBgiLookupHit(")
        self.assertIn("published_lines.Find(submit.generation)", publish)
        self.assertNotIn("rt.model.", publish)
        # The adapter installs the lane only when its structural identity holds.
        install = self._function_body(adapter, "  bool install() override {")
        self.assertIn("if (probe()) {", install)
        self.assertIn("text_installed_ = InstallBgiLookup()", install)
        # install() runs once at startup, before a protected image hydrates: a
        # pending site scan is advanced by the worker poll, scheduled by the
        # tested core (bounded window, no sleep / blind retry), and only a
        # settled scan is ever reported as a rejection.
        pending = self._function_body(adapter, "  void ProcessPendingEvents() {")
        self.assertIn("BgiLookupSitesPending()", pending)
        self.assertIn("InstallBgiLookup()", pending)
        lookup = self._function_body(runtime, "bool InstallBgiLookup() {")
        self.assertIn("rt.scan.Due(", lookup)
        self.assertIn("rt.scan.Record(", lookup)
        for forbidden in ("Sleep(", "WaitForSingleObject("):
            self.assertNotIn(forbidden, lookup)
            self.assertNotIn(forbidden, pending)
        rejected = self._function_body(runtime, "bool BgiLookupSitesRejected() {")
        self.assertIn("scan.settled()", rejected)
        schedule = self._function_body(core, "  SiteScanVerdict Record(")
        self.assertIn("IsHydrationPendingResult(", schedule)
        self.assertIn("kSiteRetryWindowMs", schedule)

    def test_malie_is_structural_keyless_and_callbacks_stay_bounded(self) -> None:
        """Malie：身份 / 语音 / 文本 / 查词站点只来自结构；不含归档密钥与解密；回调只做有界拷贝。"""
        adapters = ROOT / "hook" / "adapters"
        io_core = self._strip_comments(
            (adapters / "malie_engine_io_core.h").read_text(encoding="utf-8")
        )
        lookup_core = self._strip_comments(
            (adapters / "malie_lookup_core.h").read_text(encoding="utf-8")
        )
        adapter = self._strip_comments(
            (adapters / "malie_adapter.inc").read_text(encoding="utf-8")
        )
        runtime = self._strip_comments(
            (adapters / "malie_lookup.inc").read_text(encoding="utf-8")
        )
        profile = self._strip_comments(
            (adapters / "malie_profile.h").read_text(encoding="utf-8")
        )
        # The title CFI key and the archive decryption are gone for good.
        self.assertFalse((ROOT / "hook" / "malie_cfi.h").exists())
        self.assertFalse((ROOT / "hook" / "malie_lib.h").exists())
        everything = io_core + lookup_core + adapter + runtime + profile
        for forbidden in ("DiesAmantes", "CfiKey", "DecryptCfi", "Camellia",
                          "data2.dat", "data.dat", "malie.exe", "sha256",
                          "GetModuleFileName", "Kaziklu", "Amantes"):
            self.assertNotIn(forbidden.lower(), everything.lower(), forbidden)
        # Identity is the scheme table only; none of its slots is hooked.
        self.assertIn("ResolveScheme(", profile)
        self.assertNotIn("SchemeSites", everything)
        # Voice comes from the decoder input refill sites (return-address
        # checked), never from the archive read.
        detour = self._function_body(adapter, "int32_t __cdecl MalieSyncWroteDetour(")
        self.assertIn("IsMalieFeedReturn(caller)", detour)
        for name in ("int32_t __cdecl MalieSyncWroteDetour(",
                     "bool CopyMalieFeed("):
            body = self._function_body(adapter, name)
            for forbidden in ("MalieLog(", "CreateFile", "WriteFile", "malloc(",
                              "std::wstring", "std::vector", "WriteVoiceOggAt",
                              "Sleep("):
                self.assertNotIn(forbidden, body, name)
        # Game / render / message thread callbacks: bounded copies only.
        for name in ("int32_t __cdecl MalieParserDetour(",
                     "void __cdecl MalieRevealDetour(",
                     "int __cdecl MalieDrawDetour(",
                     "bool ReadMalieGlyphs(",
                     "LRESULT CALLBACK MalieWndProcDetour(",
                     "bool MaliePressEligible("):
            body = self._function_body(runtime, name)
            for forbidden in ("MalieLog(", "MalieLookupLog(", "CreateFile",
                              "WriteFile", "malloc(", "std::wstring",
                              "PublishHit(", "WriteTextLaneEvent", "Sleep("):
                self.assertNotIn(forbidden, body, name)
        eligible = self._function_body(runtime, "bool MaliePressEligible(")
        for required in ("NativeInputAllowed(", "kLookupGeometryProviderIdMalie",
                         "MalieShieldActive(hwnd)", "GetForegroundWindow()",
                         "HitTest("):
            self.assertIn(required, eligible)
        # A swallowed press is published before any gate of the tick.
        tick = self._function_body(runtime, "void ProcessMalieLookupTick(")
        self.assertLess(tick.index("ReadLatestMalieSubmit("),
                        tick.index("TryHookMalieWindow("))
        registry = (ROOT / "hook" / "geometry_provider_registry.h").read_text(
            encoding="utf-8"
        )
        gated = registry[
            registry.index("kLookupGeometryNativeInputGatedProviders[]") :
        ]
        gated = gated[: gated.index("};")]
        self.assertIn("kLookupGeometryProviderIdMalie", gated)

    def test_luca_lookup_claims_only_engine_samples_and_stays_gated(self) -> None:
        """LucaSystem 查词：只认领主映像自己的 GetAsyncKeyState 采样，受原生输入放行门控；游戏线程回调不做 IO。"""
        for filename in ("luca_lookup.inc", "luca_x64_lookup.inc"):
            with self.subTest(runtime=filename):
                runtime = self._strip_comments(
                    (ROOT / "hook" / "adapters" / filename).read_text(
                        encoding="utf-8"
                    )
                )
                eligible = self._function_body(runtime, "bool LucaPressEligible(")
                self.assertIn("NativeInputAllowed", eligible)
                self.assertIn("LucaShieldActive", eligible)
                self.assertIn("GetForegroundWindow", eligible)
                sample = self._function_body(runtime, "bool FilterLucaLeftButtonSample(")
                # 只有返回地址落在主映像里的采样参与认领（宿主 / 其它模块的轮询不受影响）。
                self.assertIn("g_luca.image_base", sample)
                self.assertIn("g_luca.image_size", sample)
                self.assertIn("DecideLeftButtonSample", sample)
                for body in (eligible, sample):
                    for forbidden in ("CreateFile", "LucaLog", "WideCharToMultiByte",
                                      "std::wstring", "std::vector"):
                        self.assertNotIn(forbidden, body)
        shield = self._strip_comments(
            (ROOT / "hook" / "generic_input_shield.inc").read_text(
                encoding="utf-8"
            )
        )
        detour = self._function_body(shield, "Detour_GenericGetAsyncKeyState(")
        self.assertIn("FilterLucaLeftButtonSample(", detour)
        self.assertIn("_ReturnAddress()", detour)
        registry = (ROOT / "hook" / "geometry_provider_registry.h").read_text(
            encoding="utf-8"
        )
        gated = registry[
            registry.index("kLookupGeometryNativeInputGatedProviders[]") :
        ]
        gated = gated[: gated.index("};")]
        self.assertIn("kLookupGeometryProviderIdLuca", gated)

    def test_kogado_hy_lookup_claims_in_the_window_and_stays_gated(self) -> None:
        """Kogado Hy 查词：点击只在游戏窗口子类里认领，受原生输入放行门控；游戏线程回调不做 IO。"""
        runtime = self._strip_comments(
            (ROOT / "hook" / "adapters" / "kogado_hy_lookup.inc").read_text(
                encoding="utf-8"
            )
        )
        eligible = self._function_body(runtime, "bool KogadoHyPressEligible(")
        self.assertIn("NativeInputAllowed", eligible)
        self.assertIn("KogadoHyShieldActive", eligible)
        self.assertIn("GetForegroundWindow", eligible)
        subclass = self._function_body(runtime, "LRESULT CALLBACK KogadoHyWindowProc(")
        self.assertIn("KogadoHyPressEligible", subclass)
        self.assertIn("CallWindowProcA", subclass)
        for body in (eligible, subclass):
            for forbidden in ("CreateFile", "KogadoHyLog", "MultiByteToWideChar",
                              "std::wstring", "std::vector"):
                self.assertNotIn(forbidden, body)
        tick = self._function_body(runtime, "void ProcessKogadoHyLookupTick(")
        self.assertLess(tick.index("PublishKogadoHyHit("),
                        tick.index("FindKogadoHyWindow("))
        registry = (ROOT / "hook" / "geometry_provider_registry.h").read_text(
            encoding="utf-8"
        )
        gated = registry[
            registry.index("kLookupGeometryNativeInputGatedProviders[]") :
        ]
        gated = gated[: gated.index("};")]
        self.assertIn("kLookupGeometryProviderIdKogadoHy", gated)

    def test_kogado_hy_subclass_is_per_window_and_restored(self) -> None:
        """Kogado Hy 窗口子类：按 HWND 绑定（窗口重建后重新接管）、关停时仅在仍是我们时还原原过程。"""
        runtime = self._strip_comments(
            (ROOT / "hook" / "adapters" / "kogado_hy_lookup.inc").read_text(
                encoding="utf-8"
            )
        )
        # 不再有进程级一次性标志：它让重建后的新窗口永远不被接管。
        self.assertNotIn("procedure_replaced", runtime)
        self.assertNotIn("procedure_failed", runtime)
        find = self._function_body(runtime, "void FindKogadoHyWindow(")
        # 只有子类真落在这个 HWND 上才绑定它；失败的 HWND 不重试也不提供查词。
        self.assertLess(find.index("ReplaceKogadoHyWindowProcedure("),
                        find.index("rt.window = search.window"))
        self.assertIn("rt.failed_window = search.window", find)
        replace = self._function_body(
            runtime, "bool ReplaceKogadoHyWindowProcedure(HWND window) {")
        self.assertIn("current == ours", replace)
        self.assertLess(replace.index("g_kogado_hy_previous_proc.store("),
                        replace.index("WriteKogadoHyWindowProcedure("))
        restore = self._function_body(
            runtime, "void RestoreKogadoHyWindowProcedure(")
        self.assertIn("&KogadoHyWindowProc", restore)
        self.assertLess(restore.index("ReadKogadoHyWindowProcedure("),
                        restore.index("WriteKogadoHyWindowProcedure("))
        shutdown = self._function_body(runtime, "void ShutdownKogadoHyLookup(")
        self.assertIn("RestoreKogadoHyWindowProcedure()", shutdown)

    def test_fvp_lookup_is_structural_and_callbacks_stay_bounded(self) -> None:
        """FVP 文本道 + 查词 + 语音：站点只来自结构；游戏线程 / 消息线程回调不做 IO / 转码 / 分配。"""
        core = self._strip_comments(
            (ROOT / "hook" / "adapters" / "fvp_lookup_core.h").read_text(
                encoding="utf-8"
            )
        )
        runtime = self._strip_comments(
            (ROOT / "hook" / "adapters" / "fvp_lookup.inc").read_text(
                encoding="utf-8"
            )
        )
        adapter = self._strip_comments(
            (ROOT / "hook" / "adapters" / "fvp_adapter.inc").read_text(
                encoding="utf-8"
            )
        )
        profile = self._strip_comments(
            (ROOT / "hook" / "adapters" / "fvp_profile.h").read_text(
                encoding="utf-8"
            )
        )
        # The adapter reports the host digest only on an identity rejection.
        for source in (core, runtime, profile):
            for forbidden in ("sha256", "bcrypt", "world.exe", "hoshimemo",
                              "irotori", "getmodulefilename", "voice.bin"):
                self.assertNotIn(forbidden, source.lower())
        # Every site is proven from the syscall registration and cross-checked
        # between the TextPrint handler, PrimSetText and the render case.
        resolve = self._function_body(core, "inline SiteResult ResolveSites(")
        for proof in ('FindRegistration(image, "TextPrint", 2u',
                      'FindRegistration(image, "PrimSetText", 4u',
                      "kBufferLoad", "kLengthBound", "kPrintCall", "kLayoutCall",
                      "kPutGlyph", "kPrimField", "kTranslate", "kScale",
                      "kDesign"):
            self.assertIn(proof, resolve)
        # Game-thread capture and message-thread claim: bounded copies only.
        for name in ("int __fastcall FvpPrintDetour(",
                     "int __fastcall FvpPutGlyphDetour(",
                     "int __fastcall FvpDrawDetour(",
                     "void PublishFvpTextEvent(",
                     "LRESULT CALLBACK FvpWndProcDetour(",
                     "bool FvpPressEligible("):
            body = self._function_body(runtime, name)
            for forbidden in ("FvpLookupLog(", "CreateFile", "WriteFile",
                              "malloc(", "std::wstring", "PublishHit(",
                              "MultiByteToWideChar", "WriteTextLaneEvent",
                              "Sleep("):
                self.assertNotIn(forbidden, body, name)
        # Voice comes from the decoder input only: no archive is opened or
        # read, and the game-thread detours only copy bounded bytes.
        for forbidden in ("ReadFile", "CreateFile", "Remember", "mmio"):
            self.assertNotIn(forbidden, adapter)
        for name in ("int __fastcall FvpChannelPlayDetour(",
                     "int __fastcall FvpSoundLoadDetour("):
            body = self._function_body(adapter, name)
            for forbidden in ("FvpLookupLog(", "malloc(", "WriteVoiceOggAt",
                              "VirtualAlloc", "Sleep("):
                self.assertNotIn(forbidden, body, name)
        audio = self._function_body(core, "inline AudioSiteResult ResolveAudioSites(")
        for proof in ('FindRegistration(image, "AudioPlay", 2u',
                      "kAudioChannelLoad", "kChannelPlay", "kSoundLoad",
                      "kSoundLoadOgg"):
            self.assertIn(proof, audio)
        # Conversion, lane publication and voice output stay on the worker.
        worker = self._function_body(runtime, "void ProcessFvpTextEvent(")
        self.assertIn("MultiByteToWideChar", worker)
        self.assertIn("PublishFvpTextLine(", worker)
        self.assertIn("PairLineGlyphs(", worker)
        voice = self._function_body(adapter, "void ProcessFvpVoiceSlots(")
        self.assertIn("VorbisChannels(", voice)
        self.assertIn("BindVoiceToFollowingText(", voice)
        write = self._function_body(adapter, "void WriteFvpVoiceSlot(")
        self.assertIn("WriteVoiceOggAt(", write)
        # The claim never skips the host's native-input admission.
        eligible = self._function_body(runtime, "bool FvpPressEligible(")
        for gate in ("NativeInputAllowed(", "FvpShieldActive(",
                     "GetForegroundWindow()", "FvpTextObjectUnchanged(",
                     "FvpDrawnOrigin("):
            self.assertIn(gate, eligible)
        tick = self._function_body(runtime, "void ProcessFvpLookupTick(")
        self.assertLess(tick.index("ReadLatestFvpSubmit("),
                        tick.index("TryHookFvpWindow("))
        publish = self._function_body(runtime, "bool PublishFvpLookupHit(")
        self.assertIn("published_lines.Find(submit.generation)", publish)
        self.assertNotIn("rt.model.", publish)
        # Identity is structural and installs nothing when it fails.
        install = self._function_body(adapter, "  bool install() override {")
        self.assertIn("if (!probe()) return false;", install)
        self.assertIn("ParseHcbTrailer(", profile)

    def test_unity_mono_lookup_is_structural_and_callbacks_stay_bounded(
        self,
    ) -> None:
        """Unity Mono 查词：站点只来自托管元数据结构；主线程回调不做 IO / 日志 / 分配。"""
        core = self._strip_comments(
            (ROOT / "hook" / "adapters" / "unity_mono_lookup_core.h").read_text(
                encoding="utf-8"
            )
        )
        runtime = self._strip_comments(
            (ROOT / "hook" / "adapters" / "unity_mono_lookup.inc").read_text(
                encoding="utf-8"
            )
        )
        adapter = self._strip_comments(
            (ROOT / "hook" / "adapters" / "unity_mono_adapter.inc").read_text(
                encoding="utf-8"
            )
        )
        for forbidden in ("sha256", "bcrypt", "dmlc", "kemco",
                          "getmodulefilename", "deathmatch"):
            self.assertNotIn(forbidden, core.lower())
            self.assertNotIn(forbidden, runtime.lower())
        # Every engine binding is an internal call matched by full signature,
        # by-ref-ness and the internal-call flag; the glyph container must be
        # proven List<List<GameObject>>.
        resolve = self._function_body(core, "inline SiteResolution ResolveSites(")
        for proof in ("ResolveIcallTable(", "ListLayout(", "game_object",
                      "ResolveUnityObjectMarshal(", "FixedUpdate",
                      "gchandle_new("):
            self.assertIn(proof, resolve)
        marshal = self._function_body(
            core, "inline bool ResolveUnityObjectMarshal(")
        for proof in ("m_CachedPtr", "m_InstanceID", "gchandle_get_target"):
            self.assertIn(proof, marshal)
        match = self._function_body(core, "inline IcallMatch MatchIcallDeclarations(")
        for proof in ("kMethodImplInternalCall", "ParamsByrefMatch(",
                      "MonoSignatureMatches("):
            self.assertIn(proof, match)
        # Every engine binding table resolves through the two-form resolver:
        # the classic extern and the Unity 6 `<method>_Injected` one, exactly
        # one of them; the canvas / Fungus / message tables never take the
        # classic-only shortcut.
        binding = self._function_body(
            core, "inline IcallBinding ResolveIcallBinding(")
        for proof in ("ClassicShape(spec)", "InjectedShape(", "total > 1u",
                      "IcallFailure::kAmbiguous", "IcallFailure::kSelfField",
                      "IcallFailure::kGcHandleApi", "lookup_internal_call("):
            self.assertIn(proof, binding)
        table = self._function_body(core, "inline bool ResolveIcallTable(")
        self.assertIn("ResolveIcallBinding(", table)
        for resolver in ("inline SiteResolution ResolveSites(",
                         "inline FungusSiteResolution ResolveUguiTextLayout(",
                         "inline TmpSiteResolution ResolveTmpSites("):
            body = self._function_body(core, resolver)
            self.assertIn("ResolveIcallTable(", body, resolver)
            self.assertNotIn("ResolveIcall(", body, resolver)
        # The sampler calls bindings only through the form-aware helpers: no
        # raw cast of a binding entry to an instance function type.
        for name in ("void SampleUmGlyph(", "uint32_t SampleUmInstance(",
                     "uint32_t SampleUmUguiText(uintptr_t story, UmInstanceSnapshot* out) {",
                     "uint32_t SampleUmTmp("):
            body = self._function_body(runtime, name)
            self.assertNotIn(".Get<", body, name)
            self.assertNotIn("IcallInstance", body, name)
        # The lookup rides on the text path's framework verdict and attach
        # scope; the detour is hooked only after detach.
        install = adapter.split("void TryInstallManagedTextHooks()", 1)[1]
        scope = install.split("MonoAttachedThreadScope managed_thread", 1)[1]
        scope = scope.split("text_done_ = true;", 1)[0]
        self.assertIn("ResolveUnityMonoLookup(api, runtime, domain)", scope)
        self.assertIn("kMessageRendererMes", scope)
        self.assertNotIn("InstallUnityMonoLookupHooks(", scope)
        self.assertIn("InstallUnityMonoLookupHooks(lookup_code)", install)
        # Main-thread callbacks: bounded copies and engine reads only.
        for name in ("void FUSHI_MONO_MANAGED_CALL UmFixedUpdateDetour(",
                     "void FUSHI_MONO_MANAGED_CALL UmFungusLateUpdateDetour(",
                     "void UmSampleFrame(",
                     "uint32_t SampleUmInstance(",
                     "uint32_t SampleUmFungus(",
                     "void SampleUmGlyph(",
                     "LRESULT CALLBACK UmLookupWindowProc(",
                     "bool ReadUmTmpRuby(",
                     "bool UmPressEligibleGuarded(",
                     "bool UmPointEligible("):
            body = self._function_body(runtime, name)
            for forbidden in ("UmLookupLog(", "CreateFile", "WriteFile",
                              "malloc(", "std::wstring", "PublishHit(",
                              "runtime_invoke", "thread_attach", "Sleep("):
                self.assertNotIn(forbidden, body, name)
        role = self._function_body(adapter, "uint64_t UnityMonoMessageRole(")
        for forbidden in ("UmLookupLog(", "CreateFile", "runtime_invoke",
                          "thread_attach", "Sleep("):
            self.assertNotIn(forbidden, role)
        self.assertIn("g_unity_mono_main_thread", role)
        # The claim never skips the host's native-input admission.
        eligible = self._function_body(runtime, "bool UmPointEligible(")
        self.assertIn("NativeInputAllowed(", eligible)
        self.assertIn("UmShieldActive(", eligible)
        self.assertIn("GetForegroundWindow()", eligible)
        # Hover shares the click admission and cannot submit a lookup.
        press = self._function_body(runtime, "bool UmPressEligibleGuarded(")
        hover = self._function_body(runtime, "bool ShowUmHover(")
        for body in (press, hover):
            self.assertIn("UmPointEligible(", body)
        self.assertIn("RequestLookupHoverHighlight(", hover)
        self.assertNotIn("PublishUmLookupHit(", hover)
        self.assertNotIn("pending_submit", hover)
        tick = self._function_body(runtime, "void ProcessUnityMonoLookupTick(")
        self.assertIn("ShowUmHover(", tick)
        self.assertIn("ClearLookupHoverHighlight(", tick)
        # Both candidate selection and final source mapping use the same
        # bounded matcher. Only TMP samples can supply reading ranges.
        sample = self._function_body(runtime, "uint32_t SampleUmTmp(")
        self.assertIn("ReadUmTmpRuby(", sample)
        model = self._function_body(runtime, "bool BuildUmModel(")
        self.assertEqual(model.count("MatchUmLine("), 2)
        match = self._function_body(runtime, "bool MatchUmLine(")
        self.assertIn("kUmFrameworkTmp", match)
        self.assertIn("MatchTmpMarkup(", match)
        # The subclass is bound only to the engine's own window class.
        window = self._function_body(runtime, "HWND FindUmGameWindow(")
        self.assertIn("kUmGameWindowClass", window)
        self.assertIn('L"UnityWndClass"', runtime)
        # Fungus branch: framework types by namespace + full signature, unique
        # across images; never a title / sample name.
        for forbidden in ("sentimental", "qureate", "deathloop", "timeleap",
                          "advmanager", "audiomanager"):
            self.assertNotIn(forbidden, core.lower())
            self.assertNotIn(forbidden, runtime.lower())
        fungus = self._function_body(
            core, "inline FungusSiteResolution ResolveFungusSites(")
        for proof in ("FindClassInImages(", "MonoTextHookId::kFungusSayDialogDoSay",
                      "LateUpdate", "ResolveUguiTextLayout("):
            self.assertIn(proof, fungus)
        # The UGUI Text layout reading shared by frameworks 2 and 4.
        layout = self._function_body(
            core, "inline FungusSiteResolution ResolveUguiTextLayout(")
        for proof in ("ListLayout(", "ResolveIcallTable(", "class_value_size(",
                      "m_LastString"):
            self.assertIn(proof, layout)
        # Framework 4: UI.Text by the text path's own spec, the managed
        # SendWillRenderCanvases, the shared layout; nothing title-specific.
        ui_text = self._function_body(
            core, "inline UiTextSiteResolution ResolveUiTextSites(")
        for proof in ("MonoTextHookId::kUiTextSetText", "FindClassInImages(",
                      "ResolveWillRenderCanvases(", "ResolveUguiTextLayout("):
            self.assertIn(proof, ui_text)
        will_render = self._function_body(
            core, "inline void* ResolveWillRenderCanvases(")
        self.assertIn("kMethodImplInternalCall", will_render)
        # Candidates are admitted by class, and the selected lane is never
        # evicted (a full table of UI texts pushed the dialogue out).
        remember = self._function_body(
            runtime, "void RememberUmTmpCandidateOnMain(")
        for proof in ("ClassDerivesFrom(", "rt.fungus.text_class",
                      "rt.tmp.ugui_class", "UmLanesSelected(",
                      "SelectedTextThreadId("):
            self.assertIn(proof, remember)
        for forbidden in ("UmLookupLog(", "CreateFile", "Sleep("):
            self.assertNotIn(forbidden, remember)
        self.assertIn("ResolveUnityMonoFungusLookup(api, runtime)", scope)

    def test_unity_il2cpp_lookup_is_structural_and_shares_the_mono_core(
        self,
    ) -> None:
        """Unity IL2CPP 查词：结构识别 + 共用 Mono 解析器 / 运行时；失败即拒、不认标题。"""
        api = self._strip_comments(
            (ROOT / "hook" / "adapters" / "unity_il2cpp_api.h").read_text(
                encoding="utf-8"
            )
        )
        lookup = self._strip_comments(
            (ROOT / "hook" / "adapters" / "unity_il2cpp_lookup.inc").read_text(
                encoding="utf-8"
            )
        )
        runtime = self._strip_comments(
            (ROOT / "hook" / "adapters" / "unity_mono_lookup.inc").read_text(
                encoding="utf-8"
            )
        )
        adapter = self._strip_comments(
            (ROOT / "hook" / "adapters" / "unity_adapter.inc").read_text(
                encoding="utf-8"
            )
        )
        registry = (ROOT / "hook" / "adapter_registry.inc").read_text(
            encoding="utf-8"
        )
        # Identity is structural: no title, digest or vendor special case.
        for forbidden in ("sha256", "bcrypt", "road59", "paranormasight",
                          "getmodulefilename(game", "sleep("):
            self.assertNotIn(forbidden, api.lower())
            self.assertNotIn(forbidden, lookup.lower())
        layout = self._function_body(
            api, "inline LayoutReport MatchUnityIl2CppLayout(")
        for proof in ("GameAssembly.dll", "_Data", "il2cpp_data", "true"):
            self.assertIn(proof, layout)
        # The AOT entry is MethodInfo.methodPointer, accepted only inside
        # GameAssembly's image; internal calls by il2cpp_resolve_icall with an
        # unambiguous "Ns.Class::Method" name.
        entry = self._function_body(api, "inline void* ManagedEntry(")
        self.assertIn("CodeRangeContains(entry)", entry)
        contains = self._function_body(api, "inline bool CodeRangeContains(")
        for proof in ("g_code_begin", "g_code_end"):
            self.assertIn(proof, contains)
        short = self._function_body(api, "inline bool IcallShortName(")
        self.assertIn("kMethodImplInternalCall", short)
        self.assertIn("::", short)
        facade = self._function_body(api, "inline FacadeResult InstallFacade(")
        for proof in ("report.Complete()", "kArrayHeaderBytes",
                      "array_object_header_size"):
            self.assertIn(proof, facade)
        # One resolution path for both backends; no duplicated resolvers.
        for resolver in ("ResolveTmpSites(", "ResolveUiTextSites(",
                         "ResolveSites(", "ResolveFungusSites("):
            self.assertNotIn(resolver, lookup)
            self.assertNotIn(resolver, api)
        canvas_src = "void* ResolveUmCanvasLookup(" + runtime.rsplit(
            "void* ResolveUmCanvasLookup(", 1)[1]
        canvas = self._function_body(canvas_src, "void* ResolveUmCanvasLookup(")
        for proof in ("ResolveTmpSites(", "ResolveUiTextSites("):
            self.assertIn(proof, canvas)
        mono = self._function_body(runtime, "void* ResolveUnityMonoTmpLookup(")
        self.assertIn("ResolveUmCanvasLookup(", mono)
        # Lookup starts only after the text scan, resolves inside the IL2CPP
        # attach scope and hooks only after detach.
        install = self._function_body(lookup, "void TryInstallUnityIl2CppLookup(")
        self.assertIn("scan.scanned", install)
        self.assertIn("HasCurrentProcessTopLevelWindow()", install)
        scope = install.split("Il2CppManagedThreadScope managed_thread", 1)[1]
        scope = scope.split("InstallUnityMonoLookupHooks(code);", 1)[0]
        self.assertIn("ResolveUmCanvasLookup(", scope)
        self.assertNotIn("InstallUnityMonoLookupHooks(", scope)
        self.assertIn("rt.runtime = kUmRuntimeIl2Cpp;", install)
        self.assertNotIn("PublishHit(", lookup)
        self.assertNotIn("OfferReady", lookup)
        # The sampling detour carries IL2CPP's trailing MethodInfo and only
        # reaches the shared bounded sampler.
        detour = self._function_body(
            runtime, "void UmIl2CppWillRenderDetour(const void* method)")
        self.assertIn("UmSampleCanvasCandidates()", detour)
        sampler = self._function_body(runtime, "void UmSampleCanvasCandidates() {")
        for forbidden in ("UmLookupLog(", "CreateFile", "WriteFile", "malloc(",
                          "std::wstring", "PublishHit(", "thread_attach",
                          "Sleep("):
            self.assertNotIn(forbidden, detour)
            self.assertNotIn(forbidden, sampler)
        # Canvas text detours publish through the lane spec and hand the
        # candidate to the shared runtime; SetText(string) nests correctly.
        record = self._function_body(adapter, "void RecordUnityCanvasText(")
        self.assertIn("RememberUmTmpCandidateGuarded(", record)
        self.assertIn("lane.bit", record)
        single = self._function_body(adapter, "void Detour_UnityTmpSetTextSingle(")
        for proof in ("EnterTmpSingle(", "LeaveTmpSingle(",
                      "uil2cpp::kLaneTmpSetTextSingle"):
            self.assertIn(proof, single)
        self.assertIn("ShouldHookTmpSetTextSingle(", adapter)
        # Naninovel's printer keeps its scene-stable lane (BUG-1646) and joins
        # the canvas lookup; its object's class picks TMP or UI.Text.
        naninovel = self._function_body(
            adapter, "void Detour_NaninovelRevealableSetText(")
        self.assertIn("uil2cpp::kLaneNaninovelSetText", naninovel)
        self.assertIn("lane.stable", record)
        remember = self._function_body(
            runtime, "void RememberUmTmpCandidateOnMain(")
        self.assertIn("kUmLaneClassDecided", remember)
        self.assertIn("scan.naninovel_set_text", install)
        # The registry ticks / admits / shuts down only its own runtime owner.
        il2cpp = registry.split("class UnityIl2CppAdapter", 1)[1]
        il2cpp = il2cpp.split("\nclass ", 1)[0]
        for proof in ("TryInstallUnityIl2CppLookup()",
                      "ProcessUnityMonoLookupTick(kUmRuntimeIl2Cpp)",
                      "ShutdownUnityMonoLookup(kUmRuntimeIl2Cpp)",
                      "UnityIl2CppLookupSensorInstalled()",
                      "UnityIl2CppLookupRejected()",
                      "UnityIl2CppLookupUnsupported()"):
            self.assertIn(proof, il2cpp)


    def test_unity_mono_dialogue_surface_is_structural_and_wired(self) -> None:
        """Unity Mono 对白面：判据只来自结构（显示 / 推进输入 / 替换），不认标题；

        setter 喂文本、画布更新后喂「是否上屏」、每帧评估一次并在 SEH 保护区外发布；
        窗口过程只数输入；所有主线程回调不做 IO / 日志；标记经同一个文本道写入口带出。"""
        core = self._strip_comments(
            (ROOT / "hook" / "adapters" / "unity_mono_dialogue_core.h").read_text(
                encoding="utf-8"
            )
        )
        runtime = self._strip_comments(
            (ROOT / "hook" / "adapters" / "unity_mono_lookup.inc").read_text(
                encoding="utf-8"
            )
        )
        adapter = self._strip_comments(
            (ROOT / "hook" / "adapters" / "unity_mono_adapter.inc").read_text(
                encoding="utf-8"
            )
        )
        unity = self._strip_comments(
            (ROOT / "hook" / "adapters" / "unity_adapter.inc").read_text(
                encoding="utf-8"
            )
        )
        for forbidden in ("sha256", "getmodulefilename", "kindaichi",
                          "teikan", "altair", "exe_name", "window_title"):
            self.assertNotIn(forbidden, core.lower(), forbidden)
        # The commit verdict needs all three structural facts.
        note = self._function_body(core, "inline TextOutcome NoteSurfaceText(")
        for proof in ("pending_shown", "counted_hash", "pending_inputs",
                      "ClassifyTextStep("):
            self.assertIn(proof, note)
        # Setter feeds the text, the canvas update feeds visibility, the frame
        # evaluates and publishes (outside the SEH-guarded remember).
        remember = self._function_body(
            runtime, "void RememberUmTmpCandidateOnMain(")
        self.assertIn("NoteSurfaceText(", remember)
        self.assertIn("advance_inputs", remember)
        self.assertNotIn("UpdateUmDialogueSurface(", remember)
        self.assertNotIn("WriteUnityTextEvent(", remember)
        # The frame sampler is shared by the Mono and IL2CPP render detours.
        frame = self._function_body(runtime, "void UmSampleCanvasCandidates() {")
        self.assertLess(frame.index("NoteSurfaceShown("),
                        frame.index("UpdateUmDialogueSurface("))
        self.assertIn("PublishUnityMonoDialogueSurfaceChange(", frame)
        self.assertIn("kUmSampleOk", frame)
        proc = self._function_body(runtime, "LRESULT CALLBACK UmLookupWindowProc(")
        self.assertIn("IsAdvanceInputMessage(", proc)
        # The input is counted only after a claimed press returned.
        self.assertLess(proc.index("if (decision.swallow) return 0;"),
                        proc.index("advance_inputs.fetch_add("))
        for name, source in (
            ("void RememberUmTmpCandidateOnMain(", runtime),
            ("void FUSHI_MONO_MANAGED_CALL UmTmpWillRenderDetour(", runtime),
            ("void UmSampleCanvasCandidates() {", runtime),
            ("void UpdateUmDialogueSurface(", runtime),
            ("void PublishUnityMonoDialogueLane(", adapter),
        ):
            body = self._function_body(source, name)
            for forbidden in ("UmLookupLog(", "CreateFile", "WriteFile",
                              "malloc(", "std::wstring", "runtime_invoke",
                              "thread_attach", "Sleep("):
                self.assertNotIn(forbidden, body, name)
        # The mark travels on every Unity text event through the one writer.
        write = self._function_body(unity, "void WriteUnityTextEvent(")
        self.assertIn("g_unity_dialogue_surface_thread", write)
        self.assertIn("kTextEventFlagDialogueSurface", write)
        # The subclass is bound before the lookup-enabled gate (inputs are
        # counted with the lookup off), and the claim stays gated.
        tick = self._function_body(runtime, "void ProcessUnityMonoLookupTick(")
        self.assertLess(tick.index("InstallUmSubclass("),
                        tick.index("lookup_enabled"))
        eligible = self._function_body(runtime, "bool UmPointEligible(")
        self.assertIn("lookup_enabled", eligible)
        # The dialogue surface is never evicted before the host selects it.
        self.assertIn("rt.dialogue_surface", remember)


    def test_unity_mono_voice_is_bundle_proven_and_callbacks_stay_bounded(
        self,
    ) -> None:
        """Unity Mono 逐句语音：主线程 detour 只做门 + 引擎取名 + 有界入队；

        voice bundle 判定、去重、共享环事件与日志只在 HookWorker；Fungus 打字音排除
        先于播放入口生效；判据不含任何标题 / 样本名。"""
        audio = self._strip_comments(
            (ROOT / "hook" / "adapters" / "unity_mono_audio.h").read_text(
                encoding="utf-8"
            )
        )
        adapter = self._strip_comments(
            (ROOT / "hook" / "adapters" / "unity_mono_adapter.inc").read_text(
                encoding="utf-8"
            )
        )
        for forbidden in ("sentimental", "qureate", "deathloop", "sce_",
                          "voice_0", "audiomanager", "sha256"):
            self.assertNotIn(forbidden, audio.lower())
        record = self._function_body(adapter, "void RecordUnityMonoAudio(")
        for forbidden in ("UmLookupLog(", "CreateFile", "WriteFile",
                          "PublishUnityVoiceEvent(", "thread_attach",
                          "runtime_invoke", "EnterCriticalSection", "Sleep(",
                          "HookFn("):
            self.assertNotIn(forbidden, record, forbidden)
        self.assertIn("IsVoiceCandidate(", record)
        self.assertIn("GetCurrentThreadId() != g_unity_mono_main_thread", record)
        worker = self._function_body(adapter, "void ProcessUnityMonoAudioEvents(")
        for proof in ("ShouldPublishAudioEvent(", "IsDuplicatePlayback(",
                      "PublishUnityVoiceEvent(", "CopyLastUnityVoiceBundle(",
                      "kDiagUnityAudioPlaybackHookReady"):
            self.assertIn(proof, worker)
        install = self._function_body(adapter, "void InstallUnityMonoAudioHooks(")
        self.assertLess(install.index("kUmWriterAudioDetours"),
                        install.index("kUmAudioDetours"))
        # The voice-bundle memory must be armed with the identity (suspended
        # start), before Unity loads its first bundle.
        identity = self._function_body(adapter, "bool install() override")
        self.assertIn("TryHookSiglusOvk()", identity)

    def test_reallive_nwk_capture_is_identity_gated_and_worker_owned(self) -> None:
        """RealLive NWK：身份只取结构判据；游戏线程回调只做固定检查 + 有界入队。"""
        adapter = self._strip_comments(
            (ROOT / "hook" / "adapters" / "reallive_adapter.inc").read_text(
                encoding="utf-8"
            )
        )
        siglus = self._strip_comments(
            (ROOT / "hook" / "adapters" / "siglus_adapter.inc").read_text(
                encoding="utf-8"
            )
        )
        # 身份：结构判据 + Siglus 否决，不认 exe 摘要。
        identity = self._function_body(adapter, "bool IsRealliveEngine(")
        self.assertIn("MatchesRealliveProfile(", identity)
        self.assertIn("IsSiglusEngine()", identity)
        self.assertIn("DirectoryLooksLikeSiglusOnDisk(", identity)
        # 身份判据不得用 exe 摘要 / 标题；查词站点解析同理。适配器把宿主 exe 摘要写进
        # lookupAdmission 报告只是诊断输出（与 Artemis 同），不是判据。
        lookup_core = self._strip_comments(
            (ROOT / "hook" / "adapters" / "reallive_lookup_core.h").read_text(
                encoding="utf-8"
            )
        )
        for forbidden in ("Sha256", "SHA256", "BCrypt", "Kinetic", "planetarian",
                          "tomoyo", "GetModuleFileName"):
            self.assertNotIn(forbidden, identity.replace("GetModuleFileNameW", ""))
            self.assertNotIn(forbidden.lower(), lookup_core.lower())
        # 测量失败不得直接写永久否定缓存。
        unmeasured = identity.index("if (!inputs.image_measured && !inputs.reallive_directory)")
        self.assertLess(
            unmeasured,
            identity.rindex("InterlockedExchange(&g_reallive_identity_state"),
        )
        # 入队必须先过身份武装位。
        observe = self._function_body(adapter, "void ObserveRealliveNwkRead(")
        self.assertLess(
            observe.index("g_reallive_capture_armed"),
            observe.index("QueueRealliveNwkVoice("),
        )
        for name in ("void ObserveRealliveNwkRead(", "void RememberRealliveNwk(",
                     "void ForgetRealliveNwk(", "void QueueRealliveNwkVoice("):
            callback = self._function_body(adapter, name)
            for forbidden in ("CreateFile", "malloc(", "WriteVoiceOggAt",
                              "DecodeNwaToWav", "ParseNwaHeader",
                              "EnterCriticalSection", "Sleep("):
                self.assertNotIn(forbidden, callback, f"{name} 不得含 {forbidden}")
        install = self._function_body(adapter, "bool install() override")
        self.assertLess(install.index("probe()"),
                        install.index("g_reallive_capture_armed"))
        # 共享 broker 只转发，不解析 NWK。
        self.assertIn("ObserveRealliveNwkRead(file, buffer, done, overlapped);",
                      self._function_body(siglus, "BOOL WINAPI Detour_ReadFile("))
        self.assertIn("ForgetRealliveNwk(handle);",
                      self._function_body(siglus, "BOOL WINAPI Detour_CloseHandle("))
        self.assertNotIn("reallive::", siglus)

    def test_qlie_float_callback_is_bounded_and_does_not_copy_pack_streams(
        self,
    ) -> None:
        qlie = (ROOT / "hook" / "adapters" / "qlie_adapter.inc").read_text(
            encoding="utf-8"
        )
        kirikiri = (
            ROOT / "hook" / "adapters" / "kirikiri_adapter.inc"
        ).read_text(encoding="utf-8")
        callback = kirikiri.split(
            "long __cdecl Detour_wu_ov_read_float", 1
        )[1]
        callback = callback.split("// -- detour: wu_ov_clear", 1)[0]
        self.assertIn("thread_local int16_t converted", callback)
        self.assertIn("first_frame < returned_frames", callback)
        self.assertIn("first_frame += frame_count", callback)
        self.assertIn("RingAppendVoice", callback)
        self.assertIn("RecordVoiceClipFmt", callback)
        for forbidden in (
            "CreateFile",
            "ReadFile",
            "WriteFile",
            "malloc",
            "Sleep",
            "WaitForSingleObject",
        ):
            self.assertNotIn(forbidden, callback)
        datasource_dump = kirikiri.split(
            "void DumpVorbisDatasourceGuarded", 1
        )[1]
        datasource_dump = datasource_dump.split(
            "int __cdecl Detour_wu_ov_open_callbacks", 1
        )[0]
        self.assertIn("g_qlie_profile_active", datasource_dump)
        self.assertIn("MatchesQlieProfile", qlie)
        self.assertIn('return "qlie_filepack";', qlie)

    def test_steam_games_launch_through_client_before_exact_path_injection(
        self,
    ) -> None:
        injector = (ROOT / "injector" / "injector_main.cpp").read_text(
            encoding="utf-8"
        )
        run_launch = injector.split("int RunLaunch(", 1)[1]
        run_launch = run_launch.split("}  // namespace", 1)[0]
        self.assertIn("RunSteamLaunch(exe, steam_app_id", run_launch)
        self.assertLess(
            run_launch.index("RunSteamLaunch(exe, steam_app_id"),
            run_launch.index("CreateProcessW("),
        )
        self.assertIn("const HINSTANCE launched = ShellExecuteW(", injector)
        self.assertIn("nullptr, L\"open\", uri.c_str()", injector)
        self.assertIn("WaitForSteamGameProcess", injector)
        self.assertIn(
            "_wcsicmp(image.c_str(), expected_exe.c_str()) == 0", injector
        )
        before_explicit_direct_launch = run_launch.split(
            "if (force_direct_launch && !steam_app_id.empty())", 1
        )[0]
        self.assertNotIn(
            'SetEnvironmentVariableW(L"SteamAppId"',
            before_explicit_direct_launch,
        )
        self.assertEqual(
            1,
            run_launch.count('SetEnvironmentVariableW(L"SteamAppId"'),
            "Only the explicit force-direct launch may set SteamAppId.",
        )

    def test_sgre_resource_logic_is_profile_scoped(self) -> None:
        shared_paths = (
            ROOT / "hook" / "dll_main.cpp",
            ROOT / "hook" / "adapters" / "windows_audio_adapter.inc",
            ROOT / "hook" / "xwma_resource.h",
        )
        for path in shared_paths:
            source = path.read_text(encoding="utf-8").lower()
            self.assertNotIn("sgre", source, path.name)
            self.assertNotIn("voice_body.bin", source, path.name)

        adapter = (
            ROOT / "hook" / "adapters" / "sgre_adapter.inc"
        ).read_text(encoding="utf-8")
        profile = (
            ROOT / "hook" / "adapters" / "sgre_profile.h"
        ).read_text(encoding="utf-8")
        generic = (
            ROOT / "hook" / "adapters" / "windows_audio_adapter.inc"
        ).read_text(encoding="utf-8")
        # Family membership (voice_body.bin next to the executable) is the
        # probe; the executable hash only selects measured anchors.
        self.assertIn("MatchesSgreFamily", adapter)
        self.assertNotIn("MatchesSgreProfile", adapter)
        self.assertIn("RegisterXAudioCompressedResourceHandler", adapter)
        self.assertIn("FindSgreVoiceArchiveResourceParts", adapter)
        self.assertIn("FindSgreKnownBuild", profile)
        self.assertIn("ResolveSgreRuntimeAnchors", profile)
        anchors = (ROOT / "hook" / "adapters" / "sgre_anchors.h").read_text(
            encoding="utf-8"
        )
        self.assertIn("kSgreExecutableSha256", anchors)
        self.assertIn("HasXAudioCompressedResourceHandler", generic)
        self.assertFalse((ROOT / "hook" / "xaudio_pcm_capture_xapo.h").exists())
        self.assertNotIn("700", generic)

    def test_hook_worker_rejects_unknown_ipc_before_adapter_poll(self) -> None:
        source = (ROOT / "hook" / "dll_main.cpp").read_text(encoding="utf-8")
        rejection = source.index(
            "g_header == nullptr || g_header->magic != kSharedMagic"
        )
        polling = source.index("while (!g_stop)")
        self.assertLess(rejection, polling)
        self.assertIn("return 1;", source[rejection:polling])


    def test_sgre_archive_stays_out_of_shared_middleware(self) -> None:
        adapter = (
            ROOT / "hook" / "adapters" / "windows_audio_adapter.inc"
        ).read_text(encoding="utf-8")
        profile = (ROOT / "hook" / "adapters" / "sgre_profile.h").read_text(
            encoding="utf-8"
        )
        sgre = (ROOT / "hook" / "adapters" / "sgre_adapter.inc").read_text(
            encoding="utf-8"
        )
        # The generic XAudio middleware must hold no engine-specific knowledge:
        # it only offers submissions through the registration seam.
        for forbidden in ("Sgre", "sgre", "voice_body"):
            self.assertNotIn(forbidden, adapter, forbidden)
        self.assertIn("RegisterXAudioCompressedResourceHandler", sgre)
        # Family identity is the wind3d11 voice archive next to the executable
        # -- the very data contract the audio proof checks membership against.
        # Build-specific addresses come from the measured hash table or a
        # unique signature hit, never from an executable *file name*: that is
        # a distribution property, not an engine identity, and CLAUDE.md
        # forbids enabling shared middleware on that kind of match.
        self.assertIn("voice_body.bin", profile)
        self.assertNotIn("sgre_steam.exe", profile)
        self.assertNotIn("sgre_steam.exe", adapter)
        anchors = (ROOT / "hook" / "adapters" / "sgre_anchors.h").read_text(
            encoding="utf-8"
        )
        self.assertIn("kSgreExecutableSha256", anchors)
        self.assertIn("kSgreKnownBuilds", anchors)
        self.assertNotIn("sgre_steam.exe", anchors)
        self.assertNotIn("executable_names", anchors)

    def test_unclaimed_xwma_submissions_are_published_not_dropped(self) -> None:
        adapter = (
            ROOT / "hook" / "adapters" / "windows_audio_adapter.inc"
        ).read_text(encoding="utf-8")
        branch = adapter.split("XAudioSourceEncoding::kWmaudio2) {", 1)[1]
        branch = branch.split("const bool is_adpcm", 1)[0]
        # xWMA is the only voice outlet for these engines and this process has
        # no WMA decoder, so a submission no engine profile claims must still
        # be published as a compressed resource rebuilt from its own runtime
        # fmt + dpds. Dropping it removes that engine's voice from the card
        # pipeline entirely.
        # An engine profile that claims the seam owns the verdict entirely;
        # the generic rebuild only applies when nothing claims it, so an
        # archive miss still means "not voice" for that engine.
        self.assertIn("if (g_xaudio_compressed_resource_dispatch.available())",
                      branch)
        self.assertIn("BuildXwmaResource(", branch)
        self.assertIn("kXAudioDiagRuntimeXwmaPublished", branch)
        # Without an archive to compare against, the duration prefilter is the
        # only thing separating a whole line from a chunk of streaming BGM.
        self.assertIn("IsLikelyVoiceWmaSubmission", branch)
        # Byte-exact and runtime-rebuilt resources must not share one
        # diagnostic bit: only the archive path may claim payload hash
        # identity with a source entry.
        self.assertNotIn("kXAudioDiagGameResourcePublished", branch)

    def test_hook_worker_contract_gate_covers_the_poll_pump(self) -> None:
        main = (ROOT / "hook" / "dll_main.cpp").read_text(encoding="utf-8")
        worker = main.split("DWORD WINAPI HookWorker", 1)[1]
        # Whitespace-normalised so the assertion pins the control flow, not the
        # formatter. A bare "there is a return somewhere between gate and pump"
        # check is vacuous: SignalReady's own early return already satisfies it.
        compact = " ".join(worker.split())
        gate = compact.index("g_header->version != kSharedVersion")
        self.assertLess(gate, compact.index("registry.Poll();"))
        # Take the gate's own block by brace matching. A bare "there is a
        # return somewhere between gate and pump" check is vacuous: SignalReady's
        # own early return already satisfies it. What must hold is that the
        # mismatch branch itself cannot fall through to the pump.
        open_at = compact.index("{", gate)
        depth = 0
        close_at = -1
        for i in range(open_at, len(compact)):
            if compact[i] == "{":
                depth += 1
            elif compact[i] == "}":
                depth -= 1
                if depth == 0:
                    close_at = i
                    break
        self.assertGreater(close_at, open_at, "contract gate has no block")
        self.assertIn("return 1;", compact[open_at:close_at])
        registry = (ROOT / "hook" / "adapter_registry.inc").read_text(
            encoding="utf-8"
        )
        poll = registry.split("void Poll() {", 1)[1]
        self.assertIn("loopback_.PollPolicy();", poll)

    def test_sgre_mages_normalization_uses_one_family_predicate_before_injection(
        self,
    ) -> None:
        """MAGES 控制符归一化不能只等 hook DLL 的 adapter 报告（每秒最多一次、DLL
        未注入时永不到）：注入器在注入前用与 SGRE adapter probe() **同一个**函数判
        wind3d11 语音归档。两边各写一份路径拼接，迟早漂成两个判据。"""
        injector = (ROOT / "injector" / "injector_main.cpp").read_text(
            encoding="utf-8"
        )
        apply = self._function_body(
            injector,
            "void ApplyLunaProfiles(const std::wstring& executable, DWORD pid,\n"
            "                       const std::wstring& user_profile,\n"
            "                       LunaOptions* options)",
        )
        self.assertIn(
            "SgreVoiceArchiveExistsBesideExecutable(executable)", apply
        )
        self.assertLess(
            apply.index("SgreVoiceArchiveExistsBesideExecutable(executable)"),
            apply.index("BuildTargetIdentity(executable, pid)"),
        )
        self.assertIn("options->normalize_mages_controls = true;", apply)
        # 注入后才可判的锚点路径仍经 adapter 报告兜底。
        active = self._function_body(
            injector, "bool LunaMagesNormalizationActive()"
        )
        self.assertIn("AdapterReportsClaimEngine(", active)

        profile = (ROOT / "hook" / "adapters" / "sgre_profile.h").read_text(
            encoding="utf-8"
        )
        family = self._function_body(profile, "inline bool MatchesSgreFamily()")
        self.assertIn("SgreVoiceArchiveExistsBesideExecutable(", family)
        self.assertNotIn('L"wind3d11data', profile.replace(" ", ""))

    @staticmethod
    def _function_body(source: str, signature: str) -> str:
        """取 C++ 自由函数体（从签名后的第一个 `{` 起做大括号配对）。"""
        at = source.index(signature)
        open_at = source.index("{", at)
        depth = 0
        for i in range(open_at, len(source)):
            if source[i] == "{":
                depth += 1
            elif source[i] == "}":
                depth -= 1
                if depth == 0:
                    return source[open_at : i + 1]
        raise AssertionError(f"unbalanced braces after {signature}")

    @staticmethod
    def _call_arguments(source: str, callee: str) -> list[str]:
        """取 `callee(` 每个调用点的实参表，空白已归一。

        逐字面量锚点（`assertNotIn("Foo(module,")`）对 clang-format 敏感：把实参折成
        两行，守卫就完全看不见回改。这里按括号配对取整个实参表再压空白，换行/缩进
        怎么变都命中同一串。
        """
        out: list[str] = []
        at = 0
        while True:
            at = source.find(callee + "(", at)
            if at < 0:
                return out
            open_at = at + len(callee)
            depth = 0
            for i in range(open_at, len(source)):
                if source[i] == "(":
                    depth += 1
                elif source[i] == ")":
                    depth -= 1
                    if depth == 0:
                        out.append(" ".join(source[open_at + 1 : i].split()))
                        at = i + 1
                        break
            else:
                raise AssertionError(f"unbalanced parens after {callee}")

    def test_hunex_hfa_reuses_shared_file_broker_and_parses_only_on_worker(
        self,
    ) -> None:
        broker = (
            ROOT / "hook" / "adapters" / "siglus_adapter.inc"
        ).read_text(encoding="utf-8")
        adapter = (
            ROOT / "hook" / "adapters" / "hunex_gge_adapter.inc"
        ).read_text(encoding="utf-8")
        # The x64 exact-layout/input trace above the resource section is an
        # observation-only renderer probe and legitimately owns its own exact
        # hooks.  This guard is about the HFA file broker: that lower section
        # must continue reusing Siglus' CreateFile/ReadFile detours.
        resource_adapter = adapter[adapter.index("struct HunexVoiceFileIdentity") :]
        registry = (ROOT / "hook" / "adapter_registry.inc").read_text(
            encoding="utf-8"
        )

        for callback in (
            "RememberHunexVoiceHfa(result, file_name)",
            "RememberHunexVoiceHfa(result, wide)",
            "ObserveHunexVoiceHfaRead(file, buffer, done, overlapped)",
            "ForgetHunexVoiceHfa(handle)",
        ):
            self.assertIn(callback, broker)
        close = self._function_body(broker, "BOOL WINAPI Detour_CloseHandle(")
        self.assertLess(
            close.index("ForgetHunexVoiceHfa(handle)"),
            close.index("g_orig_CloseHandle(handle)"),
        )
        for engine_detail in ("HUNEXGGEFA10", '"hw  "', "ParseHunex", "data04000"):
            self.assertNotIn(engine_detail, broker)
        for forbidden in (
            "Detour_CreateFileW",
            "Detour_CreateFileA",
            "Detour_ReadFile",
            "Detour_CloseHandle",
            "HookFn(",
        ):
            self.assertNotIn(forbidden, resource_adapter)

        observer = self._function_body(
            adapter, "void ObserveHunexVoiceHfaRead("
        )
        self.assertIn("QueueHunexVoice(archive_index, start, done, prefix,", observer)
        for forbidden in (
            "ParseHunexHfaIndex",
            "ParseHunexHwOgg",
            "g_hunex_voice_archive.ranges",
            "malloc",
            "WriteVoiceOggAt",
            "CreateFile",
            "ReadFile",
            "WaitForSingleObject",
            "Sleep(",
        ):
            self.assertNotIn(forbidden, observer)

        loader = self._function_body(adapter, "bool LoadHunexVoiceArchive(")
        worker = self._function_body(adapter, "void ProcessHunexVoiceTask(")
        self.assertIn("ParseHunexHfaIndex", loader)
        self.assertIn("ParseHunexHwOgg", worker)
        self.assertIn("WriteVoiceOggAt", worker)
        self.assertLess(
            worker.index("WriteVoiceOggAt"),
            worker.index("kXAudioDiagGameResourcePublished"),
        )
        self.assertIn("g_orig_CreateFileW", loader)
        self.assertIn("g_orig_ReadFile", adapter)
        self.assertIn("g_orig_CloseHandle", loader)

        stop = self._function_body(adapter, "void StopHunexGgeResourceAudio(")
        self.assertLess(
            stop.index("InterlockedExchange(&g_hunex_voice_archive_count, 0)"),
            stop.index("free(ranges)"),
        )
        self.assertLess(
            registry.index("hunex_gge_.install();"),
            registry.index(
                "g_header->hook_diagnostics |= kDiagStartupAudioHooksReady"
            ),
        )
        self.assertIn("hunex_gge_.ProcessPendingEvents();", registry)
        for seam in ("includes", "startup", "module", "shutdown", "fields"):
            generated = (
                ROOT / "hook" / "generated" / f"adapter_{seam}.inc"
            ).read_text(encoding="utf-8")
            self.assertIn("hunex_gge", generated)

    def test_leaf_voice_archive_ranges_are_owned_by_the_worker(self) -> None:
        """游戏线程绝不解引用 ranges，Stop 必须先撤发布再释放。

        ranges 是 HookWorker 上 malloc / free 的堆表，而
        ObserveLeafAquaplusVoicePakRead 跑在游戏线程的 ReadFile detour 里，且
        MH_DisableHook(MH_ALL_HOOKS) 排在 registry.Shutdown() 之后——shutdown 期间
        detour 仍然活着。只要游戏线程还在 ranges 上做二分，命中已归还的页就是玩家的
        游戏进程当场崩溃。修法不是加判空（那只收窄窗口），而是把索引解析整段推给
        worker，让所有权和访问落在同一条线程上。
        """
        source = (
            ROOT / "hook" / "adapters" / "leaf_aquaplus_adapter.inc"
        ).read_text(encoding="utf-8")

        observer = self._function_body(
            source, "void ObserveLeafAquaplusVoicePakRead("
        )
        self.assertNotIn(
            "g_leaf_voice_archives",
            observer,
            "游戏线程的 VOICE.PAK 观察者不得触碰 worker 拥有的档案表",
        )
        self.assertNotIn(
            ".ranges",
            observer,
            "游戏线程的 VOICE.PAK 观察者不得解引用 ranges",
        )
        self.assertIn(
            "QueueLeafVoice(archive_index, start, done,",
            observer,
            "观察者只能把 (槽位, 文件内偏移, 读长度) 这些定值抄进任务",
        )

        resolver = self._function_body(source, "bool FindLeafVoiceRangeIndex(")
        self.assertIn("archive.ranges == nullptr", resolver)

        worker = self._function_body(source, "void ProcessLeafVoiceTask(")
        self.assertIn("FindLeafVoiceRangeIndex(archive, task->offset,", worker)
        self.assertIn("task->read_bytes > range.size", worker)

        stop = self._function_body(source, "void StopLeafAquaplusResourceAudio(")
        unpublish = stop.index("InterlockedExchange(&g_leaf_voice_archive_count, 0)")
        self.assertIn("free(ranges);", stop)
        self.assertLess(
            unpublish,
            stop.index("free("),
            "必须先把 archive_count 撤成 0 再 free，顺序颠倒等于 free 一张仍在发布的表",
        )
        self.assertLess(
            stop.index("g_leaf_voice_archives[index] = {};"),
            stop.index("free(ranges);"),
            "必须先摘掉指针再 free",
        )

    def test_leaf_identity_does_not_latch_an_unmeasured_executable(self) -> None:
        """身份缓存只能记录**测量成功**的结论；exe 摘要不再参与认领。

        `g_leaf_aquaplus_profile_state` 是永久缓存（0/±1，命中即直接返回）。旧实现把
        「读不到 exe / 算不出摘要」写成 -1，一次瞬时失败就让本会话的 Leaf adapter 永久
        出局（BUG-2051）。准入改成结构证明后，摘要只做诊断与已测量构建的自检：摘要量
        不到只置诊断位，既不写永久缓存，也不挡结构证明。
        """
        source = self._strip_comments(
            (ROOT / "hook" / "adapters" / "leaf_aquaplus_adapter.inc").read_text(
                encoding="utf-8"
            )
        )
        body = self._function_body(
            source, "bool MeasureLeafAquaplusIdentityExclusive() {"
        )
        digest = self._function_body(source, "bool MeasureLeafExecutableDigest(")
        self.assertIn("kXAudioDiag2LeafExecutableUnmeasurable", digest)
        self.assertNotIn("g_leaf_aquaplus_profile_state", digest)
        self.assertNotIn("CommitLeafAquaplusIdentity", digest)
        self.assertNotIn("MatchesLeafAquaplusProfile(", source)
        # 摘要先于结构证明测，但结果只流向 Commit 的自检参数。
        self.assertLess(
            body.index("MeasureLeafExecutableDigest("),
            body.index("ProveLeafStructure("),
        )

        # 重试有界，且**量纲是时间不是调用次数**（BUG-2074）。
        self.assertIn("LeafIdentityRetryWindowExhausted()", body)
        gate = self._strip_comments(
            (ROOT / "hook" / "adapters" / "leaf_aquaplus_adapter.inc").read_text(
                encoding="utf-8"
            )
        )
        self.assertIn("kLeafIdentityRetryWindowMs", gate)
        self.assertIn("kLeafIdentityRetryIntervalMs", gate)
        self.assertNotIn(
            "g_leaf_identity_measure_attempts",
            gate,
            "调用次数预算量的是「被问了多少次」，要限的是「等了多久」——不得回退",
        )
        # 计次仍要挡 CPU：高频 Poll 不能把 SHA-256 + 映像展开摊进每一次调用。
        self.assertIn("LeafIdentityMeasurementThrottled()", body)
        # 永久缓存只有一个写入口。
        commit = self._function_body(source, "bool CommitLeafAquaplusIdentity(")
        self.assertIn("InterlockedExchange(&g_leaf_aquaplus_profile_state", commit)
        self.assertNotIn("InterlockedExchange(&g_leaf_aquaplus_profile_state", body)

    def test_leaf_structure_gate_retries_a_transient_pristine_image_failure(
        self,
    ) -> None:
        """原始映像映不上是瞬时条件，不得一次失败就永久钉死身份。

        LoadLeafPristineImage 走 CreateFileW + CreateFileMappingW + VirtualAlloc：
        杀软扫描期占住 exe、共享冲突、32 位地址空间碎片都能让它临时失败。窗口内必须
        保持未定：既不写磁盘判定缓存，也不经 Commit 写身份永久缓存。
        """
        source = self._strip_comments(
            (ROOT / "hook" / "adapters" / "leaf_aquaplus_adapter.inc").read_text(
                encoding="utf-8"
            )
        )
        body = self._function_body(
            source, "bool MeasureLeafAquaplusIdentityExclusive() {"
        )

        guard = body.index("if (!opened)")
        self.assertLess(
            guard,
            body.index("LeafIdentityRetryWindowExhausted()", guard),
            "映像映不上必须走有界重试窗口",
        )
        self.assertLess(
            guard,
            body.index("InterlockedExchange(&g_leaf_pristine_verdict"),
            "重试窗口未耗尽时必须在写磁盘判定缓存之前返回",
        )
        self.assertLess(
            guard,
            body.index("CommitLeafAquaplusIdentity("),
            "重试窗口未耗尽时也不得写 profile 的永久缓存",
        )

    def test_generic_shield_reservation_is_not_a_one_shot_static(self) -> None:
        """通用护盾对共享 USER32 导出的预留判断不得只求值一次。

        TryInstallGenericKeyAndRawInputShield() 的第一次调用就在 dll_main 里
        MH_Initialize() 成功的那一刻——注入窗口最深处，正是 exact 身份最可能还没量出来
        的时候。判断写成函数内 `static const bool` 就整个进程只求值那一次：那次返回
        false，通用护盾把 GetAsyncKeyState 抢走，之后 exact 侧再来装拿不到 trampoline
        （HookFn 已被占），身份重试成功也救不回来——BUG-2074 场景下「点击穿透」这一半
        根本没修好。

        并且「身份未定」必须按**预留**处置：抢占是不可逆的，不预留最多只是晚一拍装上
        通用护盾（本函数每个 Poll 拍都会重来）。代价不对称时站在可逆的那一边。
        """
        source = self._strip_comments(
            (ROOT / "hook" / "generic_input_shield.inc").read_text(encoding="utf-8")
        )
        body = self._function_body(
            source, "void TryInstallGenericKeyAndRawInputShield("
        )
        for line in body.splitlines():
            stripped = line.strip()
            if "reserve_" in stripped and "=" in stripped:
                self.assertFalse(
                    stripped.startswith("static "),
                    f"预留判断不得是函数内 static（只求值一次）：{stripped!r}",
                )
        self.assertIn("IsLeafAquaplusIdentityUndecided()", body)
        self.assertIn("IsSiglusLookupIdentityUndecided()", body)

        # 三态查询读的必须是身份状态本身，不能是把三态压成 bool 的那个函数。
        for adapter, state in (
            ("leaf_aquaplus_adapter.inc", "g_leaf_aquaplus_profile_state"),
            ("siglus_lookup.inc", "g_siglus_lookup_profile_state"),
        ):
            adapter_source = self._strip_comments(
                (ROOT / "hook" / "adapters" / adapter).read_text(encoding="utf-8")
            )
            name = (
                "bool IsLeafAquaplusIdentityUndecided("
                if "leaf" in adapter
                else "bool IsSiglusLookupIdentityUndecided("
            )
            undecided = self._function_body(adapter_source, name)
            self.assertIn(state, undecided)
            if "leaf" in adapter:
                self.assertIn("== 0", undecided)
            else:
                self.assertIn("IsSiglusLookupResolutionPending(state)", undecided)
                header = self._strip_comments(
                    (ROOT / "hook" / "adapters" / "siglus_lookup.h").read_text(
                        encoding="utf-8"
                    )
                )
                pending = self._function_body(
                    header, "inline bool IsSiglusLookupResolutionPending("
                )
                self.assertIn("state == 0 || state == 2", pending)

    def test_siglus_eightarg_requires_message_owner_before_sensor(self) -> None:
        source = self._siglus_source()
        install = self._function_body(source, "bool InstallSiglusLookupSensor(")
        self.assertIn("if (eightarg && !IsSiglusMessageTextInstalled()) return false;", install)
        self.assertIn("Detour_SiglusEightArgGlyphLayout", install)
        legacy = self._strip_comments(
            (ROOT / "hook" / "adapters" / "siglus_lookup_legacy.inc").read_text(
                encoding="utf-8")
        )
        owner = self._function_body(legacy, "bool IsSiglusLookupGlyphOwned(")
        self.assertIn("IsSiglusEightArgGlyphOwned(self)", owner)
        self.assertIn("if (!IsLegacySiglusLookup(*profile)) return false;", owner)
        self.assertNotIn("if (!IsLegacySiglusLookup(*profile)) return true;", owner)
        self.assertLess(owner.index("if (!IsLegacySiglusLookup(*profile))"),
                        owner.index("TryAcquireSRWLockShared"))

    def test_legacy_siglus_reserves_keyboard_table_before_generic_install(self) -> None:
        source = self._strip_comments(
            (ROOT / "hook" / "generic_input_shield.inc").read_text(encoding="utf-8")
        )
        body = self._function_body(source, "void TryInstallGenericKeyAndRawInputShield(")
        reserve = body[body.index("const bool reserve_get_keyboard_state ="):]
        reserve = reserve[:reserve.index(";")]
        self.assertIn("ShouldReserveSiglusKeyboardState()", reserve)
        policy = self._function_body(self._siglus_source(), "bool ShouldReserveSiglusKeyboardState(")
        self.assertIn("IsSiglusLookupIdentityUndecided()", policy)
        self.assertIn("profile != nullptr && IsLegacySiglusLookup(*profile)", policy)
        # Modern families must leave the generic key-table path available.
        self.assertNotIn("IsSiglusLookupProfileMatched()", reserve)
        keyboard = body[body.index("void *get_keyboard_state ="):]
        keyboard = keyboard[:keyboard.index("g_generic_key_coverage.store")]
        tracked = self._function_body(keyboard, "if (IsHookTargetTrackedByThisDll(")
        self.assertIn("coverage |= kGenericKeyCoverageGetKeyboardState", tracked)
        self.assertNotIn("HookGenericExport", tracked)
        self.assertIn("else if (!reserve_get_keyboard_state && HookGenericExport(", keyboard)
        self.assertEqual(keyboard.count("HookGenericExport("), 1)
        self.assertLess(body.index("const bool reserve_get_keyboard_state ="),
                        body.index("void *get_keyboard_state ="))

    def test_leaf_structure_gate_reads_the_pristine_file_not_process_memory(
        self,
    ) -> None:
        """身份的结构证明先读磁盘原始映像；进程内存只在磁盘代码带壳时才读。

        锚点里的 embed_leaf_hook_rva 正是 Fushi 选给 LunaHook 的 HSX0:0 文本 hook 点，
        text_traversal / raster_draw 是我们自己要 hook 的地址：进程内存里这些字节随时会
        被改写（BUG-2052），所以能读磁盘就读磁盘。带壳构建的磁盘代码证明不了任何事，
        这时才转去运行时映像，并且只有运行时那一路允许 hook 点已是注入模块的 detour。
        """
        source = self._strip_comments(
            (ROOT / "hook" / "adapters" / "leaf_aquaplus_adapter.inc").read_text(
                encoding="utf-8"
            )
        )
        body = self._function_body(
            source, "bool MeasureLeafAquaplusIdentityExclusive() {"
        )

        self.assertIn("LoadLeafPristineImage(executable, &image_copy)", body)
        self.assertIn("image.absolute_base = image_copy.preferred_base;", body)
        calls = self._call_arguments(body, "OpenLoadedPeImage")
        self.assertTrue(calls, "结构证明必须真的打开一份 PE 映像")
        for arguments in calls:
            subject = arguments.split(",")[0]
            self.assertIn(
                "image_copy",
                subject,
                "磁盘那一路只能打开 LoadLeafPristineImage 展开的私有副本，"
                f"实参却是 {subject!r}",
            )
            self.assertNotIn("GetModuleHandle", subject)
        # 磁盘证明在前；运行时证明只在磁盘判定为带壳 / 读不到时才走。
        self.assertLess(
            body.index("LoadLeafPristineImage(executable, &image_copy)"),
            body.index("ProveLeafRuntimeImageGuarded("),
        )
        self.assertLess(
            body.index("LeafExecutableCodeLooksPacked("),
            body.index("ProveLeafRuntimeImageGuarded("),
        )
        self.assertIn("if (pristine == -1)", body)
        runtime = self._function_body(source, "bool ProveLeafRuntimeImageUnsafe(")
        self.assertIn("GetModuleHandleW(nullptr)", runtime)
        self.assertIn("LeafImageSource::kRuntimeImage", runtime)
        guarded = self._function_body(source, "bool ProveLeafRuntimeImageGuarded(")
        self.assertIn("__try", guarded)
        autoprofile = self._strip_comments(
            (ROOT / "hook" / "adapters" / "leaf_aquaplus_autoprofile.h").read_text(
                encoding="utf-8"
            )
        )
        site = self._function_body(autoprofile, "inline bool EmbedHookSiteIsIntact(")
        self.assertIn("LeafImageSource::kRuntimeImage", site)

        # 加载器认路径：对**本进程自己的主映像**调 LoadLibraryEx(AS_IMAGE_RESOURCE)
        # 会把已加载的那一份别名返回（实测 masked handle == GetModuleHandleW(nullptr)），
        # 于是"原始映像"仍是被改写过的内存。这个坑踩过一次，必须钉住。
        loader = self._function_body(source, "bool LoadLeafPristineImage(")
        self.assertNotIn(
            "LoadLibraryEx",
            loader,
            "不得用加载器取原始映像：自身主映像会被别名回已加载的那一份",
        )
        self.assertNotIn("SEC_IMAGE", loader, "SEC_IMAGE 映射到非首选基址会施加重定位")
        self.assertIn("PAGE_READONLY", loader)
        self.assertIn("IMAGE_FIRST_SECTION", loader)
        # 私有副本每次 ~1.2MB：释放必须断言在**析构体**上。
        destructor = self._function_body(source, "~LeafPristineImage()")
        self.assertIn("VirtualFree", destructor)
        self.assertIn("MEM_RELEASE", destructor)

if __name__ == "__main__":
    unittest.main()
