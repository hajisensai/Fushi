package com.arthenica.ffmpegkit;

import java.util.List;

/**
 * Fushi's FFmpegKitNext adapter (BUG-6290). The vendored AAR appends to logs
 * before invoking the session callback. Compact the actual list under its own
 * monitor, not a copy returned by getLogs() nor a string already joined by
 * getAllLogsAsString(). The package is intentional: logs/logsLock are protected.
 *
 * Only ffmpeg processing jobs have diagnostic windows. ffprobe has a separate
 * factory. ffmpeg query tables and input-only probes return their logs as data.
 */
public final class FushiSessionLogWindow {
    static final int MAX_CHARS = 256 * 1024;
    static final int MAX_RECORDS = 2048;
    private final boolean processing;
    private int accounted;
    private int chars;

    public FushiSessionLogWindow(String[] args) {
        boolean inputWithOutput = false;
        for (int i = 0; i < args.length; i++) {
            if ("-i".equals(args[i])) {
                inputWithOutput = i + 2 < args.length;
                i++;
            }
        }
        processing = inputWithOutput;
    }

    public void afterAppend(Log log) {
        if (!processing) return;
        Session session = FFmpegKitConfig.getSession(log.getSessionId());
        if (!(session instanceof FFmpegSession)) return;
        AbstractSession owner = (AbstractSession) session;
        synchronized (owner.logsLock) {
            compact(owner.logs);
        }
    }

    // Several producer threads can append before the first callback. Charge
    // every new record exactly once, in the order stored by the session.
    void compact(List<Log> logs) {
        if (!processing) return;
        while (accounted < logs.size()) {
            chars += logs.get(accounted++).getMessage().length();
        }
        if (chars <= MAX_CHARS && accounted <= MAX_RECORDS) return;

        // Keep input/stream metadata and the most recent diagnostics (including
        // the final loudness report). Drop in chunks to avoid shifting per line.
        int head = 0;
        int tail = logs.size();
        int kept = 0;
        while (head < logs.size() && head < MAX_RECORDS / 4) {
            int n = logs.get(head).getMessage().length();
            if (kept + n > MAX_CHARS / 4) break;
            kept += n;
            head++;
        }
        int end = tail;
        while (end - tail < MAX_RECORDS / 4 && tail > head) {
            int n = logs.get(tail - 1).getMessage().length();
            if (kept + n > MAX_CHARS / 2) break;
            kept += n;
            tail--;
        }
        long id = logs.get(0).getSessionId();
        logs.subList(head, tail).clear();
        String gap = "\n[FFmpeg diagnostics omitted]\n";
        logs.add(head, new Log(id, Level.AV_LOG_INFO, gap));
        accounted = logs.size();
        chars = kept + gap.length();
    }
}
