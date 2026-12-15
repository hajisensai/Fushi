package app.fushi.reader;

import android.content.Context;
import android.content.SharedPreferences;
import android.content.pm.PackageManager;
import android.content.pm.ProviderInfo;
import android.net.Uri;

import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.StandardCopyOption;
import java.util.ArrayList;
import java.util.List;

/**
 * 这台设备上**实际安装**的那个 AnkiDroid（BUG-2195）。
 *
 * <p>为什么需要它：AnkiDroid 官方除了主包 {@code com.ichi2.anki} 还发布「并行版」
 * （parallel builds），供用户同时装多份。并行版是由 gradle 的 {@code customSuffix}
 * 属性经 {@code applicationIdSuffix} 生成的，因此
 * <ul>
 *   <li>包名 = {@code com.ichi2.anki.<后缀>}</li>
 *   <li>ContentProvider authority = {@code ${applicationId}.flashcards}
 *       （上游 {@code AnkiDroid/src/main/AndroidManifest.xml} 的 provider 段）</li>
 *   <li>读写权限 = {@code ${applicationId}.permission.READ_WRITE_DATABASE}
 *       （同文件的 {@code <permission>} 声明）</li>
 * </ul>
 * 三者**都带后缀**。而我们依赖的 {@code com.github.ankidroid:Anki-Android} AAR 里，
 * {@code FlashCardsContract} 把 {@code content://com.ichi2.anki.flashcards} 和
 * {@code com.ichi2.anki.permission.READ_WRITE_DATABASE} 编译成了常量（已解包该 AAR
 * 的常量池逐一核对过），{@code AddContentApi.getAnkiDroidPackageName} 也只按那个写死
 * 的 authority 去 {@code resolveContentProvider}。
 *
 * <p>后果就是用户报的现象：装了并行版 A 的机器上
 * {@code AnkiDroidHelper.isApiAvailable} 恒 false → 权限请求在
 * {@code AnkiChannelHandler} 里直接短路成 {@code unavailable}，
 * <b>系统权限对话框一次都不会弹</b>。
 *
 * <p>本类把「装的是哪一个」变成一次显式解析：逐个候选 authority 去
 * {@link PackageManager#resolveContentProvider}，命中即得包名 / authority / 权限名
 * 三件套。每次访问都查询 PackageManager：安装、卸载或启用 API 不保证重启本进程。
 *
 * <p>同时装了好几份（例如官方 AnkiDroid 与 kuma3 Anki 并装，后者的发布说明就是这么
 * 建议的）时，用户可以在「设置 › 制卡 › Anki 应用」里指定一份
 * （{@link #setPreferredPackage}）。指定的那份装着且 provider 开着就用它，否则按
 * {@link #CANDIDATE_PACKAGES} 的顺序回退。选择存在本设备的一个小文件里
 * （{@link #SELECTION_FILE}）、由本类在每次 {@link #resolve} 时直接读盘：装了哪些 app
 * 是这台设备的事实，不进 Profile / 备份 / 同步；各进程（主进程、{@code :popup}、
 * {@code :second_screen}）读的是同一个文件，主进程切换后辅助进程下一次调用即跟随，
 * 不经主进程中转。Dart 侧不保存它的镜像，所有入口（加卡、权限、媒体、打开笔记）
 * 都经 {@link #resolve} 自动跟随，冷启动时也不存在「Dart 还没把选择推过来」的窗口。
 */
public final class AnkiDroidTarget {

    /** AnkiDroid 主包。并行版都是它加一个后缀。 */
    public static final String MAIN_PACKAGE = "com.ichi2.anki";

    /**
     * kuma3 Anki（{@code Pedrubik2000/kuma3-anki-app}，带 RWKV / FSRS-7 的 AnkiDroid 分支）的
     * release 包名。上游 {@code AnkiDroid/build.gradle} 用 {@code androidComponents.onVariants}
     * 把 release 变体的 applicationId 设成它（注释写明「装上之后永不再改」），provider
     * authority 与读写权限沿用 AnkiDroid 的 {@code ${applicationId}.flashcards} /
     * {@code ${applicationId}.permission.READ_WRITE_DATABASE}，与并行版同一套三件套，
     * 走 {@link DirectAnkiProvider}（反馈 4GcjYXFAJe / f8ING_Sh_m）。
     */
    public static final String KUMA3_PACKAGE = "io.github.pedrubik2000.kuma3";

    /**
     * 候选包名，**按优先级**排列：主包永远第一（同时装了主包和并行版时行为与修复前
     * 一致），随后是官方并行版 a–e、开发者自编的 debug 版，最后是改版 AnkiDroid
     * （{@link #KUMA3_PACKAGE}）。
     *
     * <p><b>后缀必须小写。</b>并行版的**显示名**是大写的（用户桌面上那个图标写着
     * {@code AnkiDroid.E}），**包名后缀却是小写的**——上游
     * {@code tools/parallel-package-release.sh} 里两者是分别传的：
     * <pre>
     *   LCBUILD=`tr '[:upper:]' '[:lower:]' &lt;&lt;&lt; $BUILD`
     *   ./gradlew ... -PcustomSuffix="$LCBUILD" -PcustomName="AnkiDroid.$BUILD"
     * </pre>
     * {@code customSuffix} 经 {@code applicationIdSuffix} 拼进 applicationId，于是包名
     * 是 {@code com.ichi2.anki.e}。Android 包名大小写敏感，照着图标名写大写后缀
     * （BUG-2195 首版就是这么写的）等于这张表里的并行版项**一条都匹配不上**——
     * 用户装着 AnkiDroid.E 却一直被告知「未安装 AnkiDroid」。上游从 v2.15.0 起
     * 一直是小写，大写后缀的并行版从未发布过，因此不保留大写候选。
     *
     * <p>上游的 {@code customSuffix} 理论上可以是任意字符串，所以这张表不可能穷尽；
     * 它覆盖的是官方实际发布的那几个。用 {@code QUERY_ALL_PACKAGES} 去穷举是不可接受
     * 的替代方案（Play 政策受限权限，且为这点功能要它属于滥用）。清单必须与
     * {@code AndroidManifest.xml} 里的 {@code <queries>} / {@code <uses-permission>}
     * 逐条对应——**只在这里加一项而忘了改 manifest，新项在 Android 11+ 上恒不可见**，
     * 有源码守卫钉这条一致性（连同后缀大小写）。
     */
    public static final String[] CANDIDATE_PACKAGES = {
        MAIN_PACKAGE,
        MAIN_PACKAGE + ".a",
        MAIN_PACKAGE + ".b",
        MAIN_PACKAGE + ".c",
        MAIN_PACKAGE + ".d",
        MAIN_PACKAGE + ".e",
        MAIN_PACKAGE + ".debug",
        KUMA3_PACKAGE,
    };

    /**
     * 旧版存用户指定的那份所用的 SharedPreferences 文件 / 键（冻结名，只读迁移）。
     *
     * <p>SharedPreferences 每个进程各缓存一份、互不通知：主进程切了「Anki 应用」后，
     * 已常驻的 {@code :popup} / {@code :second_screen} 进程读到的仍是自己启动时的快照，
     * 制卡、查重、打开笔记就落到旧那份收藏。所以真相源改成 {@link #SELECTION_FILE}，
     * 旧键只在新文件还不存在时读一次；任何一次写入都会写新文件并删掉旧键。
     */
    static final String PREFS_NAME = "fushi_anki_target";

    /** 旧版用户指定的包名键（见 {@link #PREFS_NAME}）。 */
    static final String KEY_PREFERRED_PACKAGE = "preferred_package";

    /**
     * 用户指定的那份的真相源：{@code noBackupFilesDir} 下的一个小文件，内容是包名的
     * UTF-8，空 = 自动。每次 {@link #preferredPackage} 都直接读盘，所以主进程与各辅助
     * 进程（{@code :popup} / {@code :second_screen}）看到的永远是同一份，不经任何进程
     * 中转、不缓存；写入走「同目录临时文件 → 原子 move 覆盖」，读方只会看到完整的旧值或新值。
     * 放 noBackup：装了哪些 app 是这台设备的事实，不进系统备份。
     */
    static final String SELECTION_FILE = "fushi_anki_target_preferred";

    /** 同进程内串行化写入（跨进程靠原子 move 替换）。 */
    private static final Object SELECTION_WRITE_LOCK = new Object();


    /** 安装包名，例如 {@code com.ichi2.anki.e}。 */
    public final String packageName;

    /** 该安装的 flashcards provider authority。 */
    public final String authority;

    /** 该安装定义的读写权限名。 */
    public final String permission;

    private AnkiDroidTarget(String packageName) {
        this.packageName = packageName;
        this.authority = authorityFor(packageName);
        this.permission = permissionFor(packageName);
    }

    public static String authorityFor(String packageName) {
        return packageName + ".flashcards";
    }

    public static String permissionFor(String packageName) {
        return packageName + ".permission.READ_WRITE_DATABASE";
    }

    /** 是不是主包。并行版无法走 AAR 的 {@code AddContentApi}（authority 写死）。 */
    public boolean isMainBuild() {
        return MAIN_PACKAGE.equals(packageName);
    }

    /**
     * 把 {@code FlashCardsContract} 里那些写死主包 authority 的 URI 换成本目标的。
     *
     * <p>只换 authority，path / query 原样保留——列名、path 段、query 参数都不带包名，
     * 是 provider 契约的一部分，与装的是哪一份无关。
     */
    public Uri rebase(Uri contractUri) {
        if (contractUri == null) return null;
        if (authority.equals(contractUri.getAuthority())) return contractUri;
        return contractUri.buildUpon().authority(authority).build();
    }

    /** [packageName] 是不是 {@link #CANDIDATE_PACKAGES} 里的一项。 */
    public static boolean isCandidate(String packageName) {
        if (packageName == null) return false;
        for (final String candidate : CANDIDATE_PACKAGES) {
            if (candidate.equals(packageName)) return true;
        }
        return false;
    }

    private static SharedPreferences legacyPrefs(Context context) {
        return context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE);
    }

    static File selectionFile(Context context) {
        return new File(context.getNoBackupFilesDir(), SELECTION_FILE);
    }

    /**
     * 用户指定的包名；没指定（自动）返回 {@code null}。存的值不在候选表里（候选表
     * 将来删了某项）也当作自动——manifest 不再声明它，Android 11+ 上本就看不见。
     */
    public static String preferredPackage(Context context) {
        final String stored = readSelection(context);
        return isCandidate(stored) ? stored : null;
    }

    /**
     * 直接读 {@link #SELECTION_FILE}；文件还不存在（从没在新版里选过）时读旧
     * SharedPreferences 的值。读盘失败照抛：把「读不到」当成「自动」会静默改投另一份收藏。
     */
    private static String readSelection(Context context) {
        final File file = selectionFile(context);
        if (!file.exists()) {
            return legacyPrefs(context).getString(KEY_PREFERRED_PACKAGE, null);
        }
        try (FileInputStream in = new FileInputStream(file)) {
            final ByteArrayOutputStream bytes = new ByteArrayOutputStream();
            final byte[] buffer = new byte[256];
            int read;
            while ((read = in.read(buffer)) != -1) {
                bytes.write(buffer, 0, read);
            }
            final String stored = new String(bytes.toByteArray(), StandardCharsets.UTF_8).trim();
            return stored.isEmpty() ? null : stored;
        } catch (IOException e) {
            throw new IllegalStateException("Cannot read the Anki app selection: " + e.getMessage(), e);
        }
    }

    /**
     * 指定 [packageName]；{@code null} = 回到自动。不在候选表里的包名拒收并返回
     * {@code false}：manifest 没为它声明包可见性与读写权限，选了也永远用不上。
     *
     * <p>写同目录的唯一临时文件、fsync 后原子 move 覆盖 {@link #SELECTION_FILE}；写盘失败照抛。
     */
    public static boolean setPreferredPackage(Context context, String packageName) {
        if (packageName != null && !isCandidate(packageName)) return false;
        final File file = selectionFile(context);
        synchronized (SELECTION_WRITE_LOCK) {
            File tmp = null;
            try {
                tmp = File.createTempFile(SELECTION_FILE, ".tmp", file.getParentFile());
                try (FileOutputStream out = new FileOutputStream(tmp)) {
                    out.write((packageName == null ? "" : packageName)
                        .getBytes(StandardCharsets.UTF_8));
                    out.getFD().sync();
                }
                Files.move(tmp.toPath(), file.toPath(),
                    StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE);
                tmp = null;
            } catch (IOException e) {
                throw new IllegalStateException(
                    "Cannot save the Anki app selection: " + e.getMessage(), e);
            } finally {
                // 写失败时清掉没搬走的临时文件；失败已经照抛，残留的临时文件不影响读。
                if (tmp != null) {
                    //noinspection ResultOfMethodCallIgnored
                    tmp.delete();
                }
            }
        }
        legacyPrefs(context).edit().remove(KEY_PREFERRED_PACKAGE).apply();
        return true;
    }

    /** 此刻装着且 provider 开着的全部候选，按 {@link #CANDIDATE_PACKAGES} 的顺序。 */
    public static List<AnkiDroidTarget> installed(Context context) {
        final PackageManager pm = context.getPackageManager();
        final List<AnkiDroidTarget> targets = new ArrayList<>();
        for (final String candidate : CANDIDATE_PACKAGES) {
            if (providerPresent(pm, candidate)) targets.add(new AnkiDroidTarget(candidate));
        }
        return targets;
    }

    /**
     * 判据是 {@link PackageManager#resolveContentProvider}——「provider 在不在」比
     * 「包在不在」更准：用户可能装了 AnkiDroid 但在它的设置里关掉了 API provider，
     * 那种情况下包查得到、provider 查不到，而我们真正需要的是后者。
     */
    private static boolean providerPresent(PackageManager pm, String packageName) {
        final ProviderInfo info = pm.resolveContentProvider(authorityFor(packageName), 0);
        return info != null;
    }

    /**
     * 解析这次操作要用的那份 AnkiDroid；一个都没有则返回 {@code null}。
     *
     * <p>用户指定了且它此刻可用 → 它；否则按 {@link #CANDIDATE_PACKAGES} 的顺序取第一个
     * 可用的（指定的那份被卸载 / 关了 API 时照常能制卡，设置页据
     * {@link #preferredPackage} 与实际结果不一致提示用户）。
     */
    public static AnkiDroidTarget resolve(Context context) {
        final PackageManager pm = context.getPackageManager();
        final String preferred = preferredPackage(context);
        if (preferred != null && providerPresent(pm, preferred)) {
            return new AnkiDroidTarget(preferred);
        }
        for (final String candidate : CANDIDATE_PACKAGES) {
            if (providerPresent(pm, candidate)) {
                return new AnkiDroidTarget(candidate);
            }
        }
        return null;
    }
}
