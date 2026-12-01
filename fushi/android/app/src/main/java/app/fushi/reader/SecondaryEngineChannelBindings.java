package app.fushi.reader;

import android.content.Context;

import androidx.annotation.NonNull;
import app.fushi.reader.constants.FushiEngineChannels;
import io.flutter.embedding.engine.FlutterEngine;

/**
 * 副引擎（{@code :popup} 查词 / 第二块屏面板 / 无界面复习写入）共有的那组 app 通道。
 *
 * <p>哪种引擎该有哪些通道由通道清单（{@code fushi/tool/platform_channels/manifest.dart}）
 * 决定，生成在 {@link FushiEngineChannels} 里；每种副引擎的绑定类继承本类、再实现自己
 * 独有的那几条，清单给副引擎加了通道而这里没跟上就编译不过。只需要 {@link Context}：
 * 副引擎没有 Activity。
 */
class SecondaryEngineChannelBindings
        implements FushiEngineChannels.AnkiBinder,
                FushiEngineChannels.TtsBinder,
                FushiEngineChannels.SystemProxyBinder,
                FushiEngineChannels.CrossAppAudioBinder,
                FushiEngineChannels.SrsWriteRelayBinder {
    protected final Context context;

    SecondaryEngineChannelBindings(@NonNull Context context) {
        this.context = context.getApplicationContext();
    }

    /**
     * BUG-865：副引擎上的制卡走 AnkiRepository 的 anki 通道。applicationContext
     * （activity=null）足够：ContentProvider 制卡是进程 + 权限作用域，权限弹窗须在主 app
     * 完成（见 AnkiChannelHandler）。
     */
    @Override
    public void bindAnki(@NonNull FlutterEngine engine) {
        new AnkiChannelHandler(context, null).register(engine);
    }

    /**
     * BUG-3663：本地音频库（发音）查询走 tts 通道的 queryLocalAudio。{@code :popup} 进程里
     * 这个引擎被缓存到进程结束，handler 随它常驻（库句柄由 Dart 侧 setLocalAudioDb 绑定）。
     */
    @Override
    public void bindTts(@NonNull FlutterEngine engine) {
        new TtsChannelHandler(context).register(engine);
    }

    /** 出站代理自动模式读系统代理：副引擎的查词发音 / 网络词典同样要走 Wi-Fi 代理。 */
    @Override
    public void bindSystemProxy(@NonNull FlutterEngine engine) {
        SystemProxyChannel.registerWith(engine, context);
    }

    /**
     * 跨应用语音缓存（拍板 oqk37s3QFL）：查词那一刻取主进程环里最近一段声音、制卡时编码成
     * m4a。采集状态在主进程，走 CrossAppAudioProvider 跨进程。
     */
    @Override
    public void bindCrossAppAudio(@NonNull FlutterEngine engine) {
        CrossAppAudioChannel.registerWith(engine, context, false);
    }

    /**
     * BUG-5542：这些引擎只读打开复习库，制卡等写入经 SrsWriteRelayService 转交主进程执行
     * （拍板 D10）。
     */
    @Override
    public void bindSrsWriteRelay(@NonNull FlutterEngine engine) {
        SrsWriteRelayClient.registerWith(engine, context);
    }
}
