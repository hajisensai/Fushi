package app.fushi.reader;

import java.util.function.Consumer;

/**
 * 只由截屏线程持有的最新有效帧。acquireLatestImage 会一次取走队列里的多帧，
 * 后续已经排队的通知可能取不到帧。只有拿到替代帧，才交还手里的帧。
 *
 * <p>定格之后（{@link #stop}）到达的帧不要，但仍要交还：保持截屏会话时下一次截屏用的
 * 是同一个 ImageReader，没交还的帧占着它仅有的几个槽，占满后系统不再出帧，下一次只能
 * 等到超时（BUG-7062）。
 */
final class ScreenOcrFrameSlot<T> {
    private final Consumer<T> release;
    private T current;
    private boolean accepting = true;

    ScreenOcrFrameSlot(Consumer<T> release) {
        this.release = release;
    }

    boolean offer(T next) {
        if (next == null) return false;
        if (!accepting) {
            release.accept(next);
            return false;
        }
        clear();
        current = next;
        return true;
    }

    /** 开始取一次新的帧：上一次留下的交还。 */
    void start() {
        clear();
        accepting = true;
    }

    /** 定格：手里的帧留着，之后到达的一律直接交还。已经定格过时返回 false。 */
    boolean stop() {
        if (!accepting) return false;
        accepting = false;
        return true;
    }

    T current() {
        return current;
    }

    void clear() {
        T previous = current;
        current = null;
        if (previous != null) release.accept(previous);
    }
}
