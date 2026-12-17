import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

/// 测试夹具：本机 HTTPS 上的 git 智能 HTTP 服务（`git http-backend` 当 CGI），
/// 加一个空的假 HOME。worker 自动更新的 git 不读任何配置文件
/// （GIT_CONFIG_NOSYSTEM、GIT_CONFIG_GLOBAL=/dev/null、不传 HOME）、只许 https、
/// 环境变量整个清掉，所以测试改向官方仓 URL 只能靠 PATH 前面的假 git
/// （[writeFakeGit]）：它把参数里的官方 URL 换成这里，再交给真 git。纯测试工具，
/// 与设计系统无关。
class GitHttpsServer {
  GitHttpsServer._(this._server, this.root, this.home);

  final HttpServer _server;

  /// 被服务的仓库都放在这里（`<root>/<名>` 即 `https://127.0.0.1:<port>/<名>`）。
  final String root;

  /// 假 HOME：起服务时是空的，测试可往里写 `.gitconfig`（验证它不被读）。
  final String home;

  String urlOf(String name) => 'https://127.0.0.1:${_server.port}/$name';

  /// 在 [path] 写一个假 git（bash 脚本，可执行）：参数里以 [from] 开头的换成
  /// [to] 开头，加 `-c http.sslVerify=false`（本服务是自签证书），其余原样交给
  /// 真 git（写脚本时 [bash] 里 `command -v git` 找到的那个），并先把自己所在目录移出
  /// PATH（真 git 再起的子 git——部分克隆的按需取对象——不会撞上它）。放进 PATH 最前面，
  /// 或当 `gitCommand: [bash, path]` 用。再写一次即改向别处。
  static void writeFakeGit(
    String path, {
    required String bash,
    required String from,
    required String to,
  }) {
    final ProcessResult which = Process.runSync(bash, <String>[
      '-c',
      'command -v git',
    ]);
    final String real = '${which.stdout}'.trim();
    if (which.exitCode != 0 || real.isEmpty) {
      throw StateError('no git for the fake one: ${which.stderr}');
    }
    for (final String v in <String>[real, from, to]) {
      if (v.contains("'")) throw ArgumentError.value(v, 'quote');
    }
    writeFakeCommand(
      path,
      bash: bash,
      script:
          '#!/usr/bin/env bash\n'
          // Out of PATH for what the real git starts (a partial clone\'s
          // lazy fetch): Git for Windows would find this script and fail on
          // its #! line. The children keep the -c options anyway.
          'self=\$(cd "\$(dirname "\${BASH_SOURCE[0]}")" && pwd)\n'
          'IFS=: read -ra dirs <<< "\$PATH"\n'
          'keep=\n'
          'for d in "\${dirs[@]}"; do\n'
          '  [ "\$d" = "\$self" ] || keep="\${keep:+\$keep:}\$d"\n'
          'done\n'
          'export PATH="\$keep"\n'
          "from='$from'\n"
          "to='$to'\n"
          'args=()\n'
          'for a in "\$@"; do\n'
          '  case "\$a" in "\$from"*) a="\$to\${a#"\$from"}" ;; esac\n'
          '  args+=("\$a")\n'
          'done\n'
          "exec '$real' -c http.sslVerify=false \"\${args[@]}\"\n",
    );
  }

  /// 在 [path] 写一个假命令（bash 脚本 [script]）并设可执行位，放进 PATH 前面顶替真命令。
  ///
  /// 写与 chmod 是同一步：只写不 chmod 的脚本，Linux / macOS 上 bash 按 PATH 找命令时
  /// 直接跳过（Git for Windows 不看可执行位，于是只在 POSIX 上红——dist_shim_update 的
  /// 假 `df` 曾因此失效、跑的是真 df）。
  static void writeFakeCommand(
    String path, {
    required String bash,
    required String script,
  }) {
    File(path)
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(script);
    final ProcessResult mode = Process.runSync(bash, <String>[
      '-c',
      r'chmod +x "$1"',
      'chmod',
      path,
    ]);
    if (mode.exitCode != 0) {
      throw StateError('chmod failed: ${mode.stderr}');
    }
  }

  Future<void> close() => _server.close(force: true);

  /// 临时自签证书只用于本机测试。可在一套测试中复用已装载的上下文，
  /// 每次测试仍然启用独立的 HTTPS 服务和 Git 仓库。
  static SecurityContext createContext(String dir, {required String bash}) {
    final ProcessResult cert = Process.runSync(
      bash,
      <String>[
        '-c',
        r'openssl req -x509 -newkey rsa:2048 -nodes -keyout "$1/key.pem" '
            r'-out "$1/cert.pem" -days 2 -subj /CN=localhost 2>&1',
        'cert',
        dir,
      ],
      environment: <String, String>{'MSYS_NO_PATHCONV': '1'},
    );
    if (cert.exitCode != 0) {
      throw StateError('openssl failed: ${cert.stdout}');
    }
    return SecurityContext()
      ..useCertificateChain('$dir/cert.pem')
      ..usePrivateKey('$dir/key.pem');
  }

  /// 每次独立绑定回环端口与仓库目录。没有传入套件证书时现场生成。
  static Future<GitHttpsServer> start(
    String dir, {
    required String bash,
    SecurityContext? context,
  }) async {
    final String root = '$dir/repos';
    final String home = '$dir/home';
    Directory(root).createSync(recursive: true);
    Directory(home).createSync(recursive: true);
    final HttpServer server = await HttpServer.bindSecure(
      InternetAddress.loopbackIPv4,
      0,
      context ?? createContext(dir, bash: bash),
    );
    final String backend =
        '${'${Process.runSync('git', <String>['--exec-path']).stdout}'.trim()}'
        '/git-http-backend${Platform.isWindows ? '.exe' : ''}';
    server.listen((HttpRequest req) async {
      final BytesBuilder body = BytesBuilder(copy: false);
      await req.forEach(body.add);
      final Process p = await Process.start(
        backend,
        const <String>[],
        environment: <String, String>{
          'GIT_PROJECT_ROOT': root,
          'GIT_HTTP_EXPORT_ALL': '1',
          'REQUEST_METHOD': req.method,
          'PATH_INFO': req.uri.path,
          'QUERY_STRING': req.uri.query,
          'CONTENT_TYPE': req.headers.contentType?.toString() ?? '',
          'REMOTE_ADDR': '127.0.0.1',
          'HTTP_CONTENT_ENCODING': req.headers.value('content-encoding') ?? '',
          'GIT_PROTOCOL': req.headers.value('git-protocol') ?? '',
        },
      );
      p.stdin.add(body.takeBytes());
      unawaited(p.stdin.close());
      final BytesBuilder out = BytesBuilder(copy: false);
      unawaited(p.stderr.drain<void>());
      await p.stdout.forEach(out.add);
      await p.exitCode;
      final Uint8List bytes = out.takeBytes();
      int split = -1;
      int skip = 0;
      for (int i = 0; i + 1 < bytes.length; i++) {
        if (bytes[i] == 10 && bytes[i + 1] == 10) {
          split = i;
          skip = 2;
          break;
        }
        if (i + 3 < bytes.length &&
            bytes[i] == 13 &&
            bytes[i + 1] == 10 &&
            bytes[i + 2] == 13 &&
            bytes[i + 3] == 10) {
          split = i;
          skip = 4;
          break;
        }
      }
      final HttpResponse res = req.response;
      if (split < 0) {
        res.statusCode = 500;
        await res.close();
        return;
      }
      for (final String line in String.fromCharCodes(
        bytes.sublist(0, split),
      ).split(RegExp(r'\r?\n'))) {
        final int colon = line.indexOf(':');
        if (colon < 0) continue;
        final String name = line.substring(0, colon).trim();
        final String value = line.substring(colon + 1).trim();
        if (name.toLowerCase() == 'status') {
          res.statusCode = int.parse(value.split(' ').first);
        } else {
          res.headers.set(name, value);
        }
      }
      res.add(bytes.sublist(split + skip));
      await res.close();
    });
    return GitHttpsServer._(server, root, home);
  }
}
