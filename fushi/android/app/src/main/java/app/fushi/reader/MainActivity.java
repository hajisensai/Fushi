// Derived from the AnkiDroid API Sample

package app.fushi.reader;

import android.app.Activity;
import android.content.Intent;
import android.content.pm.PackageInfo;
import android.content.pm.PackageManager;
import android.content.pm.Signature;
import android.content.pm.SigningInfo;
import android.os.Build;
import android.os.Bundle;
import android.os.Environment;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.media.AudioManager;
import android.database.Cursor;
import android.provider.DocumentsContract;
import android.provider.MediaStore;
import android.provider.OpenableColumns;
import android.view.KeyEvent;
import android.view.MotionEvent;
import android.view.WindowManager;
import android.window.SplashScreenView;
import androidx.annotation.NonNull;
import android.net.Uri;

import io.flutter.embedding.engine.FlutterEngine;
import io.flutter.plugin.common.EventChannel;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;

import android.provider.Settings;
import android.content.SharedPreferences;
import android.graphics.drawable.ColorDrawable;
import androidx.core.content.FileProvider;

import java.io.BufferedReader;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.TreeSet;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

import app.fushi.reader.constants.ChannelNames;
import app.fushi.reader.constants.FloatingColors;
import app.fushi.reader.constants.FushiEngineChannels;
import app.fushi.reader.constants.PreferenceKeys;

import androidx.documentfile.provider.DocumentFile;

import com.ryanheise.audioservice.AudioServiceActivity;
import android.content.Context;
import android.content.res.Configuration;
import app.fushi.reader.mihon.MihonChannelHandler;

public class MainActivity extends AudioServiceActivity
        implements FushiEngineChannels.MainEngine, FushiEngineChannels.LookupImeMethodHandler {
    private static final String SPLASH_PREFS = PreferenceKeys.FILE_SPLASH;
    private static final int SAF_PICK_DIR_REQUEST = 1001;
    // BUG-427/TODO-852: install-permission gate result code. Distinct from
    // SAF_PICK_DIR_REQUEST so onActivityResult can tell the two flows apart.
    private static final int INSTALL_PERMISSION_REQUEST = 1002;
    // Native SAF pickers that RESOLVE the picked content URI to a real
    // filesystem path (no copy). Distinct from the copy-based 1001 so
    // onActivityResult routes them to path resolution instead of a tree copy.
    private static final int SAF_PICK_REAL_DIR_REQUEST = 1003;
    private static final int SAF_PICK_REAL_FILE_REQUEST = 1004;
    private static MethodChannel floatingLyricChannel;
    private static MethodChannel floatingDictChannel;

    private Activity context;
    private AnkiChannelHandler ankiChannelHandler;
    private TtsChannelHandler ttsChannelHandler;
    private MihonChannelHandler mihonChannelHandler;
    // 系统画中画。持有 Activity，所以是实例而不是静态注册：onDestroy 要断开它，
    // onPictureInPictureModeChanged 要把系统的进出事件转发给它。
    private PictureInPictureChannelHandler pictureInPictureChannelHandler;
    private MusicOutputChannelHandler musicOutputChannelHandler;
    // 互联配对链接写 NFC 贴纸：读卡模式挂在 Activity 上，同样是实例、onDestroy 断开。
    private NfcTagWriterChannelHandler nfcTagWriterChannelHandler;
    private MethodChannel.Result pendingSafResult;
    private String pendingSafDestPath;
    // BUG-427/TODO-852: when API 26+ has no install permission we route the
    // user to the system "install unknown apps" setting with
    // startActivityForResult and stash the in-flight MethodChannel.Result +
    // the already-validated cache-dir APK path here, so onActivityResult /
    // onResume can resume the install once permission is granted instead of
    // tearing the download session down and forcing a re-download.
    private MethodChannel.Result pendingInstallResult;
    private String pendingInstallApkPath;
    private final ExecutorService ioExecutor = Executors.newFixedThreadPool(2);

    // Reader opens this gate when volume-key page turning is enabled so
    // dispatchKeyEvent swallows VOLUME_UP/DOWN and forwards them to Dart.
    private volatile boolean volumeKeyIntercept = false;
    private MethodChannel volumeKeyChannel;

    // Controller triggers (LT / RT) reach Android only as joystick motion axes,
    // which the Flutter engine drops on the floor; this bridge turns their
    // press / release edges into the KEYCODE_BUTTON_L2 / R2 key events the Dart
    // shortcut layer already binds and captures. Fed from
    // dispatchGenericMotionEvent, emits through dispatchKeyEvent so the
    // synthesized keys take the exact route a physical L2 / R2 button would.
    private final GamepadTriggerKeySynthesizer gamepadTriggers =
            new GamepadTriggerKeySynthesizer(this::dispatchKeyEvent);

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        StartupTrace.mark("activity-enter");
        // Splash 缓存只设置窗口背景；保留系统 uiMode，让 Flutter 正确跟随系统明暗。
        SharedPreferences splashPrefs = getSharedPreferences(SPLASH_PREFS, MODE_PRIVATE);
        int bgColor = splashPrefs.getInt(PreferenceKeys.SPLASH_BG_COLOR, 0);
        if (bgColor != 0) {
            getWindow().setBackgroundDrawable(new ColorDrawable(bgColor));
        }
        context = MainActivity.this;
        // Whole app runs on Impeller; the Skia switch was removed. Delete the stale
        // render-backend prefs file (impellerDisabled) left by older versions.
        // deleteSharedPreferences removes the file itself, so this only does work on
        // the first launch after upgrading; afterwards there is nothing to delete.
        // (The old edit().clear().apply() recreated and rewrote an empty file on
        // every onCreate instead of clearing it once.)
        deleteSharedPreferences(PreferenceKeys.FILE_RENDER);
        ankiChannelHandler = new AnkiChannelHandler(context);
        ttsChannelHandler = new TtsChannelHandler(context);
        pictureInPictureChannelHandler = new PictureInPictureChannelHandler(context);
        musicOutputChannelHandler = new MusicOutputChannelHandler(context);
        nfcTagWriterChannelHandler = new NfcTagWriterChannelHandler(context);
        // Manga extensions are an optional subsystem. Its constructor wires up
        // Injekt, whose reified type resolution is only as sound as the R8 keep
        // rules (a stale keep rule once made this throw on every launch and
        // bricked the whole app). Nothing else in Fushi depends on it, so a
        // failure here degrades to "manga extensions unavailable" instead of
        // taking down startup: the Dart side already maps an unregistered
        // channel to MihonRuntimeException('UNAVAILABLE').
        try {
            mihonChannelHandler = new MihonChannelHandler(getApplication());
        } catch (Throwable e) {
            mihonChannelHandler = null;
            android.util.Log.e("fushi-mihon",
                "Mihon runtime init failed; manga extensions disabled this session", e);
        }

        StartupTrace.mark("activity-pre-super");
        super.onCreate(savedInstanceState);

        disableSystemFocusHighlight();

        // Android 12+ 的系统启动画面默认在 app 首帧画出后再淡出约 200 ms，首页（连同
        // 侧栏、背景）是从启动底色里慢慢透出来的。启动画面本来就是纯色、与首帧同底色
        // （launch_background），淡出没有东西可过渡：首帧一到直接撤掉。
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            getSplashScreen().setOnExitAnimationListener(SplashScreenView::remove);
        }
        StartupTrace.mark("activity-super-create");
        // 阅读器主窗口请求系统最高刷新率（收敛到共享 HighRefreshRate，与查词弹窗
        // PopupDictFlutterActivity / 悬浮窗共用同一实现，见 HighRefreshRate.java）。
        HighRefreshRate.applyToActivity(this);
        // 「用其他应用打开」/ 分享进来的书（OpenWithChannel）。重建（savedInstanceState
        // 非空）时 getIntent() 还是当初那个已经收过的 intent，不再收第二次。
        if (savedInstanceState == null) {
            OpenWithChannel.offer(this, getIntent());
        }
    }

    @Override
    protected void onNewIntent(@NonNull Intent intent) {
        super.onNewIntent(intent);
        OpenWithChannel.offer(this, intent);
    }

    // BUG-195: On API 26+ every View defaults to defaultFocusHighlightEnabled=true,
    // so when touch mode is exited the framework draws a system focus rectangle on
    // the currently focused View -- including the FlutterView host that hosts the
    // whole UI. On some skins (Samsung OneUI 6.5) that system frame overlaps Fushi's
    // own keyboard/gamepad focus ring drawn in Flutter (see fushi_focus_ring.dart),
    // giving a double highlight. We disable only the Android system default highlight
    // here; the Flutter self-drawn focus ring and focus navigation are untouched.
    // Done in code on the decorView (rather than only a theme attribute) because the
    // FlutterSurfaceView host is created programmatically inside super.onCreate, so a
    // direct setDefaultFocusHighlightEnabled(false) on the window's view hierarchy is
    // the deterministic place to kill it.
    //
    // BUG-3485: defaultFocusHighlightEnabled is a PER-VIEW flag -- setting it on the
    // decorView never reached the full-screen FlutterView, which is the view that
    // actually holds focus. Once a gamepad press left touch mode, the system drew
    // its frame around the FlutterView (= a faint ring along the screen edges) even
    // with Fushi's own focus ring turned off. So the suppression now targets the
    // FlutterView and, through a global focus-change listener, whatever view
    // (e.g. a WebView platform view) takes focus later.
    private boolean focusHighlightListenerInstalled = false;

    private void disableSystemFocusHighlight() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            android.view.View decorView = getWindow().getDecorView();
            if (decorView != null) {
                decorView.setDefaultFocusHighlightEnabled(false);
                if (!focusHighlightListenerInstalled) {
                    decorView.getViewTreeObserver().addOnGlobalFocusChangeListener(
                            (oldFocus, newFocus) -> {
                                if (newFocus != null) {
                                    newFocus.setDefaultFocusHighlightEnabled(false);
                                }
                            });
                    focusHighlightListenerInstalled = true;
                }
            }
            android.view.View flutterView = findViewById(FLUTTER_VIEW_ID);
            if (flutterView != null) {
                flutterView.setDefaultFocusHighlightEnabled(false);
            }
            android.view.View focused = getCurrentFocus();
            if (focused != null) {
                focused.setDefaultFocusHighlightEnabled(false);
            }
        }
    }

    // BUG-3485: key events only reach Flutter through the FOCUSED view chain
    // (ViewGroup.dispatchKeyEvent forwards to mFocused). Since API 28 a window in
    // touch mode is not given initial focus, so after launch (or after a focused
    // platform view went away) no view is focused: a gamepad BUTTON_B never reaches
    // FlutterView, the app reports it unhandled, and Generic.kcm's `fallback BACK`
    // pops the page -- bypassing the shortcut registry, so clearing every "back"
    // binding did nothing. A and Y only "fixed" it because their fallbacks
    // (DPAD_CENTER / SPACE) are navigation/typing keys that leave touch mode, which
    // makes ViewRootImpl hand default focus to the FlutterView. Give the
    // FlutterView (focusable in touch mode) focus before dispatching instead, so
    // the very first key is decided by Flutter's own key pipeline.
    private void ensureKeyFocusTarget() {
        if (getCurrentFocus() != null) return;
        android.view.View flutterView = findViewById(FLUTTER_VIEW_ID);
        if (flutterView != null) {
            flutterView.requestFocus();
        }
    }

    // BUG-438/TODO-889: a gamepad connect/disconnect is a keyboard/navigation
    // configuration change. This Activity declares both keyboard AND navigation in
    // android:configChanges (the navigation flag is essential: a gamepad is a
    // navigation input device, so without it CONFIG_NAVIGATION changes recreate the
    // Activity instead of calling onConfigurationChanged, re-exposing the system
    // focus frame and a load spinner). With them declared Flutter keeps the Activity
    // alive and onConfigurationChanged fires instead of a recreate; re-apply the
    // system focus-highlight suppression here too, because the framework can reset
    // defaultFocusHighlightEnabled when input config changes.
    @Override
    public void onConfigurationChanged(@NonNull Configuration newConfig) {
        super.onConfigurationChanged(newConfig);
        disableSystemFocusHighlight();
    }

    // 系统画中画的**唯一**回程。用户从小窗的关闭 / 还原按钮退出时不经过我们的
    // enter()，Dart 侧只有收到这条才知道自己已经不在 PiP 里。
    //
    // 进出 PiP 同时是一次配置变更：本 Activity 的 android:configChanges 已声明
    // orientation|screenSize|smallestScreenSize|screenLayout，因此 Activity 不会被
    // 重建、播放不会断；少任何一项都会变成 recreate，表现为切小窗时视频从头开始。
    @Override
    public void onPictureInPictureModeChanged(
            boolean isInPictureInPictureMode, @NonNull Configuration newConfig) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig);
        if (pictureInPictureChannelHandler != null) {
            pictureInPictureChannelHandler.notifyModeChanged(isInPictureInPictureMode);
        }
    }

    @Override
    protected void onDestroy() {
        CrossAppAudioChannel.unregisterMain();
        SrsWriteRelay.detachMain(getFlutterEngine());
        if (ttsChannelHandler != null) {
            ttsChannelHandler.destroy();
        }
        if (mihonChannelHandler != null) {
            mihonChannelHandler.destroy();
            mihonChannelHandler = null;
        }
        // Activity 销毁后再往 Dart 侧 invoke 是对死引擎说话；置空后
        // notifyModeChanged 退化成安全 no-op。
        if (nfcTagWriterChannelHandler != null) {
            nfcTagWriterChannelHandler.destroy();
            nfcTagWriterChannelHandler = null;
        }
        if (pictureInPictureChannelHandler != null) {
            pictureInPictureChannelHandler.destroy();
            pictureInPictureChannelHandler = null;
        }
        if (musicOutputChannelHandler != null) {
            musicOutputChannelHandler.destroy();
            musicOutputChannelHandler = null;
        }
        // HBK-AUDIT-057: the static floating-service channels are bound to this
        // engine's messenger; clear their handlers and null them so stale
        // notify*() calls after teardown become safe no-ops instead of
        // targeting a dead FlutterEngine.
        if (floatingLyricChannel != null) {
            floatingLyricChannel.setMethodCallHandler(null);
            floatingLyricChannel = null;
        }
        if (floatingDictChannel != null) {
            floatingDictChannel.setMethodCallHandler(null);
            floatingDictChannel = null;
        }
        FloatingBallChannel.detach(getFlutterEngine());
        SecondScreenDisplay.detach();
        OpenWithChannel.detach();
        ioExecutor.shutdownNow();
        super.onDestroy();
    }

    // HBK-AUDIT-057: capture the static channel into a final local before
    // posting; the posted lambda must not re-read the field, which onDestroy
    // may null in between (TOCTOU NPE). invokeMethod on a detached channel is a
    // benign no-op.
    public static void notifyFloatingLyricEvent(String method, Map<String, Object> arguments) {
        final MethodChannel ch = floatingLyricChannel;
        if (ch == null) return;
        new Handler(Looper.getMainLooper()).post(() -> ch.invokeMethod(method, arguments));
    }

    public static void notifyFloatingDictEvent(String method, Object arguments) {
        final MethodChannel ch = floatingDictChannel;
        if (ch == null) return;
        new Handler(Looper.getMainLooper()).post(() -> ch.invokeMethod(method, arguments));
    }

    public static void notifyFloatingDictAnki(String word, String reading, String meaning) {
        final MethodChannel ch = floatingDictChannel;
        if (ch == null) return;
        java.util.HashMap<String, Object> args = new java.util.HashMap<>();
        args.put("word", word);
        args.put("reading", reading);
        args.put("meaning", meaning);
        new Handler(Looper.getMainLooper()).post(() -> ch.invokeMethod("ankiExport", args));
    }

    // TODO-112 / BUG-196: volume keys must NEVER reach the FlutterView key
    // pipeline. super.dispatchKeyEvent() forwards the event to the view hierarchy
    // (including FlutterView) BEFORE Activity.onKeyDown adjusts the volume, so the
    // raw VOLUME_UP/DOWN leaked into Flutter and flipped FocusManager's highlight
    // mode to "traditional" -> a stray focus ring appeared on the reading content
    // even when volume-key page turning was OFF and the user only ever touched the
    // screen. We intercept volume keys here for BOTH states and never call super
    // for them:
    //   * intercept ON  (page turning): forward the key-down to Dart, swallow it
    //     (no volume change), exactly as before.
    //   * intercept OFF (default): adjust the system volume ourselves with
    //     adjustSuggestedStreamVolume(USE_DEFAULT_STREAM_TYPE, FLAG_SHOW_UI) — the
    //     standard "behave like the hardware volume key" API (picks the active
    //     stream, shows the volume slider) — so the buttons still work normally,
    //     but the event no longer pollutes Flutter's focus highlight mode.
    @Override
    public boolean dispatchKeyEvent(KeyEvent event) {
        int code = event.getKeyCode();
        if (code == KeyEvent.KEYCODE_VOLUME_UP || code == KeyEvent.KEYCODE_VOLUME_DOWN) {
            if (event.getAction() != KeyEvent.ACTION_DOWN) {
                // Consume the UP edge too so it never reaches FlutterView either;
                // the DOWN edge already did the work below.
                return true;
            }
            if (volumeKeyIntercept) {
                if (volumeKeyChannel != null) {
                    final String method = code == KeyEvent.KEYCODE_VOLUME_UP
                            ? "onVolumeUp"
                            : "onVolumeDown";
                    new Handler(Looper.getMainLooper()).post(() -> {
                        volumeKeyChannel.invokeMethod(method, null);
                    });
                }
                return true;
            }
            adjustSystemVolume(code == KeyEvent.KEYCODE_VOLUME_UP);
            return true;
        }
        ensureKeyFocusTarget();
        // A controller's combined source (0x501 / 0x701) would reach Dart as a
        // keyboard event; see ControllerKeySource. Already-narrowed events
        // (Flutter's own redispatch) pass through as the same object.
        final int flutterSource = ControllerKeySource.forFlutter(event.getSource());
        if (flutterSource != event.getSource()) {
            final KeyEvent narrowed = new KeyEvent(event);
            narrowed.setSource(flutterSource);
            return super.dispatchKeyEvent(narrowed);
        }
        return super.dispatchKeyEvent(event);
    }

    // Controller trigger axes → L2 / R2 key events (see GamepadTriggerKeySynthesizer).
    // Observe only, then let the event continue: the return value must stay the
    // framework's own — a joystick MotionEvent nobody consumes is what makes
    // ViewRootImpl synthesize the D-pad keys from the hat axes, so consuming it
    // here would silently kill the controller's D-pad.
    @Override
    public boolean dispatchGenericMotionEvent(MotionEvent event) {
        gamepadTriggers.onGenericMotionEvent(event);
        return super.dispatchGenericMotionEvent(event);
    }

    @Override
    protected void onPause() {
        // A trigger still pulled when the app goes to the background (or the
        // controller disconnects) would otherwise leave L2 / R2 stuck down.
        gamepadTriggers.releaseAll(SystemClock.uptimeMillis());
        super.onPause();
    }

    // Mirror the OS hardware-volume-key behaviour without routing the key through
    // FlutterView. USE_DEFAULT_STREAM_TYPE lets the framework pick the active
    // audio stream (music while playing, ring otherwise) and FLAG_SHOW_UI shows
    // the standard volume slider, so the user sees no difference from the default.
    private void adjustSystemVolume(boolean raise) {
        AudioManager audioManager =
                (AudioManager) getSystemService(Context.AUDIO_SERVICE);
        if (audioManager == null) return;
        int direction = raise
                ? AudioManager.ADJUST_RAISE
                : AudioManager.ADJUST_LOWER;
        audioManager.adjustSuggestedStreamVolume(
                direction,
                AudioManager.USE_DEFAULT_STREAM_TYPE,
                AudioManager.FLAG_SHOW_UI);
    }

    /**
     * BUG-2098：把系统运行时权限结果转发给 {@link AnkiChannelHandler}。
     *
     * <p>此前整个 app 没有任何 onRequestPermissionsResult 实现：AnkiDroid 权限请求
     * 发出去就没人接结果，Dart 侧也就无从等待，权限对话框还开着错误就已经报完了。
     * 仍先调 super（Flutter 插件的权限回调也走这里）。
     */
    @Override
    public void onRequestPermissionsResult(int requestCode, @NonNull String[] permissions,
                                           @NonNull int[] grantResults) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults);
        if (ankiChannelHandler != null) {
            ankiChannelHandler.onRequestPermissionsResult(requestCode, permissions, grantResults);
        }
    }

    @Override
    protected void onActivityResult(int requestCode, int resultCode, Intent data) {
        super.onActivityResult(requestCode, resultCode, data);
        // 上锁作品的系统验证（API 24–28 的确认锁屏页）。
        if (DeviceOwnerAuthChannel.onActivityResult(requestCode, resultCode)) return;
        // 自动备份的用户文件夹（SAF 树 + 持久授权）。
        if (BackupFolderChannel.onActivityResult(requestCode, resultCode, data)) return;
        if (requestCode == SAF_PICK_DIR_REQUEST) {
            if (pendingSafResult == null) return;
            final MethodChannel.Result safResult = pendingSafResult;
            final String destPath = pendingSafDestPath;
            pendingSafResult = null;
            pendingSafDestPath = null;
            if (resultCode != Activity.RESULT_OK || data == null || data.getData() == null) {
                safResult.success(null);
                return;
            }
            Uri treeUri = data.getData();
            ioExecutor.execute(() -> {
                try {
                    DocumentFile dir = DocumentFile.fromTreeUri(context, treeUri);
                    if (dir == null || !dir.exists()) {
                        new Handler(Looper.getMainLooper()).post(() ->
                            safResult.error("NOT_FOUND", "Directory not found", null));
                        return;
                    }
                    File destDir = new File(destPath);
                    if (destDir.exists()) deleteRecursive(destDir);
                    destDir.mkdirs();
                    copyDocumentTree(dir, destDir);
                    new Handler(Looper.getMainLooper()).post(() ->
                        safResult.success(destPath));
                } catch (Exception e) {
                    new Handler(Looper.getMainLooper()).post(() ->
                        safResult.error("SAF_ERROR", e.getMessage(), null));
                }
            });
            return;
        }
        if (requestCode == SAF_PICK_REAL_DIR_REQUEST
                || requestCode == SAF_PICK_REAL_FILE_REQUEST) {
            if (pendingSafResult == null) return;
            final MethodChannel.Result safResult = pendingSafResult;
            pendingSafResult = null;
            if (resultCode != Activity.RESULT_OK || data == null
                    || data.getData() == null) {
                safResult.success(null); // user cancelled
                return;
            }
            final Uri pickedUri = data.getData();
            final boolean isTree = requestCode == SAF_PICK_REAL_DIR_REQUEST;
            ioExecutor.execute(() -> {
                String resolved = resolveSafRealPath(pickedUri, isTree);
                // BUG-2265: provenance comes from resolution, never from the
                // provider name or the returned path's spelling. A cache copy
                // must be consumed/copied by the importer, never referenced.
                final boolean isRealPath = resolved != null;
                // Files: unresolved providers remain usable via a cache copy.
                // Folders: no fallback (dart:io cannot read a cloud tree anyway).
                if (resolved == null && !isTree) {
                    resolved = copyUriToCache(pickedUri);
                }
                final Object pickedResult;
                if (isTree || resolved == null) {
                    // Keep the directory channel's existing String contract.
                    pickedResult = resolved;
                } else {
                    Map<String, Object> fileResult = new java.util.HashMap<>();
                    fileResult.put("path", resolved);
                    fileResult.put("isRealPath", isRealPath);
                    pickedResult = fileResult;
                }
                // null = user picked a folder we cannot map, or a copy failure.
                new Handler(Looper.getMainLooper()).post(() ->
                    safResult.success(pickedResult));
            });
            return;
        }
        if (requestCode == INSTALL_PERMISSION_REQUEST) {
            // BUG-427/TODO-852: returning from the "install unknown apps"
            // setting. resultCode is usually RESULT_CANCELED here (the settings
            // page does not setResult), so we re-check canRequestPackageInstalls
            // rather than trust resultCode. On success we resume the install
            // with the stashed, already-cache-dir-validated APK path — the
            // updater never re-downloads (HBK-AUDIT-058).
            resumePendingInstall();
        }
    }

    @Override
    protected void onResume() {
        super.onResume();
        // BUG-3602/3603：截屏 OCR 的宿主 Activity 被 ROM 静默丢弃、或 screenOcrFinished
        // 在主界面销毁期间没送到时，应用内悬浮球会一直藏着；回到前台时按真实状态收尾。
        FloatingBallChannel.onHostResumed();
        // BUG-438/TODO-889: re-apply the system focus-highlight suppression on
        // resume. disableSystemFocusHighlight() runs once in onCreate. With
        // navigation now in android:configChanges a gamepad plug/unplug is kept
        // alive (onConfigurationChanged), but onResume is still a belt-and-braces
        // path for skins that re-attach the decorView and reset
        // defaultFocusHighlightEnabled back to true, re-exposing the system focus
        // rectangle over Fushi own focus ring. Re-applying here (and in
        // onConfigurationChanged) keeps it killed.
        disableSystemFocusHighlight();
        // BUG-427/TODO-852: belt-and-braces for OEMs whose settings page does
        // not deliver onActivityResult after the permission grant. If a pending
        // install is still parked and the permission is now granted, resume it
        // here. resumePendingInstall is a no-op when nothing is parked, and only
        // proceeds when canRequestPackageInstalls is true, so a benign onResume
        // (e.g. permission still off) leaves the pending result intact for the
        // user to grant later — it never double-fires the MethodChannel.Result.
        if (pendingInstallResult != null
                && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O
                && context.getPackageManager().canRequestPackageInstalls()) {
            resumePendingInstall();
        }
    }

    // BUG-427/TODO-852: finalize a parked install-permission request exactly
    // once. Clears the stashed fields up front so it can never re-enter, then
    // decides the single terminal outcome for the in-flight Result:
    //   * permission still not granted -> INSTALL_PERMISSION_REQUIRED (Dart
    //     keeps the apk and offers a manual retry);
    //   * stashed path lost -> INSTALL_ERROR;
    //   * otherwise resume the install with the already-validated cache-dir apk.
    private void resumePendingInstall() {
        final MethodChannel.Result installResult = pendingInstallResult;
        final String apkPath = pendingInstallApkPath;
        pendingInstallResult = null;
        pendingInstallApkPath = null;
        if (installResult == null) return;
        boolean granted = Build.VERSION.SDK_INT >= Build.VERSION_CODES.O
                && context.getPackageManager().canRequestPackageInstalls();
        if (!granted) {
            installResult.error("INSTALL_PERMISSION_REQUIRED",
                "Enable installing unknown apps for Fushi, then retry", null);
            return;
        }
        if (apkPath == null || apkPath.isEmpty()) {
            installResult.error("INSTALL_ERROR",
                "Pending install APK path was lost", null);
            return;
        }
        launchApkInstaller(new File(apkPath), installResult);
    }

    // BUG-427/TODO-852: the actual FileProvider + ACTION_VIEW install launch,
    // shared by the permission-already-granted path and the resume path so the
    // intent construction lives in exactly one place (no copy drift). Reports
    // the terminal outcome on the supplied Result.
    private void launchApkInstaller(File apkFile, MethodChannel.Result result) {
        try {
            Uri apkUri = FileProvider.getUriForFile(
                    context,
                    BuildConfig.APPLICATION_ID + ".provider",
                    apkFile);
            Intent intent = new Intent(Intent.ACTION_VIEW);
            intent.setDataAndType(apkUri, "application/vnd.android.package-archive");
            intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
            context.startActivity(intent);
            result.success(true);
        } catch (Exception e) {
            result.error("INSTALL_ERROR", e.getMessage(), null);
        }
    }

    private static boolean isAccessibilityServiceEnabled(Context context,
            Class<?> serviceClass) {
        String prefString = android.provider.Settings.Secure.getString(
                context.getContentResolver(),
                android.provider.Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES);
        if (prefString == null) return false;
        String flatName = context.getPackageName() + "/"
                + serviceClass.getName();
        return prefString.contains(flatName);
    }

    private void deleteRecursive(File f) {
        if (f.isDirectory()) {
            File[] children = f.listFiles();
            if (children != null) {
                for (File child : children) deleteRecursive(child);
            }
        }
        f.delete();
    }

    @Override
    public void configureFlutterEngine(@NonNull FlutterEngine flutterEngine) {
        StartupTrace.mark("engine-ready");
        super.configureFlutterEngine(flutterEngine);
        StartupTrace.mark("plugins-registered");
        // 主引擎该有的 app 通道由通道清单（fushi/tool/platform_channels/manifest.dart）生成的
        // FushiEngineChannels.MainEngine 约束：清单加了通道而这里没有对应 bind 就编译不过。
        FushiEngineChannels.bindMainEngine(flutterEngine, this);
        StartupTrace.mark("channels-installed");
    }

    @NonNull
    @Override
    public MethodChannel.MethodCallHandler startupTraceHandler(
            @NonNull FlutterEngine flutterEngine, @NonNull MethodChannel channel) {
        return StartupTrace.handler();
    }

    @NonNull
    @Override
    public MethodChannel.MethodCallHandler srsWriteRelayHostHandler(
            @NonNull FlutterEngine flutterEngine, @NonNull MethodChannel channel) {
        // BUG-5542：辅助进程（:popup / :second_screen）转交来的复习写入交给本引擎执行；本引擎开主库前
        // 先让替它执行写入的无界面引擎（若有）交出主库。
        return SrsWriteRelay.attachMain(flutterEngine, channel, getApplicationContext());
    }

    @NonNull
    @Override
    public MethodChannel.MethodCallHandler feedbackReplyWorkHandler(
            @NonNull FlutterEngine flutterEngine, @NonNull MethodChannel channel) {
        // 反馈回复后台检查的排程：纯原生 Worker，不起 Flutter 引擎（反馈 yjn-3h8B-7）。
        return app.fushi.reader.feedback.FeedbackReplyWorkChannel.handler(getApplicationContext());
    }

    @NonNull
    @Override
    public MethodChannel.MethodCallHandler selectionActionsHandler(
            @NonNull FlutterEngine flutterEngine, @NonNull MethodChannel channel) {
        return SelectionActionChannel.handler(this);
    }

    @NonNull
    @Override
    public MethodChannel.MethodCallHandler shareHandler(
            @NonNull FlutterEngine flutterEngine, @NonNull MethodChannel channel) {
        // 文件分享：Dart 侧先异步落好快照，这里只拼 Intent，主线程不做文件 I/O（BUG-4740）。
        return FushiShareChannel.handler(this);
    }

    @NonNull
    @Override
    public MethodChannel.MethodCallHandler systemOcrHandler(
            @NonNull FlutterEngine flutterEngine, @NonNull MethodChannel channel) {
        return SystemOcrChannel.handler(this);
    }

    @NonNull
    @Override
    public MethodChannel.MethodCallHandler deviceOwnerAuthHandler(
            @NonNull FlutterEngine flutterEngine, @NonNull MethodChannel channel) {
        // 上锁作品解锁的系统验证（生物识别 / 设备锁屏，拍板台 qiqSbvdxrk）。
        return DeviceOwnerAuthChannel.handler(this);
    }

    @NonNull
    @Override
    public MethodChannel.MethodCallHandler clipboardImageHandler(
            @NonNull FlutterEngine flutterEngine, @NonNull MethodChannel channel) {
        return ClipboardImageChannel.handler(getApplicationContext());
    }

    @NonNull
    @Override
    public MethodChannel.MethodCallHandler einkRefreshHandler(
            @NonNull FlutterEngine flutterEngine, @NonNull MethodChannel channel) {
        // 墨水屏全刷的厂商 EPD 通道（反射探测，需要 Activity 的 decorView）。
        return EinkRefreshChannel.handler(this);
    }

    @NonNull
    @Override
    public MethodChannel.MethodCallHandler systemProxyHandler(
            @NonNull FlutterEngine flutterEngine, @NonNull MethodChannel channel) {
        return SystemProxyChannel.handler(getApplicationContext());
    }

    @NonNull
    @Override
    public EventChannel.StreamHandler networkChangeHandler(
            @NonNull FlutterEngine flutterEngine, @NonNull EventChannel channel) {
        return NetworkChangeChannel.handler(getApplicationContext());
    }

    @NonNull
    @Override
    public MethodChannel.MethodCallHandler processExitHandler(
            @NonNull FlutterEngine flutterEngine, @NonNull MethodChannel channel) {
        // 上次进程退出原因 + onTrimMemory 记录（Dart previous_exit_log.dart 启动时读一次）。
        return ProcessExitChannel.handler(getApplicationContext());
    }

    @NonNull
    @Override
    public MethodChannel.MethodCallHandler openWithHandler(
            @NonNull FlutterEngine flutterEngine, @NonNull MethodChannel channel) {
        // 「用其他应用打开」/ 分享进来的书：content:// 复制进缓存后交 Dart 入库。
        return OpenWithChannel.handler(channel, getApplicationContext());
    }

    @NonNull
    @Override
    public MethodChannel.MethodCallHandler migrationHandler(
            @NonNull FlutterEngine flutterEngine, @NonNull MethodChannel channel) {
        return MigrationChannelHandler.handler(getApplicationContext());
    }

    @NonNull
    @Override
    public MethodChannel.MethodCallHandler downloadKeepAliveHandler(
            @NonNull FlutterEngine flutterEngine, @NonNull MethodChannel channel) {
        return DownloadKeepAliveService.handler(getApplicationContext());
    }

    @NonNull
    @Override
    public MethodChannel.MethodCallHandler notificationChannelsHandler(
            @NonNull FlutterEngine flutterEngine, @NonNull MethodChannel channel) {
        // 通知渠道显示名跟界面语言（拍板台 left3621）。
        return NotificationChannelNames.handler(getApplicationContext());
    }

    @NonNull
    @Override
    public MethodChannel.MethodCallHandler floatingBallHandler(
            @NonNull FlutterEngine flutterEngine, @NonNull MethodChannel channel) {
        // 全局悬浮球（系统常驻球 + 截屏 OCR）。传 Activity：申请悬浮窗权限 / 发起截屏确认
        // 都要从 Activity 起，不必再补 NEW_TASK。
        return FloatingBallChannel.handler(flutterEngine, channel, this);
    }

    @NonNull
    @Override
    public MethodChannel.MethodCallHandler crossAppAudioHandler(
            @NonNull FlutterEngine flutterEngine, @NonNull MethodChannel channel) {
        // 跨应用语音缓存（拍板 oqk37s3QFL）：主引擎接管采集服务的状态回调。
        return CrossAppAudioChannel.handler(channel, this, true);
    }

    @NonNull
    @Override
    public MethodChannel.MethodCallHandler widgetsHandler(
            @NonNull FlutterEngine flutterEngine, @NonNull MethodChannel channel) {
        return app.fushi.reader.widgets.WidgetChannel.handler(getApplicationContext());
    }

    @NonNull
    @Override
    public MethodChannel.MethodCallHandler secondScreenHandler(
            @NonNull FlutterEngine flutterEngine, @NonNull MethodChannel channel) {
        // 第二块屏宿主（副屏伴侣 / 串流查词面板）：列显示器、把面板拉到另一块屏上并转发消息与手柄键。
        return SecondScreenDisplay.handler(channel, this);
    }

    @NonNull
    @Override
    public MethodChannel.MethodCallHandler ankiHandler(
            @NonNull FlutterEngine flutterEngine, @NonNull MethodChannel channel) {
        return ankiChannelHandler.handler();
    }

    @NonNull
    @Override
    public FushiEngineChannels.TtsMethodHandler ttsHandler(
            @NonNull FlutterEngine flutterEngine, @NonNull MethodChannel channel) {
        return ttsChannelHandler.attach(channel);
    }

    @NonNull
    @Override
    public MethodChannel.MethodCallHandler nfcTagWriterHandler(
            @NonNull FlutterEngine flutterEngine, @NonNull MethodChannel channel) {
        return nfcTagWriterChannelHandler.attach(channel);
    }

    @NonNull
    @Override
    public MethodChannel.MethodCallHandler pictureInPictureHandler(
            @NonNull FlutterEngine flutterEngine, @NonNull MethodChannel channel) {
        return pictureInPictureChannelHandler.attach(channel);
    }

    @NonNull
    @Override
    public MethodChannel.MethodCallHandler musicOutputHandler(
            @NonNull FlutterEngine flutterEngine, @NonNull MethodChannel channel) {
        return musicOutputChannelHandler.attach(channel);
    }

    @NonNull
    @Override
    public MethodChannel.MethodCallHandler mihonHandler(
            @NonNull FlutterEngine flutterEngine, @NonNull MethodChannel channel) {
        // 漫画扩展是可选子系统：Mihon 运行时这次初始化失败（见 onCreate）时，通道照样按
        // 清单注册，只是一律答 UNAVAILABLE（Dart 侧映射成 MihonRuntimeException）。
        if (mihonChannelHandler == null) {
            return (call, result) -> result.error(
                    "UNAVAILABLE", "Mihon runtime failed to initialise this session", null);
        }
        return mihonChannelHandler.attach(channel);
    }

    @NonNull
    @Override
    public MethodChannel.MethodCallHandler volumeKeysHandler(
            @NonNull FlutterEngine flutterEngine, @NonNull MethodChannel channel) {
        volumeKeyChannel = channel;
        return (call, result) -> {
            if ("setInterceptEnabled".equals(call.method)) {
                Object arg = call.arguments;
                volumeKeyIntercept = arg instanceof Boolean && (Boolean) arg;
                result.success(null);
            } else {
                result.notImplemented();
            }
        };
    }

    @NonNull
    @Override
    public FushiEngineChannels.BackupFolderMethodHandler backupFolderHandler(
            @NonNull FlutterEngine flutterEngine, @NonNull MethodChannel channel) {
        // 自动备份的用户文件夹（SAF 树 + 持久授权）；选择结果经 onActivityResult 转回。
        return BackupFolderChannel.handler(this);
    }

    @NonNull
    @Override
    public FushiEngineChannels.NetworkStatusMethodHandler networkStatusHandler(
            @NonNull FlutterEngine flutterEngine, @NonNull MethodChannel channel) {
        return NetworkStatusChannel.handler(getApplicationContext());
    }

    @NonNull
    @Override
    public MethodChannel.MethodCallHandler safHandler(
            @NonNull FlutterEngine flutterEngine, @NonNull MethodChannel channel) {
        return (call, result) -> {
                switch (call.method) {
                    case "pickAndCopyDirectory": {
                        String destPath = call.argument("destPath");
                        if (destPath == null) {
                            result.error("INVALID_ARG", "destPath required", null);
                            return;
                        }
                        // Only one SAF picker can be pending at a time because
                        // startActivityForResult uses a single request code.
                        // Reject concurrent requests to avoid silently dropping
                        // the previous caller's result.
                        if (pendingSafResult != null) {
                            result.error("BUSY",
                                "A SAF directory pick is already in progress", null);
                            return;
                        }
                        pendingSafResult = result;
                        pendingSafDestPath = destPath;
                        Intent intent = new Intent(Intent.ACTION_OPEN_DOCUMENT_TREE);
                        applyTreeInitialLocation(intent, null);
                        startActivityForResult(intent, SAF_PICK_DIR_REQUEST);
                        break;
                    }
                    case "pickRealDirectory": {
                        // Native SAF folder picker; onActivityResult resolves the
                        // tree URI to a real absolute path (no copy).
                        if (pendingSafResult != null) {
                            result.error("BUSY",
                                "A SAF pick is already in progress", null);
                            return;
                        }
                        pendingSafResult = result;
                        Intent dirIntent = new Intent(Intent.ACTION_OPEN_DOCUMENT_TREE);
                        applyTreeInitialLocation(dirIntent, call.argument("initialDirectory"));
                        try {
                            startActivityForResult(dirIntent, SAF_PICK_REAL_DIR_REQUEST);
                        } catch (Exception e) {
                            // No DocumentsUI: reset so the channel is not stuck BUSY.
                            pendingSafResult = null;
                            result.error("NO_PICKER", e.getMessage(), null);
                        }
                        break;
                    }
                    case "pickRealFile": {
                        // Native SAF file picker; onActivityResult resolves the
                        // document URI to a real absolute path (no copy).
                        if (pendingSafResult != null) {
                            result.error("BUSY",
                                "A SAF pick is already in progress", null);
                            return;
                        }
                        pendingSafResult = result;
                        Intent fileIntent = new Intent(Intent.ACTION_OPEN_DOCUMENT);
                        fileIntent.addCategory(Intent.CATEGORY_OPENABLE);
                        fileIntent.setType("*/*");
                        try {
                            startActivityForResult(fileIntent, SAF_PICK_REAL_FILE_REQUEST);
                        } catch (Exception e) {
                            // No DocumentsUI: reset so the channel is not stuck BUSY.
                            pendingSafResult = null;
                            result.error("NO_PICKER", e.getMessage(), null);
                        }
                        break;
                    }
                    default:
                        result.notImplemented();
                }
            };
    }

    @NonNull
    @Override
    public MethodChannel.MethodCallHandler updateHandler(
            @NonNull FlutterEngine flutterEngine, @NonNull MethodChannel channel) {
        return (call, result) -> {
                if ("installApk".equals(call.method)) {
                    String path = call.argument("path");
                    if (path == null || path.isEmpty()) {
                        result.error("INVALID_PATH", "APK path is null", null);
                        return;
                    }
                    // BUG-427/TODO-852: a previous install is still parked
                    // waiting on the permission grant. Finalize it first so a
                    // stuck/abandoned pending result can never permanently lock
                    // out the install feature (its Result is resolved here, the
                    // fields cleared, before we start the new request).
                    if (pendingInstallResult != null) {
                        resumePendingInstall();
                    }
                    try {
                        File apkFile = new File(path);
                        // HBK-AUDIT-058: only install an APK that lives in our
                        // own cache dir (the updater downloads there); never
                        // trust an arbitrary caller-supplied path. And ensure we
                        // may request installs, routing the user to the system
                        // setting otherwise instead of silently failing.
                        String apkCanon = apkFile.getCanonicalPath();
                        String cacheCanon = context.getCacheDir().getCanonicalPath();
                        if (!apkCanon.startsWith(cacheCanon + File.separator)) {
                            result.error("INVALID_PATH",
                                "APK is not in the app cache directory", null);
                            return;
                        }
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O
                                && !context.getPackageManager()
                                        .canRequestPackageInstalls()) {
                            // BUG-427/TODO-852: route to the setting with
                            // startActivityForResult (NOT startActivity, and NOT
                            // FLAG_ACTIVITY_NEW_TASK — a new task detaches the
                            // result callback so onActivityResult never fires).
                            // Launch the setting first; only stash the in-flight
                            // Result + already-validated cache-dir path AFTER the
                            // launch succeeds, then return immediately. This keeps
                            // the return path isolated from the catch below: if
                            // startActivityForResult throws, nothing is parked and
                            // the catch resolves the Result once with INSTALL_ERROR
                            // — the same Result is never resolved twice. The parked
                            // Result is resolved later by resumePendingInstall().
                            Intent settings = new Intent(
                                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                Uri.parse("package:" + context.getPackageName()));
                            startActivityForResult(
                                settings, INSTALL_PERMISSION_REQUEST);
                            pendingInstallResult = result;
                            pendingInstallApkPath = apkCanon;
                            return;
                        }
                        launchApkInstaller(apkFile, result);
                    } catch (Exception e) {
                        result.error("INSTALL_ERROR", e.getMessage(), null);
                    }
                } else if ("installMachineId".equals(call.method)) {
                    // 安装统计的机器标识种子（updates/install_attestation.dart）：ANDROID_ID
                    // 在 Android 8+ 按签名密钥 + 设备 + 用户稳定，重装不变。只在本机做 HMAC 种子，
                    // Dart 侧不上传、不落盘原值。取不到返回 null，Dart 侧回退随机种子。
                    try {
                        result.success(Settings.Secure.getString(
                            getContentResolver(), Settings.Secure.ANDROID_ID));
                    } catch (Exception e) {
                        result.success(null);
                    }
                } else if ("buildInfo".equals(call.method)) {
                    // 构建信息（updates/build_info.dart）：包名、签名证书 SHA-256 与 base APK
                    // 路径。服务端按构建信息下发通知时用；任何失败都回空列表，不抛。
                    result.success(readBuildInfo(context));
                } else {
                    result.notImplemented();
                }
            };
    }

    @NonNull
    @Override
    public MethodChannel.MethodCallHandler splashHandler(
            @NonNull FlutterEngine flutterEngine, @NonNull MethodChannel channel) {
        return (call, result) -> {
                SharedPreferences prefs = getSharedPreferences(SPLASH_PREFS, MODE_PRIVATE);
                switch (call.method) {
                    case "setSplashColor": {
                        Object rawArgs = call.arguments;
                        if (!(rawArgs instanceof Map)) {
                            result.error("INVALID_ARG",
                                "setSplashColor requires a Map argument", null);
                            break;
                        }
                        Map<?, ?> args = (Map<?, ?>) rawArgs;
                        Object colorObj = args.get("color");
                        Object isDarkObj = args.get("isDark");
                        if (!(colorObj instanceof Number) || !(isDarkObj instanceof Boolean)) {
                            result.error("INVALID_ARG",
                                "color (Number) and isDark (Boolean) are required", null);
                            break;
                        }
                        int color = ((Number) colorObj).intValue();
                        boolean isDark = (Boolean) isDarkObj;
                        prefs.edit()
                             .putInt(PreferenceKeys.SPLASH_BG_COLOR, color)
                             .putBoolean(PreferenceKeys.SPLASH_IS_DARK, isDark)
                             .apply();
                        getWindow().setBackgroundDrawable(new ColorDrawable(color));
                        result.success(null);
                        break;
                    }
                    case "getSplashColor": {
                        int color = prefs.getInt(PreferenceKeys.SPLASH_BG_COLOR, 0);
                        result.success(color);
                        break;
                    }
                    default:
                        result.notImplemented();
                }
            };
    }

    @NonNull
    @Override
    public MethodChannel.MethodCallHandler floatingLyricHandler(
            @NonNull FlutterEngine flutterEngine, @NonNull MethodChannel channel) {
        floatingLyricChannel = channel;
        return (call, result) -> {
                switch (call.method) {
                    case "show": {
                        if (!Settings.canDrawOverlays(context)) {
                            Intent intent = new Intent(
                                    Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                                    Uri.parse("package:" + getPackageName()));
                            startActivity(intent);
                            result.success(false);
                            return;
                        }
                        persistFloatingLyricOptions(call.arguments);
                        Intent svc = new Intent(context, FloatingLyricService.class);
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            startForegroundService(svc);
                        } else {
                            startService(svc);
                        }
                        result.success(true);
                        break;
                    }
                    case "hide": {
                        stopService(new Intent(context, FloatingLyricService.class));
                        result.success(true);
                        break;
                    }
                    case "updateText": {
                        String text = call.argument("text");
                        // TODO-708 P4: 多行上下文块内当前行区间。缺字段回退 -1/0 = 无行标记
                        // （N=0 单行或旧 payload），退化为无中间行明暗（never-break userspace）。
                        Number lineStart = call.argument("currentLineStart");
                        Number lineLength = call.argument("currentLineLength");
                        int curStart = lineStart != null ? lineStart.intValue() : -1;
                        int curLen = lineLength != null ? lineLength.intValue() : 0;
                        // BUG-400/TODO-711: persist the line unconditionally so a
                        // service that has not yet finished onCreate (startForegroundService
                        // returns before onCreate; Dart pushes the current cue right after
                        // show) still renders the current line on its first frame via
                        // readInitialState — instead of dropping it and showing blank
                        // until the next cue. Mirrors persistFloatingLyricOptions.
                        persistFloatingLyricText(text, curStart, curLen);
                        FloatingLyricService svc = FloatingLyricService.getInstance();
                        if (svc != null && text != null) {
                            svc.updateLyricText(text, curStart, curLen);
                        }
                        result.success(null);
                        break;
                    }
                    case "updateStyle": {
                        Number size = call.argument("fontSize");
                        Number color = call.argument("textColor");
                        Number bg = call.argument("bgColor");
                        Number buttonTextColor = call.argument("buttonTextColor");
                        Number buttonBgColor = call.argument("buttonBgColor");
                        Number highlightColor = call.argument("highlightColor");
                        Number activeColor = call.argument("activeColor");
                        // TODO-708 P2: 圆角半径 / 窗宽（dp，0=平台默认）。旧 payload 缺字段回退 0。
                        Number cornerRadius = call.argument("cornerRadius");
                        Number windowWidth = call.argument("windowWidth");
                        FloatingLyricService svc = FloatingLyricService.getInstance();
                        persistFloatingLyricOptions(call.arguments);
                        if (svc != null) {
                            svc.updateStyle(
                                    size != null ? size.floatValue() : 16f,
                                    color != null ? color.intValue() : FloatingColors.LYRIC_TEXT,
                                    bg != null ? bg.intValue() : FloatingColors.LYRIC_BACKGROUND,
                                    buttonTextColor != null ? buttonTextColor.intValue() : FloatingColors.LYRIC_BUTTON_TEXT,
                                    buttonBgColor != null ? buttonBgColor.intValue() : FloatingColors.LYRIC_BUTTON_BG,
                                    highlightColor != null ? highlightColor.intValue() : FloatingColors.LYRIC_HIGHLIGHT,
                                    activeColor != null ? activeColor.intValue() : FloatingColors.LYRIC_ACTIVE,
                                    cornerRadius != null ? cornerRadius.intValue() : 0,
                                    windowWidth != null ? windowWidth.intValue() : 0);
                        }
                        result.success(null);
                        break;
                    }
                    case "highlight": {
                        Number start = call.argument("start");
                        Number length = call.argument("length");
                        FloatingLyricService svc = FloatingLyricService.getInstance();
                        if (svc != null) {
                            svc.updateHighlight(
                                    start != null ? start.intValue() : -1,
                                    length != null ? length.intValue() : 0);
                        }
                        result.success(null);
                        break;
                    }
                    case "updateLabels": {
                        Object labels = call.arguments;
                        FloatingLyricService svc = FloatingLyricService.getInstance();
                        if (svc != null && labels instanceof Map) {
                            svc.updateLabels((Map<String, Object>) labels);
                        }
                        result.success(null);
                        break;
                    }
                    case "setLocked": {
                        Boolean locked = call.argument("locked");
                        persistFloatingLyricLocked(locked != null && locked);
                        FloatingLyricService svc = FloatingLyricService.getInstance();
                        if (svc != null) {
                            svc.setLocked(locked != null && locked);
                        }
                        result.success(null);
                        break;
                    }
                    case "setClickLookupEnabled": {
                        Boolean enabled = call.argument("enabled");
                        boolean value = enabled == null || enabled;
                        persistFloatingLyricClickLookup(value);
                        FloatingLyricService svc = FloatingLyricService.getInstance();
                        if (svc != null) {
                            svc.setClickLookupEnabled(value);
                        }
                        result.success(null);
                        break;
                    }
                    case "setPlaybackState": {
                        Boolean playing = call.argument("playing");
                        // BUG-400/TODO-711: replay playback state on startup too, so the
                        // play/pause icon is correct on the overlay's first frame.
                        persistFloatingLyricPlaying(playing != null && playing);
                        FloatingLyricService svc = FloatingLyricService.getInstance();
                        if (svc != null) {
                            svc.setPlaybackState(playing != null && playing);
                        }
                        result.success(null);
                        break;
                    }
                    case "isShowing": {
                        result.success(FloatingLyricService.getInstance() != null);
                        break;
                    }
                    case "canDrawOverlays": {
                        result.success(Settings.canDrawOverlays(context));
                        break;
                    }
                    default:
                        result.notImplemented();
                }
            };
    }

    @NonNull
    @Override
    public FushiEngineChannels.LookupImeMethodHandler lookupImeHandler(
            @NonNull FlutterEngine flutterEngine, @NonNull MethodChannel channel) {
        // 查词输入法语言：Android 切不了系统输入法，这里只把用户选的语言存下来，
        // 供两个**原生** EditText 查词框（悬浮词典 / 弹窗词典）当 hintLocales 用。
        // Flutter 的查词框走 TextField.hintLocales 参数，不经这条。setLanguage / probe 是
        // 桌面与 iOS 的真·切换接口，清单里 Android 没登记，Dart 侧按 isSupported 不发。
        return this;
    }

    @Override
    public void lookupImePersistLanguage(
            @NonNull MethodCall call, @NonNull MethodChannel.Result result) {
        Object tag = call.arguments();
        LookupImeHint.store(getApplicationContext(), tag instanceof String ? (String) tag : "");
        result.success(null);
    }

    @NonNull
    @Override
    public MethodChannel.MethodCallHandler floatingDictHandler(
            @NonNull FlutterEngine flutterEngine, @NonNull MethodChannel channel) {
        floatingDictChannel = channel;
        return (call, result) -> {
            switch (call.method) {
                case "show": {
                    if (!Settings.canDrawOverlays(context)) {
                        Intent intent = new Intent(
                                Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                                Uri.parse("package:" + getPackageName()));
                        startActivity(intent);
                        result.success(false);
                        return;
                    }
                    Intent svc = new Intent(context, FloatingDictService.class);
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        startForegroundService(svc);
                    } else {
                        startService(svc);
                    }
                    result.success(true);
                    break;
                }
                case "hide": {
                    stopService(new Intent(context, FloatingDictService.class));
                    result.success(true);
                    break;
                }
                case "isShowing": {
                    result.success(FloatingDictService.getInstance() != null);
                    break;
                }
                case "canDrawOverlays": {
                    result.success(Settings.canDrawOverlays(context));
                    break;
                }
                case "setClipboardMonitoring": {
                    Object enabledObj = call.arguments;
                    boolean enabled = enabledObj instanceof Boolean && (Boolean) enabledObj;
                    FloatingDictService svc = FloatingDictService.getInstance();
                    if (svc != null) {
                        svc.setClipboardMonitoring(enabled);
                    }
                    result.success(null);
                    break;
                }
                case "setSearchText": {
                    Object textObj = call.arguments;
                    FloatingDictService svc = FloatingDictService.getInstance();
                    if (svc != null && textObj instanceof String) {
                        svc.setSearchText(((String) textObj).trim());
                    }
                    result.success(null);
                    break;
                }
                case "searchResult": {
                    Object jsonObj = call.arguments;
                    String json = jsonObj instanceof String ? (String) jsonObj : null;
                    FloatingDictService svc = FloatingDictService.getInstance();
                    if (svc != null) {
                        svc.onSearchResult(json);
                    }
                    result.success(null);
                    break;
                }
                default:
                    result.notImplemented();
            }
        };
    }

    @NonNull
    @Override
    public MethodChannel.MethodCallHandler fontsHandler(
            @NonNull FlutterEngine flutterEngine, @NonNull MethodChannel channel) {
        return (call, result) -> {
                if ("listSystemFonts".equals(call.method)) {
                    ioExecutor.execute(() -> {
                        // 只从系统字体配置取「族名」：fonts.xml 的 <family name> 与 <alias name>
                        // 正是 Skia（Flutter 引擎）与 WebView CSS 按 font-family 能解析到的名字。
                        // Android 12+ 另有 font_fallback.xml，两份都读。不再扫 /system/fonts 目录：
                        // 由文件名猜出的「NotoSansCJK-Regular」之类按族名谁都解析不到，是死条目。
                        // supportsJapanese 省略：Paint.hasGlyph 走系统回退链，判不出字体本身覆盖。
                        TreeSet<String> families = new TreeSet<>(String.CASE_INSENSITIVE_ORDER);
                        Pattern comment = Pattern.compile("<!--.*?-->", Pattern.DOTALL);
                        Pattern named = Pattern.compile(
                                "<(?:family|alias)\\b[^>]*?\\bname\\s*=\\s*\"([^\"]+)\"");
                        String[] configs = {
                                "/system/etc/fonts.xml",
                                "/system/etc/font_fallback.xml",
                        };
                        for (String path : configs) {
                            File xml = new File(path);
                            if (!xml.isFile()) continue;
                            try (BufferedReader reader = new BufferedReader(
                                    new InputStreamReader(new FileInputStream(xml),
                                            java.nio.charset.StandardCharsets.UTF_8))) {
                                StringBuilder sb = new StringBuilder();
                                String line;
                                while ((line = reader.readLine()) != null) {
                                    sb.append(line).append('\n');
                                }
                                String body = comment.matcher(sb).replaceAll("");
                                Matcher m = named.matcher(body);
                                while (m.find()) {
                                    String name = m.group(1).trim();
                                    if (!name.isEmpty()) families.add(name);
                                }
                            } catch (Exception e) {
                                android.util.Log.w("fushi-fonts", "Failed to parse " + path, e);
                            }
                        }
                        List<Map<String, Object>> entries = new ArrayList<>(families.size());
                        for (String family : families) {
                            Map<String, Object> entry = new HashMap<>();
                            entry.put("family", family);
                            entries.add(entry);
                        }
                        android.util.Log.d("fushi-fonts", "Found " + entries.size() + " font families");
                        new Handler(Looper.getMainLooper()).post(() -> result.success(entries));
                    });
                } else {
                    result.notImplemented();
                }
            };
    }

    @NonNull
    @Override
    public MethodChannel.MethodCallHandler lifecycleHandler(
            @NonNull FlutterEngine flutterEngine, @NonNull MethodChannel channel) {
        return (call, result) -> {
                if ("moveTaskToBack".equals(call.method)) {
                    moveTaskToBack(true);
                    result.success(null);
                } else if ("stopDatabaseHolderProcesses".equals(call.method)) {
                    // 换库前结束开着同一个库的 :popup / :second_screen，等它们退出再回（拍板
                    // design-db-swap-handover，Dart 侧 runDatabaseSwap）。
                    DatabaseHolderProcesses.INSTANCE.stopAll(this, result);
                } else {
                    result.notImplemented();
                }
            };
    }

    @NonNull
    @Override
    public MethodChannel.MethodCallHandler iconSwitchHandler(
            @NonNull FlutterEngine flutterEngine, @NonNull MethodChannel channel) {
        // BUG-4326：旧版长按图标菜单同步会把自定义图标快捷方式误置灰，启动时把它恢复。
        IconSwitchHelper.restoreCustomShortcut(this);
        return (call, result) -> {
                switch (call.method) {
                    case "getCurrentIcon":
                        result.success(IconSwitchHelper.getCurrentIcon(this));
                        break;
                    case "switchPresetIcon": {
                        String alias = call.argument("alias");
                        boolean ok = IconSwitchHelper.switchPresetIcon(this, alias);
                        result.success(ok);
                        break;
                    }
                    case "createCustomShortcut": {
                        byte[] imageBytes = call.argument("imageBytes");
                        boolean ok = IconSwitchHelper.createCustomShortcut(this, imageBytes);
                        result.success(ok);
                        break;
                    }
                    case "isCustomShortcutSupported":
                        result.success(IconSwitchHelper.isCustomShortcutSupported(this));
                        break;
                    default:
                        result.notImplemented();
                        break;
                }
            };
    }

    @NonNull
    @Override
    public MethodChannel.MethodCallHandler appShortcutsHandler(
            @NonNull FlutterEngine flutterEngine, @NonNull MethodChannel channel) {
        return (call, result) -> {
                if ("setShortcuts".equals(call.method)) {
                    List<Map<String, String>> items = call.argument("items");
                    String disabledMessage = call.argument("disabledMessage");
                    List<String> moduleDisabledIds = call.argument("moduleDisabledIds");
                    AppShortcutsHelper.setShortcuts(
                        this,
                        items == null ? new ArrayList<>() : items,
                        disabledMessage,
                        moduleDisabledIds == null ? new ArrayList<>() : moduleDisabledIds);
                    result.success(null);
                } else {
                    result.notImplemented();
                }
            };
    }

    @NonNull
    @Override
    public MethodChannel.MethodCallHandler screenBrightnessHandler(
            @NonNull FlutterEngine flutterEngine, @NonNull MethodChannel channel) {
        // TODO-057: window-level screen brightness for the video player's
        // left-half vertical drag. We set THIS WINDOW's brightness override
        // (WindowManager.LayoutParams.screenBrightness in 0..1); it never
        // touches the system Settings value and is dropped automatically when
        // the window goes away. restoreBrightness sets it back to
        // BRIGHTNESS_OVERRIDE_NONE (-1) so the display follows the system again.
        return (call, result) -> {
                switch (call.method) {
                    case "getBrightness": {
                        runOnUiThread(() -> {
                            float b = getWindow().getAttributes().screenBrightness;
                            if (b < 0f) {
                                // No override set yet: report the current system
                                // brightness (0..255 -> 0..1) so the drag starts
                                // from what the user actually sees.
                                try {
                                    int sys = Settings.System.getInt(
                                            getContentResolver(),
                                            Settings.System.SCREEN_BRIGHTNESS, 128);
                                    b = sys / 255f;
                                } catch (Exception e) {
                                    b = 0.5f;
                                }
                            }
                            result.success((double) b);
                        });
                        break;
                    }
                    case "setBrightness": {
                        final Object arg = call.arguments;
                        if (!(arg instanceof Number)) {
                            result.error("INVALID_ARG",
                                "setBrightness requires a number 0..1", null);
                            break;
                        }
                        final float value = Math.max(0f,
                                Math.min(1f, ((Number) arg).floatValue()));
                        runOnUiThread(() -> {
                            WindowManager.LayoutParams lp = getWindow().getAttributes();
                            lp.screenBrightness = value;
                            getWindow().setAttributes(lp);
                            result.success(null);
                        });
                        break;
                    }
                    case "restoreBrightness": {
                        runOnUiThread(() -> {
                            WindowManager.LayoutParams lp = getWindow().getAttributes();
                            lp.screenBrightness =
                                    WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE;
                            getWindow().setAttributes(lp);
                            result.success(null);
                        });
                        break;
                    }
                    default:
                        result.notImplemented();
                        break;
                }
            };
    }

    private void persistFloatingLyricOptions(Object rawArgs) {
        if (!(rawArgs instanceof Map)) return;
        Map<?, ?> args = (Map<?, ?>) rawArgs;
        SharedPreferences.Editor editor =
                getSharedPreferences(PreferenceKeys.FILE_FLOATING_LYRIC, MODE_PRIVATE)
                        .edit();
        putFloatIfNumber(editor, PreferenceKeys.LYRIC_FONT_SIZE, args.get("fontSize"));
        putIntIfNumber(editor, PreferenceKeys.LYRIC_TEXT_COLOR, args.get("textColor"));
        putIntIfNumber(editor, PreferenceKeys.LYRIC_BG_COLOR, args.get("bgColor"));
        putIntIfNumber(
                editor, PreferenceKeys.LYRIC_BUTTON_TEXT_COLOR, args.get("buttonTextColor"));
        putIntIfNumber(editor, PreferenceKeys.LYRIC_BUTTON_BG_COLOR, args.get("buttonBgColor"));
        putIntIfNumber(editor, PreferenceKeys.LYRIC_HIGHLIGHT_COLOR, args.get("highlightColor"));
        putIntIfNumber(editor, PreferenceKeys.LYRIC_ACTIVE_COLOR, args.get("activeColor"));
        // TODO-708 P2: 圆角半径 / 窗宽（dp，0=平台默认）。启动服务前落盘，让 readInitialState 首帧即应用。
        putIntIfNumber(editor, PreferenceKeys.LYRIC_CORNER_RADIUS, args.get("cornerRadius"));
        putIntIfNumber(editor, PreferenceKeys.LYRIC_WIDTH, args.get("windowWidth"));
        putBooleanIfBoolean(editor, PreferenceKeys.LYRIC_LOCKED, args.get("locked"));
        putBooleanIfBoolean(
                editor,
                PreferenceKeys.LYRIC_CLICK_LOOKUP_ENABLED,
                args.get("clickLookupEnabled"));
        editor.apply();
    }

    private void persistFloatingLyricLocked(boolean locked) {
        getSharedPreferences(PreferenceKeys.FILE_FLOATING_LYRIC, MODE_PRIVATE)
                .edit()
                .putBoolean(PreferenceKeys.LYRIC_LOCKED, locked)
                .apply();
    }

    private void persistFloatingLyricClickLookup(boolean enabled) {
        getSharedPreferences(PreferenceKeys.FILE_FLOATING_LYRIC, MODE_PRIVATE)
                .edit()
                .putBoolean(PreferenceKeys.LYRIC_CLICK_LOOKUP_ENABLED, enabled)
                .apply();
    }

    private void persistFloatingLyricText(String text, int currentLineStart, int currentLineLength) {
        getSharedPreferences(PreferenceKeys.FILE_FLOATING_LYRIC, MODE_PRIVATE)
                .edit()
                .putString(PreferenceKeys.LYRIC_CURRENT_TEXT, text != null ? text : "")
                .putInt(PreferenceKeys.LYRIC_CURRENT_LINE_START, currentLineStart)
                .putInt(PreferenceKeys.LYRIC_CURRENT_LINE_LENGTH, currentLineLength)
                .apply();
    }

    private void persistFloatingLyricPlaying(boolean playing) {
        getSharedPreferences(PreferenceKeys.FILE_FLOATING_LYRIC, MODE_PRIVATE)
                .edit()
                .putBoolean(PreferenceKeys.LYRIC_PLAYING, playing)
                .apply();
    }

    /** 包名 + 各签名证书 DER 的小写十六进制 SHA-256 + base APK 路径；失败的字段留空。 */
    private static Map<String, Object> readBuildInfo(Context context) {
        Map<String, Object> out = new HashMap<>();
        List<String> digests = new ArrayList<>();
        out.put("id", context.getPackageName());
        out.put("h", digests);
        out.put("apk", null);
        try {
            out.put("apk", context.getApplicationInfo().sourceDir);
        } catch (Exception ignored) {
            // 路径取不到时 Dart 侧只用通道给的证书摘要。
        }
        try {
            PackageManager pm = context.getPackageManager();
            Signature[] certs = null;
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                PackageInfo info = pm.getPackageInfo(
                    context.getPackageName(), PackageManager.GET_SIGNING_CERTIFICATES);
                SigningInfo signing = info.signingInfo;
                if (signing != null) {
                    if (signing.hasMultipleSigners()) {
                        certs = signing.getApkContentsSigners();
                    } else {
                        Signature[] history = signing.getSigningCertificateHistory();
                        if (history != null && history.length > 0) {
                            certs = new Signature[] {history[history.length - 1]};
                        }
                    }
                }
            } else {
                @SuppressWarnings("deprecation")
                PackageInfo info = pm.getPackageInfo(
                    context.getPackageName(), PackageManager.GET_SIGNATURES);
                @SuppressWarnings("deprecation")
                Signature[] legacy = info.signatures;
                certs = legacy;
            }
            if (certs != null) {
                MessageDigest md = MessageDigest.getInstance("SHA-256");
                for (Signature cert : certs) {
                    if (cert == null) continue;
                    byte[] hash = md.digest(cert.toByteArray());
                    StringBuilder hex = new StringBuilder(hash.length * 2);
                    for (byte b : hash) {
                        hex.append(String.format("%02x", b & 0xff));
                    }
                    digests.add(hex.toString());
                }
            }
        } catch (Exception e) {
            digests.clear();
        }
        return out;
    }

    private static void putFloatIfNumber(
            SharedPreferences.Editor editor, String key, Object value) {
        if (value instanceof Number) {
            editor.putFloat(key, ((Number) value).floatValue());
        }
    }

    private static void putIntIfNumber(
            SharedPreferences.Editor editor, String key, Object value) {
        if (value instanceof Number) {
            editor.putInt(key, ((Number) value).intValue());
        }
    }

    private static void putBooleanIfBoolean(
            SharedPreferences.Editor editor, String key, Object value) {
        if (value instanceof Boolean) {
            editor.putBoolean(key, (Boolean) value);
        }
    }

    private void copyDocumentTree(DocumentFile srcDir, File destDir) throws Exception {
        final String destCanon = destDir.getCanonicalPath();
        for (DocumentFile child : srcDir.listFiles()) {
            String name = child.getName();
            if (name == null) continue;
            // HBK-AUDIT-015: a hostile/odd document name ('../x', 'a/b') could
            // escape destDir (zip-slip). Reject path separators and dot names,
            // and verify the resolved target stays under destDir.
            if (name.contains("/") || name.contains("\\")
                    || name.equals("..") || name.equals(".")) {
                continue;
            }
            File target = new File(destDir, name);
            if (!target.getCanonicalPath().startsWith(destCanon + File.separator)) {
                continue;
            }
            if (child.isDirectory()) {
                target.mkdirs();
                copyDocumentTree(child, target);
            } else {
                // HBK-AUDIT-015: removed the >50MB "/proc/self/fd symlink"
                // special case — it copied the same bytes as the stream path
                // (no hard-link, no SAF bypass) and silently swallowed errors.
                // Always stream via ContentResolver.
                copyFile(child, target);
            }
        }
    }

    private void copyFile(DocumentFile src, File dest) throws Exception {
        try (InputStream in = getContentResolver().openInputStream(src.getUri());
             OutputStream out = new FileOutputStream(dest)) {
            if (in == null) return;
            byte[] buf = new byte[8192];
            int len;
            while ((len = in.read(buf)) > 0) {
                out.write(buf, 0, len);
            }
        }
    }

    // Resolve a SAF tree/document content URI to a real filesystem absolute path
    // (no copy). The app holds MANAGE_EXTERNAL_STORAGE, so once we recover the
    // real path dart:io can read it and the whole downstream stays real-path
    // based. Covers the common DocumentsUI entry points so "pick from Recent /
    // Videos / Downloads" does not silently fail:
    //   - externalstorage (逐级浏览设备目录/SD 卡): volumeId:relative
    //   - downloads with a raw: docId: the real path is embedded
    //   - media provider (Recent / 视频集): resolve via MediaStore _data
    //   - generic: best-effort _data column on the picked URI
    // Returns null only for providers with no real path (true cloud); the caller
    // then cancels (folder) or copies to cache (file).
    private String resolveSafRealPath(Uri uri, boolean isTree) {
        try {
            final String authority = uri.getAuthority();
            if ("com.android.externalstorage.documents".equals(authority)) {
                final String docId = isTree
                    ? DocumentsContract.getTreeDocumentId(uri)
                    : DocumentsContract.getDocumentId(uri);
                final String path = externalStorageDocIdToPath(docId);
                if (path != null) return path;
            }
            // A folder pick only ever yields a tree URI; non-externalstorage
            // trees are cloud DocumentsProviders with no readable real path.
            if (isTree) return null;

            if ("com.android.providers.downloads.documents".equals(authority)) {
                final String docId = DocumentsContract.getDocumentId(uri);
                if (docId != null && docId.startsWith("raw:")) {
                    final File raw = new File(docId.substring(4));
                    if (raw.exists()) return raw.getAbsolutePath();
                }
            }
            if ("com.android.providers.media.documents".equals(authority)) {
                final String path = mediaDocIdToPath(DocumentsContract.getDocumentId(uri));
                if (path != null) return path;
            }
            // Best-effort: some providers expose the legacy _data column directly.
            final String data = queryDataColumn(uri, null, null);
            if (data != null && new File(data).exists()) return data;
            return null;
        } catch (Exception e) {
            return null;
        }
    }

    // BUG-2646: a bare ACTION_OPEN_DOCUMENT_TREE lets DocumentsUI open wherever
    // it likes; several ROMs (reported on a ColorOS-style DocumentsUI) land on
    // "Recent", which in folder mode lists nothing and has no "use this folder"
    // button, so the user cannot pick any folder at all. Always point the picker
    // at a real browsable location: the caller's current folder when it lives on
    // shared storage, otherwise the internal-storage root. EXTRA_INITIAL_URI is
    // API 26+; older DocumentsUI already opens on a storage root.
    private void applyTreeInitialLocation(Intent intent, String initialDirectory) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return;
        final String docId = realPathToExternalStorageDocId(initialDirectory);
        intent.putExtra(DocumentsContract.EXTRA_INITIAL_URI,
            DocumentsContract.buildDocumentUri(
                "com.android.externalstorage.documents",
                docId != null ? docId : "primary:"));
    }

    // Inverse of externalStorageDocIdToPath: real absolute path -> externalstorage
    // docId "volumeId:relative". Walks up to the nearest existing directory (the
    // current folder may not be created yet). Returns null for paths outside
    // shared storage (e.g. app-private /data/user/0/...), which SAF cannot show.
    private String realPathToExternalStorageDocId(String path) {
        if (path == null || path.trim().isEmpty()) return null;
        File dir = new File(path.trim());
        while (dir != null && !dir.isDirectory()) dir = dir.getParentFile();
        if (dir == null) return null;
        final String abs = dir.getAbsolutePath();
        final String primary = Environment.getExternalStorageDirectory().getAbsolutePath();
        if (abs.equals(primary)) return "primary:";
        if (abs.startsWith(primary + "/")) {
            return "primary:" + abs.substring(primary.length() + 1);
        }
        final Matcher m = Pattern.compile("^/storage/([^/]+)(?:/(.*))?$").matcher(abs);
        if (m.matches()) {
            final String volumeId = m.group(1);
            if ("emulated".equals(volumeId) || "self".equals(volumeId)) return null;
            return volumeId + ":" + (m.group(2) != null ? m.group(2) : "");
        }
        return null;
    }

    // externalstorage docId "volumeId:relative" -> real absolute path.
    private String externalStorageDocIdToPath(String docId) {
        if (docId == null) return null;
        final int sep = docId.indexOf(':');
        if (sep < 0) return null;
        final String volumeId = docId.substring(0, sep);
        final String relative = docId.substring(sep + 1);
        final String root = resolveVolumeRoot(volumeId);
        if (root == null) return null;
        final File target = relative.isEmpty() ? new File(root) : new File(root, relative);
        return target.exists() ? target.getAbsolutePath() : null;
    }

    // externalstorage volume id -> real mount root. "primary" is internal
    // storage; other ids are physical SD cards under /storage/<id> (used only
    // when present). Both are readable via dart:io under MANAGE_EXTERNAL_STORAGE.
    private String resolveVolumeRoot(String volumeId) {
        if ("primary".equalsIgnoreCase(volumeId) || "home".equalsIgnoreCase(volumeId)) {
            return Environment.getExternalStorageDirectory().getAbsolutePath();
        }
        final File volumeRoot = new File("/storage/" + volumeId);
        return volumeRoot.exists() ? volumeRoot.getAbsolutePath() : null;
    }

    // media provider docId ("video:123" / "image:123" / "audio:123") -> real
    // path via the matching MediaStore collection's _data column.
    private String mediaDocIdToPath(String docId) {
        if (docId == null) return null;
        final int sep = docId.indexOf(':');
        if (sep < 0) return null;
        final String type = docId.substring(0, sep);
        final String id = docId.substring(sep + 1);
        final Uri contentUri;
        if ("video".equals(type)) {
            contentUri = MediaStore.Video.Media.EXTERNAL_CONTENT_URI;
        } else if ("image".equals(type)) {
            contentUri = MediaStore.Images.Media.EXTERNAL_CONTENT_URI;
        } else if ("audio".equals(type)) {
            contentUri = MediaStore.Audio.Media.EXTERNAL_CONTENT_URI;
        } else {
            return null;
        }
        final String path = queryDataColumn(contentUri, "_id=?", new String[]{id});
        return (path != null && new File(path).exists()) ? path : null;
    }

    // Read the legacy _data column for a content URI (readable under all-files
    // access). Returns null if the column is absent/empty or the query fails.
    private String queryDataColumn(Uri uri, String selection, String[] args) {
        try (Cursor cursor = getContentResolver()
                .query(uri, new String[]{"_data"}, selection, args, null)) {
            if (cursor != null && cursor.moveToFirst()) {
                final int idx = cursor.getColumnIndex("_data");
                if (idx >= 0) {
                    final String data = cursor.getString(idx);
                    if (data != null && !data.isEmpty()) return data;
                }
            }
        } catch (Exception e) {
            // fall through
        }
        return null;
    }

    // Last-resort copy of a picked file content URI into app cache, returning the
    // cache path. Used only when the URI has no real filesystem path (true cloud
    // DocumentsProvider) — same escape hatch as the no-permission file_picker
    // path. The caller labels this as isRealPath=false so importers copy it into
    // owned storage instead of persisting a reference to this temporary file.
    private String copyUriToCache(Uri uri) {
        try {
            String name = queryDisplayName(uri);
            if (name == null || name.isEmpty()) {
                name = "saf_pick_" + SystemClock.uptimeMillis();
            }
            final File cacheDir = new File(getCacheDir(), "saf_pick");
            cacheDir.mkdirs();
            final File dest = new File(cacheDir, name);
            try (InputStream in = getContentResolver().openInputStream(uri);
                 OutputStream out = new FileOutputStream(dest)) {
                if (in == null) return null;
                byte[] buf = new byte[8192];
                int len;
                while ((len = in.read(buf)) > 0) {
                    out.write(buf, 0, len);
                }
            }
            return dest.getAbsolutePath();
        } catch (Exception e) {
            return null;
        }
    }

    // Display name for a content URI (falls back to null when unavailable).
    private String queryDisplayName(Uri uri) {
        try (Cursor cursor = getContentResolver().query(
                uri, new String[]{OpenableColumns.DISPLAY_NAME}, null, null, null)) {
            if (cursor != null && cursor.moveToFirst()) {
                final int idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME);
                if (idx >= 0) return cursor.getString(idx);
            }
        } catch (Exception e) {
            // fall through
        }
        return null;
    }
}
