import 'dart:io';

import 'package:test/test.dart';

/// TODO-744: 查词音频「要等一会才出来」= 真实串行 IO 叠加。这一组源码守卫钉住
/// 三处复用优化，防止回归到「每次都重新建」的慢路径：
///   ③ 远端查词复用 keep-alive 连接（互联请求走通道层共享明文 client；远端发音
///     字节走 AppModel 的单个缓存 client）。
///   ① Android TtsChannelHandler 复用单个 MediaPlayer（reset 而非每次 new）。
///   ④（行为测试见 local_audio_db_blob_skip_test）本地 blob 已存在即跳过重写。
String _read(String path) => File(path).readAsStringSync();

void main() {
  group('③ remote lookup connections are reused', () {
    final String src = _read('lib/src/sync/sync_host_assembly.dart');
    final String flat = src.replaceAll(RegExp(r'\s+'), ' ');

    // 互联请求（远端查词 / 查音频 URL / 制卡转发 / 服务端词典目录）的 keep-alive
    // 复用已下沉到互联通道层：每条通道租用进程级共享的那一份明文 client，行为由
    // test/sync/interconnect_host_channel_test.dart 的共享租约用例钉住。AppModel 这边
    // 只剩一件事要守：它不再给这些功能 client 塞自己的 client（塞了就绕开共享出口）。
    test('interconnect clients get no client from AppModel', () {
      expect(
        RegExp(r'httpClient:\s*_remote').allMatches(src),
        isEmpty,
        reason:
            'interconnect lookups / mining / catalog lease the channel-level '
            'shared plain client; AppModel must not hand them its own',
      );
    });

    // 下载远端发音字节（Forvo / jpod / 远端查词解析出的 http(s) URL）不是互联请求，
    // 仍是 AppModel 自己的一个缓存 client：进程级槽位懒建一次、全程复用，随进程
    // 生命周期收尾（dispose 不手写 close，见 app_model_dispose_ratchet_test）。
    test('the remote audio byte client is one process-lifetime slot', () {
      expect(
        flat,
        contains('OwnedSlot<http.Client> _remoteAudioHttpClientSlot'),
        reason: 'the client must be a cached slot, not a local',
      );
      expect(
        flat,
        contains(
          '_remoteAudioHttpClientSlot.obtain( _context.processLifetime,',
        ),
        reason: 'lazy-init exactly one client, owned by the process lifetime',
      );
    });
  });

  group('① Android MediaPlayer is reused via reset(), not new per play', () {
    final String java = _read(
      'android/app/src/main/java/app/fushi/reader/TtsChannelHandler.java',
    );
    final String flat = java.replaceAll(RegExp(r'\s+'), ' ');

    test('play paths go through a shared startPlayback that resets', () {
      expect(
        flat,
        contains('private void startPlayback('),
        reason: 'playUrl/playFile must funnel through one reuse path',
      );
      expect(
        flat,
        contains('ensureMediaPlayer()'),
        reason:
            'the single instance must be lazily ensured, not new-ed '
            'inside each play handler',
      );
    });

    test('no per-play "new MediaPlayer()" in the play handlers', () {
      // The only allowed construction site is ensureMediaPlayer().
      final int constructions = RegExp(
        r'new\s+MediaPlayer\s*\(\s*\)',
      ).allMatches(java).length;
      expect(
        constructions,
        1,
        reason:
            'exactly one construction site (ensureMediaPlayer); play '
            'handlers must reset() and reuse',
      );
    });

    test('a generation guard protects superseded async callbacks', () {
      expect(
        java,
        contains('playGeneration'),
        reason:
            'stale prepare/completion callbacks must bail on a newer '
            'play/stop so they do not act on the reused player',
      );
      expect(
        flat,
        contains('generation != playGeneration'),
        reason: 'callbacks must compare their captured generation',
      );
    });

    test('completion does not release the reused instance', () {
      // release() must only happen in destroy(); completion/stop reuse via
      // reset(). Guard: reset-based recycle helper exists and is used.
      expect(
        flat,
        contains('resetMediaPlayerQuietly()'),
        reason:
            'completion/error/stop recycle the instance with reset(), '
            'not release()',
      );
    });
  });
}
