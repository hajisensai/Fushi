// tests-for-changes: fushi/lib/**

import 'dart:async';
import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_anki/fushi_anki_core.dart' show AnkiNoteHandle;
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/mining/after_mining_popup_action.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart';
import 'package:fushi/src/srs/lookup_event_recorder.dart' show LookupMinedCard;
import '../helpers/dart_decl_ast.dart';
import '../helpers/lookup_pause_host_scan.dart';
import '../helpers/memory_prefs.dart';
import '../helpers/source_corpus.dart';

/// 拍板台 8ldy3d8XFA（取代用户建议 q16Apecgbg 的全局开关）：「制卡后行为」按模块
/// 单选——留弹窗 / 关弹窗不续播 / 关弹窗并续播，视频默认关弹窗并续播。
/// 弹窗层经 [PopupMiningBridge.notifyingAccepted] 一次包住全部制卡出口，收下后调宿主的
/// `onMineAccepted`，关窗判据只有 [applyAfterMiningPopupAction]。
void main() {
  // 页面 / 弹窗读来源偏好：每条用例接一份内存库（生产由库会话接上）。
  declareMemoryMediaSourceDb();
  // [MinePopupResult.queuedLanding] 的契约：落地结局永不以错误完成（失败也是一个结果），从它派生的查词事件
  // 句柄没人等也不会变成未处理的异步错误。
  group('MinePopupResult.queuedLanding', () {
    test('后台写入出错：落地结局是失败结果，不抛', () async {
      final MinePopupResult r = MinePopupResult.queuedLanding(
        Future<MinePopupResult>.error(StateError('job failed')),
      );
      expect(r.queued, isTrue);
      final MinePopupResult landed = await r.landed!;
      expect(landed.accepted, isFalse);
      final LookupMinedCard? card = r.lookupMinedCard(<String, String>{
        'expression': '鯨',
        'reading': 'くじら',
      });
      expect(await card!.landedNoteHandle, isNull);
    });

    test('派生的句柄没人等：出错的落地不留未处理的异步错误', () async {
      final List<Object> uncaught = <Object>[];
      await runZonedGuarded(() async {
        final MinePopupResult r = MinePopupResult.queuedLanding(
          Future<MinePopupResult>.error(StateError('job failed')),
        );
        // 卡被丢弃（会话已结束 / 已有别的卡）：没人 await 这个句柄。
        r.lookupMinedCard(<String, String>{'expression': '鯨'});
        await pumpEventQueue();
      }, (Object e, StackTrace _) => uncaught.add(e));
      expect(uncaught, isEmpty);
    });

    test('落地成功：结局原样交出', () async {
      final MinePopupResult r = MinePopupResult.queuedLanding(
        Future<MinePopupResult>.value(
          const MinePopupResult(
            ankiConnect: true,
            note: AnkiNoteHandle(
              collection: AnkiNoteHandle.fushiReviewCollection,
              noteId: 42,
            ),
          ),
        ),
      );
      final MinePopupResult landed = await r.landed!;
      expect(landed.ankiConnect, isTrue);
      expect(landed.note!.noteId, 42);
      const Map<String, String> fields = <String, String>{'expression': '鯨'};
      expect(landed.lookupMinedCard(fields)!.noteHandle, 42);
      expect(await r.lookupMinedCard(fields)!.landedNoteHandle, 42);
    });

    test('外部或未知收藏的同号笔记不关联本地复习卡，查词事件仍保留', () async {
      const Map<String, String> fields = <String, String>{'expression': '鯨'};
      for (final String? collection in <String?>['com.ichi2.anki', null]) {
        final MinePopupResult accepted = MinePopupResult(
          ankiConnect: true,
          note: AnkiNoteHandle(collection: collection, noteId: 42),
        );
        final LookupMinedCard card = accepted.lookupMinedCard(fields)!;
        expect(card.headword, '鯨');
        expect(card.noteHandle, isNull);
        final MinePopupResult queued = MinePopupResult.queuedLanding(
          Future<MinePopupResult>.value(accepted),
        );
        expect(await queued.lookupMinedCard(fields)!.landedNoteHandle, isNull);
      }
    });
  });

  group('制卡后行为：收下的卡 → 弹窗动作', () {
    /// 任一出口交回 [result] 后宿主收到的调用序列（'drop' = 撤查词暂停标记，'close' =
    /// 关栈；没动 = 空表）。与两条弹窗车道同一种接法。
    Future<List<String>> run(
      _Outlet outlet,
      MinePopupResult result,
      AfterMiningPopupAction action,
    ) async {
      final List<String> calls = <String>[];
      final PopupMiningBridge bridge =
          _bridge(
            mine: () async => result,
            queueOverwrite: () async =>
                QueuedOverwriteReply(accepted: result.accepted),
          ).notifyingAccepted(
            () => applyAfterMiningPopupAction(
              action,
              dropPauseMark: () => calls.add('drop'),
              closeAll: () => calls.add('close'),
            ),
          );
      final Object got = await outlet.call(bridge);
      if (got is MinePopupResult) {
        expect(identical(got, result), isTrue, reason: '结果必须原样回传给 popup.js');
      } else {
        expect((got as QueuedOverwriteReply).accepted, result.accepted);
      }
      return calls;
    }

    const MinePopupResult landed = MinePopupResult(ankiConnect: true);

    // 反馈 Pj1CjbIZel：此前只有「新制」接了，给已有卡的词再制一张（已有卡操作）不关弹窗。
    for (final _Outlet outlet in _Outlet.values) {
      group(outlet.label, () {
        test('留弹窗：成功也不关', () async {
          expect(
            await run(outlet, landed, AfterMiningPopupAction.keepOpen),
            isEmpty,
          );
        });

        test('关弹窗：先撤暂停标记再关栈（不续播）', () async {
          expect(
            await run(outlet, landed, AfterMiningPopupAction.close),
            <String>['drop', 'close'],
          );
        });

        test('关弹窗并续播：只关栈，暂停标记留给关栈汇聚点续播', () async {
          expect(
            await run(outlet, landed, AfterMiningPopupAction.closeAndResume),
            <String>['close'],
          );
        });

        test('进了待发队列 / 后台也算收下', () async {
          expect(
            await run(
              outlet,
              const MinePopupResult.queued(),
              AfterMiningPopupAction.closeAndResume,
            ),
            <String>['close'],
          );
        });

        test('取消 / 失败 / 重复不关（用户还要看提示、可能重试）', () async {
          for (final AfterMiningPopupAction action
              in AfterMiningPopupAction.values) {
            for (final MinePopupResult rejected in const <MinePopupResult>[
              MinePopupResult(),
              MinePopupResult(duplicate: true),
              MinePopupResult.cancelled(),
            ]) {
              expect(await run(outlet, rejected, action), isEmpty);
            }
          }
        });
      });
    }

    test('关栈发生在制卡落地之后，不提前（BUG-2627：提前关栈会清掉草稿）', () async {
      final Completer<MinePopupResult> landing = Completer<MinePopupResult>();
      int accepted = 0;
      bool hostEntered = false;
      final Future<MinePopupResult> pending = _bridge(
        mine: () {
          hostEntered = true;
          return landing.future;
        },
      ).notifyingAccepted(() => accepted++).onMineEntry!(<String, String>{});
      // BUG-2634：宿主的同步前缀在包装返回前已经跑完。
      expect(hostEntered, isTrue);
      await Future<void>.delayed(Duration.zero);
      expect(accepted, 0);
      landing.complete(landed);
      await pending;
      expect(accepted, 1);
    });

    test('宿主没接的出口包装后仍是没接（桥据此判断能力）', () {
      const PopupMiningBridge none = PopupMiningBridge(
        onMineEntry: null,
        onUpdateEntry: null,
        isSessionOnScreen: null,
        onDuplicateCheck: null,
        onOverwriteTargetNoteId: null,
        onMinedCardAction: null,
        onQueueOverwrite: null,
        onOpenInAnki: null,
        onOpenAdvancedMining: null,
      );
      final PopupMiningBridge wrapped = none.notifyingAccepted(() {});
      expect(wrapped.onMineEntry, isNull);
      expect(wrapped.onUpdateEntry, isNull);
      expect(wrapped.onMinedCardAction, isNull);
      expect(wrapped.onQueueOverwrite, isNull);
      expect(identical(none.notifyingAccepted(null), none), isTrue);
    });
  });

  group('制卡后行为：按模块解析（8ldy3d8XFA）', () {
    AfterMiningPopupAction resolve(
      ModuleId module, {
      String? stored,
      bool legacy = false,
    }) => resolveAfterMiningPopupAction(
      module,
      stored: stored,
      legacyCloseAfterMining: legacy,
    );

    test('视频默认关弹窗并续播，不管旧开关', () {
      expect(resolve(ModuleId.video), AfterMiningPopupAction.closeAndResume);
      expect(
        resolve(ModuleId.video, legacy: true),
        AfterMiningPopupAction.closeAndResume,
      );
    });

    test('其余模块没开过旧开关 = 留弹窗（原默认）', () {
      for (final ModuleId module in kAfterMiningPopupModules) {
        if (module == ModuleId.video) continue;
        expect(
          resolve(module),
          AfterMiningPopupAction.keepOpen,
          reason: '$module',
        );
      }
    });

    test('开过旧开关：有播放的模块关并续播，没播放的模块只关', () {
      for (final ModuleId module in <ModuleId>[
        ModuleId.books,
        ModuleId.music,
      ]) {
        expect(
          resolve(module, legacy: true),
          AfterMiningPopupAction.closeAndResume,
          reason: '$module',
        );
      }
      for (final ModuleId module in <ModuleId>[
        ModuleId.manga,
        ModuleId.games,
        ModuleId.lookup,
      ]) {
        expect(
          resolve(module, legacy: true),
          AfterMiningPopupAction.close,
          reason: '$module',
        );
      }
    });

    test('用户选过的值优先于默认，视频也能改成留弹窗', () {
      expect(
        resolve(ModuleId.video, stored: 'keep'),
        AfterMiningPopupAction.keepOpen,
      );
      expect(
        resolve(ModuleId.video, stored: 'close'),
        AfterMiningPopupAction.close,
      );
      expect(
        resolve(ModuleId.books, stored: 'close_resume'),
        AfterMiningPopupAction.closeAndResume,
      );
    });

    test('未知值 / 该模块不给的档位回落默认', () {
      expect(
        resolve(ModuleId.video, stored: 'bogus'),
        AfterMiningPopupAction.closeAndResume,
      );
      expect(
        resolve(ModuleId.games, stored: 'close_resume'),
        AfterMiningPopupAction.keepOpen,
      );
      expect(
        afterMiningPopupOptions(ModuleId.games),
        isNot(contains(AfterMiningPopupAction.closeAndResume)),
      );
      expect(
        afterMiningPopupOptions(ModuleId.video),
        AfterMiningPopupAction.values,
      );
    });

    test('不属于任何一行的宿主归查词那行', () {
      expect(afterMiningPopupModuleFor(null), ModuleId.lookup);
      expect(afterMiningPopupModuleFor(ModuleId.srs), ModuleId.lookup);
      expect(afterMiningPopupModuleFor(ModuleId.video), ModuleId.video);
      expect(
        afterMiningPopupPrefKey(ModuleId.srs),
        afterMiningPopupPrefKey(ModuleId.lookup),
      );
    });

    test('偏好键与持久化串冻结，每行一个键', () {
      expect(
        <String>[
          for (final ModuleId module in kAfterMiningPopupModules)
            afterMiningPopupPrefKey(module),
        ],
        <String>[
          'after_mining_popup_books',
          'after_mining_popup_manga',
          'after_mining_popup_video',
          'after_mining_popup_music',
          'after_mining_popup_games',
          'after_mining_popup_lookup',
        ],
      );
      expect(
        <String>[
          for (final AfterMiningPopupAction action
              in AfterMiningPopupAction.values)
            action.wireName,
        ],
        <String>['keep', 'close', 'close_resume'],
      );
    });
  });

  group('制卡后行为：恢复默认删值（BUG-5276）', () {
    test('显式选过（哪怕选的正是默认）算存值；清掉后回到跟默认走', () async {
      final ReaderFushiSource source = ReaderFushiSource.instance;
      const ModuleId module = ModuleId.manga;
      await source.clearAfterMiningPopupAction(module);
      expect(source.hasStoredAfterMiningPopupAction(module), isFalse);

      final AfterMiningPopupAction defaultAction = source
          .afterMiningPopupDefaultFor(module);
      await source.setAfterMiningPopupAction(module, defaultAction);
      expect(source.hasStoredAfterMiningPopupAction(module), isTrue);
      expect(source.afterMiningPopupAction(module), defaultAction);

      await source.clearAfterMiningPopupAction(module);
      expect(source.hasStoredAfterMiningPopupAction(module), isFalse);
      expect(source.afterMiningPopupAction(module), defaultAction);
    });

    test('设置行声明 storedChoice，恢复默认走删值而非写回此刻的默认', () {
      final String schema = File(
        'lib/src/settings/settings_schema_lookup.dart',
      ).readAsStringSync();
      expect(schema, contains('clearAfterMiningPopupAction(module)'));
      expect(schema, contains('hasStoredAfterMiningPopupAction(module)'));
    });
  });

  group('两条弹窗车道接线', () {
    test('弹窗层把全部制卡出口一起包住，没有绕过包装的出口', () {
      final String layer = DartSource.file(
        'lib/src/pages/implementations/dictionary_popup_layer.dart',
      ).code;
      expect(
        RegExp(r'PopupMiningBridge\(').allMatches(layer).length,
        1,
        reason: '层里只有一处建制卡桥',
      );
      expect(layer, contains(').notifyingAccepted(onMineAccepted);'));
      expect(layer, contains('mining: mining,'));
      expect(layer, contains('onMineEntry: mining?.onMineEntry,'));
    });

    test('每个弹窗构造点都接 onMineAccepted，或登记为什么关不掉（目录枚举）', () {
      // 不是弹窗的表面：没有「弹窗」可按设置关。
      const Map<String, String> notPopups = <String, String>{
        'lib/src/pages/implementations/dictionary_popup_layer.dart':
            '停驻 realm：屏外隐藏层，收不到制卡',
        'lib/src/pages/implementations/game_stream_companion_page.dart':
            '串流副屏的常驻词典面板，开合归串流页',
        'lib/src/pages/implementations/game_stream_page.dart':
            '串流页的查词面板，卡由电脑端落地，开合归面板按钮',
      };
      final Set<String> wired = <String>{};
      final Set<String> exempt = <String>{};
      for (final SourceFile file in dartSourcesUnder('lib')) {
        if (!file.text.contains('DictionaryPopupLayer(')) continue;
        for (final Expression call in _constructions(file.path)) {
          if (notPopups.containsKey(file.path)) {
            exempt.add(file.path);
            continue;
          }
          wired.add(file.path);
          expect(
            _hasArgument(call, 'onMineAccepted'),
            isTrue,
            reason: '${file.path}：弹窗没接「制卡后行为」',
          );
        }
      }
      expect(wired, <String>{
        'lib/src/pages/base_source_page.dart',
        'lib/src/pages/implementations/dictionary_page_mixin.dart',
        'lib/src/pages/implementations/popup_dictionary_page.dart',
      });
      expect(exempt, notPopups.keys.toSet());
    });

    test('按宿主模块取行为，不读全局开关', () {
      for (final String path in <String>[
        'lib/src/pages/base_source_page.dart',
        'lib/src/pages/implementations/dictionary_page_mixin.dart',
      ]) {
        expect(
          File(path).readAsStringSync(),
          contains('afterMiningPopupModuleFor(lookupHostModule)'),
          reason: path,
        );
      }
    });

    test('每个查词宿主都显式声明 dropLookupPauseMark，空实现只许不暂停的宿主（目录枚举）', () {
      // 「漏覆写」由编译期堵住：BaseSourcePageState / DictionaryPageMixin 上这个方法
      // 是抽象的，宿主不写就编不过（此前给了默认空实现，漫画阅读器把持有集合包进
      // MangaLookupPause 后漏写，「关闭、不续播」照样续朗读）。这里守剩下那半：写成
      // 空实现的宿主必须是已知不按住播放的那几个——新宿主照抄空实现会红，逼着回答
      // 「查词时有没有按住播放」。
      // 宿主按类头、方法体按语法树判（test/helpers/lookup_pause_host_scan.dart）：
      // 只写注释的空体、`=> null`、多个注解都不影响判断。
      final List<String> hosts = <String>[];
      final List<String> emptyBodied = <String>[];
      for (final SourceFile entity in dartSourcesUnder('lib')) {
        final List<LookupPauseHost> found = scanLookupPauseHosts(entity.text);
        if (found.isEmpty) continue;
        final String path = entity.path;
        hosts.add(path);
        for (final LookupPauseHost host in found) {
          expect(
            host.declared,
            isTrue,
            reason: '$path 的 ${host.className} 要显式实现 dropLookupPauseMark',
          );
          if (host.empty) emptyBodied.add(path);
        }
      }
      hosts.sort();
      emptyBodied.sort();
      // 枚举本身别空转：已知宿主都要被扫到。
      expect(hosts, <String>[
        'lib/src/media/audiobook/floating_lyric_lookup_host.dart',
        'lib/src/media/manga/reader/manga_fushi_page.dart',
        'lib/src/pages/implementations/home_dictionary_page.dart',
        'lib/src/pages/implementations/music/music_lyrics_page.dart',
        'lib/src/pages/implementations/popup_dictionary_page.dart',
        'lib/src/pages/implementations/reader_fushi_page.dart',
        'lib/src/pages/implementations/reader_pdf_page.dart',
        'lib/src/pages/implementations/srs/srs_card_lookup.dart',
        'lib/src/pages/implementations/texthooker_page.dart',
        'lib/src/pages/implementations/video_fushi_page.dart',
        'lib/src/pages/implementations/video_remote_page.dart',
        'lib/src/pages/implementations/web_video_fushi_page.dart',
      ]);
      expect(emptyBodied, <String>[
        'lib/src/pages/implementations/home_dictionary_page.dart',
        'lib/src/pages/implementations/popup_dictionary_page.dart',
        'lib/src/pages/implementations/reader_pdf_page.dart',
        'lib/src/pages/implementations/srs/srs_card_lookup.dart',
        'lib/src/pages/implementations/texthooker_page.dart',
      ], reason: '空实现 = 声明「本宿主查词不按住播放」；会按住的宿主要撤掉自己那份标记');
    });

    test('漫画阅读器：撤查词暂停标记接到朗读的查词按住上', () {
      final String page = File(
        'lib/src/media/manga/reader/manga_fushi_page.dart',
      ).readAsStringSync();
      final String readAloud = File(
        'lib/src/media/manga/reader/page/manga_read_aloud_support.dart',
      ).readAsStringSync();
      expect(
        page,
        contains(
          'void dropLookupPauseMark() => _readAloud.dropLookupPauseMark();',
        ),
      );
      expect(
        readAloud,
        contains('void dropLookupPauseMark() => _lookupPause.drop();'),
      );
    });

    test('悬浮歌词查词请求带来源模块：音乐桌面歌词归音乐', () {
      // 音乐域（MusicHost）把来源模块交给 AppModel 的悬浮字幕查词路由，路由把它原样带进
      // 应用内查词卡请求；撤暂停标记信号经 [MusicContext.listenFloatingLyricLookupEnds] 订阅。
      final String music = File(
        'lib/src/models/music_host.dart',
      ).readAsStringSync();
      final String model = File(
        'lib/src/models/app_model.dart',
      ).readAsStringSync();
      expect(
        RegExp(
          r'_context\.routeFloatingLyricLookup\([\s\S]{0,120}?'
          r'hostModule: ModuleId\.music,\s*onShown: lookupStarted,',
        ).hasMatch(music),
        isTrue,
      );
      expect(
        RegExp(
          r'FloatingLyricLookupNotifier\.instance\.requestLookup\([\s\S]{0,300}?'
          r'hostModule: hostModule,',
        ).hasMatch(model),
        isTrue,
      );
      expect(
        music,
        contains('onPauseDropped: lookupHolds.surrender,'),
        reason: '音乐查词暂停方要订阅「撤暂停标记」信号',
      );
      expect(
        RegExp(
          r'lookupPauseDropped\.addListener\(\s*onPauseDropped,',
        ).hasMatch(model),
        isTrue,
      );
    });

    test('视频页不再写死「制卡后恒关弹窗」', () {
      final String page = File(
        'lib/src/pages/implementations/video_fushi_page.dart',
      ).readAsStringSync();
      expect(page.contains('closePopupAfterMining'), isFalse);
    });
  });

  // 反馈 OeS0m8tLHc：视频页点「制卡」卡在后台落地，弹窗不陪等。
  group('视频车道：制卡不陪等（OeS0m8tLHc）', () {
    final String mining = File(
      'lib/src/pages/implementations/video_fushi/lookup_mining.part.dart',
    ).readAsStringSync();
    final String tracker = File(
      'lib/src/pages/implementations/video_fushi/mine_queue.part.dart',
    ).readAsStringSync();
    final String remote = File(
      'lib/src/pages/implementations/video_fushi/playback_remote.part.dart',
    ).readAsStringSync();

    test('查词弹窗的新制卡不等落地：本地视频也走后台，只有遥控等结局', () {
      expect(
        mining.contains('bool awaitLocalLanding = false,'),
        isTrue,
        reason: '_onMineEntryImpl 默认（查词弹窗）不能等本地卡落地',
      );
      expect(
        mining.contains('awaitLocalLanding: awaitLocalLanding,'),
        isTrue,
        reason: '_onMineEntryImpl 必须把等不等交给 resolveVideoMineDispatch',
      );
      expect(
        remote.contains('_onMineEntryImpl(payload, awaitLocalLanding: true)'),
        isTrue,
        reason: '手机遥控制卡要把真实结局报回手机，仍等落地',
      );
      expect(
        mining.contains(
          'if (dispatch == VideoMineDispatch.awaitLanding) return land(await job);',
        ),
        isTrue,
      );
    });

    test('后台制卡失败：结果卡带「重试」（落地失败 / 抽取中止 / 抛错三条路）', () {
      expect(
        RegExp(
          r'expression: fields\[.expression.\],\s*retry: retry,',
        ).hasMatch(mining),
        isTrue,
        reason: '落地收尾 _landVideoMine 必须拿到 retry',
      );
      expect(
        RegExp(
          r'\}\),\s*retry: retry,\s*\);\s*return MinePopupResult\.queuedLanding\(landedMine\);',
        ).hasMatch(mining),
        isTrue,
        reason: '后台任务抛错时 _trackBackgroundMine 也要能重试',
      );
      expect(
        mining.contains(
          'described.status == MineToastStatus.failed ? retry : null',
        ),
        isTrue,
        reason: '只有真失败挂重试，重复卡片不挂',
      );
      expect(
        RegExp(
          r'_showMineOsd\(\s*message,\s*MineToastStatus\.failed,\s*retry: retry,',
        ).hasMatch(mining),
        isTrue,
        reason: '句子音频抽取中止也要能重试',
      );
      expect(
        tracker.contains(
          '_showMineOsd(message, MineToastStatus.failed, retry: retry);',
        ),
        isTrue,
      );
      // 重试用点击当下冻结的那一帧，不借后来那次查词的对话框锁帧。
      expect(
        mining.contains('frozenCurrentFrame: currentFrameSnapshot,'),
        isTrue,
      );
      expect(
        mining.contains('t.video_mine_retry_cancelled_episode'),
        isTrue,
        reason: '换集后重试不能裁到新一集',
      );
    });
  });
}

/// 弹窗里会让卡落地的出口。
enum _Outlet {
  mine('新制'),
  update('覆写最近那张'),
  cardAction('已有卡操作（再制一张 / 覆写）'),
  queueOverwrite('排队覆写');

  const _Outlet(this.label);

  final String label;

  Future<Object> call(PopupMiningBridge bridge) => switch (this) {
    mine => bridge.onMineEntry!(<String, String>{}),
    update => bridge.onUpdateEntry!(
      const AnkiNoteHandle(collection: null, noteId: 1),
      <String, String>{},
    ),
    cardAction => bridge.onMinedCardAction!(<String, String>{}),
    queueOverwrite => bridge.onQueueOverwrite!(<String, String>{}),
  };
}

PopupMiningBridge _bridge({
  required Future<MinePopupResult> Function() mine,
  Future<QueuedOverwriteReply> Function()? queueOverwrite,
}) => PopupMiningBridge(
  onMineEntry: (Map<String, String> _) => mine(),
  onUpdateEntry: (AnkiNoteHandle _, Map<String, String> _) => mine(),
  isSessionOnScreen: null,
  onDuplicateCheck: null,
  onOverwriteTargetNoteId: null,
  onMinedCardAction: (Map<String, String> _, {bool openChooser = false}) =>
      mine(),
  onQueueOverwrite: queueOverwrite == null
      ? null
      : (Map<String, String> _) => queueOverwrite(),
  onOpenInAnki: null,
  onOpenAdvancedMining: null,
);

/// [path] 里全部 `DictionaryPopupLayer(...)` 构造（未解析的语法树里是方法调用形态，
/// 带 const / new 时是实例创建）。
List<Expression> _constructions(String path) => <Expression>[
  for (final CompilationUnit unit in DartSource.file(
    path,
  ).units) ...<Expression>[
    for (final MethodInvocation call in nodesOf<MethodInvocation>(unit))
      if (call.target == null && call.methodName.name == 'DictionaryPopupLayer')
        call,
    for (final InstanceCreationExpression call
        in nodesOf<InstanceCreationExpression>(unit))
      if (call.constructorName.toSource() == 'DictionaryPopupLayer') call,
  ],
];

bool _hasArgument(Expression call, String label) {
  final ArgumentList arguments = switch (call) {
    MethodInvocation(:final ArgumentList argumentList) => argumentList,
    InstanceCreationExpression(:final ArgumentList argumentList) =>
      argumentList,
    _ => throw StateError('不是构造：${call.toSource()}'),
  };
  return arguments.arguments.any(
    (Argument a) => a is NamedArgument && a.name.lexeme == label,
  );
}
