package app.fushi.reader;

import android.app.Activity;
import android.content.ActivityNotFoundException;
import android.content.ContentResolver;
import android.content.ContentValues;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.content.pm.ProviderInfo;
import android.database.Cursor;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.provider.Settings;

import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import androidx.core.content.ContextCompat;
import androidx.core.content.FileProvider;

import com.ichi2.anki.FlashCardsContract;

import java.io.File;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.function.Consumer;

import static com.ichi2.anki.api.AddContentApi.READ_WRITE_PERMISSION;

import io.flutter.embedding.engine.FlutterEngine;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;

public class AnkiChannelHandler {
    /** Card source IDs are UUID v4 strings (see CardSourceLink). */
    private static final String SOURCE_ID_PATTERN =
            "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$";
    /** 专用非零权限请求码（'AK'），避免与 0 或其他插件请求码撞码。 */
    static final int AD_PERM_REQUEST = 0x414B;
    /** AnkiDroid / kuma3 CardContentProvider 在 manifest 中声明的协议版本号 meta-data 键。 */
    private static final String PROVIDER_SPEC_META_KEY =
            AnkiDroidTarget.MAIN_PACKAGE + ".provider.spec";

    /**
     * AnkiDroid ContentProvider 查询专用的单线程后台执行器（见 {@link #dispatch}）。
     * 进程级共享：主 engine 与悬浮词典副 engine 的调用同样串行，彼此不并发打 provider。
     */
    private static final ExecutorService PROVIDER_IO =
        Executors.newSingleThreadExecutor(r -> {
            Thread t = new Thread(r, "fushi-anki-provider");
            t.setDaemon(true);
            return t;
        });

    // BUG-2098：`requestAnkidroidPermissions` 的返回值。此前恒 success(true)——发起
    // 系统权限请求后**不等用户答复**就返回，Dart 侧紧接着查 provider，于是权限对话框
    // 还在屏幕上时错误已经报完了；而当系统压根不弹框（用户永久拒绝 / AnkiDroid 没装
    // 导致这个自定义 dangerous 权限在系统里根本没被任何包定义）时，用户在设置页里
    // 没有任何路径能把权限授出来。现在返回真实终态，Dart 据此短路并给可操作提示。
    static final String PERM_GRANTED = "granted";
    /** 用户拒绝了本次请求，但还能再问（下次仍会弹框）。 */
    static final String PERM_DENIED = "denied";
    /** 系统不再弹框（「不再询问」/永久拒绝）——只能去应用设置页手动授予。 */
    static final String PERM_PERMANENTLY_DENIED = "permanently_denied";
    /** 副 engine（无 Activity）未授权：弹不了框，须回主 app 授予（BUG-865）。 */
    static final String PERM_NO_ACTIVITY = "no_activity";
    /** AnkiDroid 没装（或其 API 被禁）——该权限在系统里不存在，授权无从谈起。 */
    static final String PERM_UNAVAILABLE = "unavailable";

    // BUG-865：AnkiDroid ContentProvider 访问是「进程 + 权限」作用域，只需 Context
    // （AnkiDroidHelper 内部已 getApplicationContext()、AddContentApi/FileProvider/
    // grantUriPermission/getContentResolver/startActivity(NEW_TASK) 均 Context 即可）。
    // 唯一真正需要 Activity 的是运行时权限弹窗 ActivityCompat.requestPermissions；
    // 副 FlutterEngine（popupMain/PopupEngineHolder）无 Activity，此时 activity=null，
    // 权限路径优雅降级（返回 PERMISSION_DENIED，不 NPE），制卡权限已在主 app 授予。
    /** 单次调用周期内锁定的解析结果槽，区分「未设置」与「解析结果为 null」。 */
    private static final class TargetSlot {
        @Nullable
        final AnkiDroidTarget target;

        TargetSlot(@Nullable AnkiDroidTarget target) {
            this.target = target;
        }
    }

    /** 记录本会话产出的 noteId 所属包名上限，防止跨进程切换目标后旧 ID 误改新收藏同号笔记。 */
    private static final int MAX_TRACKED_NOTE_OWNERS = 256;

    private final Context context;
    @Nullable
    private final Activity activity;
    private final AnkiDroidHelper ankiDroid;

    /**
     * 当前单次 channel 调用锁定的 {@link AnkiDroidTarget}（由 {@link #requirePermission}
     * 或辅助进程 off-main 解析填入，在 {@link #dispatch} / 回调的 {@code finally} 中清除）。
     * 保证单次操作内部（权限检查 → 牌组/笔记类型查表 → 读写 URI）始终指向同一份收藏，
     * 也避免辅助进程在同一操作里重复发起跨进程 IPC。
     */
    private final ThreadLocal<TargetSlot> activeCallTarget = new ThreadLocal<>();

    /**
     * 本 handler 会话内由 {@code addNote} / {@code findNotesByContent} /
     * {@code findNotesBySourceId} 产出的 {@code noteId -> packageName} 归属记录。
     * 主进程切换 Anki 应用后，若常驻副屏/弹窗仍拿旧的裸 noteId 发起覆写、删除、读取或打开，
     * 拒绝作用到另一份收藏里恰好同号的笔记。
     */
    private final Map<Long, String> sessionNoteOwners = Collections.synchronizedMap(
        new LinkedHashMap<Long, String>(64, 0.75f, true) {
            @Override
            protected boolean removeEldestEntry(Map.Entry<Long, String> eldest) {
                return size() > MAX_TRACKED_NOTE_OWNERS;
            }
        });

    /**
     * 记录「模型行已插入但卡片模板写入失败」的半成品模型（{@code packageName:modelId}）。
     * 用户重试 {@code createNoteType} 时据此补写模板，而不是仅凭名称与字段数误报「已存在」。
     */
    private final Set<String> incompleteCreatedModels =
        Collections.synchronizedSet(new HashSet<>());

    /**
     * BUG-2098：在途的权限请求——{@code requestAnkidroidPermissions} 把 Dart 侧的
     * {@link MethodChannel.Result} 挂在这里，直到 {@link #onRequestPermissionsResult}
     * 拿到系统回调才 resolve。只在主线程读写（channel 回调与权限回调同为主线程）。
     */
    @Nullable
    private MethodChannel.Result pendingPermissionResult;
    @Nullable
    private String pendingPermissionName;
    @Nullable
    private String pendingPackageName;

    /** 主 engine（MainActivity）用：Activity 既作 Context 又能弹权限。 */
    public AnkiChannelHandler(Activity activity) {
        this(activity, activity);
    }

    /**
     * BUG-865：副 engine（popupMain）用 applicationContext 注册，activity 传 null。
     *
     * @param context  用于 ContentProvider / FileProvider 的 Context（内部取
     *                 applicationContext，避免暖 engine 持有 Activity 泄漏）。
     * @param activity 运行时权限弹窗宿主；无 Activity（副 engine/服务）时传 null。
     */
    public AnkiChannelHandler(@NonNull Context context, @Nullable Activity activity) {
        this.context = context.getApplicationContext();
        this.activity = activity;
        this.ankiDroid = new AnkiDroidHelper(this.context);
    }

    /** anki 通道的 handler（通道由生成代码 FushiEngineChannels 按清单名创建）。 */
    @NonNull
    public MethodChannel.MethodCallHandler handler() {
        return (call, rawResult) -> dispatch(call, rawResult, result -> {
                final String model = call.argument("model");
                final String deck = call.argument("deck");
                final String key = call.argument("key");
                final String sourceId = call.argument("sourceId");
                final String reading = call.argument("reading");
                final ArrayList<Integer> readingFieldIndices = call.argument("readingFieldIndices");
                final ArrayList<String> fields = call.argument("fields");
                final ArrayList<String> tags = call.argument("tags");
                final ArrayList<String> models = call.argument("models");
                final String filename = call.argument("filename");
                final String preferredName = call.argument("preferredName");
                final String mimeType = call.argument("mimeType");
                final ArrayList<String> noteTypeFields = call.argument("noteTypeFields");
                final String noteTypeName = call.argument("noteTypeName");
                final String cardName = call.argument("cardName");
                final String front = call.argument("front");
                final String back = call.argument("back");
                final String css = call.argument("css");
                final String deckName = call.argument("deckName");
                final Number noteIdArg = call.argument("noteId");
                final Map<String, String> fieldValues = call.argument("fieldValues");
                // BUG-2606：覆盖=整体替换——没点名的字段也写空、并入新制会打的标签。
                final Boolean clearUnspecified = call.argument("clearUnspecified");
                // Lapis 样式客制化：模板列表（每项 name/front/back），见
                // readNoteType / updateNoteTypeTemplates。
                final ArrayList<Map<String, String>> noteTypeTemplates =
                    call.argument("templates");

                switch (call.method) {
                    case "addNote":
                        if (model == null || deck == null) {
                            result.error("MISSING_ARG",
                                "model and deck are required", null);
                        } else if (fields == null || fields.isEmpty()) {
                            result.error("INVALID_FIELDS",
                                "fields is null or empty", null);
                        } else if (requirePermission(result)) {
                            // BUG-824: addNote was the ONLY provider-touching case
                            // missing the requirePermission guard. Without it an
                            // ungranted permission let addNote() run straight into
                            // AddContentApi's internal `/decks` query, which throws a
                            // raw SecurityException ("Permission not granted for:
                            // CardContentProvider.query /decks") that escaped the
                            // IllegalStateException catch below and surfaced as an
                            // unreadable toast with no way to grant. Guarding here
                            // returns the clean PERMISSION_DENIED code AND pops the
                            // system permission dialog, exactly like getDecks et al.
                            try {
                                // TODO-270 B：返回新建 note 的真实 id（Long），供
                                // Dart 端 MineOutcome.success(noteId:) 携带，弹窗据此
                                // 进入「最新可改」第三态、后续 updateNoteFields 覆盖。
                                Long newNoteId = addNote(model, deck, fields, tags);
                                if (newNoteId == null) {
                                    result.error("ADD_NOTE_FAILED",
                                        "AnkiDroid returned no note id "
                                            + "(duplicate or note type not found)",
                                        null);
                                } else {
                                    result.success(newNoteId);
                                }
                            } catch (IllegalStateException e) {
                                // addNote throws IllegalStateException when note type / deck
                                // creation or post-insert card move fails; preserve collection-
                                // unavailable classification when that was the underlying cause.
                                final String code = "ANKI_COLLECTION_UNAVAILABLE".equals(
                                    providerErrorCode(e))
                                    ? "ANKI_COLLECTION_UNAVAILABLE"
                                    : "ADD_NOTE_FAILED";
                                result.error(code, e.getMessage(), null);
                            }
                        }
                        break;
                    case "notesInfo":
                        // TODO-270 C2：读取一个 note 的现有字段（字段名 -> 值）。
                        if (noteIdArg == null) {
                            result.error("MISSING_ARG", "noteId is required", null);
                        } else if (requirePermission(result)) {
                            try {
                                result.success(notesInfo(noteIdArg.longValue()));
                            } catch (Exception e) {
                                result.error(providerErrorCode(e),
                                    e.getMessage(), null);
                            }
                        }
                        break;
                    case "updateNoteFields":
                        // TODO-270 C2：按 noteId 覆盖给定字段（名 -> 值），其余字段保留；
                        // BUG-2606：clearUnspecified=true 时其余字段写空、tags 并入。
                        if (noteIdArg == null || fieldValues == null) {
                            result.error("MISSING_ARG",
                                "noteId and fieldValues are required", null);
                        } else if (requirePermission(result)) {
                            try {
                                String updateError = updateNoteFields(
                                    noteIdArg.longValue(), fieldValues,
                                    Boolean.TRUE.equals(clearUnspecified), tags);
                                if (updateError != null) {
                                    result.error("UPDATE_NOTE_FAILED",
                                        updateError, null);
                                } else {
                                    result.success(null);
                                }
                            } catch (Exception e) {
                                result.error(providerErrorCode(e),
                                    e.getMessage(), null);
                            }
                        }
                        break;
                    case "deleteNote":
                        // 反馈 JNyykxvuY9：撤回刚制的卡 / 在 ✓ 对话框里删卡。
                        if (noteIdArg == null) {
                            result.error("MISSING_ARG", "noteId is required", null);
                        } else if (requirePermission(result)) {
                            try {
                                result.success(deleteNote(noteIdArg.longValue()));
                            } catch (Exception e) {
                                result.error(providerErrorCode(e),
                                    e.getMessage(), null);
                            }
                        }
                        break;
                    case "findNotesBySourceId":
                        if (sourceId == null || !sourceId.matches(SOURCE_ID_PATTERN)) {
                            result.error("INVALID_ARG", "Invalid card source ID", null);
                        } else if (requirePermission(result)) {
                            try {
                                result.success(findNotesBySourceId(sourceId));
                            } catch (Exception e) {
                                result.error(providerErrorCode(e), e.getMessage(), null);
                            }
                        }
                        break;
                    case "findNotesByContent":
                        // TODO-1007/1008：按内容（第一字段 = key，可选 reading 过滤）反查
                        // 所有同词卡的 note id + 一行预览，使 AnkiDroid 与桌面 AnkiConnect
                        // 一样能发现「别处/上次会话建的卡」。经 ContentProvider
                        // findDuplicateNotes(mid, key) -> AnkiNote.getId()，不依赖 bool-only
                        // 的 checkForDuplicates。
                        if (models == null || key == null) {
                            result.error("MISSING_ARG",
                                "models and key are required", null);
                        } else if (requirePermission(result)) {
                            try {
                                result.success(findNotesByContent(
                                    models, key, reading, readingFieldIndices));
                            } catch (Exception e) {
                                result.error(providerErrorCode(e),
                                    e.getMessage(), null);
                            }
                        }
                        break;
                    case "listFirstFields":
                        // 反馈 JAEwvc6Lmr：离线已制卡缓存整份刷新——该笔记类型下全部笔记的
                        // 第一字段原文。
                        if (model == null) {
                            result.error("MISSING_ARG", "model is required", null);
                        } else if (requirePermission(result)) {
                            try {
                                result.success(listFirstFields(model));
                            } catch (Exception e) {
                                result.error(providerErrorCode(e), e.getMessage(), null);
                            }
                        }
                        break;
                    case "openNote":
                        // BUG-891：用 anki://x-callback-url/browser 深链在 AnkiDroid 中打开该 note。
                        if (noteIdArg == null) {
                            result.error("MISSING_ARG", "noteId is required", null);
                        } else {
                            handleOpenNote(noteIdArg.longValue(), result);
                        }
                        break;
                    case "checkForDuplicates":
                        if (models == null || key == null) {
                            result.error("MISSING_ARG",
                                "models and key are required", null);
                        } else {
                            // HBK-AUDIT-020 + 单次解析锁定目标：避免权限检查与后续查重
                            // 各自独立解析目标造成跨库窗口或重复 IPC。
                            try {
                                final AnkiDroidTarget dupeTarget =
                                    AnkiTargetAccess.resolve(context);
                                final String dupePerm = dupeTarget == null
                                    ? READ_WRITE_PERMISSION
                                    : dupeTarget.permission;
                                if (ankiDroid.shouldRequestPermission(dupePerm)) {
                                    // 反馈 JAEwvc6Lmr：没授权 = 没问到，不能回 false 冒充「查过了、
                                    // 没有」——Dart 侧离线已制卡缓存靠这个区别决定是否退回本地词表。
                                    // 这里只报错、不弹授权框（查重在渲染路径上逐词条发起）。
                                    result.error("PERMISSION_DENIED",
                                        "AnkiDroid permission not granted.", null);
                                } else {
                                    activeCallTarget.set(new TargetSlot(dupeTarget));
                                    result.success(checkForDuplicates(
                                        models, key, reading, readingFieldIndices));
                                }
                            } catch (Exception e) {
                                result.error("DUPE_CHECK_FAILED",
                                    e.getMessage(), null);
                            }
                        }
                        break;
                    case "getDecks":
                        if (requirePermission(result)) {
                            try {
                                result.success(requireProvider().getDeckList());
                            } catch (Exception e) {
                                result.error(providerErrorCode(e),
                                    e.getMessage(), null);
                            }
                        }
                        break;
                    case "getModelList":
                        if (requirePermission(result)) {
                            try {
                                result.success(requireProvider().getModelList(0));
                            } catch (Exception e) {
                                result.error(providerErrorCode(e),
                                    e.getMessage(), null);
                            }
                        }
                        break;
                    case "getFieldList":
                        if (model == null) {
                            result.error("MISSING_ARG",
                                "model is required", null);
                        } else if (requirePermission(result)) {
                            try {
                                final AnkiProvider api = requireProvider();
                                Long mid = ankiDroid.findModelIdByName(api, model, 1);
                                if (mid == null) {
                                    result.error("MODEL_NOT_FOUND",
                                        "Note type not found: " + model, null);
                                } else {
                                    String[] fieldList = api.getFieldList(mid);
                                    if (fieldList == null) {
                                        result.error("MODEL_NOT_FOUND",
                                            "Field list unavailable for note type: " + model,
                                            null);
                                    } else {
                                        result.success(Arrays.asList(fieldList));
                                    }
                                }
                            } catch (Exception e) {
                                result.error(providerErrorCode(e),
                                    e.getMessage(), null);
                            }
                        }
                        break;
                    case "createNoteType":
                        if (noteTypeName == null || noteTypeFields == null
                                || noteTypeFields.isEmpty()) {
                            result.error("MISSING_ARG",
                                "noteTypeName and noteTypeFields are required", null);
                        } else if (requirePermission(result)) {
                            try {
                                // BUG-2380: true = created now, false = already
                                // there. Dart needs the difference for its
                                // "created" vs "already existed" message and no
                                // longer runs a second, disagreeing existence
                                // check of its own.
                                result.success(createNoteType(noteTypeName,
                                    noteTypeFields, cardName, front, back, css));
                            } catch (Exception e) {
                                result.error("CREATE_MODEL_FAILED",
                                    e.getMessage(), null);
                            }
                        }
                        break;
                    // ── 已存在 note type 的读/改（Lapis 样式客制化）──────────
                    // 早期版本据「AnkiDroid 改不了已存在 note type」隐藏整个
                    // Lapis 样式区，那个前提是错的：CardContentProvider.update()
                    // 的 models/<mid> 分支支持写 Model.CSS，models/<mid>/
                    // templates/<ord> 分支支持写 QUESTION_FORMAT/ANSWER_FORMAT。
                    // 真正被 provider 拒绝的只有改字段名（"Field names cannot be
                    // changed via provider"），而样式客制化一个字段名都不改。
                    case "readNoteType":
                        if (noteTypeName == null) {
                            result.error("MISSING_ARG",
                                "noteTypeName is required", null);
                        } else if (requirePermission(result)) {
                            try {
                                result.success(readNoteType(noteTypeName));
                            } catch (Exception e) {
                                result.error(providerErrorCode(e),
                                    e.getMessage(), null);
                            }
                        }
                        break;
                    case "updateNoteTypeStyling":
                        if (noteTypeName == null || css == null) {
                            result.error("MISSING_ARG",
                                "noteTypeName and css are required", null);
                        } else if (requirePermission(result)) {
                            try {
                                result.success(
                                    updateNoteTypeStyling(noteTypeName, css));
                            } catch (Exception e) {
                                result.error(providerErrorCode(e),
                                    e.getMessage(), null);
                            }
                        }
                        break;
                    case "updateNoteTypeTemplates":
                        if (noteTypeName == null || noteTypeTemplates == null) {
                            result.error("MISSING_ARG",
                                "noteTypeName and templates are required", null);
                        } else if (requirePermission(result)) {
                            try {
                                result.success(updateNoteTypeTemplates(
                                    noteTypeName, noteTypeTemplates));
                            } catch (Exception e) {
                                result.error(providerErrorCode(e),
                                    e.getMessage(), null);
                            }
                        }
                        break;
                    case "createDeck":
                        if (deckName == null) {
                            result.error("MISSING_ARG",
                                "deckName is required", null);
                        } else if (requirePermission(result)) {
                            try {
                                // BUG-2380: addNewDeck's return value is the
                                // *only* success signal the provider gives us
                                // (null = the insert failed, see
                                // AnkiProvider#addNewDeck). It used to be
                                // dropped on the floor followed by an
                                // unconditional success(null), so a failed
                                // creation reached Dart as a success and
                                // "create and use Lapis" ended up selecting the
                                // user's own first deck instead. addNote and
                                // addFileToMedia in this same file have always
                                // null-checked; only the two create-structure
                                // paths were missing it.
                                //
                                // The name lookup here is also the single
                                // idempotency check now (Dart's own one is
                                // gone): this one is case-insensitive, Dart's
                                // was exact, and when they disagreed Dart asked
                                // for a creation that this branch silently
                                // skipped while still reporting success.
                                final AnkiProvider api = requireProvider();
                                if (ankiDroid.findDeckIdByName(api, deckName) != null) {
                                    result.success(false);
                                } else if (api.addNewDeck(deckName) == null) {
                                    result.error("CREATE_DECK_FAILED",
                                        "AnkiDroid refused to create the deck: "
                                            + deckName, null);
                                } else {
                                    result.success(true);
                                }
                            } catch (Exception e) {
                                result.error("CREATE_DECK_FAILED",
                                    e.getMessage(), null);
                            }
                        }
                        break;
                    case "requestAnkidroidPermissions":
                        requestAnkidroidPermissions(result);
                        break;
                    case "hasAnkidroidPermission":
                        // 只查不弹框：制卡前的模板探测不能替后面的加卡再弹一次授权框
                        // （BUG-2869）。辅助进程把跨进程目标解析放到后台执行器，避免阻塞 UI。
                        handleHasAnkidroidPermission(result);
                        break;
                    case "openAnkiPermissionSettings":
                        // BUG-2098：永久拒绝后系统不再弹框，唯一出路是应用详情页里的
                        // 权限项；把跳转做成显式能力，Dart 侧才能给「去设置」按钮。
                        result.success(openAppPermissionSettings());
                        break;
                    case "listAnkiApps":
                        // 「Anki 应用」设置行：装着的候选、各自授权状态、用户指定的、
                        // 此刻实际会用的（指定的那份不在时两者不同，设置页据此提示）。
                        result.success(ankiAppsSnapshot());
                        break;
                    case "activeAnkiApp": {
                        // 离线已制卡缓存的作用域要分清是哪一份的收藏：只回包名，不查
                        // 应用名 / 授权（每次查词判重都会问）。
                        final AnkiDroidTarget activeTarget = AnkiTargetAccess.resolve(context);
                        result.success(activeTarget == null ? null : activeTarget.packageName);
                        break;
                    }
                    case "setAnkiApp": {
                        // null = 自动。不在候选表里的包名拒收（manifest 没声明它）。
                        final String chosen = call.argument("package");
                        if (!AnkiTargetAccess.setPreferredPackage(context, chosen)) {
                            result.error("ANKI_APP_UNSUPPORTED",
                                "Not an AnkiDroid-API app Fushi can reach: " + chosen, null);
                            break;
                        }
                        result.success(ankiAppsSnapshot());
                        break;
                    }
                    case "addFileToMedia":
                        if (filename == null || preferredName == null) {
                            result.error("MISSING_ARG",
                                "filename and preferredName are required", null);
                            break;
                        }
                        // BUG-824: inserting into AnkiDroid's media provider also
                        // needs READ_WRITE_DATABASE. Guard it like addNote so an
                        // ungranted permission returns PERMISSION_DENIED (+ pops the
                        // system dialog) instead of throwing a raw SecurityException.
                        if (!requirePermission(result)) {
                            break;
                        }
                        File file = new File(filename);
                        // TODO-1012 / BUG-474: filename 多来自 Dart 的
                        // Directory.systemTemp/anki-media（Android = code_cache）。FileProvider
                        // 的 provider_paths.xml 必须声明覆盖 code_cache 的根（<files-path
                        // path="../code_cache">），否则 getUriForFile 抛
                        // IllegalArgumentException「Failed to find configured root」，SVG 外字
                        // 制卡断裂。
                        Uri fileUri = FileProvider.getUriForFile(
                            context, BuildConfig.APPLICATION_ID + ".provider", file);
                        // BUG-2195：授给实际安装的那个包。写死主包时，并行版拿不到
                        // 这个 URI 的读权限，媒体插入必失败。复用 requirePermission 已锁定的目标。
                        final AnkiDroidTarget mediaTarget = requireTarget();
                        context.grantUriPermission(mediaTarget.packageName, fileUri,
                            Intent.FLAG_GRANT_READ_URI_PERMISSION);
                        ContentValues contentValues = new ContentValues();
                        contentValues.put(FlashCardsContract.AnkiMedia.FILE_URI,
                            fileUri.toString());
                        contentValues.put(FlashCardsContract.AnkiMedia.PREFERRED_NAME,
                            preferredName);
                        ContentResolver contentResolver = context.getContentResolver();
                        Uri returnUri = contentResolver.insert(
                            AnkiUris.media(mediaTarget),
                            contentValues);
                        if (returnUri == null || returnUri.getPath() == null) {
                            result.error("MEDIA_INSERT_FAILED",
                                "AnkiDroid media insert returned null", null);
                        } else {
                            result.success(
                                new File(returnUri.getPath()).toString().substring(1));
                        }
                        break;
                    default:
                        result.notImplemented();
                }
            });
    }

    /**
     * 「空闲一阵后第一次查词要等很久」（shishamo 2026-10-05）：查词弹窗渲染后会逐条
     * 探测「这个词是否已制卡」（{@code checkForDuplicates} / {@code findNotesByContent}），
     * 每一次都是一趟跨进程 ContentProvider 查询。AnkiDroid 后台进程被系统回收后，
     * 这趟查询要先把 AnkiDroid **整个冷启动**（HiBreak 实测：主线程被占 210–250 ms、
     * 丢 37 帧，弹窗渲染信号从 ~50 ms 推迟到 ~490 ms；牌组大、机器慢时更久），而这里
     * 原先**全部在主线程**上执行——Hybrid Composition 下 Flutter 的
     * raster 与 WebView 都绑在主线程，于是整个界面（含刚翻出的弹窗）冻住，直到 AnkiDroid
     * 起来。一直查词时 AnkiDroid 进程是热的，所以只有「空闲后第一次」慢。
     *
     * <p>根因修复：所有碰 AnkiDroid ContentProvider 的方法一律在单线程后台执行器上跑
     * （保持调用间 FIFO 顺序，addNote → updateNoteFields 不会乱序），结果经
     * {@link MainThreadResult} 回投主线程（MethodChannel.Result 只能在主线程回复）。
     * 只有需要 Activity / 不做 IPC 的几个方法留在主线程（见 {@link #runsOnMainThread}）。
     */
    private void dispatch(@NonNull MethodCall call, @NonNull MethodChannel.Result result,
            @NonNull Consumer<MethodChannel.Result> handleCall) {
        if (runsOnMainThread(call.method)) {
            try {
                handleCall.accept(result);
            } finally {
                activeCallTarget.remove();
            }
            return;
        }
        final MethodChannel.Result reply = new MainThreadResult(result);
        PROVIDER_IO.execute(() -> {
            try {
                handleCall.accept(reply);
            } catch (Throwable t) {
                // 后台线程上未捕获的异常会直接杀进程；且 Dart 侧 Future 必须完成。
                // 分类与各分支自己的 catch 同一个函数：addNote 只接 IllegalStateException，
                // 「collection is not available」落到这里时也得是可本地化的那个码。
                reply.error(providerErrorCode(t), String.valueOf(t.getMessage()), null);
            } finally {
                activeCallTarget.remove();
            }
        });
    }

    /**
     * {@code listAnkiApps} / {@code setAnkiApp} 的回包：{@code apps} 按候选顺序列出装着且
     * provider 开着的每一份（{@code package} / {@code label} 取系统里的应用名 /
     * {@code granted} 是否已授予它自己那个读写权限），{@code preferred} 是用户指定的包名
     * （自动时为 null），{@code active} 是 {@link AnkiDroidTarget#resolve} 此刻的结果。
     */
    private Map<String, Object> ankiAppsSnapshot() {
        final PackageManager pm = context.getPackageManager();
        final List<Map<String, Object>> apps = new ArrayList<>();
        for (final AnkiDroidTarget target : AnkiTargetAccess.installed(context)) {
            final Map<String, Object> app = new LinkedHashMap<>();
            app.put("package", target.packageName);
            app.put("label", appLabel(pm, target.packageName));
            app.put("granted", Build.VERSION.SDK_INT < Build.VERSION_CODES.M
                || ContextCompat.checkSelfPermission(context, target.permission)
                    == PackageManager.PERMISSION_GRANTED);
            apps.add(app);
        }
        final AnkiDroidTarget active = AnkiTargetAccess.resolve(context);
        final Map<String, Object> snapshot = new LinkedHashMap<>();
        snapshot.put("apps", apps);
        snapshot.put("preferred", AnkiTargetAccess.preferredPackage(context));
        snapshot.put("active", active == null ? null : active.packageName);
        return snapshot;
    }

    /** 系统里显示的应用名（并行版是 {@code AnkiDroid.E} 这类）；查不到退回包名。 */
    private static String appLabel(PackageManager pm, String packageName) {
        try {
            return pm.getApplicationLabel(pm.getApplicationInfo(packageName, 0)).toString();
        } catch (PackageManager.NameNotFoundException e) {
            return packageName;
        }
    }

    /**
     * 留在主线程的方法：要 Activity 弹权限框 / 跳设置页 / 起 Activity，或只是本进程
     * 内的权限判断（不跨进程）。其余方法都会查询 AnkiDroid ContentProvider。
     */
    static boolean runsOnMainThread(@NonNull String method) {
        switch (method) {
            case "requestAnkidroidPermissions":
            case "hasAnkidroidPermission":
            case "openAnkiPermissionSettings":
            case "openNote":
                return true;
            default:
                return false;
        }
    }

    /**
     * TODO-292: classify an exception thrown by AnkiDroid's {@link AnkiProvider}
     * ContentProvider client. When the collection database cannot be opened
     * (collection in use / mid-sync / corrupt, AnkiDroid never opened once, API
     * disabled, background process killed) AnkiDroid throws with the literal
     * message {@code "collection is not available"}. Surface that as a dedicated
     * {@code ANKI_COLLECTION_UNAVAILABLE} code so the Dart layer can show a
     * localized, actionable hint instead of the raw English text. All other
     * failures keep the generic {@code ANKI_PROVIDER_ERROR} code.
     */
    static String providerErrorCode(Throwable e) {
        final String message = e.getMessage();
        if (message != null) {
            final String lower = message.toLowerCase();
            if (lower.contains("collection is not available")
                    || lower.contains("storage is not configured")) {
                return "ANKI_COLLECTION_UNAVAILABLE";
            }
        }
        return "ANKI_PROVIDER_ERROR";
    }

    /**
     * 取本次调用已锁定的有效目标（无槽时解析一次）；目标不在时显式报错，绝不返回 null。
     */
    @NonNull
    private AnkiDroidTarget requireTarget() {
        final TargetSlot slot = activeCallTarget.get();
        final AnkiDroidTarget target = slot != null
            ? slot.target
            : AnkiTargetAccess.resolve(context);
        if (target == null) {
            throw new IllegalStateException("AnkiDroid is unavailable");
        }
        if (slot == null) {
            activeCallTarget.set(new TargetSlot(target));
        }
        return target;
    }

    /** 按需取本次调用锁定目标的 provider；目标不在时显式报错，绝不返回 null 给调用方解引用。 */
    @NonNull
    private AnkiProvider requireProvider() {
        return AnkiProviders.forTarget(context, requireTarget());
    }

    private void recordNoteOwner(long noteId, @NonNull AnkiDroidTarget target) {
        if (noteId > 0) {
            sessionNoteOwners.put(noteId, target.packageName);
        }
    }

    @Nullable
    private String foreignNoteOwner(long noteId, @NonNull AnkiDroidTarget target) {
        final String owner = sessionNoteOwners.get(noteId);
        return (owner != null && !owner.equals(target.packageName)) ? owner : null;
    }

    private static String incompleteModelKey(@NonNull AnkiDroidTarget target, long modelId) {
        return target.packageName + ":" + modelId;
    }

    private void handleHasAnkidroidPermission(MethodChannel.Result result) {
        if (AnkiTargetAccess.isMainProcess(context)) {
            result.success(!ankiDroid.shouldRequestPermission());
            return;
        }
        final MethodChannel.Result reply = new MainThreadResult(result);
        PROVIDER_IO.execute(() -> {
            try {
                final AnkiDroidTarget target = AnkiTargetAccess.resolve(context);
                final String perm = target == null ? READ_WRITE_PERMISSION : target.permission;
                reply.success(!ankiDroid.shouldRequestPermission(perm));
            } catch (Throwable t) {
                reply.error(providerErrorCode(t), String.valueOf(t.getMessage()), null);
            }
        });
    }

    private void handleOpenNote(long noteId, MethodChannel.Result result) {
        if (AnkiTargetAccess.isMainProcess(context)) {
            try {
                result.success(openNote(noteId));
            } catch (Exception e) {
                result.error("OPEN_NOTE_FAILED", e.getMessage(), null);
            }
            return;
        }
        final MethodChannel.Result reply = new MainThreadResult(result);
        PROVIDER_IO.execute(() -> {
            final AnkiDroidTarget target;
            try {
                target = AnkiTargetAccess.resolve(context);
            } catch (Throwable t) {
                reply.error("OPEN_NOTE_FAILED", String.valueOf(t.getMessage()), null);
                return;
            }
            MainThreadResult.onMain(() -> {
                activeCallTarget.set(new TargetSlot(target));
                try {
                    reply.success(openNote(noteId));
                } catch (Throwable t) {
                    reply.error("OPEN_NOTE_FAILED", String.valueOf(t.getMessage()), null);
                } finally {
                    activeCallTarget.remove();
                }
            });
        });
    }

    /**
     * BUG-2098：发起 AnkiDroid 运行时权限请求，并**等到用户答复**再 resolve。
     *
     * <p>单次请求固定同一个解析出的 {@link AnkiDroidTarget}（锁定包名与权限名），并在
     * 弹窗前核验 provider 归属、系统权限定义及本包声明：缺任何一项都回 {@code unavailable}，
     * 绝不交由系统静默判拒后误报成「用户永久拒绝」。辅助进程将跨进程目标解析放到后台执行器，
     * 避免阻塞 UI 主线程。
     *
     * <p>五种终态见 {@code PERM_*} 常量。注意先判「是否已授权」再判 activity：副
     * engine 无 Activity 但权限早在主 app 授予过时，仍须回 {@code granted}（BUG-865）。
     */
    private void requestAnkidroidPermissions(MethodChannel.Result result) {
        if (!AnkiTargetAccess.isMainProcess(context)) {
            final MethodChannel.Result reply = new MainThreadResult(result);
            PROVIDER_IO.execute(() -> {
                final AnkiDroidTarget target;
                try {
                    target = AnkiTargetAccess.resolve(context);
                } catch (Throwable t) {
                    reply.error(providerErrorCode(t), String.valueOf(t.getMessage()), null);
                    return;
                }
                final boolean requestable = target != null
                    && ankiDroid.shouldRequestPermission(target.permission)
                    && ankiDroid.isPermissionRequestable(target);
                MainThreadResult.onMain(() ->
                    finishRequestAnkidroidPermissions(target, requestable, reply));
            });
            return;
        }
        final AnkiDroidTarget target;
        try {
            target = AnkiTargetAccess.resolve(context);
        } catch (RuntimeException e) {
            result.error(providerErrorCode(e), e.getMessage(), null);
            return;
        }
        final boolean requestable = target != null
            && ankiDroid.shouldRequestPermission(target.permission)
            && ankiDroid.isPermissionRequestable(target);
        finishRequestAnkidroidPermissions(target, requestable, result);
    }

    private void finishRequestAnkidroidPermissions(
            @Nullable AnkiDroidTarget target,
            boolean requestable,
            MethodChannel.Result result) {
        if (target == null) {
            // AnkiDroid 没装/API 被禁：READ_WRITE_DATABASE 由目标包定义，没有任
            // 何包定义它时 requestPermissions 会立即静默判拒且不弹框——报「去设置授权」
            // 是误导，那个权限项在设置里根本不存在。
            result.success(PERM_UNAVAILABLE);
            return;
        }
        if (!ankiDroid.shouldRequestPermission(target.permission)) {
            result.success(PERM_GRANTED);
            return;
        }
        if (!requestable) {
            result.success(PERM_UNAVAILABLE);
            return;
        }
        if (activity == null) {
            result.success(PERM_NO_ACTIVITY);
            return;
        }
        if (pendingPermissionResult != null) {
            // 已有一次请求在途（系统对话框正开着）。不排队、不覆盖：覆盖会让前一个
            // Dart Future 永远挂着。当作本次被拒，调用方重试即可。
            result.success(PERM_DENIED);
            return;
        }
        pendingPermissionResult = result;
        pendingPermissionName = target.permission;
        pendingPackageName = target.packageName;
        try {
            ankiDroid.requestPermission(activity, target.permission, AD_PERM_REQUEST);
        } catch (RuntimeException e) {
            clearPendingPermission();
            result.error("PERMISSION_REQUEST_FAILED", e.getMessage(), null);
        }
    }

    private void clearPendingPermission() {
        pendingPermissionResult = null;
        pendingPermissionName = null;
        pendingPackageName = null;
    }

    /**
     * BUG-2098：系统权限回调入口，由 {@code MainActivity.onRequestPermissionsResult}
     * 转发。返回 {@code true} 表示本次回调属于当前挂起的 AnkiDroid 权限请求。
     *
     * <p>严格按顺序处理：先核对请求码与是否有挂起请求 → 先判取消（Android 规定
     * 空 {@code permissions}/{@code grantResults} 表示请求被中断取消，绝不可误判为
     * 永久拒绝）→ 核对返回的权限名与本次锁定的目标权限一致 → 以回调与实时权限检查
     * 共同确认已授权 → 拒绝时再按同一权限名的 rationale 区分普通拒绝与永久拒绝。
     */
    public boolean onRequestPermissionsResult(
            int requestCode, @NonNull String[] permissions, @NonNull int[] grantResults) {
        if (requestCode != AD_PERM_REQUEST) {
            return false;
        }
        final MethodChannel.Result pending = pendingPermissionResult;
        final String expectedPermission = pendingPermissionName;
        if (pending == null || expectedPermission == null) {
            return false;
        }
        clearPendingPermission();
        // Android Activity.onRequestPermissionsResult 契约：空数组或长度不一致表示请求被
        // 中断/取消（例如另一处权限请求正在占用系统权限窗口），必须归为普通拒绝以便重试。
        if (permissions.length == 0
                || grantResults.length == 0
                || permissions.length != grantResults.length) {
            pending.success(PERM_DENIED);
            return true;
        }
        int matchedIndex = -1;
        for (int i = 0; i < permissions.length; i++) {
            if (expectedPermission.equals(permissions[i])) {
                matchedIndex = i;
                break;
            }
        }
        if (matchedIndex < 0) {
            pending.success(PERM_DENIED);
            return true;
        }
        final boolean granted = grantResults[matchedIndex] == PackageManager.PERMISSION_GRANTED
            && !ankiDroid.shouldRequestPermission(expectedPermission);
        if (granted) {
            pending.success(PERM_GRANTED);
        } else if (activity != null && ankiDroid.canAskPermissionAgain(activity, expectedPermission)) {
            pending.success(PERM_DENIED);
        } else {
            pending.success(PERM_PERMANENTLY_DENIED);
        }
        return true;
    }

    /** BUG-2098：打开本应用的系统详情页（权限项所在处）。成功返回 true。 */
    private boolean openAppPermissionSettings() {
        try {
            final Intent intent = new Intent(
                Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                Uri.fromParts("package", context.getPackageName(), null));
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
            context.startActivity(intent);
            return true;
        } catch (Exception e) {
            android.util.Log.w("fushi-anki", "cannot open app settings", e);
            return false;
        }
    }

    /**
     * provider 访问前的权限守卫。BUG-824 起每个碰 provider 的分支都过它。
     *
     * <p>BUG-2098：这里不再自己发起权限请求——发起与等待是
     * {@link #requestAnkidroidPermissions} 的单一职责（本方法发起的那次请求无人
     * 等待，会被静默丢弃）。此处只做「没权限就干净失败」的兜底。
     *
     * <p>因此 Dart 侧**每个碰 provider 的用户主动入口**都必须先走
     * {@code _ensurePermission()}（AnkiRepository 里那条），否则该入口再也弹
     * 不出权限框，只剩 PERMISSION_DENIED。守卫见
     * {@code packages/fushi_anki/test/ankidroid_permission_flow_test.dart}。
     */
    private boolean requirePermission(MethodChannel.Result result) {
        // 单次解析并锁定目标到本调用周期，避免权限检查与随后的牌组/笔记类型查找、
        // 读写 URI 之间发生跨进程目标切换或重复 Binder IPC。
        final AnkiDroidTarget target = AnkiTargetAccess.resolve(context);
        if (target == null) {
            if (ankiDroid.shouldRequestPermission(READ_WRITE_PERMISSION)) {
                result.error("PERMISSION_DENIED",
                    "AnkiDroid permission not granted. Please grant and retry.",
                    null);
            } else {
                // BUG-2278: 权限已授 != provider 现在还在（例如用户在 AnkiDroid 里关掉了 API）。
                result.error("ANKI_NOT_INSTALLED",
                    "AnkiDroid's API provider is unavailable "
                        + "(not installed, or the API is disabled in AnkiDroid).",
                    null);
            }
            return false;
        }
        if (ankiDroid.shouldRequestPermission(target.permission)) {
            result.error("PERMISSION_DENIED",
                "AnkiDroid permission not granted. Please grant and retry.",
                null);
            return false;
        }
        activeCallTarget.set(new TargetSlot(target));
        return true;
    }

    /**
     * Adds a note via {@link AnkiProvider#addNote} and returns the new note id.
     *
     * <p>TODO-270 B: AnkiDroid addNote returns the {@code Long} id of the newly
     * created note (or {@code null} if it refused to create one - e.g. a
     * duplicate the collection rejected). We surface that id all the way back to
     * {@code MineOutcome.noteId} so the popup can later overwrite this exact note
     * by id (symmetric with the AnkiConnect backend).
     *
     * @throws IllegalStateException if the note type cannot be found.
     */
    private Long addNote(String model, String deck,
                         ArrayList<String> fields, ArrayList<String> tags) {
        final AnkiDroidTarget target = requireTarget();
        final AnkiProvider api = AnkiProviders.forTarget(context, target);

        long deckId;
        Long existingDeck = ankiDroid.findDeckIdByName(api, deck);
        if (existingDeck != null) {
            deckId = existingDeck;
        } else {
            Long createdDeck = api.addNewDeck(deck);
            if (createdDeck == null) {
                throw new IllegalStateException("AnkiDroid refused to create the deck: " + deck);
            }
            deckId = createdDeck;
        }

        Long modelIdObj = ankiDroid.findModelIdByName(api, model, fields.size());
        if (modelIdObj == null) {
            throw new IllegalStateException("Note type not found: " + model);
        }
        long modelId = modelIdObj;

        // TODO-115: 旧 Yuuna fork 在此硬编码追加一个名为 Yuuna 的默认 tag（无特殊
        // 含义，仅旧应用名残留）。已移除——制卡的 `hibiki` 固定标签与 book/anime 分类标签
        // 现统一由 Dart 端 BaseAnkiRepository.buildNoteTags 计算后经 `tags` 传入，
        // 与 AnkiConnect 后端对称；这里只透传，不再注入任何后端专属默认 tag。
        Set<String> allTags = new HashSet<>();
        if (tags != null) {
            allTags.addAll(tags);
        }

        final Long noteId = api.addNote(modelId, deckId, fields.toArray(new String[0]), allTags);
        if (noteId != null) {
            recordNoteOwner(noteId, target);
        }
        return noteId;
    }

    private boolean deleteNote(long noteId) {
        final AnkiDroidTarget target = requireTarget();
        final String foreignOwner = foreignNoteOwner(noteId, target);
        if (foreignOwner != null) {
            throw new IllegalStateException(
                "Refusing to delete note " + noteId + " owned by " + foreignOwner
                    + " while active Anki app is " + target.packageName);
        }
        final boolean deleted = AnkiProviders.forTarget(context, target).deleteNote(noteId);
        if (deleted) {
            sessionNoteOwners.remove(noteId);
        }
        return deleted;
    }

    /**
     * TODO-270 C2: reads an existing note's fields as a {@code name -> value}
     * map (symmetric with the AnkiConnect notesInfo contract).
     *
     * <p>AnkiDroid is positional: {@link AnkiNote#getFields()} is an array in the
     * note's model field order, with no field names attached. We resolve the
     * note's model id (via the {@code Note.MID} column) and zip its field-name
     * list ({@link AnkiProvider#getFieldList}) with the positional values.
     *
     * @return {@code name -> value} (insertion-ordered by field order), or
     *         {@code null} if the note no longer exists / its model is gone.
     */
    private Map<String, String> notesInfo(long noteId) {
        final AnkiDroidTarget target = requireTarget();
        if (foreignNoteOwner(noteId, target) != null) {
            return null;
        }
        final AnkiProvider api = AnkiProviders.forTarget(context, target);
        AnkiNote note = api.getNote(noteId);
        if (note == null) {
            return null;
        }
        String[] fieldNames = fieldNamesForNote(api, target, noteId);
        if (fieldNames == null) {
            return null;
        }
        String[] values = note.getFields();
        Map<String, String> result = new LinkedHashMap<>();
        for (int i = 0; i < fieldNames.length && i < values.length; i++) {
            result.put(fieldNames[i], values[i] == null ? "" : values[i]);
        }
        return result;
    }

    /**
     * TODO-270 C2: overwrites the given fields of an existing note (symmetric
     * with the AnkiConnect updateNoteFields contract).
     *
     * <p>{@link AnkiProvider#updateNoteFields} takes a positional
     * {@code String[]} keyed by the model's field order. We start from the note's
     * current values and overwrite the named ones; with {@code clearUnspecified}
     * false, unspecified fields are preserved.
     *
     * <p>BUG-2606: {@code clearUnspecified} true makes this a whole-card replace
     * (the card becomes what a freshly mined one would be): every field the
     * caller did not name is written empty, so a stale value left in an unmapped
     * field (Lapis {@code SentenceFurigana}, filled by another tool and preferred
     * by the template) can no longer keep showing the old sentence. {@code tags}
     * (the set a fresh mine would carry) is unioned into the note's existing
     * tags — the user's other tags are kept.
     *
     * @return {@code null} on success, or a human-readable error string when the
     *         note / its model cannot be found or AnkiDroid refused the update.
     */
    private String updateNoteFields(long noteId, Map<String, String> fieldValues,
                                    boolean clearUnspecified, List<String> tags) {
        final AnkiDroidTarget target = requireTarget();
        final String foreignOwner = foreignNoteOwner(noteId, target);
        if (foreignOwner != null) {
            return "Note " + noteId + " belongs to " + foreignOwner
                + ", not active " + target.packageName;
        }
        final AnkiProvider api = AnkiProviders.forTarget(context, target);
        AnkiNote note = api.getNote(noteId);
        if (note == null) {
            return "Note not found: " + noteId;
        }
        String[] fieldNames = fieldNamesForNote(api, target, noteId);
        if (fieldNames == null) {
            return "Note type not found for note: " + noteId;
        }
        String[] existing = note.getFields();
        String[] merged = new String[fieldNames.length];
        for (int i = 0; i < fieldNames.length; i++) {
            String value = fieldValues.get(fieldNames[i]);
            if (value != null) {
                merged[i] = value;
            } else if (!clearUnspecified && i < existing.length && existing[i] != null) {
                merged[i] = existing[i];
            } else {
                merged[i] = "";
            }
        }
        boolean ok = api.updateNoteFields(noteId, merged);
        if (!ok) {
            return "AnkiDroid rejected the field update for note " + noteId;
        }
        if (tags != null && !tags.isEmpty()) {
            Set<String> mergedTags = new HashSet<>(note.getTags());
            if (mergedTags.addAll(tags)) {
                if (!api.updateNoteTags(noteId, mergedTags)) {
                    return "AnkiDroid rejected the tag update for note " + noteId;
                }
            }
        }
        return null;
    }

    /**
     * Resolves the field-name list (in field order) for the model that owns
     * noteId. {@link AnkiNote} carries no model id, so we read the note's
     * {@code Note.MID} column from the ContentProvider, then ask
     * {@link AnkiProvider#getFieldList} for that model's field names.
     *
     * @return the field names in order, or {@code null} if the note / model is
     *         not resolvable.
     */
    private String[] fieldNamesForNote(AnkiProvider api, AnkiDroidTarget target, long noteId) {
        Long modelId = modelIdForNote(target, noteId);
        if (modelId == null) {
            return null;
        }
        return api.getFieldList(modelId);
    }

    /**
     * Reads the {@code mid} (model id) column of a note from the active
     * AnkiDroid / parallel / kuma3 {@link FlashCardsContract.Note}
     * ContentProvider. Returns {@code null} if the note does not exist or the
     * provider yields no row.
     */
    private Long modelIdForNote(AnkiDroidTarget target, long noteId) {
        ContentResolver resolver = context.getContentResolver();
        Uri noteUri = AnkiUris.note(target, noteId);
        try (Cursor cursor = resolver.query(
                noteUri,
                new String[]{FlashCardsContract.Note.MID},
                null, null, null)) {
            if (cursor == null || !cursor.moveToFirst()) {
                return null;
            }
            int midIndex = cursor.getColumnIndex(FlashCardsContract.Note.MID);
            if (midIndex < 0 || cursor.isNull(midIndex)) {
                return null;
            }
            return cursor.getLong(midIndex);
        }
    }

    private boolean checkForDuplicates(ArrayList<String> models, String key,
                                       String reading,
                                       ArrayList<Integer> readingFieldIndices) {
        final AnkiDroidTarget target = requireTarget();
        final AnkiProvider api = AnkiProviders.forTarget(context, target);
        final String normalizedReading = (reading == null || reading.isEmpty())
            ? null
            : DirectAnkiProvider.normalizeNfc(reading);
        for (int i = 0; i < models.size(); i++) {
            String model = models.get(i);
            Long mid = ankiDroid.findModelIdByName(api, model, 1);
            if (mid == null) continue;
            List<AnkiNote> notes = api.findDuplicateNotes(mid, key);
            if (notes == null) {
                throw new IllegalStateException(
                    "AnkiDroid duplicate query failed for note type: " + model);
            }
            if (notes.isEmpty()) continue;
            if (normalizedReading == null) return true;
            int readingIdx = (readingFieldIndices != null && i < readingFieldIndices.size())
                    ? readingFieldIndices.get(i) : -1;
            if (readingIdx < 0) return true;
            for (AnkiNote note : notes) {
                String[] noteFields = note.getFields();
                if (readingIdx < noteFields.length
                        && normalizedReading.equals(
                            DirectAnkiProvider.normalizeNfc(noteFields[readingIdx]))) {
                    return true;
                }
            }
        }
        return false;
    }

    /**
     * TODO-1007/1008: find every note whose first field equals {@code key}
     * (optionally also matching {@code reading} at the given field index) and
     * return a list of {@code {noteId, preview}} maps, ordered newest-first
     * (AnkiDroid note ids are creation-epoch longs, larger = newer).
     *
     * <p>This is the AnkiDroid analogue of the AnkiConnect findNotes + notesInfo
     * path: it discovers cards created anywhere (other apps, previous sessions),
     * not just the current popup session. {@link AnkiProvider#findDuplicateNotes}
     * gives the matching {@link AnkiNote}s; {@link AnkiNote#getId()} is the note
     * id and {@link AnkiNote#getFields()}[0] (HTML-stripped on the Dart side) is
     * the preview.
     *
     * @return a list of {@code LinkedHashMap{noteId:Long, preview:String}},
     *         newest-first; empty when nothing matches.
     */
    private List<Map<String, Object>> findNotesByContent(
            ArrayList<String> models, String key, String reading,
            ArrayList<Integer> readingFieldIndices) {
        final AnkiDroidTarget target = requireTarget();
        final AnkiProvider api = AnkiProviders.forTarget(context, target);
        final String normalizedReading = (reading == null || reading.isEmpty())
            ? null
            : DirectAnkiProvider.normalizeNfc(reading);
        // De-dup by note id across models (a card matches at most one model, but
        // guard anyway), then sort newest-first.
        final LinkedHashMap<Long, String> byId = new LinkedHashMap<>();
        for (int i = 0; i < models.size(); i++) {
            String model = models.get(i);
            Long mid = ankiDroid.findModelIdByName(api, model, 1);
            if (mid == null) continue;
            List<AnkiNote> notes = api.findDuplicateNotes(mid, key);
            if (notes == null || notes.isEmpty()) continue;
            int readingIdx = (readingFieldIndices != null && i < readingFieldIndices.size())
                    ? readingFieldIndices.get(i) : -1;
            for (AnkiNote note : notes) {
                String[] noteFields = note.getFields();
                // When a reading is supplied and the model has a reading field,
                // keep only notes whose reading also matches (mirrors the dupe
                // check). Otherwise accept on the first-field match alone.
                if (normalizedReading != null && readingIdx >= 0) {
                    if (readingIdx >= noteFields.length
                            || !normalizedReading.equals(
                                DirectAnkiProvider.normalizeNfc(noteFields[readingIdx]))) {
                        continue;
                    }
                }
                long id = note.getId();
                recordNoteOwner(id, target);
                String preview = noteFields.length > 0 && noteFields[0] != null
                        ? noteFields[0] : "";
                byId.put(id, preview);
            }
        }
        List<Long> ids = new ArrayList<>(byId.keySet());
        ids.sort((a, b) -> Long.compare(b, a)); // newest (larger id) first
        List<Map<String, Object>> out = new ArrayList<>(ids.size());
        for (Long id : ids) {
            Map<String, Object> entry = new LinkedHashMap<>();
            entry.put("noteId", id);
            entry.put("preview", byId.get(id));
            out.add(entry);
        }
        return out;
    }

    /**
     * Candidate notes whose fields contain the card source ID substring, without
     * guessing by word or local note id. The notes URI accepts Anki browser
     * syntax (notes_v2 accepts SQL instead); a {@code *:}-qualified substring
     * match over every note field (BUG-4232: unqualified terms skip fields set
     * to "Exclude from unqualified searches"), mirroring
     * {@code CardSourceLink.searchQueryForSourceId}. Substring hits are only
     * candidates: the Dart repository confirms identity by parsing each note's
     * {@code fushi://source} href (BUG-2527 removed the redundant marker tag).
     * Rebase to the selected installation so parallel AnkiDroid builds work too.
     */
    private List<Long> findNotesBySourceId(String sourceId) {
        final AnkiDroidTarget target = requireTarget();
        final List<Long> ids = new ArrayList<>();
        try (Cursor cursor = context.getContentResolver().query(
                AnkiUris.notes(target),
                new String[] {FlashCardsContract.Note._ID},
                "*:*sourceId=" + sourceId + "*", null, null)) {
            // A null cursor means lookup failed, never a trustworthy empty match.
            if (cursor == null) {
                throw new IllegalStateException("AnkiDroid source lookup returned no cursor");
            }
            final int idIndex = cursor.getColumnIndexOrThrow(FlashCardsContract.Note._ID);
            while (cursor.moveToNext()) {
                final long id = cursor.getLong(idIndex);
                if (id > 0 && !ids.contains(id)) {
                    recordNoteOwner(id, target);
                    ids.add(id);
                }
            }
        }
        return ids;
    }

    /**
     * 检查目标 provider 是否声明了 spec 2（支持 {@code /notes_v2} 参数化 SQL 查询）。
     *
     * <p>AnkiDroid / kuma3 的 {@code CardContentProvider} 在 {@code /notes} 查不到任何
     * 笔记时返回 {@code null} cursor，而 {@code /notes_v2} 直接查 SQLite {@code notes} 表，
     * 空笔记类型返回 0 行 cursor，不会把空收藏误判成查询失败。旧版主包未声明 spec >= 2
     * 时保留 {@code /notes} 兼容路径。
     */
    private boolean supportsNotesV2(@NonNull AnkiDroidTarget target) {
        final ProviderInfo info = context.getPackageManager()
            .resolveContentProvider(target.authority, PackageManager.GET_META_DATA);
        if (info != null && info.metaData != null) {
            return info.metaData.getInt(PROVIDER_SPEC_META_KEY, 1) >= 2;
        }
        return false;
    }

    /**
     * Feedback JAEwvc6Lmr: the raw first field of every note of note type
     * {@code model}, for the offline "already mined" cache. The duplicate check
     * ({@link #checkForDuplicates}) compares the first field within one note type
     * across the whole collection, so the snapshot has exactly that scope.
     *
     * <p>Spec-2 providers (AnkiDroid 2.15+ / kuma3) are queried via
     * {@code /notes_v2} with {@code mid=?} so an empty note type yields an empty
     * cursor instead of {@code null}; older providers fall back to {@code /notes}
     * ({@code mid:<id>}). Only {@link FlashCardsContract.Note#FLDS} is projected;
     * the first field is cut at the U+001F separator here so the Dart side does
     * not receive every glossary body. A null cursor is a failed lookup, never an
     * empty collection: the caller would otherwise wipe its cache.
     */
    private List<String> listFirstFields(String model) {
        final AnkiDroidTarget target = requireTarget();
        final AnkiProvider api = AnkiProviders.forTarget(context, target);
        final Long mid = ankiDroid.findModelIdByName(api, model, 1);
        final List<String> out = new ArrayList<>();
        if (mid == null) return out;
        final Uri queryUri;
        final String selection;
        final String[] selectionArgs;
        if (supportsNotesV2(target)) {
            queryUri = AnkiUris.notesV2(target);
            selection = FlashCardsContract.Note.MID + "=?";
            selectionArgs = new String[] {Long.toString(mid)};
        } else {
            queryUri = AnkiUris.notes(target);
            selection = "mid:" + mid;
            selectionArgs = null;
        }
        try (Cursor cursor = context.getContentResolver().query(
                queryUri,
                new String[] {FlashCardsContract.Note.FLDS},
                selection, selectionArgs, null)) {
            if (cursor == null) {
                throw new IllegalStateException("AnkiDroid note query returned no cursor");
            }
            final int fldsIndex = cursor.getColumnIndexOrThrow(FlashCardsContract.Note.FLDS);
            while (cursor.moveToNext()) {
                final String flds = cursor.getString(fldsIndex);
                if (flds == null) continue;
                final int sep = flds.indexOf('\u001f');
                out.add(sep < 0 ? flds : flds.substring(0, sep));
            }
        }
        return out;
    }

    /**
     * BUG-891: open the given note in AnkiDroid's Card Browser via the exported
     * {@code anki://x-callback-url/browser?search=nid:<id>} VIEW deep link.
     *
     * The old approach — {@code ACTION_VIEW} on the note ContentProvider URI
     * ({@code content://com.ichi2.anki.flashcards/notes/<id>}) — never resolved:
     * that URI is served only by AnkiDroid's ContentProvider (query/insert), and
     * NO AnkiDroid activity registers an intent-filter for {@code ACTION_VIEW} on
     * it (nor on its {@code vnd.com.ichi2.anki.note} mimeType). So
     * {@code resolveActivity} always returned null and the card never opened.
     *
     * The supported deep link is the exported {@code CardBrowserDeepLink} alias
     * (scheme {@code anki}, host {@code x-callback-url}, path {@code /browser});
     * its {@code search} query param is fed straight into the browser, so
     * {@code nid:<id>} filters to this note. Returns {@code true} when an activity
     * was launched, {@code false} when nothing can handle it (e.g. an AnkiDroid
     * too old to expose the deep link) — the caller then surfaces a toast.
     *
     * <p>Feedback 6lORfLyhXd ("cards were mined but can no longer be opened"):
     * <ul>
     *   <li>The intent is pinned to the AnkiDroid package whose provider we mine
     *   into ({@link AnkiDroidTarget#resolve}). The note id only exists in that
     *   install's collection; an unpinned {@code anki://} intent may land in another
     *   installed variant (parallel build, debug build) or a chooser.</li>
     *   <li>{@code startActivity} is the authority, not {@code resolveActivity}: the
     *   latter is only a prediction filtered by package visibility and OEM
     *   resolver policy, and a wrong {@code null} there made us report "cannot
     *   open" without ever trying. {@link ActivityNotFoundException} is the real
     *   "nothing handles this" signal.</li>
     * </ul>
     */
    private boolean openNote(long noteId) {
        Uri browserUri = Uri.parse("anki://x-callback-url/browser?search="
            + Uri.encode("nid:" + noteId));
        Intent intent = new Intent(Intent.ACTION_VIEW, browserUri);
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
        final TargetSlot slot = activeCallTarget.get();
        final AnkiDroidTarget target = slot != null
            ? slot.target
            : AnkiTargetAccess.resolve(context);
        if (target != null && foreignNoteOwner(noteId, target) != null) {
            return false;
        }
        if (target != null) {
            intent.setPackage(target.packageName);
        }
        try {
            context.startActivity(intent);
            return true;
        } catch (ActivityNotFoundException e) {
            android.util.Log.w("fushi-anki", "no activity handles the AnkiDroid browser deep link"
                + (target != null ? " in " + target.packageName : ""), e);
            return false;
        }
    }

    /**
     * BUG-2380: returns true when this call actually created the note type,
     * false when an equivalent one already existed.
     *
     * It used to return void and drop {@code addNewCustomModel}'s result. That
     * result is the *only* success signal the provider gives us (it returns
     * null on failure, see {@link AnkiProvider#addNewCustomModel}), so dropping
     * it meant a failed creation reached Dart as a success — and "create and
     * use Lapis" then picked whatever note type happened to be first in the
     * user's collection. Throw instead, so the channel maps it to
     * CREATE_MODEL_FAILED like any other failure on this path.
     *
     * The existence check also *is* the idempotency check now: Dart no longer
     * runs its own (they disagreed — this one matches on name + field count,
     * Dart compared names for exact equality, so a collection where the two
     * disagreed made Dart ask for a creation that this method silently skipped
     * while reporting success).
     */
    private boolean createNoteType(String name, ArrayList<String> fields,
                                   String cardName, String front, String back,
                                   String css) {
        final AnkiDroidTarget target = requireTarget();
        final AnkiProvider api = AnkiProviders.forTarget(context, target);
        // Idempotent: a model with this name + field count already exists.
        // If it was left half-created by an earlier template update failure in
        // this session, repair its template instead of falsely reporting success.
        final Long existingMid = ankiDroid.findModelIdByName(api, name, fields.size());
        if (existingMid != null) {
            final String incompleteKey = incompleteModelKey(target, existingMid);
            if (!incompleteCreatedModels.contains(incompleteKey)) {
                return false;
            }
            final ContentValues template = new ContentValues();
            template.put(FlashCardsContract.CardTemplate.NAME, cardName);
            template.put(FlashCardsContract.CardTemplate.QUESTION_FORMAT, front);
            template.put(FlashCardsContract.CardTemplate.ANSWER_FORMAT, back);
            final int updated = context.getContentResolver().update(
                AnkiUris.modelTemplate(target, existingMid, 0),
                template, null, null);
            if (updated <= 0) {
                throw new IllegalStateException(
                    "AnkiDroid note type " + existingMid
                        + " still failed to update template 0 on retry");
            }
            incompleteCreatedModels.remove(incompleteKey);
            return true;
        }
        final Long modelId;
        try {
            modelId = api.addNewCustomModel(
                name,
                fields.toArray(new String[0]),
                new String[] { cardName },
                new String[] { front },
                new String[] { back },
                css,
                null,
                null
            );
        } catch (DirectAnkiProvider.IncompleteNoteTypeException e) {
            incompleteCreatedModels.add(incompleteModelKey(target, e.modelId));
            throw e;
        }
        if (modelId == null) {
            throw new IllegalStateException(
                "AnkiDroid refused to create the note type: " + name);
        }
        return true;
    }

    /**
     * 读一个已存在 note type 的完整定义（字段顺序 / 卡模板 / CSS），供 Lapis
     * 备份与漂移判定。note type 不存在返回 {@code null}（Dart 侧照契约转
     * 「未找到」，不是错误）。
     *
     * <p>字段名列表由 provider 用 {@code Utils.joinFields} 以 0x1f 连接成一个
     * 字符串返回（{@link FlashCardsContract.Model#FIELD_NAMES}），这里拆回列表。
     */
    @Nullable
    private Map<String, Object> readNoteType(String name) {
        final AnkiDroidTarget target = requireTarget();
        final AnkiProvider api = AnkiProviders.forTarget(context, target);
        final Long mid = ankiDroid.findModelIdByName(api, name, 1);
        if (mid == null) return null;
        final ContentResolver resolver = context.getContentResolver();
        final Map<String, Object> out = new LinkedHashMap<>();
        try (Cursor cursor = resolver.query(
                AnkiUris.model(target, mid),
                new String[] {
                    FlashCardsContract.Model.NAME,
                    FlashCardsContract.Model.FIELD_NAMES,
                    FlashCardsContract.Model.CSS,
                },
                null, null, null)) {
            if (cursor == null || !cursor.moveToFirst()) return null;
            out.put("name", emptyIfNull(cursor.getString(0)));
            out.put("fields", splitFieldNames(cursor.getString(1)));
            out.put("css", emptyIfNull(cursor.getString(2)));
        }
        out.put("templates", readNoteTypeTemplates(resolver, target, mid));
        return out;
    }

    /**
     * 读一个 note type 的全部卡模板，按 provider 给出的 ord 升序。
     * 每项含 {@code ord}（0 基，写回时就是 URI 末段）、{@code name}、
     * {@code front}、{@code back}。
     */
    private List<Map<String, Object>> readNoteTypeTemplates(
            ContentResolver resolver, AnkiDroidTarget target, long mid) {
        final List<Map<String, Object>> templates = new ArrayList<>();
        try (Cursor cursor = resolver.query(
                AnkiUris.modelTemplates(target, mid),
                new String[] {
                    FlashCardsContract.CardTemplate.ORD,
                    FlashCardsContract.CardTemplate.NAME,
                    FlashCardsContract.CardTemplate.QUESTION_FORMAT,
                    FlashCardsContract.CardTemplate.ANSWER_FORMAT,
                },
                null, null, null)) {
            if (cursor == null) return templates;
            while (cursor.moveToNext()) {
                final Map<String, Object> tmpl = new LinkedHashMap<>();
                tmpl.put("ord", cursor.getInt(0));
                tmpl.put("name", emptyIfNull(cursor.getString(1)));
                tmpl.put("front", emptyIfNull(cursor.getString(2)));
                tmpl.put("back", emptyIfNull(cursor.getString(3)));
                templates.add(tmpl);
            }
        }
        return templates;
    }

    /**
     * 覆写已存在 note type 的 styling（CSS）。note type 不存在或 provider 没
     * 认下这次改动返回 {@code false}；provider 抛错照抛（调用方转错误码）。
     */
    private boolean updateNoteTypeStyling(String name, String newCss) {
        final AnkiDroidTarget target = requireTarget();
        final AnkiProvider api = AnkiProviders.forTarget(context, target);
        final Long mid = ankiDroid.findModelIdByName(api, name, 1);
        if (mid == null) return false;
        final ContentValues values = new ContentValues();
        values.put(FlashCardsContract.Model.CSS, newCss);
        return context.getContentResolver()
            .update(AnkiUris.model(target, mid), values, null, null) > 0;
    }

    /**
     * 覆写已存在 note type 的卡模板正/反面，**按模板名匹配**。
     *
     * <p>provider 的写入 URI 用的是 ord（0 基下标），但备份文件里只有模板名
     * ——ord 是位置，模板被用户重排之后按位置写回就会把正面写进另一张卡。
     * 所以这里先读一遍现有模板建立「名 → ord」，只写名字对得上的那些；备份里
     * 有、当前 note type 里没有的模板名直接跳过（provider 不支持增删模板）。
     *
     * @return 是否至少有一张模板被真正改写。
     */
    private boolean updateNoteTypeTemplates(
            String name, List<Map<String, String>> templates) {
        final AnkiDroidTarget target = requireTarget();
        final AnkiProvider api = AnkiProviders.forTarget(context, target);
        final Long mid = ankiDroid.findModelIdByName(api, name, 1);
        if (mid == null) return false;
        final ContentResolver resolver = context.getContentResolver();
        final Map<String, Integer> ordByName = new LinkedHashMap<>();
        for (Map<String, Object> existing : readNoteTypeTemplates(resolver, target, mid)) {
            ordByName.put((String) existing.get("name"),
                (Integer) existing.get("ord"));
        }
        boolean changed = false;
        for (Map<String, String> tmpl : templates) {
            final Integer ord = ordByName.get(tmpl.get("name"));
            if (ord == null) continue;
            final ContentValues values = new ContentValues();
            values.put(FlashCardsContract.CardTemplate.QUESTION_FORMAT,
                emptyIfNull(tmpl.get("front")));
            values.put(FlashCardsContract.CardTemplate.ANSWER_FORMAT,
                emptyIfNull(tmpl.get("back")));
            final Uri uri = AnkiUris.modelTemplate(target, mid, ord);
            if (resolver.update(uri, values, null, null) > 0) changed = true;
        }
        return changed;
    }

    /** provider 的字段名串（0x1f 连接）→ 列表；空串 = 无字段。 */
    private static ArrayList<String> splitFieldNames(@Nullable String joined) {
        final ArrayList<String> fields = new ArrayList<>();
        if (joined == null || joined.isEmpty()) return fields;
        fields.addAll(Arrays.asList(joined.split("\u001f", -1)));
        return fields;
    }

    private static String emptyIfNull(@Nullable String value) {
        return value == null ? "" : value;
    }

    /**
     * 把后台执行器上产生的回复投回主线程：Flutter 要求 {@link MethodChannel.Result}
     * 在平台主线程上回复。已在主线程时直接回复，不多绕一圈消息队列。只认第一次回复：
     * 分支回复后又抛异常时，{@link #dispatch} 的兜底 error 不得二次回复（Flutter 对
     * 重复回复抛 IllegalStateException，会在主线程上崩）。
     */
    static final class MainThreadResult implements MethodChannel.Result {
        private static final Handler MAIN = new Handler(Looper.getMainLooper());
        private final MethodChannel.Result inner;
        private final AtomicBoolean replied = new AtomicBoolean(false);

        MainThreadResult(@NonNull MethodChannel.Result inner) {
            this.inner = inner;
        }

        private static void onMain(@NonNull Runnable r) {
            if (Looper.myLooper() == Looper.getMainLooper()) {
                r.run();
            } else {
                MAIN.post(r);
            }
        }

        @Override
        public void success(@Nullable Object value) {
            if (replied.compareAndSet(false, true)) onMain(() -> inner.success(value));
        }

        @Override
        public void error(@NonNull String code, @Nullable String message,
                @Nullable Object details) {
            if (replied.compareAndSet(false, true)) {
                onMain(() -> inner.error(code, message, details));
            }
        }

        @Override
        public void notImplemented() {
            if (replied.compareAndSet(false, true)) onMain(inner::notImplemented);
        }
    }
}
