// GENERATED FILE - DO NOT EDIT.
// Source: fushi/tool/platform_channels/manifest.dart
// Regenerate: (in fushi/) dart tool/gen_platform_channels.dart

package app.fushi.reader.constants;

import androidx.annotation.NonNull;

import io.flutter.embedding.engine.FlutterEngine;

/**
 * 每种 Flutter 引擎该注册哪些 app 通道（唯一源：通道清单）。
 *
 * <p>每条通道一个 {@code <Channel>Binder} 接口，每种引擎一个把它该有的
 * Binder 全部继承下来的接口：引擎入口实现该接口，清单给某引擎加了通道而实现
 * 没跟上就编译不过（BUG-865、BUG-3663 这类「副引擎漏注册」不再能写出来）。
 * 引擎入口只调对应的 {@code bind<Engine>Engine} 一处。
 */
public final class FushiEngineChannels {
    private FushiEngineChannels() {}

    /** 注册 {@code app.fushi.reader/splash}。 */
    public interface SplashBinder {
        void bindSplash(@NonNull FlutterEngine engine);
    }

    /** 注册 {@code app.fushi.reader/startup_trace}。 */
    public interface StartupTraceBinder {
        void bindStartupTrace(@NonNull FlutterEngine engine);
    }

    /** 注册 {@code app.fushi.reader/anki}。 */
    public interface AnkiBinder {
        void bindAnki(@NonNull FlutterEngine engine);
    }

    /** 注册 {@code app.fushi.reader/popup}。 */
    public interface PopupBinder {
        void bindPopup(@NonNull FlutterEngine engine);
    }

    /** 注册 {@code app.fushi.reader/tts}。 */
    public interface TtsBinder {
        void bindTts(@NonNull FlutterEngine engine);
    }

    /** 注册 {@code app.fushi.reader/update}。 */
    public interface UpdateBinder {
        void bindUpdate(@NonNull FlutterEngine engine);
    }

    /** 注册 {@code app.fushi.reader/volume_keys}。 */
    public interface VolumeKeysBinder {
        void bindVolumeKeys(@NonNull FlutterEngine engine);
    }

    /** 注册 {@code app.fushi.reader/floating_lyric}。 */
    public interface FloatingLyricBinder {
        void bindFloatingLyric(@NonNull FlutterEngine engine);
    }

    /** 注册 {@code app.fushi.reader/floating_dict}。 */
    public interface FloatingDictBinder {
        void bindFloatingDict(@NonNull FlutterEngine engine);
    }

    /** 注册 {@code app.fushi.reader/lookup_ime}。 */
    public interface LookupImeBinder {
        void bindLookupIme(@NonNull FlutterEngine engine);
    }

    /** 注册 {@code app.fushi.reader/lifecycle}。 */
    public interface LifecycleBinder {
        void bindLifecycle(@NonNull FlutterEngine engine);
    }

    /** 注册 {@code app.fushi.reader/fonts}。 */
    public interface FontsBinder {
        void bindFonts(@NonNull FlutterEngine engine);
    }

    /** 注册 {@code app.fushi.reader/saf}。 */
    public interface SafBinder {
        void bindSaf(@NonNull FlutterEngine engine);
    }

    /** 注册 {@code app.fushi.reader/migration}。 */
    public interface MigrationBinder {
        void bindMigration(@NonNull FlutterEngine engine);
    }

    /** 注册 {@code app.fushi.reader/download_keep_alive}。 */
    public interface DownloadKeepAliveBinder {
        void bindDownloadKeepAlive(@NonNull FlutterEngine engine);
    }

    /** 注册 {@code app.fushi.reader/icon_switch}。 */
    public interface IconSwitchBinder {
        void bindIconSwitch(@NonNull FlutterEngine engine);
    }

    /** 注册 {@code app.fushi.reader/app_shortcuts}。 */
    public interface AppShortcutsBinder {
        void bindAppShortcuts(@NonNull FlutterEngine engine);
    }

    /** 注册 {@code app.fushi.reader/widgets}。 */
    public interface WidgetsBinder {
        void bindWidgets(@NonNull FlutterEngine engine);
    }

    /** 注册 {@code app.fushi.reader/feedback_reply_work}。 */
    public interface FeedbackReplyWorkBinder {
        void bindFeedbackReplyWork(@NonNull FlutterEngine engine);
    }

    /** 注册 {@code app.fushi.reader/share}。 */
    public interface ShareBinder {
        void bindShare(@NonNull FlutterEngine engine);
    }

    /** 注册 {@code app.fushi.reader/clipboard_image}。 */
    public interface ClipboardImageBinder {
        void bindClipboardImage(@NonNull FlutterEngine engine);
    }

    /** 注册 {@code app.fushi.reader/open_with}。 */
    public interface OpenWithBinder {
        void bindOpenWith(@NonNull FlutterEngine engine);
    }

    /** 注册 {@code app.fushi.reader/system_proxy}。 */
    public interface SystemProxyBinder {
        void bindSystemProxy(@NonNull FlutterEngine engine);
    }

    /** 注册 {@code app.fushi.reader/process_exit}。 */
    public interface ProcessExitBinder {
        void bindProcessExit(@NonNull FlutterEngine engine);
    }

    /** 注册 {@code app.fushi.reader/network_change}。 */
    public interface NetworkChangeBinder {
        void bindNetworkChange(@NonNull FlutterEngine engine);
    }

    /** 注册 {@code app.fushi.reader/screen_brightness}。 */
    public interface ScreenBrightnessBinder {
        void bindScreenBrightness(@NonNull FlutterEngine engine);
    }

    /** 注册 {@code app.fushi.reader/selection_actions}。 */
    public interface SelectionActionsBinder {
        void bindSelectionActions(@NonNull FlutterEngine engine);
    }

    /** 注册 {@code app.fushi.reader/picture_in_picture}。 */
    public interface PictureInPictureBinder {
        void bindPictureInPicture(@NonNull FlutterEngine engine);
    }

    /** 注册 {@code app.fushi.reader/eink_refresh}。 */
    public interface EinkRefreshBinder {
        void bindEinkRefresh(@NonNull FlutterEngine engine);
    }

    /** 注册 {@code app.fushi.reader/second_screen}。 */
    public interface SecondScreenBinder {
        void bindSecondScreen(@NonNull FlutterEngine engine);
    }

    /** 注册 {@code app.fushi.reader/notification_channels}。 */
    public interface NotificationChannelsBinder {
        void bindNotificationChannels(@NonNull FlutterEngine engine);
    }

    /** 注册 {@code app.fushi.reader/nfc_tag_writer}。 */
    public interface NfcTagWriterBinder {
        void bindNfcTagWriter(@NonNull FlutterEngine engine);
    }

    /** 注册 {@code app.fushi.reader/system_ocr}。 */
    public interface SystemOcrBinder {
        void bindSystemOcr(@NonNull FlutterEngine engine);
    }

    /** 注册 {@code app.fushi.reader/floating_ball}。 */
    public interface FloatingBallBinder {
        void bindFloatingBall(@NonNull FlutterEngine engine);
    }

    /** 注册 {@code app.fushi.reader/cross_app_audio}。 */
    public interface CrossAppAudioBinder {
        void bindCrossAppAudio(@NonNull FlutterEngine engine);
    }

    /** 注册 {@code app.fushi.reader/device_owner_auth}。 */
    public interface DeviceOwnerAuthBinder {
        void bindDeviceOwnerAuth(@NonNull FlutterEngine engine);
    }

    /** 注册 {@code app.fushi.reader/mihon}。 */
    public interface MihonBinder {
        void bindMihon(@NonNull FlutterEngine engine);
    }

    /** 注册 {@code app.fushi.reader/music_output}。 */
    public interface MusicOutputBinder {
        void bindMusicOutput(@NonNull FlutterEngine engine);
    }

    /** 注册 {@code app.fushi.reader/srs_write_relay}。 */
    public interface SrsWriteRelayBinder {
        void bindSrsWriteRelay(@NonNull FlutterEngine engine);
    }

    /** 注册 {@code app.fushi.reader/srs_write_relay_host}。 */
    public interface SrsWriteRelayHostBinder {
        void bindSrsWriteRelayHost(@NonNull FlutterEngine engine);
    }

    /** {@code main} 引擎上的全部 app 通道。 */
    public interface MainEngine extends
            SplashBinder,
            StartupTraceBinder,
            AnkiBinder,
            TtsBinder,
            UpdateBinder,
            VolumeKeysBinder,
            FloatingLyricBinder,
            FloatingDictBinder,
            LookupImeBinder,
            LifecycleBinder,
            FontsBinder,
            SafBinder,
            MigrationBinder,
            DownloadKeepAliveBinder,
            IconSwitchBinder,
            AppShortcutsBinder,
            WidgetsBinder,
            FeedbackReplyWorkBinder,
            ShareBinder,
            ClipboardImageBinder,
            OpenWithBinder,
            SystemProxyBinder,
            ProcessExitBinder,
            NetworkChangeBinder,
            ScreenBrightnessBinder,
            SelectionActionsBinder,
            PictureInPictureBinder,
            EinkRefreshBinder,
            SecondScreenBinder,
            NotificationChannelsBinder,
            NfcTagWriterBinder,
            SystemOcrBinder,
            FloatingBallBinder,
            CrossAppAudioBinder,
            DeviceOwnerAuthBinder,
            MihonBinder,
            MusicOutputBinder,
            SrsWriteRelayHostBinder {
    }

    public static void bindMainEngine(@NonNull FlutterEngine engine,
            @NonNull MainEngine binder) {
        binder.bindSplash(engine);
        binder.bindStartupTrace(engine);
        binder.bindAnki(engine);
        binder.bindTts(engine);
        binder.bindUpdate(engine);
        binder.bindVolumeKeys(engine);
        binder.bindFloatingLyric(engine);
        binder.bindFloatingDict(engine);
        binder.bindLookupIme(engine);
        binder.bindLifecycle(engine);
        binder.bindFonts(engine);
        binder.bindSaf(engine);
        binder.bindMigration(engine);
        binder.bindDownloadKeepAlive(engine);
        binder.bindIconSwitch(engine);
        binder.bindAppShortcuts(engine);
        binder.bindWidgets(engine);
        binder.bindFeedbackReplyWork(engine);
        binder.bindShare(engine);
        binder.bindClipboardImage(engine);
        binder.bindOpenWith(engine);
        binder.bindSystemProxy(engine);
        binder.bindProcessExit(engine);
        binder.bindNetworkChange(engine);
        binder.bindScreenBrightness(engine);
        binder.bindSelectionActions(engine);
        binder.bindPictureInPicture(engine);
        binder.bindEinkRefresh(engine);
        binder.bindSecondScreen(engine);
        binder.bindNotificationChannels(engine);
        binder.bindNfcTagWriter(engine);
        binder.bindSystemOcr(engine);
        binder.bindFloatingBall(engine);
        binder.bindCrossAppAudio(engine);
        binder.bindDeviceOwnerAuth(engine);
        binder.bindMihon(engine);
        binder.bindMusicOutput(engine);
        binder.bindSrsWriteRelayHost(engine);
    }

    /** {@code popup} 引擎上的全部 app 通道。 */
    public interface PopupEngine extends
            AnkiBinder,
            PopupBinder,
            TtsBinder,
            SystemProxyBinder,
            SelectionActionsBinder,
            CrossAppAudioBinder,
            SrsWriteRelayBinder {
    }

    public static void bindPopupEngine(@NonNull FlutterEngine engine,
            @NonNull PopupEngine binder) {
        binder.bindAnki(engine);
        binder.bindPopup(engine);
        binder.bindTts(engine);
        binder.bindSystemProxy(engine);
        binder.bindSelectionActions(engine);
        binder.bindCrossAppAudio(engine);
        binder.bindSrsWriteRelay(engine);
    }

    /** {@code secondScreen} 引擎上的全部 app 通道。 */
    public interface SecondScreenEngine extends
            AnkiBinder,
            TtsBinder,
            SystemProxyBinder,
            SecondScreenBinder,
            CrossAppAudioBinder,
            SrsWriteRelayBinder {
    }

    public static void bindSecondScreenEngine(@NonNull FlutterEngine engine,
            @NonNull SecondScreenEngine binder) {
        binder.bindAnki(engine);
        binder.bindTts(engine);
        binder.bindSystemProxy(engine);
        binder.bindSecondScreen(engine);
        binder.bindCrossAppAudio(engine);
        binder.bindSrsWriteRelay(engine);
    }

    /** {@code srsWriteHost} 引擎上的全部 app 通道。 */
    public interface SrsWriteHostEngine extends
            AnkiBinder,
            TtsBinder,
            SystemProxyBinder,
            CrossAppAudioBinder,
            SrsWriteRelayBinder,
            SrsWriteRelayHostBinder {
    }

    public static void bindSrsWriteHostEngine(@NonNull FlutterEngine engine,
            @NonNull SrsWriteHostEngine binder) {
        binder.bindAnki(engine);
        binder.bindTts(engine);
        binder.bindSystemProxy(engine);
        binder.bindCrossAppAudio(engine);
        binder.bindSrsWriteRelay(engine);
        binder.bindSrsWriteRelayHost(engine);
    }
}
