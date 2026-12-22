package app.fushi.reader.widgets

import android.content.Context
import android.content.Intent
import android.media.session.MediaController
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.net.Uri
import android.util.Log
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.min
import androidx.compose.ui.unit.sp
import androidx.glance.ColorFilter
import androidx.glance.GlanceId
import androidx.glance.GlanceModifier
import androidx.glance.GlanceTheme
import androidx.glance.Image
import androidx.glance.ImageProvider
import androidx.glance.LocalSize
import androidx.glance.action.Action
import androidx.glance.action.ActionParameters
import androidx.glance.action.actionParametersOf
import androidx.glance.action.clickable
import androidx.glance.appwidget.GlanceAppWidgetReceiver
import androidx.glance.appwidget.action.ActionCallback
import androidx.glance.appwidget.action.actionRunCallback
import androidx.glance.layout.Alignment
import androidx.glance.layout.Box
import androidx.glance.layout.Column
import androidx.glance.layout.Row
import androidx.glance.layout.Spacer
import androidx.glance.layout.fillMaxHeight
import androidx.glance.layout.fillMaxSize
import androidx.glance.layout.fillMaxWidth
import androidx.glance.layout.height
import androidx.glance.layout.padding
import androidx.glance.layout.size
import androidx.glance.layout.width
import androidx.glance.text.FontWeight
import androidx.glance.text.Text
import androidx.glance.text.TextAlign
import androidx.glance.text.TextStyle
import androidx.glance.unit.ColorProvider
import androidx.media.MediaBrowserServiceCompat
import app.fushi.reader.R

// "Now playing": cover, title, artist/author, progress and transport controls for the current (or
// last played) song or audiobook.
//
// Controls talk to the live MediaSession that audio_service publishes (one shared handler serves
// music and audiobooks, see AudioController), natively and without Flutter in the loop:
// [NowPlayingControl]. When the session is not alive the buttons open the app instead (the snapshot
// link) rather than cold-starting audio_service's foreground service.

private val CMD = ActionParameters.Key<String>("cmd")
private val LINK = ActionParameters.Key<String>("link")

private const val CMD_TOGGLE = "toggle"
private const val CMD_NEXT = "next"
private const val CMD_PREVIOUS = "previous"

/** A snapshot older than this that claims "playing" with no live session is treated as paused. */
private const val STALE_PLAYING_MS = 15_000L

class NowPlayingWidget : FushiGlanceWidget() {
    override val options: Set<WidgetOption> = setOf(WidgetOption.PRIVACY)

    @Composable
    override fun Content(context: Context, snapshot: WidgetSnapshot?, cfg: WidgetConfig) {
        val np = snapshot?.nowPlaying
        if (snapshot == null || np == null) {
            NowPlayingEmpty(snapshot)
            return
        }
        val hide = cfg.hideTitles(snapshot)
        // Decide once per render: the session either answers (controls run natively) or not (open app).
        val live = remember(snapshot.generatedAt, np.updatedAt, np.playing) { NowPlayingControl.isAvailable(context) }
        NowPlayingContent(snapshot, np, hide, live)
    }
}

@Composable
private fun NowPlayingEmpty(snapshot: WidgetSnapshot?) {
    val size = LocalSize.current
    val title = snapshot.label("nowPlaying")
    val empty = snapshot.label("nothingPlaying")
    WidgetRoot(url = WidgetLinks.TAB_MUSIC, padding = npPadding(size.height)) {
        if (size.height < 100.dp) {
            Row(modifier = GlanceModifier.fillMaxSize(), verticalAlignment = Alignment.CenterVertically) {
                Image(
                    provider = ImageProvider(R.drawable.ic_widget_play),
                    contentDescription = title,
                    colorFilter = ColorFilter.tint(GlanceTheme.colors.primary),
                    modifier = GlanceModifier.size(24.dp),
                )
                if (size.width >= 170.dp) {
                    Spacer(GlanceModifier.width(8.dp))
                    Text(
                        empty,
                        maxLines = 1,
                        style = TextStyle(color = GlanceTheme.colors.onSurfaceVariant, fontSize = 13.sp),
                    )
                }
            }
        } else {
            Column(modifier = GlanceModifier.fillMaxSize()) {
                CardTitle(title, R.drawable.ic_widget_play)
                Spacer(GlanceModifier.defaultWeight())
                Title(empty)
            }
        }
    }
}

@Composable
private fun NowPlayingContent(
    snapshot: WidgetSnapshot,
    np: WidgetNowPlaying,
    hide: Boolean,
    live: Boolean,
) {
    val context = androidx.glance.LocalContext.current
    val size = LocalSize.current
    val now = System.currentTimeMillis()
    // Only trust a "playing" flag that a live session (or a fresh sample) backs up: after the app
    // is killed mid-song the stored snapshot would otherwise show a ticking progress forever.
    val playing = np.playing && (live || now - np.updatedAt < STALE_PLAYING_MS)
    val shown = shownPosition(np, playing, now)
    val kindLabel = snapshot.kindLabel(np.kind)
    // Privacy: the kind label stands in for the title; artist / author and cover are hidden.
    val title = if (hide) kindLabel else np.title
    val subtitle = if (hide) "" else np.subtitle
    val media = WidgetMedia(np.kind, "", np.title, np.subtitle, 0f, np.cover)
    val aspect = remember(np.cover, hide) { (if (hide) null else WidgetCovers.aspect(np.cover)) ?: 1f }
    val body: Action = openLink(context, np.link)
    val controls = controlsFor(body, snapshot, np, playing, live)

    WidgetRoot(url = null, action = body, padding = npPadding(size.height)) {
        if (size.height < 100.dp) {
            if (size.width < 200.dp) {
                // 2x1: controls only.
                Row(
                    modifier = GlanceModifier.fillMaxSize(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    ControlsRow(controls, if (size.width < 172.dp) 2 else 3)
                }
            } else {
                // 4x1: cover, text, controls.
                val coverH = min(size.height - npPadding(size.height) * 2, 64.dp)
                Row(modifier = GlanceModifier.fillMaxSize(), verticalAlignment = Alignment.CenterVertically) {
                    Cover(media, coverH * aspect, coverH, hide)
                    Spacer(GlanceModifier.width(12.dp))
                    Column(modifier = GlanceModifier.defaultWeight(), verticalAlignment = Alignment.CenterVertically) {
                        Title(title, size = 14, maxLines = 1)
                        if (subtitle.isNotEmpty()) Label(subtitle)
                    }
                    ControlsRow(controls, if (size.width < 320.dp) 2 else 3)
                }
            }
        } else {
            NowPlayingCard(snapshot, np, media, aspect, title, subtitle, shown, hide, controls)
        }
    }
}

/** One-row widgets get tighter padding so the 48dp buttons still fit. */
private fun npPadding(height: Dp): Dp = if (height < 100.dp) 8.dp else CARD_PADDING

/** 4x2 and up: the upright cover on the left; what is playing, progress and controls beside it. */
@Composable
private fun NowPlayingCard(
    s: WidgetSnapshot,
    np: WidgetNowPlaying,
    media: WidgetMedia,
    aspect: Float,
    title: String,
    subtitle: String,
    shown: Long,
    hide: Boolean,
    controls: List<Control>,
) {
    val size = sizeClass()
    // Everything else first: title, progress and the button row.
    val room = size.innerH.value - lineH(16) - lineH(12) - MIN_TOUCH.value
    val showLabel = room >= TITLE_HEIGHT.value
    val showSubtitle = subtitle.isNotEmpty() && room >= TITLE_HEIGHT.value + lineH(13)
    val titleLines = if (room >= TITLE_HEIGHT.value + lineH(13) + lineH(16) + 8f) 2 else 1
    Row(modifier = GlanceModifier.fillMaxSize(), verticalAlignment = Alignment.CenterVertically) {
        if (size.width >= 250.dp) {
            // The text side keeps the width its three buttons need.
            val coverW = min(min(size.innerH, 200.dp) * aspect, size.innerW - 16.dp - CONTROLS_W)
            Cover(media, coverW, coverW / aspect, hide)
            Spacer(GlanceModifier.width(16.dp))
        }
        Column(modifier = GlanceModifier.defaultWeight().fillMaxHeight()) {
            if (showLabel) CardTitle(s.label("nowPlaying"))
            Title(title, size = 16, maxLines = titleLines)
            if (showSubtitle) Label(subtitle, size = 13)
            Spacer(GlanceModifier.defaultWeight())
            ProgressRow(shown, np.durationMs)
            Row(modifier = GlanceModifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                ControlsRow(controls, 3)
            }
        }
    }
}

private val CONTROLS_W: Dp = 152.dp

/** Elapsed - bar - remaining. The bar is omitted while the duration is unknown. */
@Composable
private fun ProgressRow(positionMs: Long, durationMs: Long) {
    Row(modifier = GlanceModifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Label(formatClock(positionMs))
        Spacer(GlanceModifier.width(6.dp))
        if (durationMs > 0) {
            Bar(positionMs.toFloat() / durationMs, GlanceModifier.defaultWeight())
            Spacer(GlanceModifier.width(6.dp))
            Label("-" + formatClock((durationMs - positionMs).coerceAtLeast(0L)))
        } else {
            Spacer(GlanceModifier.defaultWeight())
        }
    }
}

// ---------------------------------------------------------------------------
// Controls
// ---------------------------------------------------------------------------

private class Control(
    val icon: Int?,
    /** Seconds drawn inside a turning arrow instead of [icon] (second-based audiobook skips). */
    val text: String?,
    val description: String,
    val action: Action,
    val primary: Boolean = false,
    val forward: Boolean = false,
)

/**
 * The buttons for this state, most important first: `[play]`, `[play, next]`, `[prev, play, next]`
 * is what [ControlsRow] picks from by available slots. Music offers previous / next only when the
 * queue has them; audiobooks always offer back / forward (seconds when the reader's skip interval
 * is set, otherwise sentences).
 */
private fun controlsFor(
    openPlayer: Action,
    s: WidgetSnapshot,
    np: WidgetNowPlaying,
    playing: Boolean,
    live: Boolean,
): List<Control> {
    // Live session: run the command natively. Otherwise open the app (explicit intent, no service start).
    fun act(cmd: String): Action =
        if (live) {
            actionRunCallback<NowPlayingActionCallback>(actionParametersOf(CMD to cmd, LINK to np.link))
        } else {
            openPlayer
        }

    val play = Control(
        icon = if (playing) R.drawable.ic_widget_pause else R.drawable.ic_widget_play,
        text = null,
        description = if (playing) s.label("pause") else s.label("play"),
        action = act(CMD_TOGGLE),
        primary = true,
    )
    val audiobook = np.kind == "audiobook"
    val showSkips = audiobook || np.canSkipTrack
    if (!showSkips) return listOf(play)
    val n = np.skipSeconds
    val back = if (audiobook && n > 0) {
        Control(null, "$n", s.template("skipBack", "n" to n.toString()), act(CMD_PREVIOUS))
    } else {
        Control(R.drawable.ic_widget_skip_previous, null, s.label("previous"), act(CMD_PREVIOUS))
    }
    val forward = if (audiobook && n > 0) {
        Control(null, "$n", s.template("skipForward", "n" to n.toString()), act(CMD_NEXT), forward = true)
    } else {
        Control(R.drawable.ic_widget_skip_next, null, s.label("next"), act(CMD_NEXT))
    }
    return listOf(back, play, forward)
}

/** Lays out up to [slots] of [controls] (play always kept), each with a 48dp touch target. */
@Composable
private fun ControlsRow(controls: List<Control>, slots: Int) {
    val play = controls.first { it.primary }
    val visible = when {
        controls.size == 1 || slots <= 1 -> listOf(play)
        slots == 2 -> listOf(play, controls.last())
        else -> controls
    }
    // Row child budget (Glance caps at 10): at most 3 buttons here.
    visible.forEach { ControlButton(it) }
}

@Composable
private fun ControlButton(c: Control) {
    if (c.primary) {
        Box(
            modifier = GlanceModifier.width(56.dp).height(MIN_TOUCH).clickable(c.action),
            contentAlignment = Alignment.Center,
        ) {
            Box(
                modifier = GlanceModifier.width(56.dp).height(40.dp).fill(GlanceTheme.colors.primary, 20.dp),
                contentAlignment = Alignment.Center,
            ) {
                ControlIcon(c.icon ?: R.drawable.ic_widget_play, c.description, GlanceTheme.colors.onPrimary, 24.dp)
            }
        }
        return
    }
    // The side buttons are bare glyphs: play is the only filled control.
    val ink = GlanceTheme.colors.onSurface
    Box(modifier = GlanceModifier.size(MIN_TOUCH).clickable(c.action), contentAlignment = Alignment.Center) {
        if (c.icon != null) {
            ControlIcon(c.icon, c.description, ink, 26.dp)
        } else {
            // Skip by seconds: the number stands inside the turning arrow.
            ControlIcon(if (c.forward) R.drawable.ic_widget_forward else R.drawable.ic_widget_replay, c.description, ink, 32.dp)
            Text(
                c.text.orEmpty(),
                maxLines = 1,
                modifier = GlanceModifier.padding(top = 3.dp),
                style = TextStyle(color = ink, fontSize = 9.sp, fontWeight = FontWeight.Bold, textAlign = TextAlign.Center),
            )
        }
    }
}

@Composable
private fun ControlIcon(icon: Int, description: String, color: ColorProvider, size: Dp) = Image(
    provider = ImageProvider(icon),
    contentDescription = description,
    colorFilter = ColorFilter.tint(color),
    modifier = GlanceModifier.size(size),
)

// ---------------------------------------------------------------------------
// Time helpers
// ---------------------------------------------------------------------------

/** Position to draw: the sample plus the time since it when playing, clamped to the duration. */
internal fun shownPosition(np: WidgetNowPlaying, playing: Boolean, now: Long): Long {
    var pos = np.positionMs
    if (playing && np.updatedAt > 0) pos += (now - np.updatedAt).coerceAtLeast(0L)
    if (np.durationMs > 0) pos = pos.coerceAtMost(np.durationMs)
    return pos.coerceAtLeast(0L)
}

internal fun formatClock(ms: Long): String {
    val total = (ms / 1000).coerceAtLeast(0L)
    val h = total / 3600
    val m = (total % 3600) / 60
    val s = total % 60
    return if (h > 0) String.format(java.util.Locale.US, "%d:%02d:%02d", h, m, s)
    else String.format(java.util.Locale.US, "%d:%02d", m, s)
}

// ---------------------------------------------------------------------------
// Native control of the live MediaSession
// ---------------------------------------------------------------------------

/**
 * Sends transport commands to the MediaSession of audio_service's `AudioService` in this process.
 *
 * Why not `ACTION_MEDIA_BUTTON` to `MediaButtonReceiver`: that receiver cold-starts the service
 * (foreground-service start from the background, and a session whose Dart handler is not attached
 * yet drops the key), and PLAY_PAUSE is a blind toggle. Reading the live session instead lets the
 * toggle be directional and lets us refuse (and open the app) when nothing is attached.
 *
 * `AudioService.instance` is package-private, so that one field is read by reflection (the class
 * is kept by proguard-rules.pro); the token is then taken through the typed
 * `MediaBrowserServiceCompat.getSessionToken()` (androidx.media, declared in app/build.gradle at
 * the plugin's version). The widget runs in the app process, so the service instance
 * exists exactly while audio_service is up. The platform [MediaController] is built directly: the
 * compat one needs a Looper, which a widget callback thread does not have.
 *
 * Compatibility layer for an external limit: audio_service exposes neither the service instance
 * nor the token, and hardcodes `AudioService.class` (so no app subclass can publish it). Connecting
 * through MediaBrowserCompat instead would BIND_AUTO_CREATE the service on every render. Impact if
 * the plugin changes the field: [controller] returns null and the buttons fall back to opening the
 * app. test/platform/now_playing_audio_service_contract_test.dart pins the field and the keep rule
 * so a plugin upgrade fails there instead. Remove this when audio_service exposes the token.
 */
internal object NowPlayingControl {
    private const val TAG = "NowPlayingControl"
    private const val SERVICE = "com.ryanheise.audioservice.AudioService"

    private fun controller(context: Context): MediaController? = try {
        val field = Class.forName(SERVICE).getDeclaredField("instance").apply { isAccessible = true }
        // Only the package-private field is read by name. Everything after it is a typed call, so
        // R8 rewrites the call sites along with any rename or inlining (a by-name getMethod on
        // MediaSessionCompat.Token.getToken() broke in release: R8 inlines and drops that method).
        val service = field.get(null) as? MediaBrowserServiceCompat
        val token = service?.sessionToken?.token as? MediaSession.Token
        if (token != null) MediaController(context.applicationContext, token) else null
    } catch (t: Throwable) {
        Log.w(TAG, "no live media session", t)
        null
    }

    private fun PlaybackState?.isAttached(): Boolean =
        this != null && state != PlaybackState.STATE_NONE

    /** True when a media session is up and has published a playback state (Dart handler attached). */
    fun isAvailable(context: Context): Boolean = controller(context)?.playbackState.isAttached()

    /** Runs [cmd]; false = nothing to send it to (caller opens the app instead). */
    fun send(context: Context, cmd: String): Boolean {
        val c = controller(context) ?: return false
        val state = c.playbackState
        if (!state.isAttached()) return false
        val t = c.transportControls
        when (cmd) {
            CMD_TOGGLE -> when (state?.state) {
                PlaybackState.STATE_PLAYING, PlaybackState.STATE_BUFFERING, PlaybackState.STATE_FAST_FORWARDING,
                PlaybackState.STATE_REWINDING -> t.pause()
                else -> t.play()
            }
            CMD_NEXT -> t.skipToNext()
            CMD_PREVIOUS -> t.skipToPrevious()
            else -> return false
        }
        return true
    }
}

class NowPlayingActionCallback : ActionCallback {
    override suspend fun onAction(context: Context, glanceId: GlanceId, parameters: ActionParameters) {
        val cmd = parameters[CMD] ?: return
        if (NowPlayingControl.send(context, cmd)) return
        // The session went away between render and tap (process restarted, playback stopped):
        // fall back to opening the app on the player.
        val link = parameters[LINK] ?: WidgetLinks.OPEN
        try {
            context.startActivity(
                Intent(Intent.ACTION_VIEW, Uri.parse(link))
                    .setClassName(context.packageName, MAIN_ACTIVITY)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
        } catch (t: Throwable) {
            Log.w("NowPlayingControl", "could not open the app from the widget", t)
        }
    }
}

class NowPlayingReceiver : GlanceAppWidgetReceiver() {
    override val glanceAppWidget = NowPlayingWidget()
}
