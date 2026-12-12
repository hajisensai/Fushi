// GENERATED FILE - DO NOT EDIT.
// Source: fushi/tool/platform_channels/manifest.dart
// Regenerate: (in fushi/) dart tool/gen_platform_channels.dart

package app.fushi.reader.constants;

import androidx.annotation.NonNull;

import io.flutter.FlutterInjector;
import io.flutter.embedding.engine.FlutterEngine;
import io.flutter.embedding.engine.dart.DartExecutor;
import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.EventChannel;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;

/**
 * 每种 Flutter 引擎该注册哪些 app 通道（唯一源：通道清单）。
 *
 * <p>通道由这里的 {@code start<Engine>Engine}（主引擎由 FlutterActivity 执行 Dart
 * 入口，是 {@code bindMainEngine}）按清单名创建，引擎入口只提供
 * handler：每条通道一个 {@code <Channel>Binder} 接口，
 * {@code <id>Handler(engine, channel)} 交回非 null 的 handler（channel 可留着往 Dart
 * 发回调）；每种引擎一个把它该有的 Binder 全部继承下来的接口。清单给某引擎加了
 * 通道而实现没跟上就编译不过；通道名由生成代码绑死，实现方写不出「注册成别的
 * 名字」或「什么都没注册」（BUG-865、BUG-3663）。
 *
 * <p>登记了方法的通道，handler 是生成的 {@code <Channel>MethodHandler}（清单
 * 里的每个方法一个接口方法），分发由 {@code dispatch<Channel>} 生成：清单外的
 * 方法一律 notImplemented，实现方没法绕过清单加方法。
 */
public final class FushiEngineChannels {
    private FushiEngineChannels() {}

    /** {@code app.fushi.reader/tts} 在 Android 上的方法实现（清单登记的每个方法一个）。 */
    public interface TtsMethodHandler {
        void ttsPlayUrl(@NonNull MethodCall call, @NonNull MethodChannel.Result result);
        void ttsSetLocalAudioDb(@NonNull MethodCall call, @NonNull MethodChannel.Result result);
        void ttsListLocalAudioSources(@NonNull MethodCall call, @NonNull MethodChannel.Result result);
        void ttsQueryLocalAudio(@NonNull MethodCall call, @NonNull MethodChannel.Result result);
        void ttsExtractLocalAudio(@NonNull MethodCall call, @NonNull MethodChannel.Result result);
        void ttsPlayFile(@NonNull MethodCall call, @NonNull MethodChannel.Result result);
        void ttsExtractEmbeddedCover(@NonNull MethodCall call, @NonNull MethodChannel.Result result);
        void ttsGetEngines(@NonNull MethodCall call, @NonNull MethodChannel.Result result);
        void ttsGetVoices(@NonNull MethodCall call, @NonNull MethodChannel.Result result);
        void ttsTtsToFile(@NonNull MethodCall call, @NonNull MethodChannel.Result result);
        void ttsStop(@NonNull MethodCall call, @NonNull MethodChannel.Result result);
    }

    /** 按清单分发 {@code app.fushi.reader/tts}；清单外的方法一律 notImplemented。 */
    @NonNull
    public static MethodChannel.MethodCallHandler dispatchTts(
            @NonNull TtsMethodHandler handler) {
        return (call, result) -> {
            switch (call.method) {
                case ChannelNames.TtsMethods.PLAY_URL:
                    handler.ttsPlayUrl(call, result);
                    return;
                case ChannelNames.TtsMethods.SET_LOCAL_AUDIO_DB:
                    handler.ttsSetLocalAudioDb(call, result);
                    return;
                case ChannelNames.TtsMethods.LIST_LOCAL_AUDIO_SOURCES:
                    handler.ttsListLocalAudioSources(call, result);
                    return;
                case ChannelNames.TtsMethods.QUERY_LOCAL_AUDIO:
                    handler.ttsQueryLocalAudio(call, result);
                    return;
                case ChannelNames.TtsMethods.EXTRACT_LOCAL_AUDIO:
                    handler.ttsExtractLocalAudio(call, result);
                    return;
                case ChannelNames.TtsMethods.PLAY_FILE:
                    handler.ttsPlayFile(call, result);
                    return;
                case ChannelNames.TtsMethods.EXTRACT_EMBEDDED_COVER:
                    handler.ttsExtractEmbeddedCover(call, result);
                    return;
                case ChannelNames.TtsMethods.GET_ENGINES:
                    handler.ttsGetEngines(call, result);
                    return;
                case ChannelNames.TtsMethods.GET_VOICES:
                    handler.ttsGetVoices(call, result);
                    return;
                case ChannelNames.TtsMethods.TTS_TO_FILE:
                    handler.ttsTtsToFile(call, result);
                    return;
                case ChannelNames.TtsMethods.STOP:
                    handler.ttsStop(call, result);
                    return;
                default:
                    result.notImplemented();
            }
        };
    }

    /** {@code app.fushi.reader/lookup_ime} 在 Android 上的方法实现（清单登记的每个方法一个）。 */
    public interface LookupImeMethodHandler {
        void lookupImePersistLanguage(@NonNull MethodCall call, @NonNull MethodChannel.Result result);
    }

    /** 按清单分发 {@code app.fushi.reader/lookup_ime}；清单外的方法一律 notImplemented。 */
    @NonNull
    public static MethodChannel.MethodCallHandler dispatchLookupIme(
            @NonNull LookupImeMethodHandler handler) {
        return (call, result) -> {
            switch (call.method) {
                case ChannelNames.LookupImeMethods.PERSIST_LANGUAGE:
                    handler.lookupImePersistLanguage(call, result);
                    return;
                default:
                    result.notImplemented();
            }
        };
    }

    /** {@code app.fushi.reader/backup_folder} 在 Android 上的方法实现（清单登记的每个方法一个）。 */
    public interface BackupFolderMethodHandler {
        void backupFolderPick(@NonNull MethodCall call, @NonNull MethodChannel.Result result);
        void backupFolderRelease(@NonNull MethodCall call, @NonNull MethodChannel.Result result);
        void backupFolderCheck(@NonNull MethodCall call, @NonNull MethodChannel.Result result);
        void backupFolderList(@NonNull MethodCall call, @NonNull MethodChannel.Result result);
        void backupFolderUpload(@NonNull MethodCall call, @NonNull MethodChannel.Result result);
        void backupFolderDownload(@NonNull MethodCall call, @NonNull MethodChannel.Result result);
        void backupFolderDelete(@NonNull MethodCall call, @NonNull MethodChannel.Result result);
    }

    /** 按清单分发 {@code app.fushi.reader/backup_folder}；清单外的方法一律 notImplemented。 */
    @NonNull
    public static MethodChannel.MethodCallHandler dispatchBackupFolder(
            @NonNull BackupFolderMethodHandler handler) {
        return (call, result) -> {
            switch (call.method) {
                case ChannelNames.BackupFolderMethods.PICK:
                    handler.backupFolderPick(call, result);
                    return;
                case ChannelNames.BackupFolderMethods.RELEASE:
                    handler.backupFolderRelease(call, result);
                    return;
                case ChannelNames.BackupFolderMethods.CHECK:
                    handler.backupFolderCheck(call, result);
                    return;
                case ChannelNames.BackupFolderMethods.LIST:
                    handler.backupFolderList(call, result);
                    return;
                case ChannelNames.BackupFolderMethods.UPLOAD:
                    handler.backupFolderUpload(call, result);
                    return;
                case ChannelNames.BackupFolderMethods.DOWNLOAD:
                    handler.backupFolderDownload(call, result);
                    return;
                case ChannelNames.BackupFolderMethods.DELETE:
                    handler.backupFolderDelete(call, result);
                    return;
                default:
                    result.notImplemented();
            }
        };
    }

    /** {@code app.fushi.reader/network_status} 在 Android 上的方法实现（清单登记的每个方法一个）。 */
    public interface NetworkStatusMethodHandler {
        void networkStatusIsUnmetered(@NonNull MethodCall call, @NonNull MethodChannel.Result result);
    }

    /** 按清单分发 {@code app.fushi.reader/network_status}；清单外的方法一律 notImplemented。 */
    @NonNull
    public static MethodChannel.MethodCallHandler dispatchNetworkStatus(
            @NonNull NetworkStatusMethodHandler handler) {
        return (call, result) -> {
            switch (call.method) {
                case ChannelNames.NetworkStatusMethods.IS_UNMETERED:
                    handler.networkStatusIsUnmetered(call, result);
                    return;
                default:
                    result.notImplemented();
            }
        };
    }

    /** 提供 {@code app.fushi.reader/splash} 的 handler。 */
    public interface SplashBinder {
        @NonNull
        MethodChannel.MethodCallHandler splashHandler(@NonNull FlutterEngine engine, @NonNull MethodChannel channel);
    }

    /** 提供 {@code app.fushi.reader/startup_trace} 的 handler。 */
    public interface StartupTraceBinder {
        @NonNull
        MethodChannel.MethodCallHandler startupTraceHandler(@NonNull FlutterEngine engine, @NonNull MethodChannel channel);
    }

    /** 提供 {@code app.fushi.reader/anki} 的 handler。 */
    public interface AnkiBinder {
        @NonNull
        MethodChannel.MethodCallHandler ankiHandler(@NonNull FlutterEngine engine, @NonNull MethodChannel channel);
    }

    /** 提供 {@code app.fushi.reader/popup} 的 handler。 */
    public interface PopupBinder {
        @NonNull
        MethodChannel.MethodCallHandler popupHandler(@NonNull FlutterEngine engine, @NonNull MethodChannel channel);
    }

    /** 提供 {@code app.fushi.reader/tts} 的 handler。 */
    public interface TtsBinder {
        @NonNull
        TtsMethodHandler ttsHandler(@NonNull FlutterEngine engine, @NonNull MethodChannel channel);
    }

    /** 提供 {@code app.fushi.reader/update} 的 handler。 */
    public interface UpdateBinder {
        @NonNull
        MethodChannel.MethodCallHandler updateHandler(@NonNull FlutterEngine engine, @NonNull MethodChannel channel);
    }

    /** 提供 {@code app.fushi.reader/volume_keys} 的 handler。 */
    public interface VolumeKeysBinder {
        @NonNull
        MethodChannel.MethodCallHandler volumeKeysHandler(@NonNull FlutterEngine engine, @NonNull MethodChannel channel);
    }

    /** 提供 {@code app.fushi.reader/floating_lyric} 的 handler。 */
    public interface FloatingLyricBinder {
        @NonNull
        MethodChannel.MethodCallHandler floatingLyricHandler(@NonNull FlutterEngine engine, @NonNull MethodChannel channel);
    }

    /** 提供 {@code app.fushi.reader/floating_dict} 的 handler。 */
    public interface FloatingDictBinder {
        @NonNull
        MethodChannel.MethodCallHandler floatingDictHandler(@NonNull FlutterEngine engine, @NonNull MethodChannel channel);
    }

    /** 提供 {@code app.fushi.reader/lookup_ime} 的 handler。 */
    public interface LookupImeBinder {
        @NonNull
        LookupImeMethodHandler lookupImeHandler(@NonNull FlutterEngine engine, @NonNull MethodChannel channel);
    }

    /** 提供 {@code app.fushi.reader/lifecycle} 的 handler。 */
    public interface LifecycleBinder {
        @NonNull
        MethodChannel.MethodCallHandler lifecycleHandler(@NonNull FlutterEngine engine, @NonNull MethodChannel channel);
    }

    /** 提供 {@code app.fushi.reader/fonts} 的 handler。 */
    public interface FontsBinder {
        @NonNull
        MethodChannel.MethodCallHandler fontsHandler(@NonNull FlutterEngine engine, @NonNull MethodChannel channel);
    }

    /** 提供 {@code app.fushi.reader/saf} 的 handler。 */
    public interface SafBinder {
        @NonNull
        MethodChannel.MethodCallHandler safHandler(@NonNull FlutterEngine engine, @NonNull MethodChannel channel);
    }

    /** 提供 {@code app.fushi.reader/backup_folder} 的 handler。 */
    public interface BackupFolderBinder {
        @NonNull
        BackupFolderMethodHandler backupFolderHandler(@NonNull FlutterEngine engine, @NonNull MethodChannel channel);
    }

    /** 提供 {@code app.fushi.reader/network_status} 的 handler。 */
    public interface NetworkStatusBinder {
        @NonNull
        NetworkStatusMethodHandler networkStatusHandler(@NonNull FlutterEngine engine, @NonNull MethodChannel channel);
    }

    /** 提供 {@code app.fushi.reader/migration} 的 handler。 */
    public interface MigrationBinder {
        @NonNull
        MethodChannel.MethodCallHandler migrationHandler(@NonNull FlutterEngine engine, @NonNull MethodChannel channel);
    }

    /** 提供 {@code app.fushi.reader/download_keep_alive} 的 handler。 */
    public interface DownloadKeepAliveBinder {
        @NonNull
        MethodChannel.MethodCallHandler downloadKeepAliveHandler(@NonNull FlutterEngine engine, @NonNull MethodChannel channel);
    }

    /** 提供 {@code app.fushi.reader/icon_switch} 的 handler。 */
    public interface IconSwitchBinder {
        @NonNull
        MethodChannel.MethodCallHandler iconSwitchHandler(@NonNull FlutterEngine engine, @NonNull MethodChannel channel);
    }

    /** 提供 {@code app.fushi.reader/app_shortcuts} 的 handler。 */
    public interface AppShortcutsBinder {
        @NonNull
        MethodChannel.MethodCallHandler appShortcutsHandler(@NonNull FlutterEngine engine, @NonNull MethodChannel channel);
    }

    /** 提供 {@code app.fushi.reader/widgets} 的 handler。 */
    public interface WidgetsBinder {
        @NonNull
        MethodChannel.MethodCallHandler widgetsHandler(@NonNull FlutterEngine engine, @NonNull MethodChannel channel);
    }

    /** 提供 {@code app.fushi.reader/feedback_reply_work} 的 handler。 */
    public interface FeedbackReplyWorkBinder {
        @NonNull
        MethodChannel.MethodCallHandler feedbackReplyWorkHandler(@NonNull FlutterEngine engine, @NonNull MethodChannel channel);
    }

    /** 提供 {@code app.fushi.reader/share} 的 handler。 */
    public interface ShareBinder {
        @NonNull
        MethodChannel.MethodCallHandler shareHandler(@NonNull FlutterEngine engine, @NonNull MethodChannel channel);
    }

    /** 提供 {@code app.fushi.reader/clipboard_image} 的 handler。 */
    public interface ClipboardImageBinder {
        @NonNull
        MethodChannel.MethodCallHandler clipboardImageHandler(@NonNull FlutterEngine engine, @NonNull MethodChannel channel);
    }

    /** 提供 {@code app.fushi.reader/open_with} 的 handler。 */
    public interface OpenWithBinder {
        @NonNull
        MethodChannel.MethodCallHandler openWithHandler(@NonNull FlutterEngine engine, @NonNull MethodChannel channel);
    }

    /** 提供 {@code app.fushi.reader/system_proxy} 的 handler。 */
    public interface SystemProxyBinder {
        @NonNull
        MethodChannel.MethodCallHandler systemProxyHandler(@NonNull FlutterEngine engine, @NonNull MethodChannel channel);
    }

    /** 提供 {@code app.fushi.reader/process_exit} 的 handler。 */
    public interface ProcessExitBinder {
        @NonNull
        MethodChannel.MethodCallHandler processExitHandler(@NonNull FlutterEngine engine, @NonNull MethodChannel channel);
    }

    /** 提供 {@code app.fushi.reader/network_change} 的 handler。 */
    public interface NetworkChangeBinder {
        @NonNull
        EventChannel.StreamHandler networkChangeHandler(@NonNull FlutterEngine engine, @NonNull EventChannel channel);
    }

    /** 提供 {@code app.fushi.reader/screen_brightness} 的 handler。 */
    public interface ScreenBrightnessBinder {
        @NonNull
        MethodChannel.MethodCallHandler screenBrightnessHandler(@NonNull FlutterEngine engine, @NonNull MethodChannel channel);
    }

    /** 提供 {@code app.fushi.reader/selection_actions} 的 handler。 */
    public interface SelectionActionsBinder {
        @NonNull
        MethodChannel.MethodCallHandler selectionActionsHandler(@NonNull FlutterEngine engine, @NonNull MethodChannel channel);
    }

    /** 提供 {@code app.fushi.reader/picture_in_picture} 的 handler。 */
    public interface PictureInPictureBinder {
        @NonNull
        MethodChannel.MethodCallHandler pictureInPictureHandler(@NonNull FlutterEngine engine, @NonNull MethodChannel channel);
    }

    /** 提供 {@code app.fushi.reader/eink_refresh} 的 handler。 */
    public interface EinkRefreshBinder {
        @NonNull
        MethodChannel.MethodCallHandler einkRefreshHandler(@NonNull FlutterEngine engine, @NonNull MethodChannel channel);
    }

    /** 提供 {@code app.fushi.reader/second_screen} 的 handler。 */
    public interface SecondScreenBinder {
        @NonNull
        MethodChannel.MethodCallHandler secondScreenHandler(@NonNull FlutterEngine engine, @NonNull MethodChannel channel);
    }

    /** 提供 {@code app.fushi.reader/notification_channels} 的 handler。 */
    public interface NotificationChannelsBinder {
        @NonNull
        MethodChannel.MethodCallHandler notificationChannelsHandler(@NonNull FlutterEngine engine, @NonNull MethodChannel channel);
    }

    /** 提供 {@code app.fushi.reader/nfc_tag_writer} 的 handler。 */
    public interface NfcTagWriterBinder {
        @NonNull
        MethodChannel.MethodCallHandler nfcTagWriterHandler(@NonNull FlutterEngine engine, @NonNull MethodChannel channel);
    }

    /** 提供 {@code app.fushi.reader/system_ocr} 的 handler。 */
    public interface SystemOcrBinder {
        @NonNull
        MethodChannel.MethodCallHandler systemOcrHandler(@NonNull FlutterEngine engine, @NonNull MethodChannel channel);
    }

    /** 提供 {@code app.fushi.reader/floating_ball} 的 handler。 */
    public interface FloatingBallBinder {
        @NonNull
        MethodChannel.MethodCallHandler floatingBallHandler(@NonNull FlutterEngine engine, @NonNull MethodChannel channel);
    }

    /** 提供 {@code app.fushi.reader/cross_app_audio} 的 handler。 */
    public interface CrossAppAudioBinder {
        @NonNull
        MethodChannel.MethodCallHandler crossAppAudioHandler(@NonNull FlutterEngine engine, @NonNull MethodChannel channel);
    }

    /** 提供 {@code app.fushi.reader/device_owner_auth} 的 handler。 */
    public interface DeviceOwnerAuthBinder {
        @NonNull
        MethodChannel.MethodCallHandler deviceOwnerAuthHandler(@NonNull FlutterEngine engine, @NonNull MethodChannel channel);
    }

    /** 提供 {@code app.fushi.reader/mihon} 的 handler。 */
    public interface MihonBinder {
        @NonNull
        MethodChannel.MethodCallHandler mihonHandler(@NonNull FlutterEngine engine, @NonNull MethodChannel channel);
    }

    /** 提供 {@code app.fushi.reader/music_output} 的 handler。 */
    public interface MusicOutputBinder {
        @NonNull
        MethodChannel.MethodCallHandler musicOutputHandler(@NonNull FlutterEngine engine, @NonNull MethodChannel channel);
    }

    /** 提供 {@code app.fushi.reader/srs_write_relay} 的 handler。 */
    public interface SrsWriteRelayBinder {
        @NonNull
        MethodChannel.MethodCallHandler srsWriteRelayHandler(@NonNull FlutterEngine engine, @NonNull MethodChannel channel);
    }

    /** 提供 {@code app.fushi.reader/srs_write_relay_host} 的 handler。 */
    public interface SrsWriteRelayHostBinder {
        @NonNull
        MethodChannel.MethodCallHandler srsWriteRelayHostHandler(@NonNull FlutterEngine engine, @NonNull MethodChannel channel);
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
            BackupFolderBinder,
            NetworkStatusBinder,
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

    /** 按清单在 engine 上创建 {@code main} 引擎的全部 app 通道并挂上 handler。 */
    public static void bindMainEngine(@NonNull FlutterEngine engine,
            @NonNull MainEngine binder) {
        final BinaryMessenger messenger = engine.getDartExecutor().getBinaryMessenger();
        final MethodChannel splashChannel = new MethodChannel(messenger, ChannelNames.SPLASH);
        splashChannel.setMethodCallHandler(require(binder.splashHandler(engine, splashChannel), ChannelNames.SPLASH));
        final MethodChannel startupTraceChannel = new MethodChannel(messenger, ChannelNames.STARTUP_TRACE);
        startupTraceChannel.setMethodCallHandler(require(binder.startupTraceHandler(engine, startupTraceChannel), ChannelNames.STARTUP_TRACE));
        final MethodChannel ankiChannel = new MethodChannel(messenger, ChannelNames.ANKI);
        ankiChannel.setMethodCallHandler(require(binder.ankiHandler(engine, ankiChannel), ChannelNames.ANKI));
        final MethodChannel ttsChannel = new MethodChannel(messenger, ChannelNames.TTS);
        ttsChannel.setMethodCallHandler(dispatchTts(require(binder.ttsHandler(engine, ttsChannel), ChannelNames.TTS)));
        final MethodChannel updateChannel = new MethodChannel(messenger, ChannelNames.UPDATE);
        updateChannel.setMethodCallHandler(require(binder.updateHandler(engine, updateChannel), ChannelNames.UPDATE));
        final MethodChannel volumeKeysChannel = new MethodChannel(messenger, ChannelNames.VOLUME_KEYS);
        volumeKeysChannel.setMethodCallHandler(require(binder.volumeKeysHandler(engine, volumeKeysChannel), ChannelNames.VOLUME_KEYS));
        final MethodChannel floatingLyricChannel = new MethodChannel(messenger, ChannelNames.FLOATING_LYRIC);
        floatingLyricChannel.setMethodCallHandler(require(binder.floatingLyricHandler(engine, floatingLyricChannel), ChannelNames.FLOATING_LYRIC));
        final MethodChannel floatingDictChannel = new MethodChannel(messenger, ChannelNames.FLOATING_DICT);
        floatingDictChannel.setMethodCallHandler(require(binder.floatingDictHandler(engine, floatingDictChannel), ChannelNames.FLOATING_DICT));
        final MethodChannel lookupImeChannel = new MethodChannel(messenger, ChannelNames.LOOKUP_IME);
        lookupImeChannel.setMethodCallHandler(dispatchLookupIme(require(binder.lookupImeHandler(engine, lookupImeChannel), ChannelNames.LOOKUP_IME)));
        final MethodChannel lifecycleChannel = new MethodChannel(messenger, ChannelNames.LIFECYCLE);
        lifecycleChannel.setMethodCallHandler(require(binder.lifecycleHandler(engine, lifecycleChannel), ChannelNames.LIFECYCLE));
        final MethodChannel fontsChannel = new MethodChannel(messenger, ChannelNames.FONTS);
        fontsChannel.setMethodCallHandler(require(binder.fontsHandler(engine, fontsChannel), ChannelNames.FONTS));
        final MethodChannel safChannel = new MethodChannel(messenger, ChannelNames.SAF);
        safChannel.setMethodCallHandler(require(binder.safHandler(engine, safChannel), ChannelNames.SAF));
        final MethodChannel backupFolderChannel = new MethodChannel(messenger, ChannelNames.BACKUP_FOLDER);
        backupFolderChannel.setMethodCallHandler(dispatchBackupFolder(require(binder.backupFolderHandler(engine, backupFolderChannel), ChannelNames.BACKUP_FOLDER)));
        final MethodChannel networkStatusChannel = new MethodChannel(messenger, ChannelNames.NETWORK_STATUS);
        networkStatusChannel.setMethodCallHandler(dispatchNetworkStatus(require(binder.networkStatusHandler(engine, networkStatusChannel), ChannelNames.NETWORK_STATUS)));
        final MethodChannel migrationChannel = new MethodChannel(messenger, ChannelNames.MIGRATION);
        migrationChannel.setMethodCallHandler(require(binder.migrationHandler(engine, migrationChannel), ChannelNames.MIGRATION));
        final MethodChannel downloadKeepAliveChannel = new MethodChannel(messenger, ChannelNames.DOWNLOAD_KEEP_ALIVE);
        downloadKeepAliveChannel.setMethodCallHandler(require(binder.downloadKeepAliveHandler(engine, downloadKeepAliveChannel), ChannelNames.DOWNLOAD_KEEP_ALIVE));
        final MethodChannel iconSwitchChannel = new MethodChannel(messenger, ChannelNames.ICON_SWITCH);
        iconSwitchChannel.setMethodCallHandler(require(binder.iconSwitchHandler(engine, iconSwitchChannel), ChannelNames.ICON_SWITCH));
        final MethodChannel appShortcutsChannel = new MethodChannel(messenger, ChannelNames.APP_SHORTCUTS);
        appShortcutsChannel.setMethodCallHandler(require(binder.appShortcutsHandler(engine, appShortcutsChannel), ChannelNames.APP_SHORTCUTS));
        final MethodChannel widgetsChannel = new MethodChannel(messenger, ChannelNames.WIDGETS);
        widgetsChannel.setMethodCallHandler(require(binder.widgetsHandler(engine, widgetsChannel), ChannelNames.WIDGETS));
        final MethodChannel feedbackReplyWorkChannel = new MethodChannel(messenger, ChannelNames.FEEDBACK_REPLY_WORK);
        feedbackReplyWorkChannel.setMethodCallHandler(require(binder.feedbackReplyWorkHandler(engine, feedbackReplyWorkChannel), ChannelNames.FEEDBACK_REPLY_WORK));
        final MethodChannel shareChannel = new MethodChannel(messenger, ChannelNames.SHARE);
        shareChannel.setMethodCallHandler(require(binder.shareHandler(engine, shareChannel), ChannelNames.SHARE));
        final MethodChannel clipboardImageChannel = new MethodChannel(messenger, ChannelNames.CLIPBOARD_IMAGE);
        clipboardImageChannel.setMethodCallHandler(require(binder.clipboardImageHandler(engine, clipboardImageChannel), ChannelNames.CLIPBOARD_IMAGE));
        final MethodChannel openWithChannel = new MethodChannel(messenger, ChannelNames.OPEN_WITH);
        openWithChannel.setMethodCallHandler(require(binder.openWithHandler(engine, openWithChannel), ChannelNames.OPEN_WITH));
        final MethodChannel systemProxyChannel = new MethodChannel(messenger, ChannelNames.SYSTEM_PROXY);
        systemProxyChannel.setMethodCallHandler(require(binder.systemProxyHandler(engine, systemProxyChannel), ChannelNames.SYSTEM_PROXY));
        final MethodChannel processExitChannel = new MethodChannel(messenger, ChannelNames.PROCESS_EXIT);
        processExitChannel.setMethodCallHandler(require(binder.processExitHandler(engine, processExitChannel), ChannelNames.PROCESS_EXIT));
        final EventChannel networkChangeChannel = new EventChannel(messenger, ChannelNames.NETWORK_CHANGE);
        networkChangeChannel.setStreamHandler(require(binder.networkChangeHandler(engine, networkChangeChannel), ChannelNames.NETWORK_CHANGE));
        final MethodChannel screenBrightnessChannel = new MethodChannel(messenger, ChannelNames.SCREEN_BRIGHTNESS);
        screenBrightnessChannel.setMethodCallHandler(require(binder.screenBrightnessHandler(engine, screenBrightnessChannel), ChannelNames.SCREEN_BRIGHTNESS));
        final MethodChannel selectionActionsChannel = new MethodChannel(messenger, ChannelNames.SELECTION_ACTIONS);
        selectionActionsChannel.setMethodCallHandler(require(binder.selectionActionsHandler(engine, selectionActionsChannel), ChannelNames.SELECTION_ACTIONS));
        final MethodChannel pictureInPictureChannel = new MethodChannel(messenger, ChannelNames.PICTURE_IN_PICTURE);
        pictureInPictureChannel.setMethodCallHandler(require(binder.pictureInPictureHandler(engine, pictureInPictureChannel), ChannelNames.PICTURE_IN_PICTURE));
        final MethodChannel einkRefreshChannel = new MethodChannel(messenger, ChannelNames.EINK_REFRESH);
        einkRefreshChannel.setMethodCallHandler(require(binder.einkRefreshHandler(engine, einkRefreshChannel), ChannelNames.EINK_REFRESH));
        final MethodChannel secondScreenChannel = new MethodChannel(messenger, ChannelNames.SECOND_SCREEN);
        secondScreenChannel.setMethodCallHandler(require(binder.secondScreenHandler(engine, secondScreenChannel), ChannelNames.SECOND_SCREEN));
        final MethodChannel notificationChannelsChannel = new MethodChannel(messenger, ChannelNames.NOTIFICATION_CHANNELS);
        notificationChannelsChannel.setMethodCallHandler(require(binder.notificationChannelsHandler(engine, notificationChannelsChannel), ChannelNames.NOTIFICATION_CHANNELS));
        final MethodChannel nfcTagWriterChannel = new MethodChannel(messenger, ChannelNames.NFC_TAG_WRITER);
        nfcTagWriterChannel.setMethodCallHandler(require(binder.nfcTagWriterHandler(engine, nfcTagWriterChannel), ChannelNames.NFC_TAG_WRITER));
        final MethodChannel systemOcrChannel = new MethodChannel(messenger, ChannelNames.SYSTEM_OCR);
        systemOcrChannel.setMethodCallHandler(require(binder.systemOcrHandler(engine, systemOcrChannel), ChannelNames.SYSTEM_OCR));
        final MethodChannel floatingBallChannel = new MethodChannel(messenger, ChannelNames.FLOATING_BALL);
        floatingBallChannel.setMethodCallHandler(require(binder.floatingBallHandler(engine, floatingBallChannel), ChannelNames.FLOATING_BALL));
        final MethodChannel crossAppAudioChannel = new MethodChannel(messenger, ChannelNames.CROSS_APP_AUDIO);
        crossAppAudioChannel.setMethodCallHandler(require(binder.crossAppAudioHandler(engine, crossAppAudioChannel), ChannelNames.CROSS_APP_AUDIO));
        final MethodChannel deviceOwnerAuthChannel = new MethodChannel(messenger, ChannelNames.DEVICE_OWNER_AUTH);
        deviceOwnerAuthChannel.setMethodCallHandler(require(binder.deviceOwnerAuthHandler(engine, deviceOwnerAuthChannel), ChannelNames.DEVICE_OWNER_AUTH));
        final MethodChannel mihonChannel = new MethodChannel(messenger, ChannelNames.MIHON);
        mihonChannel.setMethodCallHandler(require(binder.mihonHandler(engine, mihonChannel), ChannelNames.MIHON));
        final MethodChannel musicOutputChannel = new MethodChannel(messenger, ChannelNames.MUSIC_OUTPUT);
        musicOutputChannel.setMethodCallHandler(require(binder.musicOutputHandler(engine, musicOutputChannel), ChannelNames.MUSIC_OUTPUT));
        final MethodChannel srsWriteRelayHostChannel = new MethodChannel(messenger, ChannelNames.SRS_WRITE_RELAY_HOST);
        srsWriteRelayHostChannel.setMethodCallHandler(require(binder.srsWriteRelayHostHandler(engine, srsWriteRelayHostChannel), ChannelNames.SRS_WRITE_RELAY_HOST));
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

    /** 按清单在 engine 上创建 {@code popup} 引擎的全部 app 通道并挂上 handler。 */
    private static void bindPopupEngine(@NonNull FlutterEngine engine,
            @NonNull PopupEngine binder) {
        final BinaryMessenger messenger = engine.getDartExecutor().getBinaryMessenger();
        final MethodChannel ankiChannel = new MethodChannel(messenger, ChannelNames.ANKI);
        ankiChannel.setMethodCallHandler(require(binder.ankiHandler(engine, ankiChannel), ChannelNames.ANKI));
        final MethodChannel popupChannel = new MethodChannel(messenger, ChannelNames.POPUP);
        popupChannel.setMethodCallHandler(require(binder.popupHandler(engine, popupChannel), ChannelNames.POPUP));
        final MethodChannel ttsChannel = new MethodChannel(messenger, ChannelNames.TTS);
        ttsChannel.setMethodCallHandler(dispatchTts(require(binder.ttsHandler(engine, ttsChannel), ChannelNames.TTS)));
        final MethodChannel systemProxyChannel = new MethodChannel(messenger, ChannelNames.SYSTEM_PROXY);
        systemProxyChannel.setMethodCallHandler(require(binder.systemProxyHandler(engine, systemProxyChannel), ChannelNames.SYSTEM_PROXY));
        final MethodChannel selectionActionsChannel = new MethodChannel(messenger, ChannelNames.SELECTION_ACTIONS);
        selectionActionsChannel.setMethodCallHandler(require(binder.selectionActionsHandler(engine, selectionActionsChannel), ChannelNames.SELECTION_ACTIONS));
        final MethodChannel crossAppAudioChannel = new MethodChannel(messenger, ChannelNames.CROSS_APP_AUDIO);
        crossAppAudioChannel.setMethodCallHandler(require(binder.crossAppAudioHandler(engine, crossAppAudioChannel), ChannelNames.CROSS_APP_AUDIO));
        final MethodChannel srsWriteRelayChannel = new MethodChannel(messenger, ChannelNames.SRS_WRITE_RELAY);
        srsWriteRelayChannel.setMethodCallHandler(require(binder.srsWriteRelayHandler(engine, srsWriteRelayChannel), ChannelNames.SRS_WRITE_RELAY));
    }

    /** {@code popup} 引擎的 Dart 入口（清单 AndroidEngine.dartEntrypoint）。 */
    public static final String POPUP_DART_ENTRYPOINT = "popupMain";

    /**
     * 装好 {@code popup} 引擎的全部 app 通道，再执行它的 Dart 入口 {@code popupMain}：
     * 通道种类与入口函数出自清单同一条目，配不错。
     */
    public static void startPopupEngine(@NonNull FlutterEngine engine,
            @NonNull PopupEngine binder) {
        bindPopupEngine(engine, binder);
        engine.getDartExecutor().executeDartEntrypoint(
                new DartExecutor.DartEntrypoint(
                        FlutterInjector.instance().flutterLoader().findAppBundlePath(),
                        POPUP_DART_ENTRYPOINT));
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

    /** 按清单在 engine 上创建 {@code secondScreen} 引擎的全部 app 通道并挂上 handler。 */
    private static void bindSecondScreenEngine(@NonNull FlutterEngine engine,
            @NonNull SecondScreenEngine binder) {
        final BinaryMessenger messenger = engine.getDartExecutor().getBinaryMessenger();
        final MethodChannel ankiChannel = new MethodChannel(messenger, ChannelNames.ANKI);
        ankiChannel.setMethodCallHandler(require(binder.ankiHandler(engine, ankiChannel), ChannelNames.ANKI));
        final MethodChannel ttsChannel = new MethodChannel(messenger, ChannelNames.TTS);
        ttsChannel.setMethodCallHandler(dispatchTts(require(binder.ttsHandler(engine, ttsChannel), ChannelNames.TTS)));
        final MethodChannel systemProxyChannel = new MethodChannel(messenger, ChannelNames.SYSTEM_PROXY);
        systemProxyChannel.setMethodCallHandler(require(binder.systemProxyHandler(engine, systemProxyChannel), ChannelNames.SYSTEM_PROXY));
        final MethodChannel secondScreenChannel = new MethodChannel(messenger, ChannelNames.SECOND_SCREEN);
        secondScreenChannel.setMethodCallHandler(require(binder.secondScreenHandler(engine, secondScreenChannel), ChannelNames.SECOND_SCREEN));
        final MethodChannel crossAppAudioChannel = new MethodChannel(messenger, ChannelNames.CROSS_APP_AUDIO);
        crossAppAudioChannel.setMethodCallHandler(require(binder.crossAppAudioHandler(engine, crossAppAudioChannel), ChannelNames.CROSS_APP_AUDIO));
        final MethodChannel srsWriteRelayChannel = new MethodChannel(messenger, ChannelNames.SRS_WRITE_RELAY);
        srsWriteRelayChannel.setMethodCallHandler(require(binder.srsWriteRelayHandler(engine, srsWriteRelayChannel), ChannelNames.SRS_WRITE_RELAY));
    }

    /** {@code secondScreen} 引擎的 Dart 入口（清单 AndroidEngine.dartEntrypoint）。 */
    public static final String SECOND_SCREEN_DART_ENTRYPOINT = "secondScreenMain";

    /**
     * 装好 {@code secondScreen} 引擎的全部 app 通道，再执行它的 Dart 入口 {@code secondScreenMain}：
     * 通道种类与入口函数出自清单同一条目，配不错。
     */
    public static void startSecondScreenEngine(@NonNull FlutterEngine engine,
            @NonNull SecondScreenEngine binder) {
        bindSecondScreenEngine(engine, binder);
        engine.getDartExecutor().executeDartEntrypoint(
                new DartExecutor.DartEntrypoint(
                        FlutterInjector.instance().flutterLoader().findAppBundlePath(),
                        SECOND_SCREEN_DART_ENTRYPOINT));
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

    /** 按清单在 engine 上创建 {@code srsWriteHost} 引擎的全部 app 通道并挂上 handler。 */
    private static void bindSrsWriteHostEngine(@NonNull FlutterEngine engine,
            @NonNull SrsWriteHostEngine binder) {
        final BinaryMessenger messenger = engine.getDartExecutor().getBinaryMessenger();
        final MethodChannel ankiChannel = new MethodChannel(messenger, ChannelNames.ANKI);
        ankiChannel.setMethodCallHandler(require(binder.ankiHandler(engine, ankiChannel), ChannelNames.ANKI));
        final MethodChannel ttsChannel = new MethodChannel(messenger, ChannelNames.TTS);
        ttsChannel.setMethodCallHandler(dispatchTts(require(binder.ttsHandler(engine, ttsChannel), ChannelNames.TTS)));
        final MethodChannel systemProxyChannel = new MethodChannel(messenger, ChannelNames.SYSTEM_PROXY);
        systemProxyChannel.setMethodCallHandler(require(binder.systemProxyHandler(engine, systemProxyChannel), ChannelNames.SYSTEM_PROXY));
        final MethodChannel crossAppAudioChannel = new MethodChannel(messenger, ChannelNames.CROSS_APP_AUDIO);
        crossAppAudioChannel.setMethodCallHandler(require(binder.crossAppAudioHandler(engine, crossAppAudioChannel), ChannelNames.CROSS_APP_AUDIO));
        final MethodChannel srsWriteRelayChannel = new MethodChannel(messenger, ChannelNames.SRS_WRITE_RELAY);
        srsWriteRelayChannel.setMethodCallHandler(require(binder.srsWriteRelayHandler(engine, srsWriteRelayChannel), ChannelNames.SRS_WRITE_RELAY));
        final MethodChannel srsWriteRelayHostChannel = new MethodChannel(messenger, ChannelNames.SRS_WRITE_RELAY_HOST);
        srsWriteRelayHostChannel.setMethodCallHandler(require(binder.srsWriteRelayHostHandler(engine, srsWriteRelayHostChannel), ChannelNames.SRS_WRITE_RELAY_HOST));
    }

    /** {@code srsWriteHost} 引擎的 Dart 入口（清单 AndroidEngine.dartEntrypoint）。 */
    public static final String SRS_WRITE_HOST_DART_ENTRYPOINT = "srsWriteHostMain";

    /**
     * 装好 {@code srsWriteHost} 引擎的全部 app 通道，再执行它的 Dart 入口 {@code srsWriteHostMain}：
     * 通道种类与入口函数出自清单同一条目，配不错。
     */
    public static void startSrsWriteHostEngine(@NonNull FlutterEngine engine,
            @NonNull SrsWriteHostEngine binder) {
        bindSrsWriteHostEngine(engine, binder);
        engine.getDartExecutor().executeDartEntrypoint(
                new DartExecutor.DartEntrypoint(
                        FlutterInjector.instance().flutterLoader().findAppBundlePath(),
                        SRS_WRITE_HOST_DART_ENTRYPOINT));
    }

    /** Kotlin 平台类型 / 反射等仍可能交回 null：当场失败，不留没挂 handler 的通道。 */
    @NonNull
    private static <T> T require(T handler, @NonNull String channel) {
        if (handler == null) {
            throw new IllegalStateException(channel + ": binder 交回了 null handler");
        }
        return handler;
    }
}
