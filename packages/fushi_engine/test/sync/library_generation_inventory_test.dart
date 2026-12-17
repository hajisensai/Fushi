import 'dart:io';

import 'package:test/test.dart';

/// 库换代（`lib/sync/library_generation.dart`）的盘点与守卫。
///
/// 互联 host 起来之后宿主的库会换代，host 不随之重建。凡是**从库派生、跨请求存活**的状态都必须按连接
/// 身份建与失效——以前逐个缓存补「换代通知」，第三个缓存（合集清单报文体）就漏了。这里把装配类上每一个
/// 会跨请求存活的状态字段都登记一次：
///
/// - [_bound]：包在 `LibraryBound` 里，只能经 `.value` 取到，连接一换就收掉重建（守卫同时核对声明类型
///   真的是 `LibraryBound<…>`）；
/// - [_tagged]：表里每一项记着建它时的连接身份，读之前把别代的摘掉（流票）；
/// - 其余写明「为什么与库无关」。
///
/// 「装配类」= 标了 `@hostAssembly` 的类（server、互联运行时、库服务与各模块……）；「跨请求存活的状态
/// 字段」= 非 final 的实例字段，或带初始化式的实例字段（装配期注入、构造器里赋值的 final 依赖不算）。
/// 新增这样一个字段不登记即红：写它的人必须先回答「它从库派生吗」。
///
/// 另：表写入订阅（`tableUpdates`）在互联 host 一侧只许出现在登记过的地方——订阅挂在哪条连接上，
/// 就必须随那条连接一起收掉。
const String _bound = '按连接身份：LibraryBound';
const String _tagged = '按连接身份：每项记签发时的连接';

/// 类名 → 字段名 → 归类。
const Map<String, Map<String, String>> _inventory =
    <String, Map<String, String>>{
      'FushiSyncServer': <String, String>{
        '_injectedModules': '与库无关：装配带进来的模块（构造参数的 host 槽位），构造时定型、拼进端点表',
        '_musicModule':
            '与库无关：音乐库模块实例（构造参数的 host 槽位），构造时定型、拼进端点表；流媒体出票按它的临时读票选解析器',
        '_modules': '与库无关：端点表，构造时定型',
        '_features': '与库无关：各功能的装没装声明，读装配',
        '_peerPopupDictionaryCss': '与库无关：按宿主交来的词典样式 map 的身份复用（词典集合一换 map 就换）',
        '_videoFingerprintWarmStart': '与库无关：预热定时器，随起停',
        '_videoFingerprintWarmer': '与库无关：预热器每轮现列视频；指纹按路径 + 大小 + 修改时间缓存',
        '_videoFingerprintWork': '与库无关：在途指纹计算的登记，停机时等它们',
        '_videoFingerprintCancel': '与库无关：本次运行的取消信号',
        '_videoFingerprintsClosed': '与库无关：停机闸',
        '_audioTokens': '与库无关：单词音频 token，来自查词结果，不是库里的对象',
        '_lookupRoutes': '与库无关：查词 / 制卡端点的 handler',
        '_mediaStreams': _tagged,
        '_transcodeSegments': '与库无关：键是流票，票被摘掉连同它的段一起清（流票按连接身份失效）',
        '_transcodePrefetches': '与库无关：按流票分组，票被摘掉即取消',
        '_transcodePrefetchRuns': '与库无关：在途预取的完成信号',
        '_sourceBitrateCache': '与库无关：键是文件路径 + 大小 + 修改时间',
        '_discShares': _bound,
        '_davWriteChain': '与库无关：WebDAV 按路径串行闸门',
        '_pairSessions': '与库无关：进行中的配对会话（内存态）',
        '_pinRateLimiter': '与库无关：PIN 爆破限速',
        '_pinBudgets': '与库无关：PIN 失败预算',
        '_server': '与库无关：监听句柄',
        '_aiRelayService': '与库无关：AI 中继，按请求现读本机 AI 设置',
        '_hostUpdateNonces': '与库无关：远程更新的一次性 nonce',
        '_pairTicket': '与库无关：一次性配对票据',
        '_pluginRelayTickets': '与库无关：插件中继的一次性票，按对端凭据签发',
        '_requestObserver': '与库无关：请求计数 / 日志观察者',
        '_inProcessHandler': '与库无关：进程内调用复用的 handler 链（路由读的都是现取的模块）',
        '_p2pServer': '与库无关：P2P 隧道的监听句柄',
        '_p2pStarting': '与库无关：P2P 监听启动中的 future',
        '_p2pPeerResolver': '与库无关：隧道端口 → 对端解析，随 startP2pListener 给',
        '_peerCredentials': _bound,
        '_exportCache': _bound,
        '_gateAuthority': '与库无关：判门时问 host 的口',
        'srsChanges': '与库无关：SRS 变更流（SRS 存储不随库换代）',
      },
      'InterconnectHostRuntime': <String, String>{
        '_server': '与库无关：接管的 server',
        '_peerNames': _bound,
        '_p2pAddresses': '与库无关：P2P 端点给的地址读取口',
        '_p2pAttachedTo': '与库无关：P2P 挂在哪台 server 上',
        '_p2pLastError': '与库无关：P2P 最近一次失败原因',
        '_p2pGeneration': '与库无关：P2P 对账的趟次（不是库的代）',
        '_p2pOps': '与库无关：P2P 对账串行链',
      },
      'LocalLibraryHostService': <String, String>{
        'modules': '与库无关：模块表，装配期定型；连接身份经它的 generation 现取',
      },
      'LocalLibrarySyncStateHost': <String, String>{
        '_collectionsBodyCache': _bound,
      },
      // 只存进度的记录（#5063）：每条连接一个收养器，换库时撤旧的（retire 关订阅）。
      'LocalProgressOnlyHost': <String, String>{'_adopter': _bound},
    };

String _read(String path) =>
    File(path).readAsStringSync().replaceAll('\r\n', '\n');

Iterable<File> _dartFiles(String dir) => Directory(dir)
    .listSync(recursive: true)
    .whereType<File>()
    .where((File f) => f.path.endsWith('.dart') && !f.path.endsWith('.g.dart'));

/// 去掉注释（整行 `//` 与行尾 `//`；字符串里的 `//`（URL）不受影响的粗略做法：只认前面是空白的）。
String _withoutComments(String source) => source
    .split('\n')
    .map((String l) {
      if (l.trimLeft().startsWith('//')) return '';
      final int at = l.indexOf(RegExp(r'\s//\s'));
      return at < 0 ? l : l.substring(0, at);
    })
    .join('\n');

/// [open] 处的 `{` 到与之配对的 `}` 之间的文本（字符串字面量里的括号不计）。
String _balancedBody(String source, int open) {
  int depth = 0;
  String? quote;
  for (int i = open; i < source.length; i++) {
    final String c = source[i];
    if (quote != null) {
      if (c == '\\') {
        i++;
      } else if (source.startsWith(quote, i)) {
        i += quote.length - 1;
        quote = null;
      }
      continue;
    }
    if (c == "'" || c == '"') {
      quote = source.startsWith(c * 3, i) ? c * 3 : c;
      i += quote.length - 1;
      continue;
    }
    if (c == '{') depth++;
    if (c == '}') {
      depth--;
      if (depth == 0) return source.substring(open + 1, i);
    }
  }
  fail('花括号没配上（下标 $open）');
}

/// 类体按第一层成员切开：成员在第一层的 `;` 或回到第一层的 `}` 处结束。
List<String> _members(String body) {
  final List<String> out = <String>[];
  final StringBuffer current = StringBuffer();
  int depth = 0;
  String? quote;
  for (int i = 0; i < body.length; i++) {
    final String c = body[i];
    current.write(c);
    if (quote != null) {
      if (c == '\\' && i + 1 < body.length) {
        current.write(body[++i]);
      } else if (body.startsWith(quote, i)) {
        if (quote.length > 1) {
          current.write(body.substring(i + 1, i + quote.length));
          i += quote.length - 1;
        }
        quote = null;
      }
      continue;
    }
    if (c == "'" || c == '"') {
      quote = body.startsWith(c * 3, i) ? c * 3 : c;
      if (quote.length > 1) {
        current.write(body.substring(i + 1, i + 3));
        i += 2;
      }
      continue;
    }
    if (c == '(' || c == '[' || c == '{') depth++;
    if (c == ')' || c == ']' || c == '}') {
      depth--;
      // 回到第一层的 `}` 是方法 / 构造器体的结尾；后面紧跟 `;` / `,` / `)` / `.` 的是集合字面量
      // （`= <K, V>{};`），成员到那个 `;` 才完。
      if (depth == 0 && c == '}') {
        final String rest = body.substring(i + 1).trimLeft();
        if (rest.isEmpty || !RegExp(r'^[;,).]').hasMatch(rest)) {
          out.add(current.toString());
          current.clear();
        }
      }
    }
    if (c == ';' && depth == 0) {
      out.add(current.toString());
      current.clear();
    }
  }
  return out;
}

/// 一个跨请求存活的状态字段。
typedef _Field = ({String name, String type});

/// [member] 是实例字段且跨请求存活（非 final，或带初始化式）时返回它，否则 null。
_Field? _statefulField(String member, String className) {
  final String text = member
      .split('\n')
      .where((String l) => !l.trimLeft().startsWith('@'))
      .join(' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (!text.endsWith(';')) return null;
  if (RegExp(
    r'^(static|const|factory|typedef|external|abstract) ',
  ).hasMatch(text)) {
    return null;
  }
  // 构造器（含只有初始化列表、以 `;` 结尾的那种：`X({…}) : _a = a;`）。
  if (text.startsWith('$className(') || text.startsWith('$className.')) {
    return null;
  }
  // 声明头：第一层的 `=`（不是 `=>`）之前；没有就是到 `;` 为止。
  int depth = 0;
  int cut = text.length - 1;
  bool initialized = false;
  for (int i = 0; i < text.length; i++) {
    final String c = text[i];
    if (c == '(' || c == '<' || c == '[' || c == '{') depth++;
    if (c == ')' || c == '>' || c == ']' || c == '}') depth--;
    if (c == '=' && depth == 0) {
      if (i + 1 < text.length && text[i + 1] == '>') return null; // 方法 / getter
      cut = i;
      initialized = true;
      break;
    }
  }
  final String head = text.substring(0, cut).trim();
  if (RegExp(r'\b(get|set|operator)\b').hasMatch(head)) return null;
  final RegExpMatch? m = RegExp(
    r'^(.*\S)\s+([A-Za-z_$][\w$]*)$',
  ).firstMatch(head);
  if (m == null) return null;
  String type = m.group(1)!;
  final bool isFinal = RegExp(r'^(late )?final ').hasMatch(type);
  if (isFinal && !initialized) return null;
  type = type.replaceFirst(RegExp(r'^(late )?(final |var )?'), '');
  return (name: m.group(2)!, type: type);
}

/// 标了 `@hostAssembly` 的类：类名 → 跨请求存活的状态字段。
Map<String, List<_Field>> _assemblyState(Iterable<String> dirs) {
  final RegExp marked = RegExp(
    r'^@hostAssembly\n(?:abstract |final |base |sealed |interface )*class (\w+)[^{]*\{',
    multiLine: true,
  );
  final Map<String, List<_Field>> out = <String, List<_Field>>{};
  for (final String dir in dirs) {
    for (final File f in _dartFiles(dir)) {
      final String source = _withoutComments(_read(f.path));
      for (final RegExpMatch m in marked.allMatches(source)) {
        final List<_Field> fields = <_Field>[
          for (final String member in _members(
            _balancedBody(source, m.end - 1),
          ))
            ?_statefulField(member, m.group(1)!),
        ];
        if (fields.isNotEmpty) out[m.group(1)!] = fields;
      }
    }
  }
  return out;
}

void main() {
  const List<String> dirs = <String>[
    'lib',
    '../fushi_server/lib',
    '../../fushi/lib',
  ];

  test('装配类上每个跨请求存活的状态字段都登记了：按连接身份，或写明与库无关', () {
    final Map<String, List<_Field>> found = _assemblyState(dirs);
    final Map<String, Set<String>> foundNames = <String, Set<String>>{
      for (final MapEntry<String, List<_Field>> e in found.entries)
        e.key: <String>{for (final _Field f in e.value) f.name},
    };
    final Map<String, Set<String>> listed = <String, Set<String>>{
      for (final MapEntry<String, Map<String, String>> e in _inventory.entries)
        e.key: e.value.keys.toSet(),
    };
    expect(
      foundNames,
      listed,
      reason:
          '新增（或删掉）了跨请求存活的状态字段：在 _inventory 里登记它从不从库派生；'
          '从库派生的必须经 LibraryBound（library_generation.dart）',
    );
    for (final MapEntry<String, List<_Field>> e in found.entries) {
      for (final _Field f in e.value) {
        final String? how = _inventory[e.key]?[f.name];
        if (how == _bound) {
          expect(
            f.type,
            startsWith('LibraryBound<'),
            reason: '${e.key}.${f.name} 登记为按连接身份建，声明类型必须是 LibraryBound',
          );
        }
        if (how != null && how != _bound && how != _tagged) {
          expect(how, startsWith('与库无关：'), reason: '${e.key}.${f.name}');
        }
      }
    }
  });

  test('解析器自测：认得出折行声明、带初始化式的 final、非 final；不把方法 / getter / 注入依赖当字段', () {
    const String body = '''
  Foo({required HostSlot<int> slot}) : _slot = slot, injected = slot;
  Foo.production() : _slot = const HostNotApplicable<int>('x'), injected = _slot;
  final Map<String, int> _cache = <String, int>{};
  late final LibraryBound<Object?, Foo> _bound = _bind(
    build: () => Foo(),
  );
  Future<List<NetworkInterface>> Function()?
  writable;
  final HostSlot<int> injected;
  int get size => _cache.length;
  void close() => _cache.clear();
  static final Map<String, int> shared = <String, int>{};
  Foo build() {
    return Foo();
  }
''';
    expect(
      <String>[
        for (final String m in _members(body))
          if (_statefulField(m, 'Foo') case final _Field f) f.name,
      ],
      <String>['_cache', '_bound', 'writable'],
    );
  });

  test('互联 host 一侧的表写入订阅只在登记过的地方：订阅挂在哪条连接上就随它收掉', () {
    final Map<String, int> allowed = <String, int>{
      // 合集清单的两条订阅流；唯一的使用方是库服务同步状态模块里经 LibraryBound 建的缓存。
      'lib/sync/host_manifest_bodies.dart': 2,
      // 只存进度的记录的收养器（#5063）：经 LibraryBound 按连接建，换库时 retire 关掉。
      'lib/sync/local_library_host_service/progress_only.part.dart': 1,
    };
    final Map<String, int> found = <String, int>{};
    for (final String dir in <String>['lib/sync', '../fushi_server/lib']) {
      for (final File f in _dartFiles(dir)) {
        final int n = RegExp(
          r'\.tableUpdates\(',
        ).allMatches(_withoutComments(_read(f.path))).length;
        if (n > 0) found[f.path.replaceAll('\\', '/')] = n;
      }
    }
    expect(found, allowed);
    final String syncState = _withoutComments(
      _read('lib/sync/local_library_host_service/sync_state.part.dart'),
    );
    expect(
      RegExp(
        r'collectionManifest(Invalidations|ProjectedUpdates)\(',
      ).allMatches(syncState).length,
      2,
    );
    expect(
      syncState,
      contains('_collectionsBodyCache = _context.bind('),
      reason: '合集清单缓存（连同它的两条订阅）必须经 LibraryHostContext.bind 按连接身份建',
    );
  });
}
