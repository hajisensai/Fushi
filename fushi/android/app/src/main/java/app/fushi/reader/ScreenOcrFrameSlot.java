package app.fushi.reader;

import java.util.function.Consumer;

/**
 * 只由截屏线程持有的最新有效帧。acquireLatestImage 会一次取走队列里的多帧，
 * 后续已经排队的通知可能取不到帧。只有拿到替代帧，才交还手里的帧。
 */
final class ScreenOcrFrameSlot<T> {
    private final Consumer<T> release;
    private T current;

    ScreenOcrFrameSlot(Consumer<T> release) {
        this.release = release;
    }

    boolean offer(T next) {
        if (next == null) return false;
        clear();
        current = next;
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
