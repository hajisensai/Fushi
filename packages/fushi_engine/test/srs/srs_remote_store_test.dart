// 远程复习库的主机侧（docs/specs/2026-11-01-srs-remote-review-design.md；线格式 V2，G10-2）：
// - 线格式还原出的视图（笔记 / 笔记类型 / 牌组树 / 历史 / 预览 / 牌组行）与主机上直接读到的逐项相同；
// - 写操作同一请求 id 重发只执行一次；作答带基准时卡变了回 stale；
// - 主机切了配置回 profile_changed；路由的错误码；
// - V2：信封带集合与规范内置 ID、归一问主机；V1 请求与代号不对一律 426；白名单拒绝越权命令。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_engine/srs/srs_kernel_op_policy.dart';
import 'package:fushi_core/fushi_core.dart' show SrsCardCacheRow;
import 'package:fushi_engine/srs/apkg/srs_apkg_import.dart';
import 'package:fushi_engine/srs/srs_builtin.dart' show srsLapisFieldId;
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_fushi_card_native_media.dart'
    show SrsCardNativeFallback, SrsCardNativeFallbackCode;
import 'package:fushi_engine/srs/srs_entity_views.dart';
import 'package:fushi_engine/srs/srs_remote_store.dart';
import 'package:fushi_engine/srs/sync2/srs_location_store.dart';
import 'package:fushi_engine/srs/sync2/srs_sync2_round.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:test/test.dart';

import 'apkg/apkg_test_support.dart';
import 'apkg/srs_apkg_import_bench_test.dart' show benchApkg;
import 'apkg/srs_apkg_import_test.dart' show kFullOptions;
import 'support/srs_remote_wire.dart';

const String _uid = '01928c3e-0000-7000-8000-0000000a5e02';

/// [onWrite]：主机的库每发一条「要推送」的变更事件调一次（宿主就是这样得知远程写入的：订阅库自己的变更流，
/// 服务没有写后回调）。
Future<(SrsDbStore, SrsRemoteStoreService, String)> _setUp({
  void Function(String profileUid)? onWrite,
}) async {
  int clock = DateTime.utc(2026, 11, 1, 12).millisecondsSinceEpoch;
  final SrsDbStore store = await openTestStore(
    profileUid: _uid,
    deviceId: 'host',
    now: () => clock += 1000,
  );
  await importAnkiPackage(
    store: store,
    bytes: benchApkg(6),
    storeMedia: (String name, Uint8List b, String _) async => name,
    options: kFullOptions,
    zstdDecompress: (Uint8List b) => null,
  );
  final SrsRemoteStoreService service = SrsRemoteStoreService(
    readStore: () async => store,
    readMedia: (String name) async =>
        name == 'a.png' ? Uint8List.fromList(<int>[1, 2, 3]) : null,
  );
  if (onWrite != null) {
    final StreamSubscription<SrsStoreChange> sub = store.changes
        .where((SrsStoreChange c) => c.needsPush)
        .listen((_) => onWrite(store.profileUid));
    addTearDown(sub.cancel);
  }
  final String deck = (await store.deckSummaries())
      .where((SrsDeckSummary d) => d.totalCards > 0)
      .first
      .deck
      .id;
  return (store, service, deck);
}

/// 经路由走一遍 JSON（与真实网络同一份编码），返回整个回包。本代 V2 请求（测试夹具 [srsRemoteRoute]，代号由产品的
/// `srsRemoteCallBody` 补；旧端的请求经 [SrsLegacyRemoteWire]）。
Future<(int, Map<String, Object?>)> _route(
  SrsRemoteStoreService service,
  Map<String, Object?> body,
) => srsRemoteRoute(service, body);

Future<Object?> _call(
  SrsRemoteStoreService service,
  String op, [
  Map<String, Object?> args = const <String, Object?>{},
  String? request,
]) async {
  final (int status, Map<String, Object?> body) = await _route(
    service,
    <String, Object?>{
      'profile': _uid,
      'op': op,
      'args': args,
      'request': ?request,
    },
  );
  expect(status, 200, reason: '$op → $body');
  return body['result'];
}

/// 一个 JSON 值的骨架：对象 = 排序后的键名与各自值的骨架，列表 = 元素骨架的并，标量 = 类型名。按 ID / 序号作键的
/// 表（键不是线格式的键名）写成 `map<值骨架的并>`；[depth] 层以下只写类型（内核视图的 `v` 是内核自己的东西）。
String _skeleton(Object? v, [int depth = 3]) {
  String union(Iterable<Object?> values) => (<String>{
    for (final Object? e in values) _skeleton(e, depth - 1),
  }.toList()..sort()).join('|');
  return switch (v) {
    null => 'null',
    bool _ => 'bool',
    int _ => 'int',
    num _ => 'num',
    String _ => 'str',
    List<Object?> l when depth == 0 || l.isEmpty => 'list',
    List<Object?> l => '[${union(l)}]',
    Map<Object?, Object?> m when depth == 0 || m.isEmpty => 'map',
    Map<Object?, Object?> m
        when m.keys.any((Object? k) => _idKey.hasMatch('$k')) =>
      'map<${union(m.values)}>',
    Map<Object?, Object?> m =>
      '{${(<String>[for (final Object? k in m.keys) '$k:${_skeleton(m[k], depth - 1)}']..sort()).join(',')}}',
    _ => throw StateError('not JSON: ${v.runtimeType}'),
  };
}

final RegExp _idKey = RegExp(r'^\d+$|^[0-9a-f]{8}-[0-9a-f]{4}-');

const Map<String, String> _kReadSkeletons = <String, String>{
  'hello': 'null',
  'rwkvStart': 'null',
  'dayContext': '{off:int,roll:int}',
  'deckTree':
      '[{e:[list],id:str,v:{d:null,r:list,v:map,x:list}}|{e:list,id:str,v:{d:null,r:list,v:map,x:list}}]',
  'deckSummaries':
      '[{b:{allowed:int,limit:int,rb:int,why:null},deck:str,depth:int,l:int,n:int,name:str,parent:null,r:int,re:int,rp:bool,rs:bool,total:int}|{b:{allowed:int,limit:int,rb:int,why:null},deck:str,depth:int,l:int,n:int,name:str,parent:str,r:int,re:int,rp:bool,rs:bool,total:int}]',
  'limitUnitLegacyDecks': 'list',
  'todayReviewSummary': '{again:int,ms:int,n:int}',
  'dueCost':
      '{all:{learn:int,new:int,review:int,samples:int},roots:map<{learn:int,new:int,review:int,samples:int}>}',
  'deckSummary':
      '{b:{allowed:int,limit:int,rb:int,why:null},deck:str,depth:int,l:int,n:int,name:str,parent:null,r:int,re:int,rp:bool,rs:bool,total:int}',
  'studyState':
      '{after:str,next:str,sum:{b:{allowed:int,limit:int,rb:int,why:null},deck:str,depth:int,l:int,n:int,name:str,parent:null,r:int,re:int,rp:bool,rs:bool,total:int}}',
  'cardRow':
      '{buriedUntilDay:null,clozeOrd:int,deckId:str,difficulty:null,dueAt:null,dueDay:int,flag:int,freqRank:null,hidden:bool,id:str,lapses:int,lastLogId:str,lastReviewedAt:int,newPosition:null,noteCreatedAt:int,noteId:str,profileUid:str,queue:str,reps:int,scheduledDays:int,scheduler:str,stability:null,suspended:bool,templateId:str}',
  'cardRows':
      '[{buriedUntilDay:null,clozeOrd:int,deckId:str,difficulty:null,dueAt:null,dueDay:int,flag:int,freqRank:null,hidden:bool,id:str,lapses:int,lastLogId:str,lastReviewedAt:int,newPosition:null,noteCreatedAt:int,noteId:str,profileUid:str,queue:str,reps:int,scheduledDays:int,scheduler:str,stability:null,suspended:bool,templateId:str}]',
  'cardsOfNote':
      '[{buriedUntilDay:null,clozeOrd:int,deckId:str,difficulty:null,dueAt:null,dueDay:int,flag:int,freqRank:null,hidden:bool,id:str,lapses:int,lastLogId:str,lastReviewedAt:int,newPosition:null,noteCreatedAt:int,noteId:str,profileUid:str,queue:str,reps:int,scheduledDays:int,scheduler:str,stability:null,suspended:bool,templateId:str}]',
  'cardDetail':
      '{card:{buriedUntilDay:null,clozeOrd:int,deckId:str,difficulty:null,dueAt:null,dueDay:int,flag:int,freqRank:null,hidden:bool,id:str,lapses:int,lastLogId:str,lastReviewedAt:int,newPosition:null,noteCreatedAt:int,noteId:str,profileUid:str,queue:str,reps:int,scheduledDays:int,scheduler:str,stability:null,suspended:bool,templateId:str},deckName:str,note:{e:[list],f:map<str>,id:str,v:{d:null,r:list,v:map,x:list}},tpl:str,type:{id:str,tag:str}}',
  'renderCard':
      '{a:str,back:list,css:str,defs:null,empty:bool,fields:{Back:str,Front:str},front:list,nfb:{code:str,detail:str},q:str}',
  'preview':
      '{alg:str,mem:{d:num,s:num,sf:num},now:int,params:[num],plan:map<{dueDay:int,ivl:int,lapses:int,lastReviewedAt:int,mem:map,queue:str,reps:int,scheduler:str,step:int}>,ts:str}',
  'notes': '[{e:[list],f:map<str>,id:str,v:{d:null,r:list,v:map,x:list}}]',
  'noteTypeRefs': '[{id:str,tag:str}]',
  'allNoteTypeRefs': '[{id:str,tag:str}]',
  'noteTypeViews': '[{e:[list],id:str,v:{d:null,r:list,v:map,x:list}}]',
  'history':
      '{all:[{alg:str,ankiId:int,at:int,card:str,dur:int,fv:int,hlc:str,id:str,kind:str,origin:str,p:str,rating:int,res:map,rollover:int,rtype:str,ts:str,utcOff:int}|{at:int,card:str,fv:int,hlc:str,id:str,kind:str,origin:str,p:str,res:map,rollover:int,rtype:str,ts:str,utcOff:int}],clamped:list,eff:[str],eq:list,last:str,rev:list,sched:null}',
  'entityEdits': '[[null|str]]',
  'expandFields': 'map',
  'syncConflicts': '{edits:map,items:list}',
  'instantDueCardIds': 'null',
  'instantRecallNow': 'null',
  'instantRecallAt': 'null',
  'previewNoteTypeChange':
      '{dropped:int,from:{id:str,tag:str},linked:int,to:{id:str,tag:str}}',
  'sourceTypeOf': '{type:{id:str,tag:str}}',
  'noteStates': 'map<{createdAt:int,deletedAt:null,tags:[str],type:str}>',
  'trash': '{n:int,notes:list}',
  'editHistory':
      '[{at:int,device:str,key:str,tagAdded:str,value:null,writer:str}|{at:int,device:str,key:str,value:str,writer:str}]',
  'canonicalIds': '[str]',
  'deviceNames': 'map',
  'noteIdsOfType': '[str]',
  'browseCommand': '{files:list,json:{released:bool}}',
};

const Map<String, String> _kWriteSkeletons = <String, String>{
  'answerAndStudy':
      '{log:{alg:str,at:int,card:str,dur:int,fv:int,hlc:str,id:str,kind:str,origin:str,p:str,params:str,rating:int,res:{dueDay:int,ivl:int,lapses:int,lastReviewedAt:int,mem:map,queue:str,reps:int,scheduler:str,step:int},rollover:int,rtype:str,ts:str,utcOff:int},study:{after:str,next:str,sum:{b:map,deck:str,depth:int,l:int,n:int,name:str,parent:null,r:int,re:int,rp:bool,rs:bool,total:int}}}',
  'resetCards':
      '[{at:int,card:str,fv:int,hlc:str,id:str,kind:str,origin:str,p:str,res:{ivl:int,lapses:int,queue:str,reps:int,scheduler:str,step:int},rollover:int,rtype:str,sc:{alg:str,fuzz:bool,ls:list,mi:int,params:list,ret:num,rs:list},ts:str,utcOff:int}]',
  'setDueDays':
      '[{at:int,card:str,fv:int,hlc:str,id:str,kind:str,origin:str,p:str,res:{dueDay:int,ivl:int,lapses:int,queue:str,reps:int,scheduler:str,step:int},rollover:int,rtype:str,sc:{alg:str,fuzz:bool,ls:list,mi:int,params:list,ret:num,rs:list},ts:str,utcOff:int}]',
  'editFields':
      '[{ctx:{vv:map},e:str,f:str,hlc:str,id:str,k:str,p:str,s:int,ts:str,v:[str],w:str}]',
  'editFieldsBatch':
      '[{ctx:{vv:map},e:str,f:str,hlc:str,id:str,k:str,p:str,s:int,ts:str,v:[str],w:str}]',
  'writeEdits':
      '[{ctx:{vv:map},e:str,f:str,hlc:str,id:str,k:str,p:str,s:int,ts:str,v:[str],w:str}]',
  'revertEdits': '{kept:list,reverted:int}',
};

void main() {
  // 反馈 O5YDP27Xko：远程复习卡退回整面 WebView 时，客户端要拿到主机侧的原因（`nfb`）记诊断，
  // 不再一律 remoteUnknown。
  group('整面 WebView 原因 nfb 线格式', () {
    SrsRenderedCard card(SrsCardNativeFallback? f) => SrsRenderedCard(
      question: 'q',
      answer: 'a',
      css: '',
      isEmpty: false,
      nativeFallback: f,
    );

    test('往返保留类别与说明', () {
      const SrsCardNativeFallback f = SrsCardNativeFallback(
        SrsCardNativeFallbackCode.backTemplate,
        '<div class="fc-x">',
      );
      final Map<String, Object?> json = SrsRemoteWire.rendered(card(f));
      final SrsRenderedCard back = SrsRemoteWire.renderedFrom(
        jsonDecode(jsonEncode(json)),
      )!;
      expect(back.nativeFallback, f);
    });

    test('能原生画时不发 nfb，解码为 null', () {
      final Map<String, Object?> json = SrsRemoteWire.rendered(card(null));
      expect(json.containsKey('nfb'), isFalse);
      expect(SrsRemoteWire.renderedFrom(json)!.nativeFallback, isNull);
    });

    test('更新的主机发来不认识的类别：按 remoteUnknown，原类别并进说明', () {
      final SrsRenderedCard back = SrsRemoteWire.renderedFrom(<String, Object?>{
        'q': '',
        'a': '',
        'css': '',
        'fields': <String, Object?>{},
        'nfb': <String, Object?>{'code': 'futureCode', 'detail': 'x'},
      })!;
      expect(
        back.nativeFallback,
        const SrsCardNativeFallback(
          SrsCardNativeFallbackCode.remoteUnknown,
          'futureCode: x',
        ),
      );
    });

    test('nfb 不合契约抛带路径的 SrsRemoteWireError', () {
      expect(
        () => SrsRemoteWire.renderedFrom(<String, Object?>{
          'q': '',
          'a': '',
          'css': '',
          'fields': <String, Object?>{},
          'nfb': <String, Object?>{'code': 3},
        }),
        throwsA(
          isA<SrsRemoteWireError>().having(
            (SrsRemoteWireError e) => e.path,
            'path',
            'result.nfb.code',
          ),
        ),
      );
    });
  });

  // BUG-5950：运行时媒体别名随渲染结果发给客户端（`ma`），客户端在本地把别名换成本机名再取媒体。
  group('运行时媒体别名 ma 线格式', () {
    SrsRenderedCard card(SrsMediaAliases a) => SrsRenderedCard(
      question: 'q',
      answer: 'a',
      css: '',
      isEmpty: false,
      mediaAliases: a,
    );

    test('有别名时发 ma，往返值相等', () {
      final SrsMediaAliases a = SrsMediaAliases.fromMap(<String, String>{
        '_bg_day.webp': '${'1' * 40}.webp',
        '_Logo.png': '${'2' * 40}.png',
      });
      final Map<String, Object?> json = SrsRemoteWire.rendered(card(a));
      expect(json['ma'], a.toWire());
      final SrsRenderedCard back = SrsRemoteWire.renderedFrom(
        jsonDecode(jsonEncode(json)),
      )!;
      expect(back.mediaAliases, a);
      expect(back.mediaAliases.storedNameOf('_logo.png'), '${'2' * 40}.png');
    });

    test('没有别名时不发 ma；老主机不发 ma 解码为空表', () {
      final Map<String, Object?> json = SrsRemoteWire.rendered(
        card(SrsMediaAliases.empty),
      );
      expect(json.containsKey('ma'), isFalse);
      expect(SrsRemoteWire.renderedFrom(json)!.mediaAliases.isEmpty, isTrue);
    });
  });

  test('牌组行线格式往返保留 RWKV 状态（rp / rs）与截断前合格数（re）', () async {
    final SrsDbStore store = await openTestStore(
      profileUid: _uid,
      deviceId: 'wire',
      now: () => DateTime.utc(2026, 11, 1, 12).millisecondsSinceEpoch,
    );
    final SrsDeckTree tree = await store.deckTree();
    final SrsDeckView deck = tree[store.defaultDeckId]!;
    SrsDeckSummary row({
      required bool pending,
      required bool scheduled,
      int? eligible,
    }) => SrsDeckSummary(
      deck: deck,
      fullName: 'Default',
      depth: 0,
      newCount: 1,
      learnCount: 2,
      reviewCount: 7,
      newBudget: const SrsNewCardBudget(
        limit: 20,
        allowed: 20,
        reviewBudget: 100,
        reason: null,
      ),
      totalCards: 30,
      rwkvPending: pending,
      rwkvScheduled: scheduled,
      reviewEligible: eligible,
    );
    for (final SrsDeckSummary s in <SrsDeckSummary>[
      row(pending: true, scheduled: true),
      row(pending: false, scheduled: true, eligible: 1130),
      row(pending: false, scheduled: false),
    ]) {
      final SrsDeckSummary back = SrsRemoteWire.summaryFrom(
        jsonDecode(jsonEncode(SrsRemoteWire.summary(s))),
        tree,
      )!;
      expect(back.rwkvPending, s.rwkvPending);
      expect(back.rwkvScheduled, s.rwkvScheduled);
      expect(back.reviewCount, s.reviewCount);
      expect(back.reviewEligible, s.reviewEligible);
    }
  });

  test('排队结果线格式往返保留「多久后又排得出」（wake，应用内反馈 LAk5vHGWUe）', () async {
    final SrsDbStore store = await openTestStore(
      profileUid: _uid,
      deviceId: 'wire',
      now: () => DateTime.utc(2026, 11, 1, 12).millisecondsSinceEpoch,
    );
    final SrsDeckTree tree = await store.deckTree();
    final SrsDeckSummary sum = (await store.deckSummary(store.defaultDeckId))!;
    for (final Duration? wake in <Duration?>[
      const Duration(seconds: 18),
      null,
    ]) {
      final SrsStudyState back = SrsRemoteWire.studyFrom(
        jsonDecode(
          jsonEncode(
            SrsRemoteWire.study(
              SrsStudyState(
                summary: sum,
                next: null,
                after: null,
                wakeIn: wake,
              ),
            ),
          ),
        ),
        tree,
      )!;
      expect(back.wakeIn, wake);
    }
  });

  test('握手回报主机支持的全部操作；别的回包不带', () async {
    final (_, SrsRemoteStoreService service, _) = await _setUp();
    final (int status, Map<String, Object?> hello) = await _route(
      service,
      <String, Object?>{'op': 'hello'},
    );
    expect(status, 200);
    expect(hello[kSrsRemoteOpsKey], SrsCollectionOp.wireNames);
    final (_, Map<String, Object?> other) = await _route(
      service,
      <String, Object?>{'op': 'dayContext', 'profile': _uid},
    );
    expect(other.containsKey(kSrsRemoteOpsKey), isFalse);
  });

  test('目录里的每个读操作主机都答得上来（分派、解请求、编回包一条龙）', () async {
    final (SrsDbStore store, SrsRemoteStoreService service, String deck) =
        await _setUp();
    final String card = (await store.studyState(deck))!.next!;
    final String note = (await store.cardRow(card))!.noteId;
    final String type = (await store.note(note))!.noteTypeId;
    final Map<SrsCollectionOp<Object?, Object?>, Map<String, Object?>> args =
        <SrsCollectionOp<Object?, Object?>, Map<String, Object?>>{
          SrsCollectionOp.deckSummary: <String, Object?>{'deck': deck},
          SrsCollectionOp.studyState: <String, Object?>{'deck': deck},
          SrsCollectionOp.cardRow: <String, Object?>{'card': card},
          SrsCollectionOp.cardRows: <String, Object?>{
            'cards': <String>[card],
          },
          SrsCollectionOp.cardsOfNote: <String, Object?>{'note': note},
          SrsCollectionOp.cardDetail: <String, Object?>{'card': card},
          SrsCollectionOp.renderCard: <String, Object?>{'card': card},
          SrsCollectionOp.preview: <String, Object?>{'card': card},
          SrsCollectionOp.notes: <String, Object?>{
            'ids': <String>[note],
          },
          SrsCollectionOp.noteTypeRefs: <String, Object?>{
            'ids': <String>[type],
          },
          SrsCollectionOp.noteTypeViews: <String, Object?>{
            'ids': <String>[type],
          },
          SrsCollectionOp.instantRecallAt: <String, Object?>{
            'cardId': card,
            'at': <int>[0],
          },
          SrsCollectionOp.history: <String, Object?>{'card': card},
          SrsCollectionOp.entityEdits: <String, Object?>{
            'kind': SrsEntityKind.note.wire,
            'id': note,
          },
          SrsCollectionOp.editHistory: <String, Object?>{
            'kind': SrsEntityKind.note.wire,
            'id': note,
          },
          SrsCollectionOp.previewNoteTypeChange: <String, Object?>{
            'notes': <String>[note],
            'target': type,
            'fieldMap': <String, Object?>{},
            'templateMap': <String, Object?>{},
          },
          SrsCollectionOp.canonicalIds: <String, Object?>{
            'ids': <String>[note],
          },
          SrsCollectionOp.noteIdsOfType: <String, Object?>{'type': type},
          SrsCollectionOp.sourceTypeOf: <String, Object?>{
            'ids': <String>[note],
          },
          SrsCollectionOp.noteStates: <String, Object?>{
            'ids': <String>[note],
          },
          SrsCollectionOp.browseCommand: <String, Object?>{
            'request': <String, Object?>{'op': SrsKernelOp.browseClose.wire},
          },
        };
    final SrsDeckTree tree = await store.deckTree();
    final Map<String, String> skeletons = <String, String>{};
    for (final SrsCollectionOp<Object?, Object?> op in SrsCollectionOp.values) {
      if (op.write) continue;
      final (int status, Map<String, Object?> body) = await _route(
        service,
        <String, Object?>{
          'profile': _uid,
          'op': op.wire,
          'args': args[op] ?? const <String, Object?>{},
        },
      );
      expect(status, 200, reason: '${op.name} → $body');
      // 回包经目录解得回来（两端同一份编解码）。
      op.decodeResult(body['result'], tree: op.needsTree ? tree : null);
      skeletons[op.wire] = _skeleton(body['result']);
    }
    // 回包骨架（线格式金样的另一半，srs_collection_ops_test.dart）：真主机每个读操作回包的键名与值类型。
    // 改了领域类型的 toJson 键名这里就红——那是换代（kSrsRemoteWireGeneration），不是随手改。
    expect(
      skeletons,
      _kReadSkeletons,
      reason: const JsonEncoder.withIndent('  ').convert(skeletons),
    );
  });

  test('回包骨架·写操作：回包形状由领域类型定的那几个', () async {
    final (SrsDbStore store, SrsRemoteStoreService service, String deck) =
        await _setUp();
    final String card = (await store.studyState(deck))!.next!;
    final String note = (await store.cardRow(card))!.noteId;
    int n = 0;
    Future<String> skeletonOf(String op, Map<String, Object?> args) async =>
        _skeleton(await _call(service, op, args, 'sk-${n++}'));
    final List<Object?> tagEdit = <Object?>[
      SrsEntityKind.note.wire,
      note,
      SrsFieldKeys.noteTags,
      <String>['sk'],
    ];
    final Object? undo = await _call(
      service,
      'editFieldsUndoable',
      <String, Object?>{
        'changes': <Object?>[tagEdit],
      },
      'sk-undoable',
    );
    expect(
      <String, String>{
        'answerAndStudy': await skeletonOf('answerAndStudy', <String, Object?>{
          'card': card,
          'rating': 3,
          'durationMs': 1000,
          'deck': deck,
        }),
        'resetCards': await skeletonOf('resetCards', <String, Object?>{
          'cards': <String>[card],
        }),
        'setDueDays': await skeletonOf('setDueDays', <String, Object?>{
          'days': <String, int>{card: 3},
        }),
        'editFields': await skeletonOf('editFields', <String, Object?>{
          'kind': SrsEntityKind.note.wire,
          'id': note,
          'values': <String, Object?>{
            SrsFieldKeys.noteTags: <String>['sk', 'a'],
          },
          'machine': false,
        }),
        'editFieldsBatch': await skeletonOf(
          'editFieldsBatch',
          <String, Object?>{
            'changes': <Object?>[
              <Object?>[
                SrsEntityKind.note.wire,
                note,
                SrsFieldKeys.noteTags,
                <String>['sk', 'b'],
              ],
            ],
          },
        ),
        'writeEdits': await skeletonOf('writeEdits', <String, Object?>{
          'specs': <Object?>[
            <Object?>[
              SrsEntityKind.note.wire,
              note,
              SrsFieldKeys.noteTags,
              <String>['sk', 'c'],
            ],
          ],
        }),
        // 期间别人动过那个键：撤不成，回包带「保留了现值」的那一项。
        'revertEdits': await skeletonOf('revertEdits', <String, Object?>{
          'undo': undo,
        }),
      },
      _kWriteSkeletons,
      reason: 'see _kWriteSkeletons',
    );
  });

  test('批量撤销日志、恢复默认参数', () async {
    final (SrsDbStore store, SrsRemoteStoreService service, String deck) =
        await _setUp();
    final String card = (await store.studyState(deck))!.next!;
    final SrsAnswerOutcome answered = await store.answerAndStudy(card, 3);
    expect(
      await _call(service, 'undoLogs', <String, Object?>{
        'logs': <Object?>[
          <Object?>[card, answered.log.id],
        ],
      }, 'undo-logs-1'),
      0,
    );
    expect((await store.cardRow(card))!.lastLogId, isNot(answered.log.id));
    // 形状不对的日志项 400，不进 store。
    final (int bad, _) = await _route(service, <String, Object?>{
      'profile': _uid,
      'op': 'undoLogs',
      'request': 'undo-logs-2',
      'args': <String, Object?>{
        'logs': <Object?>[
          <Object?>[card],
        ],
      },
    });
    expect(bad, 400);

    // 恢复默认参数会写下触发基线（一条牌组修改记录）。
    final int before = store.revision;
    await _call(service, 'resetDeckParams', <String, Object?>{
      'deck': deck,
    }, 'reset-params-1');
    final SrsDeckTree tree = await store.deckTree();
    final SrsDeckView owner = tree.paramsOwner(deck);
    expect(owner.paramSetFor(owner.localAlgorithm.memoryAlgorithm), isNull);
    expect(store.revision, greaterThan(before));
    final (int missing, _) = await _route(service, <String, Object?>{
      'profile': _uid,
      'op': 'resetDeckParams',
      'request': 'reset-params-2',
      'args': <String, Object?>{'deck': 'no-such-deck'},
    });
    expect(missing, 400);
  });

  test('握手回包带主机的修订号、牌组树标签、时钟与排程能力', () async {
    final (SrsDbStore store, SrsRemoteStoreService service, _) = await _setUp();
    final (int status, Map<String, Object?> body) = await _route(
      service,
      <String, Object?>{'op': 'hello'},
    );
    expect(status, 200);
    expect(body['profile'], _uid);
    expect(body['rev'], store.revision);
    expect(body['fp'], store.contentFingerprint);
    // 第 4 代给旧客户端留的 `sched` 键随换代删了（那一代的客户端已被代号 426 拒在门外）。
    expect(body.containsKey('sched'), isFalse);
    expect(body['tt'], isA<String>());
    expect(body['now'], isA<int>());
    // V2：集合与根上内置实体的规范 ID 随信封给，客户端不派生。
    expect(body['col'], store.sync2Collection);
    expect(body['col'], isNotNull);
    final SrsRemoteEnvelope env = SrsRemoteWire.envelopeFrom(body);
    expect(env.collection, store.sync2Collection);
    expect(env.roots, (
      defaultDeck: store.defaultDeckId,
      lapis: store.lapisNoteTypeId,
      fushiCard: store.fushiCardNoteTypeId,
    ));
  });

  test('线格式还原的视图与主机上读到的相同', () async {
    final (SrsDbStore store, SrsRemoteStoreService service, String deck) =
        await _setUp();
    final String cardId = (await store.studyState(deck))!.next!;
    final SrsCardDetail host = (await store.cardDetail(cardId))!;

    // 牌组树。
    final Object? treeWire = await _call(service, 'deckTree');
    // 搬的就是主机内核读命令给的那一批视图（线格式往返后逐字节相同）。
    expect(
      jsonEncode(treeWire),
      jsonEncode(<Object?>[
        for (final SrsKernelView v in await store.kernelDeckViews())
          SrsRemoteWire.kernelView(v),
      ]),
    );
    final SrsDeckTree tree = SrsRemoteWire.deckTreeFrom(
      SrsRemoteWire.kernelViewsFrom(treeWire),
    );
    final SrsDeckTree hostTree = await store.deckTree();
    expect(
      <String>[for (final SrsDeckView d in tree.decks) '${d.id}:${d.name}']
        ..sort(),
      <String>[for (final SrsDeckView d in hostTree.decks) '${d.id}:${d.name}']
        ..sort(),
    );

    // 卡片详情：卡片行 + 笔记源 + 笔记类型引用。
    final Map<String, Object?> detail =
        ((await _call(service, 'cardDetail', <String, Object?>{
                  'card': cardId,
                }))!
                as Map)
            .cast<String, Object?>();
    final SrsCardCacheRow row = SrsRemoteWire.cardRowFrom(detail['card'])!;
    expect(row, host.card);
    final SrsNoteView note = SrsRemoteWire.notesFrom(<SrsKernelView>[
      SrsRemoteWire.kernelViewFrom(detail['note']),
    ]).single;
    expect(note.fields, host.note.fields);
    expect(note.tags, host.note.tags);
    expect(note.edits.keys.toSet(), host.note.edits.keys.toSet());
    expect(detail['tpl'], host.template?.id);
    expect(detail['deckName'], host.deckName);

    final Map<String, Object?> ref = (detail['type']! as Map)
        .cast<String, Object?>();
    // 笔记类型视图：引用里的版本标签取自主机内核的 entity_views，视图取自内核读命令；内置类型的代码默认值
    // 由主机内核填好（客户端不再按信封的根 ID 自己物化）。
    expect(
      ref['tag'],
      (await store.entityViews(
        SrsEntityKind.noteType,
        ids: <String>[ref['id']! as String],
      )).single.tag,
    );
    final SrsNoteTypeView type = SrsRemoteWire.noteTypesFrom(
      SrsRemoteWire.kernelViewsFrom(
        await _call(service, 'noteTypeViews', <String, Object?>{
          'ids': <String>[ref['id']! as String],
        }),
      ),
    ).single;
    String shape(SrsNoteTypeView t) => <String>[
      for (final SrsFieldDef f in t.fields) '${f.id}:${f.name}',
      for (final SrsTemplateDef d in t.templates) '${d.id}${d.front}${d.back}',
    ].join('|');
    final SrsNoteTypeView lapis = SrsRemoteWire.noteTypesFrom(
      SrsRemoteWire.kernelViewsFrom(
        await _call(service, 'noteTypeViews', <String, Object?>{
          'ids': <String>[store.lapisNoteTypeId],
        }),
      ),
    ).single;
    final SrsNoteTypeView hostLapis = (await store.noteTypes()).firstWhere(
      (SrsNoteTypeView t) => t.id == store.lapisNoteTypeId,
    );
    expect(lapis.fields, isNotEmpty);
    expect(shape(lapis), shape(hostLapis));
    expect(type.name, host.noteType.name);
    expect(type.css, host.noteType.css);
    expect(type.builtinKey, host.noteType.builtinKey);
    expect(
      <String>[
        for (final SrsTemplateDef t in type.templates)
          '${t.id}${t.front}${t.back}',
      ],
      <String>[
        for (final SrsTemplateDef t in host.noteType.templates)
          '${t.id}${t.front}${t.back}',
      ],
    );

    // 渲染 / 预览 / 牌组行 / 排队。
    final SrsRenderedCard rendered = SrsRemoteWire.renderedFrom(
      await _call(service, 'renderCard', <String, Object?>{'card': cardId}),
    )!;
    final SrsRenderedCard hostRendered = (await store.renderCard(cardId))!;
    expect(rendered.question, hostRendered.question);
    expect(rendered.answer, hostRendered.answer);
    expect(rendered.css, hostRendered.css);
    expect(rendered.fields, hostRendered.fields);
    expect(rendered.mediaAliases, hostRendered.mediaAliases);

    final SrsAnswerPreview preview = SrsRemoteWire.previewFrom(
      await _call(service, 'preview', <String, Object?>{'card': cardId}),
    );
    final SrsAnswerPreview hostPreview = await store.preview(cardId);
    // 测试时钟每读一次走 1 秒：两次预览的「此刻」不同，到期按相对此刻比。
    for (int r = 1; r <= 4; r++) {
      final SrsScheduleResult got = preview.plan[r];
      final SrsScheduleResult want = hostPreview.plan[r];
      int? rel(int? at, int now) => at == null ? null : at - now;
      expect(rel(got.dueAt, preview.nowMs), rel(want.dueAt, hostPreview.nowMs));
      expect(got.queue, want.queue);
      expect(got.memory?.toJson(), want.memory?.toJson());
      expect(got.reps, want.reps);
    }
    expect(preview.algorithm, hostPreview.algorithm);

    final SrsStudyState study = SrsRemoteWire.studyFrom(
      await _call(service, 'studyState', <String, Object?>{'deck': deck}),
      tree,
    )!;
    final SrsStudyState hostStudy = (await store.studyState(deck))!;
    expect(study.next, hostStudy.next);
    expect(study.after, hostStudy.after);
    expect(study.summary.deck.id, hostStudy.summary.deck.id);
    expect(study.summary.newCount, hostStudy.summary.newCount);
    expect(study.summary.reviewCount, hostStudy.summary.reviewCount);
    expect(
      study.summary.newBudget.allowed,
      hostStudy.summary.newBudget.allowed,
    );

    // 历史（有日志的卡）。
    final SrsCardHistory hostHistory = await store.history(cardId);
    final SrsCardHistory history = SrsCardHistory.fromWire(
      ((await _call(service, 'history', <String, Object?>{'card': cardId}))!
              as Map)
          .cast<String, Object?>(),
    );
    expect(
      <String>[for (final SrsReviewLog l in history.all) l.id],
      <String>[for (final SrsReviewLog l in hostHistory.all) l.id],
    );
    expect(
      <String>[for (final SrsReviewLog l in history.effective) l.id],
      <String>[for (final SrsReviewLog l in hostHistory.effective) l.id],
    );
    expect(history.lastEffective?.id, hostHistory.lastEffective?.id);
    expect(history.state, hostHistory.state);
  });

  test('写操作同一请求 id 重发只执行一次，成功后通知主机', () async {
    int writes = 0;
    final (SrsDbStore store, SrsRemoteStoreService service, String deck) =
        await _setUp(onWrite: (String _) => writes++);
    final String cardId = (await store.studyState(deck))!.next!;
    final int before = (await store.history(cardId)).all.length;
    final Map<String, Object?> args = <String, Object?>{
      'card': cardId,
      'rating': 3,
      'durationMs': 999999,
      'deck': deck,
    };
    final List<Object?> both = await Future.wait(<Future<Object?>>[
      _call(service, 'answerAndStudy', args, 'req-1'),
      _call(service, 'answerAndStudy', args, 'req-1'),
    ]);
    final Object? again = await _call(service, 'answerAndStudy', args, 'req-1');
    expect(jsonEncode(both[0]), jsonEncode(both[1]));
    expect(jsonEncode(again), jsonEncode(both[0]));
    final SrsCardHistory after = await store.history(cardId);
    expect(after.all.length, before + 1);
    final SrsReviewLog log = SrsRemoteWire.logFrom((again! as Map)['log']);
    expect(log.id, after.lastEffective!.id);
    // 日志存真实用时（不封 60 秒）；今日用时按单次封顶聚合。
    expect(log.durationMs, 999999);
    expect(after.lastEffective!.durationMs, 999999);
    expect(
      (await store.todayReviewSummary()).durationMs,
      kSrsMaxAnswerDurationMs,
    );
    await Future<void>.delayed(Duration.zero);
    expect(writes, 1, reason: '主机的库发了一条本机写入事件（宿主据此重读 / 推送）');

    // 写操作不带请求 id 不执行。
    final (int status, Map<String, Object?> body) = await _route(
      service,
      <String, Object?>{'profile': _uid, 'op': 'setFlag', 'args': args},
    );
    expect(status, 400);
    expect(body['error'], SrsRemoteStoreError.badRequest);
  });

  test('作答带基准：卡在主机上变了回 stale，不记日志', () async {
    final (SrsDbStore store, SrsRemoteStoreService service, String deck) =
        await _setUp();
    final String cardId = (await store.studyState(deck))!.next!;
    final String? base = (await store.cardRow(cardId))!.lastLogId;
    await store.answer(cardId, 4);
    final int before = (await store.history(cardId)).all.length;
    final (int status, Map<String, Object?> body) = await _route(
      service,
      <String, Object?>{
        'profile': _uid,
        'op': 'answerAndStudy',
        'request': 'r-stale',
        'args': <String, Object?>{
          'card': cardId,
          'rating': 1,
          'durationMs': 1000,
          'checkBase': true,
          'base': base,
        },
      },
    );
    expect(status, 409);
    expect(body['error'], SrsRemoteStoreError.stale);
    expect((await store.history(cardId)).all.length, before);
  });

  test('卡片操作与撤销经远程执行', () async {
    final (SrsDbStore store, SrsRemoteStoreService service, String deck) =
        await _setUp();
    final String cardId = (await store.studyState(deck))!.next!;
    await _call(service, 'setFlag', <String, Object?>{
      'card': cardId,
      'flag': 2,
    }, 'f1');
    await _call(service, 'setSuspended', <String, Object?>{
      'card': cardId,
      'value': true,
    }, 's1');
    SrsCardCacheRow row = (await store.cardRow(cardId))!;
    expect(row.flag, 2);
    expect(row.suspended, isTrue);
    await _call(service, 'setSuspended', <String, Object?>{
      'card': cardId,
      'value': false,
    }, 's2');

    final Map<String, Object?> out =
        ((await _call(service, 'answerAndStudy', <String, Object?>{
                  'card': cardId,
                  'rating': 1,
                  'durationMs': 1000,
                }, 'a1'))!
                as Map)
            .cast<String, Object?>();
    final String logId = SrsRemoteWire.logFrom(out['log']).id;
    expect(
      await _call(service, 'undo', <String, Object?>{
        'card': cardId,
        'log': logId,
      }, 'u1'),
      isTrue,
    );
    row = (await store.cardRow(cardId))!;
    expect(row.suspended, isFalse);
    expect((await store.history(cardId)).lastEffective?.id, isNot(logId));
  });

  test('执行途中主机关了库（SrsCoreClosedException）：409 failed，不落成 500 internal', () async {
    // BUG-5724：Dart 侧已关从 StateError 改成 SrsCoreClosedException 后，`_run` 的 `on StateError` 接不到它。
    final (SrsDbStore store, SrsRemoteStoreService service, _) = await _setUp();
    await store.core.close();
    final (int status, Map<String, Object?> body) = await _route(
      service,
      <String, Object?>{'profile': _uid, 'op': 'deckTree'},
    );
    expect((status, body['error']), (409, SrsRemoteStoreError.failed));
  });

  test(
    '执行途中副本被换掉（SrsStoreRetiredException）：409 failed，不落成 500 internal',
    () async {
      final (SrsDbStore store, SrsRemoteStoreService service, String deck) =
          await _setUp();
      final String cardId = (await store.studyState(deck))!.next!;
      // 作废只拦写：读仍是换掉之前那份副本的内容。
      await store.retire(() async {});
      final (int status, Map<String, Object?> body) = await _route(
        service,
        <String, Object?>{
          'profile': _uid,
          'op': 'setFlag',
          'request': 'r-retired',
          'args': <String, Object?>{'card': cardId, 'flag': 2},
        },
      );
      expect((status, body['error']), (409, SrsRemoteStoreError.failed));
    },
  );

  test('错误码：配置变了、不认识的操作、参数不对、模块关着', () async {
    final (_, SrsRemoteStoreService service, _) = await _setUp();
    Future<(int, Object?)> err(Map<String, Object?> body) async {
      final (int status, Map<String, Object?> b) = await _route(service, body);
      return (status, b['error']);
    }

    expect(await err(<String, Object?>{'profile': 'other', 'op': 'hello'}), (
      409,
      SrsRemoteStoreError.profileChanged,
    ));
    expect(await err(<String, Object?>{'op': 'nope'}), (
      404,
      SrsRemoteStoreError.unknownOp,
    ));
    expect(
      await err(<String, Object?>{
        'op': 'cardRow',
        'args': <String, Object?>{'card': 3},
      }),
      (400, SrsRemoteStoreError.badRequest),
    );
    expect(
      await err(<String, Object?>{
        'profile': _uid,
        'op': 'answerAndStudy',
        'request': 'x',
        'args': <String, Object?>{
          'card': 'missing',
          'rating': 9,
          'durationMs': 0,
        },
      }),
      (400, SrsRemoteStoreError.failed),
    );

    final SrsRemoteStoreService off = SrsRemoteStoreService(
      readStore: () async => null,
      readMedia: (String name) async => null,
    );
    final (int offStatus, Map<String, Object?> offBody) = await _route(
      off,
      <String, Object?>{'op': 'hello'},
    );
    expect(offStatus, 503);
    expect(offBody['error'], SrsRemoteStoreError.unavailable);

    final shelf.Response media = await srsRemoteMedia(service, 'a.png');
    expect(media.statusCode, 200);
    expect(await media.read().expand((List<int> c) => c).toList(), <int>[
      1,
      2,
      3,
    ]);
  });

  test('写操作不带 profile 一律 400，不执行', () async {
    final (SrsDbStore store, SrsRemoteStoreService service, String deck) =
        await _setUp();
    final String cardId = (await store.studyState(deck))!.next!;
    final (int status, Map<String, Object?> body) = await _route(
      service,
      <String, Object?>{
        'op': 'setFlag',
        'request': 'no-profile',
        'args': <String, Object?>{'card': cardId, 'flag': 3},
      },
    );
    expect(status, 400);
    expect(body['error'], SrsRemoteStoreError.badRequest);
    expect((await store.cardRow(cardId))!.flag, isNot(3));
  });

  test('作答的基准核对与记日志在同一个写独占区：中途主机本机作答不会记两条', () async {
    final (SrsDbStore store, SrsRemoteStoreService service, String deck) =
        await _setUp();
    final String cardId = (await store.studyState(deck))!.next!;
    final String? base = (await store.cardRow(cardId))!.lastLogId;
    final int before = (await store.history(cardId)).all.length;
    // 主机本机占着写锁、还没提交作答时，远程作答已经发出。
    final Completer<void> gate = Completer<void>();
    final Future<void> local = store.runExclusive(() async {
      await gate.future;
      await store.answer(cardId, 4);
    });
    final Future<(int, Map<String, Object?>)> remote = _route(
      service,
      <String, Object?>{
        'profile': _uid,
        'op': 'answerAndStudy',
        'request': 'r-race',
        'args': <String, Object?>{
          'card': cardId,
          'rating': 1,
          'durationMs': 1000,
          'checkBase': true,
          'base': base,
        },
      },
    );
    // 让远程请求先跑到它的第一个等待点（修复前：已在锁外读完基准、正排队等记日志）。
    await Future<void>.delayed(const Duration(milliseconds: 100));
    gate.complete();
    await local;
    final (int status, Map<String, Object?> body) = await remote;
    expect(status, 409, reason: '$body');
    expect(body['error'], SrsRemoteStoreError.stale);
    expect((await store.history(cardId)).all.length, before + 1);
  });

  test('browseCommand 只放行浏览会话命令：seal_file / open_file / 改库命令一律拒绝', () async {
    final (SrsDbStore store, SrsRemoteStoreService service, _) = await _setUp();
    final Directory tmp = await Directory.systemTemp.createTemp('srs_remote_');
    addTearDown(() => tmp.delete(recursive: true));
    final File src = File('${tmp.path}/secret.txt')
      ..writeAsStringSync('secret');
    final String dst = '${tmp.path}/leak.bin';
    final List<Map<String, Object?>> forbidden = <Map<String, Object?>>[
      <String, Object?>{
        'op': 'seal_file',
        'key': List<int>.filled(32, 7),
        'name': 'leak.bin',
        'src': src.path,
        'dst': dst,
      },
      <String, Object?>{
        'op': 'open_file',
        'key': List<int>.filled(32, 7),
        'src': src.path,
        'dst': dst,
      },
      <String, Object?>{'op': 'apply'},
      <String, Object?>{'op': 'migrate'},
      <String, Object?>{'op': 'replay_all'},
      <String, Object?>{'op': 'status'},
      <String, Object?>{},
    ];
    for (final Map<String, Object?> request in forbidden) {
      final (int status, Map<String, Object?> body) = await _route(
        service,
        <String, Object?>{
          'profile': _uid,
          'op': 'browseCommand',
          'args': <String, Object?>{'request': request},
        },
      );
      expect(status, 400, reason: '${request['op']} → $body');
      expect(body['error'], SrsRemoteStoreError.badRequest);
      // 本机入口同一判据：这个入口不进写锁，不许被拿来绕开 sync2Command。入口收的是内核目录里的命令
      // （SrsKernelOp）：目录里没有的（已移除 / 缺 op）根本表达不出来，目录里有的不是浏览会话命令就拒绝。
      final SrsKernelOp? op = SrsKernelOp.tryParse(request['op']);
      if (op == null) continue;
      expect(
        () => store.browseCommand(
          op,
          <String, Object?>{...request}..remove('op'),
        ),
        throwsA(isA<ArgumentError>()),
        reason: '${request['op']}',
      );
    }
    expect(File(dst).existsSync(), isFalse);

    // 浏览会话命令照常可用。
    final Object? stats = await _call(
      service,
      'browseCommand',
      <String, Object?>{
        'request': <String, Object?>{'op': 'browse_stats'},
      },
    );
    expect(stats, isNotNull);
    await _call(service, 'browseCommand', <String, Object?>{
      'request': <String, Object?>{'op': 'browse_close'},
    });
  });
  // 回包 / 请求体不合契约：解码器抛带路径的 SrsRemoteWireError，不漏成 TypeError（客户端据此落成
  // bad_response，主机落成 400）。
  test('线格式解码不合契约一律抛带路径的 SrsRemoteWireError', () async {
    final SrsDbStore store = await openTestStore(
      profileUid: _uid,
      deviceId: 'wire',
      now: () => DateTime.utc(2026, 11, 1, 12).millisecondsSinceEpoch,
    );
    final SrsDeckTree tree = await store.deckTree();
    final Map<String, Object?> row = SrsRemoteWire.summary(
      (await store.deckSummaries()).first,
    );
    final List<(String, Object? Function())> cases =
        <(String, Object? Function())>[
          ('result', () => SrsRemoteWire.summariesFrom(5, tree)),
          (
            'result[0].n',
            () => SrsRemoteWire.summariesFrom(<Object?>[
              <String, Object?>{...row, 'n': 'x'},
            ], tree),
          ),
          (
            'result.b.why',
            () => SrsRemoteWire.summaryFrom(<String, Object?>{
              ...row,
              'b': <String, Object?>{
                ...(row['b']! as Map<String, Object?>),
                'why': 'nope',
              },
            }, tree),
          ),
          (
            'result.roll',
            () => SrsRemoteWire.dayContextFrom(<String, Object?>{'off': 60}),
          ),
          (
            'result.fields.x',
            () => SrsRemoteWire.renderedFrom(<String, Object?>{
              'q': '',
              'a': '',
              'css': '',
              'fields': <String, Object?>{'x': 1},
            }),
          ),
          (
            'result[0]',
            () => SrsRemoteWire.cardRowsFrom(<Object?>[
              <String, Object?>{'id': 3},
            ]),
          ),
          (
            'result.files[0]',
            () => SrsRemoteWire.sync2ResultFrom(<String, Object?>{
              'files': <Object?>[
                <Object?>['a', '!!'],
              ],
            }),
          ),
          (
            'result.items[0]',
            () => SrsRemoteWire.conflictsFrom(<String, Object?>{
              'edits': <String, Object?>{},
              'items': <Object?>[3],
            }),
          ),
          (
            'result.dropped',
            () => SrsRemoteWire.noteTypeChangeFrom(<String, Object?>{
              'from': <String, Object?>{'id': 'a', 'tag': 't'},
              'to': <String, Object?>{'id': 'b', 'tag': 't'},
              'linked': 0,
              'dropped': 'x',
            }),
          ),
          (
            'result',
            () => SrsRemoteWire.sourceTypeFrom(<String, Object?>{
              'type': <String, Object?>{'id': 'a', 'tag': 't'},
              'mixed': true,
            }),
          ),
          (
            'rev',
            () => SrsRemoteWire.envelopeFrom(<String, Object?>{'rev': '1'}),
          ),
          (
            'cache.tree',
            () => SrsRemoteWire.deckCacheFrom(<String, Object?>{'tree': 3}),
          ),
          ('result[1]', () => SrsRemoteWire.stringsFrom(<Object?>['a', 1])),
        ];
    for (final (String path, Object? Function() decode) in cases) {
      expect(
        decode,
        throwsA(
          isA<SrsRemoteWireError>().having(
            (SrsRemoteWireError e) => e.path,
            'path',
            path,
          ),
        ),
        reason: path,
      );
    }
  });

  test('牌组缓存格式往返：同一棵树、同一批牌组行', () async {
    final (SrsDbStore store, _, _) = await _setUp();
    final List<SrsDeckSummary> decks = await store.deckSummaries();
    final Map<String, Object?> cache = SrsRemoteWire.deckCache(
      await store.kernelDeckViews(),
      decks,
    );
    final List<SrsDeckSummary> back = SrsRemoteWire.deckCacheFrom(
      jsonDecode(jsonEncode(cache)),
    );
    expect(back.map((SrsDeckSummary d) => d.deck.id), <String>[
      for (final SrsDeckSummary d in decks) d.deck.id,
    ]);
    expect(back.map((SrsDeckSummary d) => d.deck.name), <String>[
      for (final SrsDeckSummary d in decks) d.deck.name,
    ]);
    expect(
      jsonEncode(<Object?>[
        for (final SrsDeckSummary d in back) SrsRemoteWire.summary(d),
      ]),
      jsonEncode(<Object?>[
        for (final SrsDeckSummary d in decks) SrsRemoteWire.summary(d),
      ]),
    );
  });

  test('请求体里经线格式解码的结构不合契约：400 bad_request，不执行', () async {
    int writes = 0;
    final (_, SrsRemoteStoreService service, _) = await _setUp(
      onWrite: (String _) => writes++,
    );
    for (final (String op, Map<String, Object?> args)
        in <(String, Map<String, Object?>)>[
          (
            'writeEdits',
            <String, Object?>{
              'specs': <Object?>[],
              'records': <Object?>[5],
            },
          ),
          (
            'editFieldsBatch',
            <String, Object?>{
              'changes': <Object?>[
                <Object?>['nope', 'id', 'k', 1],
              ],
            },
          ),
          (
            'studyState',
            <String, Object?>{
              'deck': 'd',
              'custom': <String, Object?>{'mode': 'nope', 'since': 0},
            },
          ),
        ]) {
      final (int status, Map<String, Object?> body) = await _route(
        service,
        <String, Object?>{
          'profile': _uid,
          'op': op,
          'args': args,
          'request': 'r-$op',
        },
      );
      expect(status, 400, reason: '$op → $body');
      expect(body['error'], SrsRemoteStoreError.badRequest, reason: op);
    }
    await Future<void>.delayed(Duration.zero);
    expect(writes, 0);
  });

  group('「今天」的时区取客户端设备（请求体 tz）', () {
    // 主机在 UTC+9、翻日 4 点；时钟可拨。
    late int clock;
    late SrsDbStore store;
    late SrsRemoteStoreService service;
    late String deck;
    setUp(() async {
      clock = DateTime.utc(2026, 11, 1, 18, 30).millisecondsSinceEpoch;
      store = await openTestStore(
        profileUid: _uid,
        deviceId: 'host',
        now: () => clock,
        localOffsetMin: () => 540,
      );
      await importAnkiPackage(
        store: store,
        bytes: benchApkg(6),
        storeMedia: (String name, Uint8List b, String _) async => name,
        options: kFullOptions,
        zstdDecompress: (Uint8List b) => null,
      );
      service = SrsRemoteStoreService(
        readStore: () async => store,
        readMedia: (String name) async => null,
      );
      deck = (await store.deckSummaries())
          .where((SrsDeckSummary d) => d.totalCards > 0)
          .first
          .deck
          .id;
    });

    Future<(int, Map<String, Object?>)> callTz(
      String op,
      Object? tz, {
      Map<String, Object?> args = const <String, Object?>{},
      String? request,
    }) => _route(service, <String, Object?>{
      'profile': _uid,
      'op': op,
      'args': args,
      'request': ?request,
      kSrsRemoteDeviceOffsetKey: ?tz,
    });

    Future<SrsDayContext> dayOf(Object? tz) async {
      final (int status, Map<String, Object?> body) = await callTz(
        'dayContext',
        tz,
      );
      expect(status, 200, reason: '$body');
      return SrsRemoteWire.dayContextFrom(body['result']);
    }

    Future<int> todayCount(Object? tz) async {
      final (int status, Map<String, Object?> body) = await callTz(
        'todayReviewSummary',
        tz,
      );
      expect(status, 200, reason: '$body');
      return SrsRemoteWire.todayReviewsFrom(body['result']).count;
    }

    test('新客户端带偏移：这次调用按它算日界；翻日时刻与主机本机调用不变', () async {
      final SrsDayContext day = await dayOf(-300);
      expect(day.utcOffsetMin, -300);
      expect(day.rolloverHour, 4);
      expect((await store.dayContext()).utcOffsetMin, 540, reason: '只作用于那次调用');
    });

    test('旧客户端不带偏移：按主机偏移算（与旧协议一致）', () async {
      expect((await dayOf(null)).utcOffsetMin, 540);
    });

    test('越界偏移当没带、按主机偏移算；不是整数回 400 不执行', () async {
      expect((await dayOf(kSrsRemoteDeviceOffsetMinMax + 1)).utcOffsetMin, 540);
      expect((await dayOf(kSrsRemoteDeviceOffsetMinMin - 1)).utcOffsetMin, 540);
      expect((await dayOf(kSrsRemoteDeviceOffsetMinMax)).utcOffsetMin, 840);
      expect((await dayOf(kSrsRemoteDeviceOffsetMinMin)).utcOffsetMin, -720);
      for (final Object bad in <Object>['0', 60.5, true]) {
        final (int status, Map<String, Object?> body) = await callTz(
          'dayContext',
          bad,
        );
        expect(status, 400, reason: '$bad');
        expect(body['error'], SrsRemoteStoreError.badRequest);
      }
    });

    test('不认识的顶层键一律忽略（旧主机收到 tz 即如此）', () async {
      final (int status, Map<String, Object?> body) = await _route(
        service,
        <String, Object?>{'profile': _uid, 'op': 'dayContext', 'tzFuture': 'x'},
      );
      expect(status, 200);
      expect(SrsRemoteWire.dayContextFrom(body['result']).utcOffsetMin, 540);
    });

    test('作答与今日计数按客户端的「今天」：跨过主机的翻日时刻、没跨过客户端的', () async {
      final String card = (await store.studyState(deck))!.next!;
      // 18:30 UTC：主机 UTC+9 是次日 03:30（还没到翻日 4 点），客户端 UTC+0 是当天 18:30。
      final (int status, Map<String, Object?> body) = await callTz(
        'answerAndStudy',
        0,
        args: <String, Object?>{
          'card': card,
          'rating': 3,
          'durationMs': 1000,
          'deck': deck,
        },
        request: 'tz-answer',
      );
      expect(status, 200, reason: '$body');
      final SrsReviewLog log = SrsRemoteWire.logFrom(
        (body['result']! as Map)['log'],
      );
      expect(log.utcOffsetMin, 0, reason: '日志记下的是作答设备的偏移');
      expect(log.dayRolloverHour, 4);

      // 一小时后（19:30 UTC）：主机已翻到下一天，客户端还在同一天。
      clock += const Duration(hours: 1).inMilliseconds;
      expect(await todayCount(null), 0, reason: '旧客户端：主机的今天');
      expect(await todayCount(0), 1, reason: '新客户端：客户端的今天');
    });
  });

  group('一台主机提供几份 profile（无头服务端：一门语言一份）', () {
    const String other = '01928c3e-0000-7000-8000-0000000b0b02';

    test('握手列出提供的 profile，点名的 uid 读那一份；不提供的 uid 回 profile_changed', () async {
      final (SrsDbStore a, _, _) = await _setUp();
      final SrsDbStore b = await openTestStore(
        profileUid: other,
        deviceId: 'host',
        now: () => DateTime.utc(2026, 11, 1, 12).millisecondsSinceEpoch,
      );
      final Map<String, SrsDbStore> served = <String, SrsDbStore>{
        _uid: a,
        other: b,
      };
      final SrsRemoteStoreService service = SrsRemoteStoreService(
        readStore: () async => a,
        readProfile: (String uid) async => served[uid],
        profiles: () async => const <SrsRemoteServedProfile>[
          SrsRemoteServedProfile(uid: _uid, name: 'Japanese', notes: 6),
          SrsRemoteServedProfile(uid: other, name: 'Chinese'),
        ],
        readMedia: (String name) async => null,
      );

      final (int s0, Map<String, Object?> hello) = await _route(
        service,
        <String, Object?>{'op': 'hello'},
      );
      expect(s0, 200);
      expect(hello['profile'], _uid, reason: '不点名 = 默认 profile');
      expect(
        (hello['profiles']! as List<Object?>)
            .map(
              (Object? e) => SrsRemoteServedProfile.fromJson(
                (e! as Map).cast<String, Object?>(),
              ).uid,
            )
            .toList(),
        <String>[_uid, other],
      );

      final (int s1, Map<String, Object?> helloB) = await _route(
        service,
        <String, Object?>{'op': 'hello', 'profile': other},
      );
      expect(s1, 200);
      expect(helloB['profile'], other);

      // 牌组树缓存按 profile 分开：A 的树不会被当成 B 的回出去。
      final (_, Map<String, Object?> treeA) = await _route(
        service,
        <String, Object?>{'op': 'deckSummaries', 'profile': _uid},
      );
      final (_, Map<String, Object?> treeB) = await _route(
        service,
        <String, Object?>{'op': 'deckSummaries', 'profile': other},
      );
      expect(treeA['tt'], isNot(treeB['tt']));
      expect(
        (treeA['result']! as List<Object?>).length,
        greaterThan((treeB['result']! as List<Object?>).length),
      );

      final (int s2, Map<String, Object?> gone) = await _route(
        service,
        <String, Object?>{
          'op': 'hello',
          'profile': '01928c3e-0000-7000-8000-00000000dead',
        },
      );
      expect((s2, gone['error']), (409, SrsRemoteStoreError.profileChanged));
    });

    test('桌面 host（不给 profiles）握手不带 profiles 字段', () async {
      final (_, SrsRemoteStoreService service, _) = await _setUp();
      final (_, Map<String, Object?> hello) = await _route(
        service,
        <String, Object?>{'op': 'hello'},
      );
      expect(hello.containsKey('profiles'), isFalse);
    });
  });

  group('V2 协商、规范 ID 与白名单（G10-2）', () {
    test('V1 端点（旧客户端）一律 426 upgrade_required，不碰库', () async {
      final (SrsDbStore store, SrsRemoteStoreService service, String deck) =
          await _setUp();
      final String cardId = (await store.studyState(deck))!.next!;
      final int rev = store.revision;
      final (
        int status,
        Map<String, Object?> body,
      ) = await SrsLegacyRemoteWire.v1ClientCall(service, <String, Object?>{
        'profile': _uid,
        'op': 'setFlag',
        'request': 'v1',
        'args': <String, Object?>{'card': cardId, 'flag': 4},
      });
      expect(
        (status, body['error']),
        (426, SrsRemoteStoreError.upgradeRequired),
      );
      final shelf.Response media = await SrsLegacyRemoteWire.v1ClientMedia(
        service,
        'a.png',
      );
      expect(media.statusCode, 426);
      expect(store.revision, rev);
      expect((await store.cardRow(cardId))!.flag, isNot(4));
    });

    test('V2 请求的代号不对（缺、类型不对、别的代）：426，不执行', () async {
      final (SrsDbStore store, SrsRemoteStoreService service, String deck) =
          await _setUp();
      final String cardId = (await store.studyState(deck))!.next!;
      // 缺键（omit）、JSON null、别的代、类型不对。
      for (final (Object? g, bool omit) in <(Object?, bool)>[
        (null, true),
        (null, false),
        (3, false),
        (4, false),
        (6, false),
        ('5', false),
        (5.0, false),
      ]) {
        final (
          int status,
          Map<String, Object?> body,
        ) = await SrsLegacyRemoteWire.oldClientCall(
          service,
          <String, Object?>{
            'profile': _uid,
            'op': 'setFlag',
            'request': 'g-$g-$omit',
            'args': <String, Object?>{'card': cardId, 'flag': 5},
          },
          generation: g,
          omitGeneration: omit,
        );
        expect(
          (status, body['error']),
          (426, SrsRemoteStoreError.upgradeRequired),
          reason: 'g = $g（omit = $omit）',
        );
      }
      expect((await store.cardRow(cardId))!.flag, isNot(5));
    });

    test('canonicalIds 问主机的内核：派生的内置 ID 归到信封里的规范 ID', () async {
      final (SrsDbStore store, SrsRemoteStoreService service, _) =
          await _setUp();
      final SrsKernelIds derived = store.kernelIds;
      final List<String> got = SrsRemoteWire.stringsFrom(
        await _call(service, 'canonicalIds', <String, Object?>{
          'ids': <String>[derived.defaultDeck, 'not-an-id'],
        }),
      );
      expect(got, <String>[store.defaultDeckId, 'not-an-id']);
      final (int status, Map<String, Object?> body) = await _route(
        service,
        <String, Object?>{
          'profile': _uid,
          'op': 'canonicalIds',
          'args': <String, Object?>{
            'ids': List<String>.filled(kSrsEntityViewsBatchMax + 1, 'x'),
          },
        },
      );
      expect((status, body['error']), (400, SrsRemoteStoreError.badRequest));
    });

    test('notes 一次至多 kSrsNoteViewsMax 条（BUG-6013）；noteStates 与本机同值', () async {
      final (SrsDbStore store, SrsRemoteStoreService service, _) =
          await _setUp();
      final (int status, Map<String, Object?> body) = await _route(
        service,
        <String, Object?>{
          'profile': _uid,
          'op': 'notes',
          'args': <String, Object?>{
            'ids': <String>[for (int i = 0; i <= kSrsNoteViewsMax; i++) 'n$i'],
          },
        },
      );
      expect((status, body['error']), (400, SrsRemoteStoreError.badRequest));
      final List<String> ids = (await store.entityIds(
        SrsEntityKind.note,
      )).toList();
      expect(ids, isNotEmpty);
      final Map<String, SrsNoteState> remote = SrsRemoteWire.noteStatesFrom(
        await _call(service, 'noteStates', <String, Object?>{
          'ids': <String>[...ids, 'no-such-note'],
        }),
      );
      final Map<String, SrsNoteState> local = await store.noteStates(ids);
      expect(remote.keys.toSet(), local.keys.toSet());
      for (final String id in ids) {
        expect(remote[id]!.tags, local[id]!.tags);
        expect(remote[id]!.noteTypeId, local[id]!.noteTypeId);
        expect(remote[id]!.deletedAt, local[id]!.deletedAt);
        expect(remote[id]!.createdAt, local[id]!.createdAt);
      }
    });

    test('写操作带的集合与主机此刻的不同：409 profile_changed，不执行', () async {
      final (SrsDbStore store, SrsRemoteStoreService service, String deck) =
          await _setUp();
      final String cardId = (await store.studyState(deck))!.next!;
      final (int status, Map<String, Object?> body) = await _route(
        service,
        <String, Object?>{
          'profile': _uid,
          'col': 'another-collection',
          'op': 'setFlag',
          'request': 'col-1',
          'args': <String, Object?>{'card': cardId, 'flag': 6},
        },
      );
      expect(
        (status, body['error']),
        (409, SrsRemoteStoreError.profileChanged),
      );
      expect((await store.cardRow(cardId))!.flag, isNot(6));
      // 带对的集合照常写。
      final (int ok, _) = await _route(service, <String, Object?>{
        'profile': _uid,
        'col': store.sync2Collection,
        'op': 'setFlag',
        'request': 'col-2',
        'args': <String, Object?>{'card': cardId, 'flag': 6},
      });
      expect(ok, 200);
      expect((await store.cardRow(cardId))!.flag, 6);
    });

    test('读操作带的集合与主机此刻的不同：同样 409 profile_changed（不让读悄悄换集合）', () async {
      final (SrsDbStore store, SrsRemoteStoreService service, String deck) =
          await _setUp();
      for (final String op in <String>['deckSummaries', 'deckTree']) {
        final (
          int status,
          Map<String, Object?> body,
        ) = await _route(service, <String, Object?>{
          'profile': _uid,
          'col': 'another-collection',
          'op': op,
          'args': const <String, Object?>{},
        });
        expect(
          (status, body['error']),
          (409, SrsRemoteStoreError.profileChanged),
          reason: op,
        );
      }
      // 带对的集合 / 握手（不带集合）照常读。
      final (
        int ok,
        Map<String, Object?> body,
      ) = await _route(service, <String, Object?>{
        'profile': _uid,
        'col': store.sync2Collection,
        'op': 'deckSummaries',
        'args': const <String, Object?>{},
      });
      expect(ok, 200);
      expect(body['col'], store.sync2Collection);
      expect(deck, isNotEmpty);
      final (int hello, _) = await _route(service, <String, Object?>{
        'op': 'hello',
        'args': const <String, Object?>{},
      });
      expect(hello, 200);
    });

    test('主机替远程发内核命令的闸门：白名单外的命令 400、不进 store', () async {
      final (SrsDbStore store, SrsRemoteStoreService _, String _) =
          await _setUp();
      for (final String op in <String>[
        'identity',
        'binding_set',
        'collection_join',
        'collection_adopt',
        'import_drafts',
        'export',
        'purge',
        'profile_purge',
        'apply',
        'seal_file',
        'open_file',
        'round',
      ]) {
        final int before = store.debugCoreCommands;
        await expectLater(
          srsRemoteKernelCommand(store, <String, Object?>{'op': op}),
          throwsA(
            isA<SrsRemoteStoreError>().having(
              (SrsRemoteStoreError e) => e.code,
              'code',
              SrsRemoteStoreError.badRequest,
            ),
          ),
          reason: op,
        );
        expect(store.debugCoreCommands, before, reason: '$op 不进 store');
      }
      // 白名单内的只读命令照常经它发出。
      final SrsSync2Result r = await srsRemoteKernelCommand(
        store,
        <String, Object?>{
          'op': 'canonical_ids',
          'ids': <String>[store.defaultDeckId],
        },
      );
      expect(r.map['ids'], <Object?>[store.defaultDeckId]);
    });

    test('syncConflicts 的修改记录按类批量取视图：内核命令数不随冲突实体数增长，内容与逐个取的相同', () async {
      int t = DateTime.utc(2026, 11, 1, 12).millisecondsSinceEpoch;
      final SrsMemoryLocationStore loc = SrsMemoryLocationStore();
      final SrsDbStore a = await openTestStore(
        profileUid: _uid,
        deviceId: 'a',
        now: () => t,
      );
      final SrsDbStore b = await openTestStore(
        profileUid: _uid,
        deviceId: 'b',
        now: () => t,
      );
      Future<void> syncAll() async {
        for (int round = 0; round < 3; round++) {
          for (final SrsDbStore s in <SrsDbStore>[a, b]) {
            await srsSync2Round(
              host: s,
              location: loc,
              locationId: 'test',
              nowMs: () => t,
            );
          }
        }
      }

      final List<String> cards = <String>[];
      for (int i = 0; i < 5; i++) {
        final String note = await a.createNote(
          noteTypeId: a.lapisNoteTypeId,
          fieldsById: <String, String>{
            srsLapisFieldId(_uid, 'Expression'): '猫$i',
          },
        );
        cards.add((await a.cardsOfNote(note)).single.id);
      }
      await syncAll();
      Future<void> conflict(Iterable<String> ids) async {
        for (final String c in ids) {
          await a.setSuspended(c, true);
        }
        t += 1000;
        for (final String c in ids) {
          await b.setSuspended(c, false);
        }
        await syncAll();
      }

      final SrsRemoteStoreService service = SrsRemoteStoreService(
        readStore: () async => a,
        readMedia: (String _) async => null,
      );
      Future<(int, Map<String, Object?>)> conflicts() async {
        final int before = a.debugCoreCommands;
        final Map<String, Object?> r =
            (await _call(service, 'syncConflicts'))! as Map<String, Object?>;
        return (a.debugCoreCommands - before, r);
      }

      await conflict(cards.take(2));
      final (int two, Map<String, Object?> r2) = await conflicts();
      expect(r2['items'], hasLength(2));
      await conflict(cards.skip(2));
      final (int five, Map<String, Object?> r5) = await conflicts();
      expect(r5['items'], hasLength(5));
      expect(five, two, reason: '每类一次 entity_views，不按冲突实体逐个取');
      final Map<String, Object?> edits = r5['edits']! as Map<String, Object?>;
      for (final String c in cards) {
        expect(
          edits['${SrsEntityKind.card.wire}/$c'],
          await _call(service, 'entityEdits', <String, Object?>{
            'kind': SrsEntityKind.card.wire,
            'id': c,
          }),
          reason: c,
        );
      }
    });

    test('白名单：身份 / 绑定 / 导入导出 / 清除 / 同步类命令没有任何远程入口', () async {
      final (SrsDbStore store, SrsRemoteStoreService service, String deck) =
          await _setUp();
      const List<String> forbidden = <String>[
        'identity',
        'binding_set',
        'collection_join',
        'collection_salts_add',
        'collection_adopt',
        'import',
        'export',
        'purge',
        'profile_purge',
        'profile_merge_commit',
        'ingest',
        'outbox',
        'rotate',
        'retire',
        'apply',
        // 移除位置在库文件里每一个集合上都忘（位置配置是设备级的，不按发命令的 profile 收窄）：只能由本机调度器的
        // 待忘清单发，远程客户端不能借它清掉主机上别的 profile 的同步状态。
        'location_forget',
        'seal_file',
        'open_file',
        'sync2Command',
      ];
      for (final String op in forbidden) {
        expect(SrsCollectionOp.wireNames, isNot(contains(op)));
        expect(SrsCollectionOp.tryParse(op), isNull);
        expect(
          SrsKernelOp.tryParse(op)?.policy.remote ?? false,
          isFalse,
          reason: op,
        );
        final (int status, Map<String, Object?> body) = await _route(
          service,
          <String, Object?>{
            'profile': _uid,
            'op': op,
            'request': 'w-$op',
            'args': <String, Object?>{'profile': _uid},
          },
        );
        expect(
          (status, body['error']),
          (404, SrsRemoteStoreError.unknownOp),
          reason: op,
        );
        // 经浏览入口夹带也不行。
        final (int bs, Map<String, Object?> bb) = await _route(
          service,
          <String, Object?>{
            'profile': _uid,
            'op': 'browseCommand',
            'args': <String, Object?>{
              'request': <String, Object?>{'op': op},
            },
          },
        );
        expect(
          (bs, bb['error']),
          (400, SrsRemoteStoreError.badRequest),
          reason: 'browseCommand($op)',
        );
      }
      final int rev = store.revision;
      // profile 级设置实体（翻日时刻等）远程不开：编辑、修改历史、编辑规格都拒绝。
      final String cardId = (await store.studyState(deck))!.next!;
      for (final (String op, Map<String, Object?> args)
          in <(String, Map<String, Object?>)>[
            (
              'editFields',
              <String, Object?>{
                'kind': SrsEntityKind.profile.wire,
                'id': _uid,
                'values': <String, Object?>{'dayRolloverHour': 9},
              },
            ),
            (
              'editFieldsBatch',
              <String, Object?>{
                'changes': <Object?>[
                  <Object?>[
                    SrsEntityKind.profile.wire,
                    _uid,
                    'dayRolloverHour',
                    9,
                  ],
                ],
              },
            ),
            (
              'writeEdits',
              <String, Object?>{
                'specs': <Object?>[
                  <Object?>[
                    SrsEntityKind.profile.wire,
                    _uid,
                    'dayRolloverHour',
                    9,
                  ],
                ],
              },
            ),
            // 身份记录（任意种类的实体定义）远程不收。
            (
              'writeEdits',
              <String, Object?>{
                'specs': <Object?>[],
                'records': <Object?>[
                  <String, Object?>{'kind': 'deck', 'id': 'x', 'payload': {}},
                ],
              },
            ),
            (
              'editHistory',
              <String, Object?>{'kind': SrsEntityKind.profile.wire, 'id': _uid},
            ),
          ]) {
        final (int status, Map<String, Object?> body) = await _route(
          service,
          <String, Object?>{
            'profile': _uid,
            'op': op,
            'request': 'p-$op-${args.length}',
            'args': args,
          },
        );
        expect(
          (status, body['error']),
          (400, SrsRemoteStoreError.badRequest),
          reason: '$op $args',
        );
      }
      expect(store.revision, rev);
      // 复习需要的读与作答照常可用。
      await _call(service, 'answerAndStudy', <String, Object?>{
        'card': cardId,
        'rating': 3,
        'durationMs': 1000,
      }, 'ok-answer');
      expect((await store.history(cardId)).all, isNotEmpty);
    });
  });
}
