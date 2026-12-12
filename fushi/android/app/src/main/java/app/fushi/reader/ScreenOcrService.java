package app.fushi.reader;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.pm.ServiceInfo;
import android.content.res.Configuration;
import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.graphics.PixelFormat;
import android.graphics.Rect;
import android.graphics.drawable.Icon;
import android.graphics.RectF;
import android.hardware.display.DisplayManager;
import android.hardware.display.VirtualDisplay;
import android.media.Image;
import android.media.ImageReader;
import android.media.projection.MediaProjection;
import android.media.projection.MediaProjectionManager;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.HandlerThread;
import android.os.IBinder;
import android.os.Looper;
import android.os.RemoteException;
import android.os.SystemClock;
import android.text.TextPaint;
import android.text.TextUtils;
import android.util.DisplayMetrics;
import android.util.Log;
import android.util.TypedValue;
import android.view.Display;
import android.view.Gravity;
import android.view.KeyEvent;
import android.view.MotionEvent;
import android.view.Surface;
import android.view.View;
import android.view.ViewConfiguration;
import android.view.WindowInsets;
import android.view.WindowManager;
import android.view.accessibility.AccessibilityNodeInfo;
import android.widget.Toast;

import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import androidx.core.content.ContextCompat;

import com.google.mlkit.common.MlKitException;
import com.google.mlkit.vision.common.InputImage;
import com.google.mlkit.vision.text.Text;

import java.io.ByteArrayOutputStream;
import java.io.File;
import java.nio.ByteBuffer;
import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.RejectedExecutionException;

import app.fushi.reader.constants.NotificationIds;
import io.flutter.plugin.common.MethodChannel;

/**
 * 截屏 OCR：拿用户同意后的 MediaProjection 截**一帧**整屏 → 识别（按截屏识字引擎设置：
 * 设备自带 ML Kit 就地识别，本机模型 / Google Lens 交给 Dart，见 {@link #recognize}）→ 全屏透明
 * 选取层框出文字行 → 点字 → {@link PopupDictFlutterActivity}（锚点 = 被点字符的框，
 * 避让区 = 整行框，均为屏幕物理像素）。
 *
 * <p>类型是 mediaProjection 前台服务：Android 14 起 {@code getMediaProjection} 必须在
 * 这种前台服务里、且在 {@code startForeground(..., MEDIA_PROJECTION)} 之后调用。截到帧
 * 就立刻 stop 投屏并退出前台状态——之后只剩选取层，不再持有任何录屏能力。
 *
 * <p><b>取哪一帧</b>：确认框消失、透明请求页 finish 的退场动画都要几帧才画完，第一帧常
 * 带着它们的残影。所以不取第一帧、也不固定 sleep，而是等画面<em>静止</em>：VirtualDisplay
 * 只在合成结果变化时才出新帧，于是「最近一帧之后 {@link #SETTLE_MS} 内没有新帧」就等价
 * 于「退场动画已结束」，取那一帧。一直在动的画面（视频）没有静止的时候，
 * {@link #MAX_WAIT_MS} 封顶后取当时最新一帧；封顶时一帧都没有就按失败处理。
 *
 * <p><b>选取层可重复用（BUG-2901）</b>：点字拉起查词窗后选取层只是<em>隐藏</em>，不拆。
 * 查词窗与选取层之间是一次「会话」（会话号见 {@link ScreenOcrSelectionSession}），查词窗经定向广播回报：
 * 显示出来了（{@link #ACTION_LOOKUP_SHOWN}，此时才隐藏选取层——拉起失败时选取层留着，
 * 不会藏起来再也回不来）、被关掉了（{@link #ACTION_LOOKUP_CLOSED}，恢复选取层，同一张
 * 截图接着点）、用户离开了（{@link #ACTION_LOOKUP_LEFT}，整条流程收尾）。选取层画的是
 * 定格的那一帧，所以恢复时框与画面始终对齐，与底下的 app 此刻在播什么无关。
 * 会话的取舍全在纯状态机 {@link ScreenOcrSelectionSession} 里（JVM 单测钉住），本服务只接线。
 *
 * <p><b>选取层随屏幕几何失效</b>：截屏时记下屏幕物理尺寸 + display rotation 作这张截图的
 * 身份；之后屏幕转了 / 尺寸变了（{@link #onConfigurationChanged}，或查词窗关掉、恢复选取层
 * 之前核对）就收尾，不把竖屏几何的旧定格帧盖到横屏上，也不尝试映射旧框。
 *
 * <p>整条流程的「进行中」锁与悬浮球的隐藏由 {@link ScreenCaptureRequestActivity} 持有，
 * 本服务在任何出口（选取层关闭 / 失败 / 被系统停掉）都经 {@link #finishFlow} 收尾。
 *
 * <p><b>保持截屏会话</b>（{@link ScreenOcrOptions#keepSession}，默认关；反馈 9bdhVTgq3A /
 * LHyeNKyYjH）：截到帧后不 stop 投屏，只把 VirtualDisplay 的 surface 摘掉（不再合成、不
 * 耗电），服务留在 mediaProjection 前台、常驻通知说明会话在保持并给「停止」按钮。下一次
 * 截屏识字由 {@link #captureWithKeptSession} 直接把 surface 挂回去取帧——不弹系统确认框、
 * 不从后台起 Activity（vivo 等 ROM 的「后台弹窗」管控也就无从拦截）。屏幕尺寸变了就
 * {@code resize} 虚拟屏、换一个同尺寸的 ImageReader。系统停掉投屏（锁屏、用户从状态栏
 * 停止共享、撤销授权）时 {@link MediaProjection.Callback#onStop} 收掉会话，下一次截屏识字
 * 干净地回到「每次申请」。
 *
 * <p><b>制卡带图</b>（{@link ScreenOcrOptions#cardImage}，默认开；反馈 Gz7z6Y6Mbr）：识别
 * 成功后把定格帧写成 app 缓存里的 JPEG，点字时把路径与所点文本块 / 行框随 Intent 交给
 * 查词窗（{@code :popup} 进程按路径读，裁成卡图）。
 */
public class ScreenOcrService extends Service {
    private static final String TAG = "ScreenOcrService";

    static final String EXTRA_RESULT_CODE = "resultCode";
    static final String EXTRA_RESULT_DATA = "resultData";
    static final String EXTRA_LANGUAGE = "language";
    static final String EXTRA_LABELS = "labels";

    // labels 可选键（Dart 侧 i18n 下发；缺省回退英文）。
    static final String LABEL_HINT = "ocr_hint";
    static final String LABEL_NO_TEXT = "ocr_no_text";
    static final String LABEL_MODEL_UNAVAILABLE = "ocr_model_unavailable";
    static final String LABEL_FAILED = "ocr_failed";
    static final String LABEL_NOTIFICATION = "ocr_notification";
    static final String LABEL_SESSION_NOTIFICATION = "ocr_session_notification";
    static final String LABEL_SESSION_HINT = "ocr_session_hint";
    static final String LABEL_SESSION_STOP = "ocr_session_stop";
    /** 识别中通知上的「取消」（BUG-4790）。 */
    static final String LABEL_CANCEL = "ocr_cancel";
    /**
     * 选取层顶部提示条上「✕ 关闭」的无障碍名（反馈 Z0JMfFZXQ9：满屏文字时点哪都查词，
     * 「点空白处关闭」找不到空白）。
     */
    static final String LABEL_CLOSE = "ocr_close";
    /** Dart `ScreenOcrEngine` 的名字（截屏识字引擎，决定 4BBSaB12zj）。 */
    static final String ENGINE_SYSTEM_OCR = "systemOcr";
    static final String ENGINE_LOCAL_MODEL = "localModel";

    /** 常驻会话通知上的「停止」。 */
    static final String ACTION_STOP_SESSION = "app.fushi.reader.SCREEN_OCR_STOP_SESSION";
    /** 识别中通知上的「取消」（BUG-4790），带 {@link #EXTRA_FLOW}。 */
    static final String ACTION_CANCEL_RECOGNITION =
            "app.fushi.reader.SCREEN_OCR_CANCEL_RECOGNITION";
    /** 取消针对的流程编号（{@link ScreenOcrRecognitionGate}）。 */
    static final String EXTRA_FLOW = "screenOcrFlow";
    /** 借用 App 外内录手里的投屏授权截一帧（BUG-4922，见 {@link ProjectionShare}）。 */
    static final String ACTION_CAPTURE_SHARED = "app.fushi.reader.SCREEN_OCR_CAPTURE_SHARED";

    // 查词窗（:popup 进程）→ 本服务的会话回报，经 setPackage 定向、接收端不导出。
    static final String ACTION_LOOKUP_SHOWN = "app.fushi.reader.SCREEN_OCR_LOOKUP_SHOWN";
    static final String ACTION_LOOKUP_CLOSED = "app.fushi.reader.SCREEN_OCR_LOOKUP_CLOSED";
    static final String ACTION_LOOKUP_LEFT = "app.fushi.reader.SCREEN_OCR_LOOKUP_LEFT";
    static final String EXTRA_SESSION = "screenOcrSession";
    /** SHOWN 回报带上查词窗的 Binder 令牌：:popup 进程死了也能收到通知（linkToDeath）。 */
    static final String EXTRA_LOOKUP_TOKEN = "screenOcrLookupToken";

    /** 画面静止判据：最后一帧之后这么久没有新帧，就认为退场动画已画完。 */
    private static final long SETTLE_MS = 250;
    /** 等帧封顶：持续变化的画面取此刻最新一帧；此刻仍无帧则判失败。 */
    private static final long MAX_WAIT_MS = 1500;
    /** 点在行框外这么多 dp 以内仍算点到该行（手指比字框粗）。 */
    private static final int LINE_SLOP_DP = 12;

    private final Handler mainHandler = new Handler(Looper.getMainLooper());

    /** 保持着截屏会话、此刻可以直接取帧的实例（主线程读写）。 */
    @Nullable private static ScreenOcrService keptInstance;
    /** 本次投屏截完帧后是否保持会话（拿到授权时按选项定，用户关掉选项时清掉）。 */
    private boolean keepSession = false;
    /** 制卡带图：定格帧写盘（与回收同一条单线程队列，写完才回收）。 */
    private final ExecutorService cardWriter = Executors.newSingleThreadExecutor();
    /** 交给 Dart 识别前把定格帧编成 PNG（整屏几百毫秒，不占主线程）。 */
    private final ExecutorService frameEncoder = Executors.newSingleThreadExecutor();
    /** 本次定格帧的卡图文件；制卡带图关着时为 null。 */
    @Nullable private File cardFrameFile;

    private HandlerThread captureThread;
    private Handler captureHandler;

    private MediaProjection projection;
    /**
     * 本次的 projection 是借来的（{@link ProjectionShare#MEDIA}，持有方是 App 外内录）：
     * 收尾时只摘 surface、注销回调，不停投屏、不放虚拟屏（虚拟屏归共享方持有）。
     */
    private boolean projectionShared = false;
    @Nullable private MediaProjection.Callback projectionCallback;
    private VirtualDisplay virtualDisplay;
    private ImageReader imageReader;
    /** 最近一帧（只在 captureThread 上读写）。 */
    private Image latestImage;
    private boolean captureDone = false;

    private int screenWidth;
    private int screenHeight;
    private int screenDensityDpi;

    private String language = "ja";
    private Map<String, String> labels = Collections.emptyMap();

    private WindowManager windowManager;
    private SelectionView selectionView;
    private WindowManager.LayoutParams selectionParams;
    /** 识别用的那一帧，选取层拿它当背景；流程收尾时回收。 */
    private Bitmap frozenFrame;
    private boolean receiverRegistered = false;
    private boolean finished = false;
    /** 流程编号与识别中阶段：识别中可取消、过期回调丢弃（BUG-4790）。 */
    private final ScreenOcrRecognitionGate recognition = new ScreenOcrRecognitionGate();
    /** 隐藏选取层时盯住的查词窗令牌；它所在进程一死就收尾（否则选取层永远藏着、悬浮球回不来）。 */
    @Nullable private IBinder lookupToken;
    @Nullable private IBinder.DeathRecipient lookupDeath;

    /** 会话协议的全部决定（隐藏 / 恢复 / 收尾 / 失效）；本服务只把副作用接到 Android 上。 */
    private final ScreenOcrSelectionSession<IBinder> session =
            new ScreenOcrSelectionSession<>(new ScreenOcrSelectionSession.Effects<IBinder>() {
                @Override
                public boolean watchLookupToken(@NonNull IBinder token) {
                    return ScreenOcrService.this.watchLookupToken(token);
                }

                @Override
                public void unwatchLookupToken() {
                    ScreenOcrService.this.unwatchLookupToken();
                }

                @Override
                public void setSelectionHidden(boolean hidden) {
                    ScreenOcrService.this.setSelectionHidden(hidden);
                }

                @Override
                public void finishFlow() {
                    ScreenOcrService.this.finishFlow();
                }
            });

    private final BroadcastReceiver lookupReceiver = new BroadcastReceiver() {
        @Override
        public void onReceive(Context context, Intent intent) {
            ScreenOcrLookupEvent event = lookupEventOf(intent.getAction());
            if (event == null) return;
            Bundle extras = intent.getExtras();
            IBinder token = extras == null ? null : extras.getBinder(EXTRA_LOOKUP_TOKEN);
            session.onLookupEvent(event, intent.getLongExtra(EXTRA_SESSION, 0), token,
                    currentScreenIdentity());
        }
    };

    @Nullable
    private static ScreenOcrLookupEvent lookupEventOf(@Nullable String action) {
        if (ACTION_LOOKUP_SHOWN.equals(action)) return ScreenOcrLookupEvent.SHOWN;
        if (ACTION_LOOKUP_CLOSED.equals(action)) return ScreenOcrLookupEvent.CLOSED;
        if (ACTION_LOOKUP_LEFT.equals(action)) return ScreenOcrLookupEvent.LEFT;
        return null;
    }

    private final Runnable settleTimeout = this::finishCapture;
    private final Runnable maxWaitTimeout = this::finishCapture;

    @Nullable
    @Override
    public IBinder onBind(Intent intent) {
        return null;
    }

    @Override
    public void onCreate() {
        super.onCreate();
        windowManager = (WindowManager) getSystemService(Context.WINDOW_SERVICE);
        createNotificationChannel();
        IntentFilter filter = new IntentFilter();
        filter.addAction(ACTION_LOOKUP_SHOWN);
        filter.addAction(ACTION_LOOKUP_CLOSED);
        filter.addAction(ACTION_LOOKUP_LEFT);
        // 不导出：只收本 app（同 UID，含 :popup 进程）发来的回报。
        ContextCompat.registerReceiver(this, lookupReceiver, filter,
                ContextCompat.RECEIVER_NOT_EXPORTED);
        receiverRegistered = true;
    }

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        if (intent != null && ACTION_STOP_SESSION.equals(intent.getAction())) {
            stopSessionNow();
            return START_NOT_STICKY;
        }
        if (intent != null && ACTION_CANCEL_RECOGNITION.equals(intent.getAction())) {
            cancelRecognition(intent.getLongExtra(EXTRA_FLOW, 0));
            return START_NOT_STICKY;
        }
        if (projection != null && intent != null
                && ACTION_CAPTURE_SHARED.equals(intent.getAction())) {
            // 借用请求持有流程锁（launch 只在没有流程时发），本实例却还占着另一份授权（系统
            // 停掉它的 onStop 回调还没到）：这次作罢，把锁和悬浮球还回去。
            ScreenCaptureRequestActivity.onFlowFinished();
            return START_NOT_STICKY;
        }
        if (projection != null || intent == null) {
            // 已有一次截屏在进行（流程锁本应挡住），或系统重投空 intent：不接新活。
            if (projection == null && selectionView == null) finishFlow();
            return START_NOT_STICKY;
        }
        // 新的一次流程（服务可能是上一次停掉会话后还没销毁就被重新拉起的那个实例）。
        finished = false;
        recognition.begin();
        String lang = intent.getStringExtra(EXTRA_LANGUAGE);
        if (lang != null && !lang.isEmpty()) language = lang;
        labels = ScreenCaptureRequestActivity.fromBundle(intent.getBundleExtra(EXTRA_LABELS));

        if (ACTION_CAPTURE_SHARED.equals(intent.getAction())) {
            // 借内录的授权：不申请新的（新的会让系统停掉内录那份），也不进前台——投屏
            // 能力由持有方（内录的 mediaProjection 前台服务）担着。
            MediaProjection shared = ProjectionShare.MEDIA.current();
            if (shared == null) {
                // 发起之后、服务起来之前内录停了。
                toast(label(LABEL_FAILED, "Screen capture failed"));
                finishFlow();
                return START_NOT_STICKY;
            }
            projection = shared;
            projectionShared = true;
            keepSession = false;
            startCapture();
            return START_NOT_STICKY;
        }

        // Android 14+：必须先以 mediaProjection 类型进入前台，再 getMediaProjection。
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(NotificationIds.SCREEN_OCR, buildNotification(),
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION);
            } else {
                startForeground(NotificationIds.SCREEN_OCR, buildNotification());
            }
        } catch (RuntimeException e) {
            Log.w(TAG, "startForeground(mediaProjection) failed", e);
            finishFlow();
            return START_NOT_STICKY;
        }

        int resultCode = intent.getIntExtra(EXTRA_RESULT_CODE, 0);
        Intent data = Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU
                ? intent.getParcelableExtra(EXTRA_RESULT_DATA, Intent.class)
                : intent.getParcelableExtra(EXTRA_RESULT_DATA);
        MediaProjectionManager mpm = getSystemService(MediaProjectionManager.class);
        try {
            projection = (mpm == null || data == null)
                    ? null
                    : mpm.getMediaProjection(resultCode, data);
        } catch (RuntimeException e) {
            Log.w(TAG, "getMediaProjection failed", e);
            projection = null;
        }
        if (projection == null) {
            toast(label(LABEL_FAILED, "Screen capture failed"));
            finishFlow();
            return START_NOT_STICKY;
        }
        keepSession = ScreenOcrOptions.keepSession(this);
        startCapture();
        return START_NOT_STICKY;
    }

    @Override
    public void onConfigurationChanged(@NonNull Configuration newConfig) {
        super.onConfigurationChanged(newConfig);
        // 选取层（含隐藏中的）画的是截屏那一刻的几何：屏幕转了 / 尺寸变了就收尾。
        session.onConfigurationChanged(currentScreenIdentity());
    }

    @Override
    public void onDestroy() {
        if (keptInstance == this) keptInstance = null;
        if (receiverRegistered) {
            unregisterReceiver(lookupReceiver);
            receiverRegistered = false;
        }
        unwatchLookupToken();
        releaseCapture();
        // 被系统停掉时识别中的取消通知（已不是前台通知）不会随服务消失。
        cancelScreenOcrNotification();
        removeSelectionView();
        releaseFrame();
        cardWriter.shutdown();
        frameEncoder.shutdown();
        if (captureThread != null) {
            captureThread.quitSafely();
            captureThread = null;
        }
        if (!finished) {
            finished = true;
            ScreenCaptureRequestActivity.onFlowFinished();
        }
        super.onDestroy();
    }

    // ── 截屏 ──────────────────────────────────────────────────────────────────

    private void startCapture() {
        Rect bounds = realScreenBounds();
        screenWidth = bounds.width();
        screenHeight = bounds.height();
        screenDensityDpi = getResources().getDisplayMetrics().densityDpi;
        // 这张截图的屏幕身份：虚拟屏按此尺寸建，定格帧与行框都按它算。
        session.onCaptureStarted(new ScreenOcrSelectionSession.ScreenIdentity(
                screenWidth, screenHeight, displayRotation()));

        // 上一次会话停掉后服务没来得及销毁就又接了新授权：沿用同一条截屏线程。
        if (captureThread == null) {
            captureThread = new HandlerThread("fushi-screen-ocr");
            captureThread.start();
            captureHandler = new Handler(captureThread.getLooper());
        }
        captureDone = false;

        // Android 14+ 规定 createVirtualDisplay 之前必须先注册回调。
        final MediaProjection current = projection;
        projectionCallback = new MediaProjection.Callback() {
            @Override
            public void onStop() {
                // 用户从系统面板停止共享 / 系统收回授权 / 锁屏：截到一半就当失败收尾；
                // 保持着的空闲会话则干净收掉，下一次截屏识字回到「每次申请」。
                captureHandler.post(() -> {
                    final boolean inCapture = !captureDone;
                    if (inCapture) {
                        captureDone = true;
                        closeLatestImage();
                    }
                    mainHandler.post(() -> onProjectionStopped(current, inCapture));
                });
            }
        };
        current.registerCallback(projectionCallback, captureHandler);

        imageReader = newImageReader();

        try {
            if (projectionShared) {
                // 共享授权上的虚拟屏只建一次（Android 14 起同一 projection 不能建第二块），
                // 之后每次借用都把它改到当前尺寸、挂上这次的 surface。
                final boolean[] created = {false};
                final ImageReader reader = imageReader;
                virtualDisplay = ProjectionShare.MEDIA.displayFor(current, () -> {
                    created[0] = true;
                    return current.createVirtualDisplay(
                            "fushi-screen-ocr",
                            screenWidth, screenHeight, screenDensityDpi,
                            DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,
                            reader.getSurface(), null, null);
                });
                if (!created[0]) {
                    virtualDisplay.resize(screenWidth, screenHeight, screenDensityDpi);
                    virtualDisplay.setSurface(reader.getSurface());
                }
            } else {
                virtualDisplay = projection.createVirtualDisplay(
                        "fushi-screen-ocr",
                        screenWidth, screenHeight, screenDensityDpi,
                        DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,
                        imageReader.getSurface(), null, captureHandler);
            }
        } catch (RuntimeException e) {
            Log.w(TAG, "createVirtualDisplay failed", e);
            toast(label(LABEL_FAILED, "Screen capture failed"));
            releaseCapture();
            finishFlow();
            return;
        }
        captureHandler.postDelayed(maxWaitTimeout, MAX_WAIT_MS);
    }

    /** maxImages = 3：手里压着 latestImage 时 acquireLatestImage 仍有余量。 */
    private ImageReader newImageReader() {
        ImageReader reader = ImageReader.newInstance(
                screenWidth, screenHeight, PixelFormat.RGBA_8888, 3);
        reader.setOnImageAvailableListener(r -> {
            if (captureDone) return;
            Image next;
            try {
                closeLatestImage();
                next = r.acquireLatestImage();
            } catch (RuntimeException e) {
                Log.w(TAG, "acquireLatestImage failed", e);
                return;
            }
            if (next == null) return;
            latestImage = next;
            captureHandler.removeCallbacks(settleTimeout);
            captureHandler.postDelayed(settleTimeout, SETTLE_MS);
        }, captureHandler);
        return reader;
    }

    /** 主线程：投屏被系统 / 用户停掉。 */
    private void onProjectionStopped(@NonNull MediaProjection stopped, boolean inCapture) {
        if (stopped != projection) return;
        keepSession = false;
        if (keptInstance == this) keptInstance = null;
        releaseCapture();
        // 截到一半：失败收尾。空闲的保持会话（没有流程在跑）：停服务。选取层还开着的
        // 那次流程照常用下去，收尾时（keepSession 已清）自然停服务。
        if (inCapture || finished) finishFlow();
    }

    // ── 保持截屏会话 ──────────────────────────────────────────────────────────

    /** App 外内录开着、有可以借用的投屏授权（BUG-4922）。主线程。 */
    static boolean hasSharedProjection() {
        return ProjectionShare.MEDIA.current() != null;
    }

    /**
     * 借内录的投屏授权截一帧：起本服务（普通 startService，不弹确认框、不起 Activity）。
     * 起不来返回 false，调用方走「每次申请」。主线程。
     */
    static boolean captureWithSharedProjection(@NonNull Context context,
            @Nullable String language, @Nullable Map<String, String> labels) {
        if (!hasSharedProjection()) return false;
        Intent intent = new Intent(context, ScreenOcrService.class)
                .setAction(ACTION_CAPTURE_SHARED)
                .putExtra(EXTRA_LANGUAGE, language == null ? "" : language)
                .putExtra(EXTRA_LABELS, ScreenCaptureRequestActivity.toBundle(labels));
        try {
            context.startService(intent);
        } catch (RuntimeException e) {
            // 后台启动服务受限（IllegalStateException）等：走确认框。
            Log.w(TAG, "ScreenOcrService could not be started for the shared projection", e);
            return false;
        }
        return true;
    }

    /** 有保持着、此刻空闲（没有流程在跑）的截屏会话。主线程。 */
    static boolean hasKeptSession() {
        ScreenOcrService s = keptInstance;
        return s != null && s.keepSession && s.finished
                && s.projection != null && s.virtualDisplay != null;
    }

    /**
     * 用保持着的会话截一帧（不弹确认框、不起 Activity）。没有可用会话返回 false，
     * 调用方走「每次申请」。主线程。
     */
    static boolean captureWithKeptSession(
            @Nullable String language, @Nullable Map<String, String> labels) {
        if (!hasKeptSession()) return false;
        return keptInstance.beginKeptCapture(language, labels);
    }

    /** 用户关掉「保持截屏会话」：空闲就立刻停；有流程在跑就等它收尾时停。主线程。 */
    static void stopKeptSession() {
        ScreenOcrService s = keptInstance;
        if (s != null) s.stopSessionNow();
    }

    private void stopSessionNow() {
        keepSession = false;
        if (keptInstance == this) keptInstance = null;
        if (finished || projection == null) {
            releaseCapture();
            stopSelf();
        }
    }

    private boolean beginKeptCapture(
            @Nullable String lang, @Nullable Map<String, String> newLabels) {
        if (lang != null && !lang.isEmpty()) language = lang;
        if (newLabels != null && !newLabels.isEmpty()) labels = newLabels;
        try {
            Rect bounds = realScreenBounds();
            int dpi = getResources().getDisplayMetrics().densityDpi;
            if (bounds.width() != screenWidth || bounds.height() != screenHeight
                    || dpi != screenDensityDpi) {
                // 转屏 / 分辨率变了：虚拟屏跟着改尺寸，换一个同尺寸的 ImageReader。
                screenWidth = bounds.width();
                screenHeight = bounds.height();
                screenDensityDpi = dpi;
                final ImageReader old = imageReader;
                imageReader = newImageReader();
                virtualDisplay.resize(screenWidth, screenHeight, screenDensityDpi);
                if (old != null) captureHandler.post(old::close);
            }
            session.onCaptureStarted(new ScreenOcrSelectionSession.ScreenIdentity(
                    screenWidth, screenHeight, displayRotation()));
            // 先在截屏线程上清状态，再挂 surface：挂上之后的帧都排在这条消息后面。
            captureHandler.post(() -> {
                captureDone = false;
                closeLatestImage();
            });
            finished = false;
            recognition.begin();
            // surface 一挂回去，系统就重新合成这块虚拟屏、出新帧；悬浮球随后藏起的那次
            // 合成也会再出一帧，「画面静止」判据取的是它之后的最后一帧。
            virtualDisplay.setSurface(imageReader.getSurface());
            captureHandler.postDelayed(maxWaitTimeout, MAX_WAIT_MS);
        } catch (RuntimeException e) {
            Log.w(TAG, "kept screen-capture session could not be reused", e);
            finished = true;
            stopSessionNow();
            return false;
        }
        notifyForeground(buildNotification());
        return true;
    }

    /** 截完帧、会话保持：摘掉 surface（虚拟屏不再合成），通知换成「会话保持中」。主线程。 */
    private void pauseCapture() {
        if (virtualDisplay != null) virtualDisplay.setSurface(null);
        keptInstance = this;
        notifyForeground(buildSessionNotification());
    }

    private void notifyForeground(@NonNull Notification notification) {
        NotificationManager nm = getSystemService(NotificationManager.class);
        if (nm != null) nm.notify(NotificationIds.SCREEN_OCR, notification);
    }

    /** captureThread 上执行：定格最新一帧，立刻停投屏，转交主线程识别。 */
    private void finishCapture() {
        if (captureDone) return;
        captureDone = true;
        captureHandler.removeCallbacks(settleTimeout);
        captureHandler.removeCallbacks(maxWaitTimeout);
        Bitmap bitmap = null;
        if (latestImage != null) {
            try {
                bitmap = imageToBitmap(latestImage);
            } catch (RuntimeException e) {
                Log.w(TAG, "frame conversion failed", e);
            }
        }
        closeLatestImage();
        final Bitmap frame = bitmap;
        mainHandler.post(() -> {
            if (keepSession && projection != null) {
                pauseCapture();
            } else {
                releaseCapture();
            }
            // 画面已定格：Dart 可以立刻放回自己的 Flutter 球（识别与选取层不再截屏）。
            FloatingBallChannel.notifyScreenOcrFinished();
            if (frame == null) {
                toast(label(LABEL_FAILED, "Screen capture failed"));
                finishFlow();
                return;
            }
            recognize(frame);
        });
    }

    private Bitmap imageToBitmap(@NonNull Image image) {
        Image.Plane plane = image.getPlanes()[0];
        ByteBuffer buffer = plane.getBuffer();
        int pixelStride = plane.getPixelStride();
        int rowStride = plane.getRowStride();
        int width = image.getWidth();
        int height = image.getHeight();
        int rowPaddingPx = (rowStride - pixelStride * width) / pixelStride;
        Bitmap padded = Bitmap.createBitmap(
                width + rowPaddingPx, height, Bitmap.Config.ARGB_8888);
        padded.copyPixelsFromBuffer(buffer);
        if (rowPaddingPx == 0) return padded;
        Bitmap cropped = Bitmap.createBitmap(padded, 0, 0, width, height);
        padded.recycle();
        return cropped;
    }

    private void closeLatestImage() {
        if (latestImage != null) {
            latestImage.close();
            latestImage = null;
        }
    }

    /** 主线程：停掉投屏相关的一切，并退出前台（之后只剩选取层，不再持有录屏能力）。 */
    private void releaseCapture() {
        if (keptInstance == this) keptInstance = null;
        if (projectionShared) {
            // 借来的授权：虚拟屏还归共享方——仍在登记里就只摘掉本次的 surface（不再合成），
            // 已被撤下（内录停了）时它已被放掉，不再碰；注销回调，不停投屏。
            if (virtualDisplay != null && projection != null
                    && ProjectionShare.MEDIA.holds(projection, virtualDisplay)) {
                virtualDisplay.setSurface(null);
            }
            virtualDisplay = null;
            if (projection != null && projectionCallback != null) {
                projection.unregisterCallback(projectionCallback);
            }
            projection = null;
        }
        projectionShared = false;
        projectionCallback = null;
        if (virtualDisplay != null) {
            virtualDisplay.release();
            virtualDisplay = null;
        }
        if (projection != null) {
            try {
                projection.stop();
            } catch (RuntimeException e) {
                Log.w(TAG, "projection.stop failed", e);
            }
            projection = null;
        }
        if (imageReader != null) {
            // 在 captureThread 上关：监听回调也跑在那条线程，避免关到一半还有回调进来。
            final ImageReader reader = imageReader;
            imageReader = null;
            if (captureHandler != null) {
                captureHandler.post(reader::close);
            } else {
                reader.close();
            }
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            stopForeground(STOP_FOREGROUND_REMOVE);
        } else {
            stopForeground(true);
        }
    }

    // ── 识别 ──────────────────────────────────────────────────────────────────

    /**
     * 识别定格帧（决定 4BBSaB12zj：跟随截屏识字引擎设置，默认跟随全局 OCR 引擎）。
     *
     * <p>先问 Dart 这次用哪个引擎：设备自带（或主引擎不在、Dart 没回话）→ 本地 ML Kit
     * （{@link #recognizeWithMlKit}）；本机模型 / Google Lens → 定格帧编成 PNG 交给 Dart
     * （{@link #recognizeInDart}），识别出的行回来后照常画选取层。Lens 还没同意上传时
     * Dart 回提示文案，这次不识别、把 Fushi 拉到前台去同意。
     *
     * <p>ML Kit 报模型不可用（BUG-4508：有的机型 Play 服务报模块就绪、动态模块却
     * 加载失败）时先退到 Dart 侧本机模型再试一次；本机模型也没就绪才提示并拉起系统
     * OCR 模型配置。
     */
    private void recognize(@NonNull Bitmap bitmap) {
        final long flow = recognition.current();
        recognition.onRecognitionStarted(flow);
        // BUG-4790：识别期间（本机模型首次加载 / Lens 联网可能要一两分钟）选取层还没
        // 画出来、悬浮球藏着，通知是唯一的出口：挂上带「取消」的「正在识别」。
        notifyForeground(buildRecognizingNotification(flow));
        boolean asked = FloatingBallChannel.queryScreenOcrEngine(new MethodChannel.Result() {
            @Override
            public void success(@Nullable Object reply) {
                onEngineReply(bitmap, reply, flow);
            }

            @Override
            public void error(@NonNull String code, @Nullable String message,
                    @Nullable Object details) {
                Log.w(TAG, "screenOcrEngine failed: " + code + " " + message);
                onEngineReply(bitmap, null, flow);
            }

            @Override
            public void notImplemented() {
                onEngineReply(bitmap, null, flow);
            }
        });
        if (!asked) recognizeWithMlKit(bitmap, flow);
    }

    private void onEngineReply(@NonNull Bitmap bitmap, @Nullable Object reply, long flow) {
        if (stale(flow)) {
            bitmap.recycle();
            return;
        }
        Map<?, ?> map = reply instanceof Map ? (Map<?, ?>) reply : null;
        Object message = map == null ? null : map.get("message");
        if (message instanceof String) {
            bitmap.recycle();
            toast((String) message);
            finishFlow();
            if (Boolean.TRUE.equals(map.get("openApp"))) {
                BackgroundActivityLauncher.bringAppToFront(this);
            }
            return;
        }
        Object engine = map == null ? null : map.get("engine");
        if (!(engine instanceof String) || ENGINE_SYSTEM_OCR.equals(engine)) {
            recognizeWithMlKit(bitmap, flow);
            return;
        }
        recognizeInDart(bitmap, (String) engine, false, flow);
    }

    /** 设备自带 OCR（ML Kit）就地识别。 */
    private void recognizeWithMlKit(@NonNull Bitmap bitmap, long flow) {
        SystemOcrChannel.recognizerFor(language)
                .process(InputImage.fromBitmap(bitmap, 0))
                .addOnSuccessListener(text -> showRecognized(bitmap, toLines(text), flow))
                .addOnFailureListener(error -> {
                    if (stale(flow)) {
                        bitmap.recycle();
                        return;
                    }
                    // 与 SystemOcrChannel 同口径：模型没就绪 ≠ 识别失败，提示要分开。
                    boolean unavailable = error instanceof MlKitException
                            && ((MlKitException) error).getErrorCode()
                            == MlKitException.UNAVAILABLE;
                    Log.w(TAG, "text recognition failed", error);
                    if (unavailable) {
                        // BUG-4508：ML Kit 动态模块加载失败时退到本机模型再试。
                        recognizeInDart(bitmap, ENGINE_LOCAL_MODEL, true, flow);
                        return;
                    }
                    bitmap.recycle();
                    toast(label(LABEL_FAILED, "Text recognition failed"));
                    finishFlow();
                });
    }

    /**
     * 定格帧编成 PNG（后台线程）交给 Dart 侧 {@code engine} 识别。{@code fallback} = ML Kit
     * 报模型不可用后的本机模型重试：Dart 不在 / 本机模型也没就绪时走
     * {@link #reportMlKitUnavailable}；非重试时 Dart 不在则退回 ML Kit。
     */
    private void recognizeInDart(@NonNull Bitmap bitmap, @NonNull String engine,
            boolean fallback, long flow) {
        try {
            frameEncoder.execute(() -> {
                byte[] png = encodePng(bitmap);
                mainHandler.post(() -> sendFrameToDart(bitmap, png, engine, fallback, flow));
            });
        } catch (RejectedExecutionException e) {
            Log.w(TAG, "frame encoder is shut down", e);
            bitmap.recycle();
            if (!stale(flow)) finishFlow();
        }
    }

    @Nullable
    private static byte[] encodePng(@NonNull Bitmap bitmap) {
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        try {
            if (!bitmap.compress(Bitmap.CompressFormat.PNG, 100, out)) return null;
        } catch (RuntimeException e) {
            Log.w(TAG, "frame PNG encoding failed", e);
            return null;
        }
        return out.toByteArray();
    }

    private void sendFrameToDart(@NonNull Bitmap bitmap, @Nullable byte[] png,
            @NonNull String engine, boolean fallback, long flow) {
        if (stale(flow)) {
            bitmap.recycle();
            return;
        }
        if (png == null) {
            onDartUnreachable(bitmap, fallback, flow);
            return;
        }
        boolean sent = FloatingBallChannel.recognizeScreenOcrFrame(png, engine, fallback,
                flow, new MethodChannel.Result() {
                    @Override
                    public void success(@Nullable Object reply) {
                        onDartRecognized(bitmap, reply, fallback, flow);
                    }

                    @Override
                    public void error(@NonNull String code, @Nullable String message,
                            @Nullable Object details) {
                        Log.w(TAG, "recognizeScreenOcrFrame failed: " + code + " " + message);
                        onDartUnreachable(bitmap, fallback, flow);
                    }

                    @Override
                    public void notImplemented() {
                        onDartUnreachable(bitmap, fallback, flow);
                    }
                });
        if (!sent) onDartUnreachable(bitmap, fallback, flow);
    }

    /** Dart 不在 / 没回话：首选引擎时退回 ML Kit；ML Kit 失败后的重试则按模型不可用收尾。 */
    private void onDartUnreachable(@NonNull Bitmap bitmap, boolean fallback, long flow) {
        if (stale(flow)) {
            bitmap.recycle();
            return;
        }
        if (fallback) {
            reportMlKitUnavailable(bitmap);
        } else {
            recognizeWithMlKit(bitmap, flow);
        }
    }

    private void onDartRecognized(@NonNull Bitmap bitmap, @Nullable Object reply,
            boolean fallback, long flow) {
        if (stale(flow)) {
            bitmap.recycle();
            return;
        }
        Map<?, ?> map = reply instanceof Map ? (Map<?, ?>) reply : null;
        if (map == null) {
            onDartUnreachable(bitmap, fallback, flow);
            return;
        }
        if (Boolean.TRUE.equals(map.get("cancelled"))) {
            // Dart 侧这次识别已被取消（BUG-4790）：用户自己取消的，不提示，静默收尾。
            bitmap.recycle();
            finishFlow();
            return;
        }
        if (Boolean.TRUE.equals(map.get("unavailable"))) {
            reportMlKitUnavailable(bitmap);
            return;
        }
        Object message = map.get("message");
        if (message instanceof String) {
            bitmap.recycle();
            toast((String) message);
            finishFlow();
            return;
        }
        showRecognized(bitmap, ScreenOcrLayout.linesFromWire(map.get("lines")), flow);
    }

    /** 识别出的行 → 选取层；一行都没有就提示并收尾。 */
    private void showRecognized(@NonNull Bitmap bitmap,
            @NonNull List<ScreenOcrLayout.Line> lines, long flow) {
        // 识别期间流程已被收尾（系统重投空 intent / 用户在通知上取消等）、或已换成下一次
        // 流程：不能再挂一个没人管的选取层。
        if (stale(flow)) {
            bitmap.recycle();
            return;
        }
        if (lines.isEmpty()) {
            bitmap.recycle();
            toast(label(LABEL_NO_TEXT, "No text recognized"));
            finishFlow();
            return;
        }
        // 识别完了：撤掉通知上的取消（选取层有自己的关闭方式）。
        endRecognition();
        // 框是在这一帧上识别出来的：选取层就画这一帧，框与画面恒对齐。
        frozenFrame = bitmap;
        writeCardFrame(bitmap);
        showSelection(lines);
    }

    /** 异步回调带回来的流程编号已过期（流程已收尾 / 被取消，或已换成下一次流程）。 */
    private boolean stale(long flow) {
        return finished || !recognition.isCurrent(flow);
    }

    /**
     * 识别中通知上点了「取消」（BUG-4790）。当前流程正在识别：先让 Dart 放弃这次识别
     * （Lens 断开请求；本机模型的结果到了也丢掉），再照常收尾——解流程锁、放回悬浮球、
     * 撤通知。还没停下来的识别晚到的结果带着旧编号，落不进下一次流程。
     */
    private void cancelRecognition(long flow) {
        if (!finished && recognition.takeCancel(flow)) {
            FloatingBallChannel.cancelScreenOcrRecognition(flow);
            finishFlow();
            return;
        }
        // 过期的取消（选取层已画出 / 流程早已结束）。服务是被这次点击冷启动的、或已收尾
        // 只是被这次点击重新 start 起来的：没有活要干就停掉，不留一个空跑的服务。
        if (recognition.current() == 0 || (finished && keptInstance != this)) stopSelf();
    }

    /** 识别结束（选取层画出来了）：撤掉识别中的取消通知，保持会话时换回会话通知。 */
    private void endRecognition() {
        if (!recognition.isRecognizing()) return;
        recognition.onRecognitionEnded();
        if (keepSession && projection != null && virtualDisplay != null) {
            notifyForeground(buildSessionNotification());
        } else {
            cancelScreenOcrNotification();
        }
    }

    /** 撤掉本服务的通知（不是前台通知时用；前台通知随 stopForeground / stopSelf 撤）。 */
    private void cancelScreenOcrNotification() {
        NotificationManager nm = getSystemService(NotificationManager.class);
        if (nm != null) nm.cancel(NotificationIds.SCREEN_OCR);
    }

    /** ML Kit 模型不可用、本机模型也用不了：提示并拉起系统 OCR 模型配置（BUG-2906）。 */
    private void reportMlKitUnavailable(@NonNull Bitmap bitmap) {
        bitmap.recycle();
        toast(label(LABEL_MODEL_UNAVAILABLE, "Text recognition model is not ready yet"));
        finishFlow();
        // 只提示「没就绪」是死胡同：用户不知道该去哪配。拉起 Fushi，
        // 由 Dart 弹出系统 OCR 模型配置（查状态 / 立即下载）（BUG-2906）。
        FloatingBallChannel.requestSystemOcrSetup();
        BackgroundActivityLauncher.bringAppToFront(this);
    }

    /** 制卡带图开着：定格帧落盘（后台单线程，写完前不回收）。 */
    private void writeCardFrame(@NonNull Bitmap frame) {
        cardFrameFile = null;
        if (!ScreenOcrOptions.cardImage(this)) return;
        final File target = ScreenOcrOptions.newCardFrameFile(
                this, SystemClock.elapsedRealtimeNanos());
        try {
            cardWriter.execute(() -> ScreenOcrOptions.writeCardFrame(frame, target));
            cardFrameFile = target;
        } catch (RejectedExecutionException e) {
            Log.w(TAG, "card frame writer is shut down", e);
        }
    }

    private static List<ScreenOcrLayout.Line> toLines(@NonNull Text text) {
        List<ScreenOcrLayout.Line> out = new ArrayList<>();
        for (Text.TextBlock block : text.getTextBlocks()) {
            // BUG-3487：先收齐本块留下的行，再把它们拼成块全文、记下每行偏移——竖排 /
            // 折行的长句跨行，制卡句子要从块全文里截，不能只拿被点的那一行。
            List<ScreenOcrLayout.Line> blockLines = new ArrayList<>();
            for (Text.Line line : block.getLines()) {
                Rect box = line.getBoundingBox();
                String value = line.getText();
                if (box == null || box.width() <= 0 || box.height() <= 0) continue;
                if (value == null || value.trim().isEmpty()) continue;
                List<String> symbolTexts = new ArrayList<>();
                List<int[]> symbolBoxes = new ArrayList<>();
                for (Text.Element element : line.getElements()) {
                    for (Text.Symbol symbol : element.getSymbols()) {
                        Rect sb = symbol.getBoundingBox();
                        if (sb == null) continue;
                        symbolTexts.add(symbol.getText());
                        symbolBoxes.add(new int[] {sb.left, sb.top, sb.right, sb.bottom});
                    }
                }
                List<ScreenOcrLayout.Glyph> glyphs =
                        ScreenOcrLayout.glyphsFromSymbols(value, symbolTexts, symbolBoxes);
                boolean vertical = ScreenOcrLayout.isVertical(
                        box.left, box.top, box.right, box.bottom, glyphs);
                if (glyphs.isEmpty()) {
                    glyphs = ScreenOcrLayout.proportionalGlyphs(
                            value, box.left, box.top, box.right, box.bottom, vertical);
                }
                blockLines.add(new ScreenOcrLayout.Line(
                        value, box.left, box.top, box.right, box.bottom, glyphs, vertical));
            }
            List<String> blockTexts = new ArrayList<>(blockLines.size());
            for (ScreenOcrLayout.Line l : blockLines) blockTexts.add(l.text);
            String blockText = TextUtils.join("\n", blockTexts);
            int[] offsets = ScreenOcrLayout.blockLineOffsets(blockTexts);
            // 块包围盒 = 本块留下的各行之并（制卡卡图按它裁，反馈 Gz7z6Y6Mbr）。
            Rect blockBox = new Rect();
            for (ScreenOcrLayout.Line l : blockLines) {
                blockBox.union(l.left, l.top, l.right, l.bottom);
            }
            for (int i = 0; i < blockLines.size(); i++) {
                ScreenOcrLayout.Line l = blockLines.get(i);
                out.add(new ScreenOcrLayout.Line(l.text, l.left, l.top, l.right, l.bottom,
                        l.glyphs, l.vertical, blockText, offsets[i],
                        blockBox.left, blockBox.top, blockBox.right, blockBox.bottom));
            }
        }
        return out;
    }

    // ── 选取层 ────────────────────────────────────────────────────────────────

    private void showSelection(@NonNull List<ScreenOcrLayout.Line> lines) {
        selectionView = new SelectionView(this, lines, frozenFrame, label(LABEL_HINT,
                "Tap text to look it up · tap elsewhere to close"),
                label(LABEL_CLOSE, "Close"));
        WindowManager.LayoutParams lp = new WindowManager.LayoutParams(
                WindowManager.LayoutParams.MATCH_PARENT,
                WindowManager.LayoutParams.MATCH_PARENT,
                Build.VERSION.SDK_INT >= Build.VERSION_CODES.O
                        ? WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
                        : WindowManager.LayoutParams.TYPE_PHONE,
                // 不带 FLAG_NOT_FOCUSABLE：要收返回键关闭选取层。
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN
                        | WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS,
                PixelFormat.TRANSLUCENT);
        lp.gravity = Gravity.TOP | Gravity.START;
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            lp.layoutInDisplayCutoutMode =
                    WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES;
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            // 盖住状态栏 / 导航栏区域：截图是整屏，框也要能画到那里。
            lp.setFitInsetsTypes(0);
            lp.layoutInDisplayCutoutMode =
                    WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS;
        }
        selectionParams = lp;
        try {
            windowManager.addView(selectionView, lp);
        } catch (RuntimeException e) {
            Log.w(TAG, "selection overlay could not be added", e);
            selectionView = null;
            selectionParams = null;
            toast(label(LABEL_FAILED, "Screen capture failed"));
            finishFlow();
            return;
        }
        selectionView.setFocusableInTouchMode(true);
        selectionView.requestFocus();
    }

    private void onSelectionTap(int rawX, int rawY) {
        if (selectionView == null) return;
        // 反馈 Z0JMfFZXQ9：顶部提示条（带 ✕）是关闭按钮，压在它下面的行不查词——
        // 满屏文字时这是唯一保证点得到的关闭处，必须先于行命中判断。
        if (selectionView.hitsCloseChip(rawX, rawY)) {
            finishFlow();
            return;
        }
        List<ScreenOcrLayout.Line> lines = selectionView.lines;
        int slop = dpToPx(LINE_SLOP_DP);
        int index = ScreenOcrLayout.hitLine(lines, rawX, rawY, slop);
        if (index < 0) {
            finishFlow();
            return;
        }
        ScreenOcrLayout.Line line = lines.get(index);
        ScreenOcrLayout.Glyph glyph = ScreenOcrLayout.glyphAt(line, rawX, rawY);

        Intent intent = new Intent(this, PopupDictFlutterActivity.class);
        intent.putExtra(Intent.EXTRA_PROCESS_TEXT, line.text);
        intent.putExtra(PopupDictFlutterActivity.EXTRA_CHAR_INDEX,
                glyph != null ? glyph.start : -1);
        // BUG-3487：所属块全文 + 本行在块里的起点，查词窗据此截出含被点字的整句作制卡
        // {sentence}；EXTRA_PROCESS_TEXT 仍是整行（源文本条与扫描查词不变）。
        intent.putExtra(PopupDictFlutterActivity.EXTRA_SOURCE_BLOCK, line.blockText);
        intent.putExtra(PopupDictFlutterActivity.EXTRA_SOURCE_BLOCK_OFFSET, line.blockOffset);
        // 反馈 Gz7z6Y6Mbr：定格帧文件 + 文本块 / 行框（截图像素 = 屏幕物理像素），查词窗
        // 制卡时裁成卡图。
        File cardFrame = cardFrameFile;
        if (cardFrame != null) {
            intent.putExtra(PopupDictFlutterActivity.EXTRA_CARD_IMAGE_PATH,
                    cardFrame.getAbsolutePath());
            intent.putExtra(PopupDictFlutterActivity.EXTRA_CARD_IMAGE_BLOCK, new int[] {
                    line.blockLeft, line.blockTop, line.blockRight, line.blockBottom});
            intent.putExtra(PopupDictFlutterActivity.EXTRA_CARD_IMAGE_LINE, new int[] {
                    line.left, line.top, line.right, line.bottom});
        }
        if (glyph != null) {
            intent.putExtra(PopupDictFlutterActivity.EXTRA_ANCHOR_LEFT, glyph.left);
            intent.putExtra(PopupDictFlutterActivity.EXTRA_ANCHOR_TOP, glyph.top);
            intent.putExtra(PopupDictFlutterActivity.EXTRA_ANCHOR_RIGHT, glyph.right);
            intent.putExtra(PopupDictFlutterActivity.EXTRA_ANCHOR_BOTTOM, glyph.bottom);
        }
        intent.putExtra(PopupDictFlutterActivity.EXTRA_SUBTITLE_LEFT, line.left);
        intent.putExtra(PopupDictFlutterActivity.EXTRA_SUBTITLE_TOP, line.top);
        intent.putExtra(PopupDictFlutterActivity.EXTRA_SUBTITLE_RIGHT, line.right);
        intent.putExtra(PopupDictFlutterActivity.EXTRA_SUBTITLE_BOTTOM, line.bottom);
        // BUG-2901：选取层不再随点字拆掉。它是 TYPE_APPLICATION_OVERLAY、压在一切 Activity
        // 之上，查词窗显示出来后（ACTION_LOOKUP_SHOWN）才隐藏它；查词窗关掉再恢复。启动
        // 那一刻选取层仍可见，Android 15 的后台启动豁免（要求有可见悬浮窗）照样成立。
        session.onLookupLaunched(SystemClock.elapsedRealtimeNanos());
        intent.putExtra(PopupDictFlutterActivity.EXTRA_SCREEN_OCR_SESSION,
                session.getSessionId());
        BackgroundActivityLauncher.start(this, intent);
    }

    /**
     * 查词窗在前时隐藏选取层：不画、不吃触摸、不抢焦点（返回键归查词窗）。恢复时
     * 重新拿焦点，返回键仍能关闭选取层。
     */
    private void setSelectionHidden(boolean hidden) {
        if (selectionView == null || selectionParams == null) return;
        int passThrough = WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE
                | WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE;
        selectionParams.flags = hidden
                ? selectionParams.flags | passThrough
                : selectionParams.flags & ~passThrough;
        selectionView.clearPressed();
        selectionView.setVisibility(hidden ? View.GONE : View.VISIBLE);
        try {
            windowManager.updateViewLayout(selectionView, selectionParams);
        } catch (RuntimeException e) {
            Log.w(TAG, "selection overlay update failed", e);
            finishFlow();
            return;
        }
        if (!hidden) selectionView.requestFocus();
    }

    /** 盯住查词窗进程；令牌已死（进程刚没了）返回 false。主线程。 */
    private boolean watchLookupToken(@NonNull IBinder token) {
        if (token == lookupToken) return true;
        unwatchLookupToken();
        IBinder.DeathRecipient recipient = () -> mainHandler.post(() -> {
            if (lookupToken != token) return;
            lookupToken = null;
            lookupDeath = null;
            Log.w(TAG, "lookup popup process died; finishing screen OCR flow");
            session.onLookupProcessDied();
        });
        try {
            token.linkToDeath(recipient, 0);
        } catch (RemoteException e) {
            return false;
        }
        lookupToken = token;
        lookupDeath = recipient;
        return true;
    }

    private void unwatchLookupToken() {
        if (lookupToken != null && lookupDeath != null) {
            lookupToken.unlinkToDeath(lookupDeath, 0);
        }
        lookupToken = null;
        lookupDeath = null;
    }

    /**
     * 拆选取层。主线程。
     *
     * <p>用 removeViewImmediate 而不是 removeView：后者只是给 ViewRootImpl 排一条 MSG_DIE，
     * 排在它前面的重绘（点按 / 抬起时 invalidate 出来的那一帧）仍会走
     * {@link SelectionView#onDraw} 去画定格帧。定格帧随后由 {@link #releaseFrame} 回收，
     * 两者一交错就是 libhwui「cannot access an invalid/free'd bitmap」SIGABRT（反馈
     * v0de7i39_3 / J3eTuO_fTi / IeECC-5k_S / fugnhirKuO）。立即摘除时 View 当场
     * detach，之后不会再有 onDraw；正处在遍历中（极少见）时系统退回排 MSG_DIE，
     * 由 releaseFrame 把回收排到主线程队尾兜住。
     */
    private void removeSelectionView() {
        if (selectionView != null) {
            try {
                windowManager.removeViewImmediate(selectionView);
            } catch (RuntimeException e) {
                Log.w(TAG, "selection overlay removal failed", e);
            }
            selectionView = null;
        }
        selectionParams = null;
    }

    /**
     * 放掉定格帧。主线程，且必须在 {@link #removeSelectionView} 之后调。
     *
     * <p>定格帧同时被两方用着：选取层在主线程画它，卡图写盘在 cardWriter 上读它。回收
     * 要等两方都放手——先排在写盘之后（同一条单线程队列），写完再转回主线程回收。
     * 回收一律在主线程做：onDraw 的 isRecycled 检查与回收同线程，才不是 TOCTOU；
     * 而且这条主线程消息排在拆选取层（含退回的 MSG_DIE）之后，View 已 detach、
     * 不会再画（反馈 v0de7i39_3 等：此前在 cardWriter 线程直接 recycle，主线程
     * 排队中的重绘画到已回收位图，SIGABRT）。
     */
    private void releaseFrame() {
        cardFrameFile = null;
        final Bitmap frame = frozenFrame;
        frozenFrame = null;
        if (frame == null) return;
        final Runnable recycleOnMain = () -> mainHandler.post(frame::recycle);
        try {
            cardWriter.execute(recycleOnMain);
        } catch (RejectedExecutionException e) {
            // 写盘队列已停（服务销毁后）：没有在写的了，直接排主线程。
            recycleOnMain.run();
        }
    }

    /** 任何出口都走这里：拆选取层、解流程锁、放回悬浮球、停服务。主线程。 */
    private void finishFlow() {
        session.reset();
        recognition.onRecognitionEnded();
        unwatchLookupToken();
        removeSelectionView();
        releaseFrame();
        if (!finished) {
            finished = true;
            ScreenCaptureRequestActivity.onFlowFinished();
        }
        if (keepSession && projection != null && virtualDisplay != null) {
            // 会话保持：服务留着（前台通知说明会话在保持），下一次截屏识字直接取帧。
            keptInstance = this;
            notifyForeground(buildSessionNotification());
            return;
        }
        // 识别中挂的取消通知不是前台通知，stopSelf 不会替它撤。
        cancelScreenOcrNotification();
        stopSelf();
    }

    /**
     * 全屏选取层：铺定格帧，每一行只给一层淡底色标出「这里能点」；手指按下的那一行
     * 才加深并描边（BUG-2901：此前每行都画实线框、整屏再压暗，满屏蓝框盖住要读的字）。
     * 坐标一律用屏幕物理像素（与截图 1:1）；画的时候减去本窗口在屏幕上的原点，点的
     * 时候直接用 getRawX/Y，两边都不依赖窗口是否真的铺到了 (0,0)。
     *
     * <p>顶部提示条同时是关闭按钮（反馈 Z0JMfFZXQ9）：条尾画 ✕，整条（命中高度补足
     * {@link #CLOSE_MIN_TOUCH_DP}）点下去收尾，优先于压在它下面的文字行。满屏文字时
     * 「点空白处关闭」没有空白可点，这是唯一一定点得到的出口（另有返回键与无障碍
     * dismiss 动作）。
     */
    private final class SelectionView extends View {
        /** 关闭条的最小命中高度（Material 触控目标 48dp）。 */
        private static final int CLOSE_MIN_TOUCH_DP = 48;
        final List<ScreenOcrLayout.Line> lines;
        private final String hint;
        private final String closeLabel;
        @Nullable private final Bitmap frame;
        private final Paint framePaint = new Paint(Paint.FILTER_BITMAP_FLAG);
        private final Paint restPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint pressedFillPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint strokePaint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final TextPaint hintPaint = new TextPaint(Paint.ANTI_ALIAS_FLAG);
        private final Paint hintBgPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint hintBgPressedPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint closeGlyphPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint dividerPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final int[] origin = new int[2];
        /** 关闭条命中区，屏幕物理像素（与 getRawX/Y 同口径）；画过一帧才有值。 */
        private final RectF closeHit = new RectF();
        /** 手指按在关闭条上（画按下态，抬起时收尾）。 */
        private boolean closePressed;
        private final RectF scratch = new RectF();
        private final int touchSlop;
        private float downX;
        private float downY;
        private boolean tapCandidate;
        /** 手指按着的那一行；-1 = 没按在任何一行上。 */
        private int pressedLine = -1;

        SelectionView(Context context, List<ScreenOcrLayout.Line> lines,
                @Nullable Bitmap frame, String hint, String closeLabel) {
            super(context);
            this.lines = lines;
            this.frame = frame;
            this.hint = hint;
            this.closeLabel = closeLabel;
            restPaint.setColor(0x1A3D8BFF);
            pressedFillPaint.setColor(0x403D8BFF);
            strokePaint.setColor(0xFF3D8BFF);
            strokePaint.setStyle(Paint.Style.STROKE);
            strokePaint.setStrokeWidth(dpToPx(2));
            hintPaint.setColor(Color.WHITE);
            hintPaint.setTextSize(TypedValue.applyDimension(
                    TypedValue.COMPLEX_UNIT_SP, 14, getResources().getDisplayMetrics()));
            hintBgPaint.setColor(0xCC202124);
            hintBgPressedPaint.setColor(0xF0303134);
            closeGlyphPaint.setColor(Color.WHITE);
            closeGlyphPaint.setStyle(Paint.Style.STROKE);
            closeGlyphPaint.setStrokeCap(Paint.Cap.ROUND);
            closeGlyphPaint.setStrokeWidth(dpToPx(2));
            dividerPaint.setColor(0x66FFFFFF);
            dividerPaint.setStrokeWidth(dpToPx(1));
            touchSlop = ViewConfiguration.get(context).getScaledTouchSlop();
        }

        @Override
        protected void onDraw(@NonNull Canvas canvas) {
            super.onDraw(canvas);
            getLocationOnScreen(origin);
            // 定格帧只在主线程、且本 View 摘除之后回收（releaseFrame），这里的检查与回收
            // 同线程，不是 TOCTOU；留着只防回归。
            if (frame != null && !frame.isRecycled()) {
                canvas.drawBitmap(frame, -origin[0], -origin[1], framePaint);
            }
            float radius = dpToPx(4);
            float pad = dpToPx(2);
            for (int i = 0; i < lines.size(); i++) {
                ScreenOcrLayout.Line line = lines.get(i);
                scratch.set(line.left - origin[0] - pad, line.top - origin[1] - pad,
                        line.right - origin[0] + pad, line.bottom - origin[1] + pad);
                if (i == pressedLine) {
                    canvas.drawRoundRect(scratch, radius, radius, pressedFillPaint);
                    canvas.drawRoundRect(scratch, radius, radius, strokePaint);
                } else {
                    canvas.drawRoundRect(scratch, radius, radius, restPaint);
                }
            }
            drawCloseChip(canvas);
        }

        /**
         * 顶部「提示 | ✕」条：提示文字过长时省略号截断，整条不超出屏宽减两侧边距。
         * 同时记下命中区（屏幕坐标，高度补足 48dp）。
         */
        private void drawCloseChip(@NonNull Canvas canvas) {
            float padH = dpToPx(12);
            float padV = dpToPx(8);
            float glyph = dpToPx(12);
            float gap = dpToPx(10);
            float top = topInset() + dpToPx(8);
            float height = hintPaint.descent() - hintPaint.ascent() + padV * 2;
            float maxText = getWidth() - dpToPx(32) - padH * 2 - gap * 2 - glyph;
            CharSequence text = hint == null ? "" : hint;
            if (maxText <= 0) {
                text = "";
            } else if (hintPaint.measureText(text, 0, text.length()) > maxText) {
                text = TextUtils.ellipsize(text, hintPaint, maxText, TextUtils.TruncateAt.END);
            }
            float textWidth = hintPaint.measureText(text, 0, text.length());
            boolean hasText = textWidth > 0;
            float width = padH * 2 + glyph + (hasText ? textWidth + gap * 2 : 0);
            float left = (getWidth() - width) / 2f;
            scratch.set(left, top, left + width, top + height);
            canvas.drawRoundRect(scratch, height / 2f, height / 2f,
                    closePressed ? hintBgPressedPaint : hintBgPaint);
            if (hasText) {
                canvas.drawText(text, 0, text.length(), left + padH,
                        top + padV - hintPaint.ascent(), hintPaint);
                float dividerX = left + padH + textWidth + gap;
                canvas.drawLine(dividerX, top + padV, dividerX, top + height - padV,
                        dividerPaint);
            }
            float gx = left + width - padH - glyph;
            float gy = top + (height - glyph) / 2f;
            canvas.drawLine(gx, gy, gx + glyph, gy + glyph, closeGlyphPaint);
            canvas.drawLine(gx + glyph, gy, gx, gy + glyph, closeGlyphPaint);
            float extraV = Math.max(0f, (dpToPx(CLOSE_MIN_TOUCH_DP) - height) / 2f);
            closeHit.set(left + origin[0], top - extraV + origin[1],
                    left + width + origin[0], top + height + extraV + origin[1]);
        }

        /** 屏幕物理像素坐标是否落在顶部关闭条上。 */
        boolean hitsCloseChip(int rawX, int rawY) {
            return !closeHit.isEmpty() && closeHit.contains(rawX, rawY);
        }

        private void setClosePressed(boolean pressed) {
            if (closePressed == pressed) return;
            closePressed = pressed;
            invalidate();
        }

        private float topInset() {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                WindowInsets insets = getRootWindowInsets();
                if (insets != null) {
                    return insets.getInsets(WindowInsets.Type.statusBars()).top;
                }
            }
            return dpToPx(24);
        }

        @Override
        public boolean onTouchEvent(MotionEvent event) {
            switch (event.getActionMasked()) {
                case MotionEvent.ACTION_DOWN:
                    downX = event.getRawX();
                    downY = event.getRawY();
                    tapCandidate = true;
                    if (hitsCloseChip((int) downX, (int) downY)) {
                        setPressedLine(-1);
                        setClosePressed(true);
                    } else {
                        setPressedLine(ScreenOcrLayout.hitLine(lines,
                                (int) downX, (int) downY, dpToPx(LINE_SLOP_DP)));
                    }
                    return true;
                case MotionEvent.ACTION_MOVE:
                    if (Math.abs(event.getRawX() - downX) > touchSlop
                            || Math.abs(event.getRawY() - downY) > touchSlop) {
                        tapCandidate = false;
                        clearPressed();
                    }
                    return true;
                case MotionEvent.ACTION_UP:
                    clearPressed();
                    if (tapCandidate) {
                        onSelectionTap((int) event.getRawX(), (int) event.getRawY());
                    }
                    return true;
                case MotionEvent.ACTION_CANCEL:
                    tapCandidate = false;
                    clearPressed();
                    return true;
                default:
                    return true;
            }
        }

        void clearPressed() {
            setPressedLine(-1);
            setClosePressed(false);
        }

        // 无障碍：选取层整体暴露「关闭」动作（TalkBack 动作菜单），与顶部 ✕ 条、
        // 返回键同一出口。
        @Override
        public void onInitializeAccessibilityNodeInfo(@NonNull AccessibilityNodeInfo info) {
            super.onInitializeAccessibilityNodeInfo(info);
            info.setDismissable(true);
            info.addAction(new AccessibilityNodeInfo.AccessibilityAction(
                    AccessibilityNodeInfo.ACTION_DISMISS, closeLabel));
        }

        @Override
        public boolean performAccessibilityAction(int action, @Nullable Bundle arguments) {
            if (action == AccessibilityNodeInfo.ACTION_DISMISS) {
                finishFlow();
                return true;
            }
            return super.performAccessibilityAction(action, arguments);
        }

        private void setPressedLine(int index) {
            if (pressedLine == index) return;
            pressedLine = index;
            invalidate();
        }

        @Override
        public boolean dispatchKeyEvent(KeyEvent event) {
            if (event.getKeyCode() == KeyEvent.KEYCODE_BACK) {
                if (event.getAction() == KeyEvent.ACTION_UP) finishFlow();
                return true;
            }
            return super.dispatchKeyEvent(event);
        }
    }

    // ── 杂项 ──────────────────────────────────────────────────────────────────

    private Rect realScreenBounds() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            return new Rect(windowManager.getMaximumWindowMetrics().getBounds());
        }
        DisplayMetrics dm = new DisplayMetrics();
        windowManager.getDefaultDisplay().getRealMetrics(dm);
        return new Rect(0, 0, dm.widthPixels, dm.heightPixels);
    }

    /** 此刻的屏幕身份：与截屏时同一口径（物理像素尺寸 + 默认屏 rotation）。 */
    @NonNull
    private ScreenOcrSelectionSession.ScreenIdentity currentScreenIdentity() {
        Rect bounds = realScreenBounds();
        return new ScreenOcrSelectionSession.ScreenIdentity(
                bounds.width(), bounds.height(), displayRotation());
    }

    /**
     * 默认屏的 rotation。Service 不是视觉 Context，R+ 上 {@code getDisplay()} 会抛，
     * 走 DisplayManager 取。0 与 180 尺寸相同但定格帧是倒的，所以 rotation 必须进身份。
     */
    private int displayRotation() {
        DisplayManager dm = getSystemService(DisplayManager.class);
        Display display = dm == null ? null : dm.getDisplay(Display.DEFAULT_DISPLAY);
        return display == null ? Surface.ROTATION_0 : display.getRotation();
    }

    private String label(String key, String fallback) {
        String value = labels.get(key);
        return value == null || value.isEmpty() ? fallback : value;
    }

    private void toast(String message) {
        mainHandler.post(() ->
                Toast.makeText(getApplicationContext(), message, Toast.LENGTH_SHORT).show());
    }

    private int dpToPx(int dp) {
        return (int) (dp * getResources().getDisplayMetrics().density);
    }

    private void createNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            NotificationChannel channel = new NotificationChannel(
                    NotificationIds.CHANNEL_SCREEN_OCR,
                    NotificationChannelNames.nameFor(
                            this, NotificationIds.CHANNEL_SCREEN_OCR, "Screen OCR"),
                    NotificationManager.IMPORTANCE_LOW);
            channel.setShowBadge(false);
            NotificationManager nm = getSystemService(NotificationManager.class);
            if (nm != null) nm.createNotificationChannel(channel);
        }
    }

    /** 保持会话时的常驻通知：说明会话在保持、何时结束，带「停止」。 */
    private Notification buildSessionNotification() {
        Notification.Builder builder = Build.VERSION.SDK_INT >= Build.VERSION_CODES.O
                ? new Notification.Builder(this, NotificationIds.CHANNEL_SCREEN_OCR)
                : new Notification.Builder(this);
        Intent stop = new Intent(this, ScreenOcrService.class).setAction(ACTION_STOP_SESSION);
        PendingIntent stopIntent = PendingIntent.getService(this, 0, stop,
                PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT);
        Notification.Action stopAction = new Notification.Action.Builder(
                Icon.createWithResource(this, R.drawable.ic_stat_fushi),
                label(LABEL_SESSION_STOP, "Stop"),
                stopIntent).build();
        String hint = label(LABEL_SESSION_HINT,
                "Screen OCR won't ask again until you stop sharing or lock the screen");
        return builder
                .setContentTitle(label(LABEL_SESSION_NOTIFICATION,
                        "Screen capture session kept for Screen OCR"))
                .setContentText(hint)
                .setStyle(new Notification.BigTextStyle().bigText(hint))
                .setSmallIcon(R.drawable.ic_stat_fushi)
                .setOngoing(true)
                .addAction(stopAction)
                .build();
    }

    /**
     * 识别中（BUG-4790）：同样是「正在识别」，多一个「取消」。取消带着本次流程编号，
     * 点到上一次流程残留的通知不会取消掉此刻的这一次。
     */
    private Notification buildRecognizingNotification(long flow) {
        Notification.Builder builder = Build.VERSION.SDK_INT >= Build.VERSION_CODES.O
                ? new Notification.Builder(this, NotificationIds.CHANNEL_SCREEN_OCR)
                : new Notification.Builder(this);
        Intent cancel = new Intent(this, ScreenOcrService.class)
                .setAction(ACTION_CANCEL_RECOGNITION)
                .putExtra(EXTRA_FLOW, flow);
        PendingIntent cancelIntent = PendingIntent.getService(this, 1, cancel,
                PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT);
        Notification.Action cancelAction = new Notification.Action.Builder(
                Icon.createWithResource(this, R.drawable.ic_stat_fushi),
                label(LABEL_CANCEL, "Cancel"),
                cancelIntent).build();
        return builder
                .setContentTitle(label(LABEL_NOTIFICATION, "Reading text on screen…"))
                .setSmallIcon(R.drawable.ic_stat_fushi)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .addAction(cancelAction)
                .build();
    }

    private Notification buildNotification() {
        Notification.Builder builder = Build.VERSION.SDK_INT >= Build.VERSION_CODES.O
                ? new Notification.Builder(this, NotificationIds.CHANNEL_SCREEN_OCR)
                : new Notification.Builder(this);
        return builder
                .setContentTitle(label(LABEL_NOTIFICATION, "Reading text on screen…"))
                .setSmallIcon(R.drawable.ic_stat_fushi)
                .setOngoing(true)
                .build();
    }
}
