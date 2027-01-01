package com.baseflow.permissionhandler;

import java.util.HashMap;
import java.util.HashSet;
import java.util.Map;
import java.util.Set;

/**
 * Fushi patch (BUG-7056): the one permission request that is waiting for the system, if any.
 *
 * <p>Android delivers activity / permission results to whatever plugin instance is attached. That
 * is not always the instance that asked: when the process or the activity was recreated while the
 * settings page was open, nothing is pending here. Upstream kept the callback in a bare nullable
 * field and called it for every matching request code, which crashed the app on resume in that
 * case, and answered the same MethodChannel result twice when one request opened several pages.
 *
 * <p>Here a result only counts when this instance is waiting for exactly that request code, and
 * the callback runs once, after every awaited result has arrived. No Android dependency, so it is
 * covered by a JVM test.
 */
final class PendingPermissionRequest {

    private PermissionManager.RequestPermissionsSuccessCallback callback;

    private Map<Integer, Integer> results = new HashMap<>();

    private final Set<Integer> awaitedCodes = new HashSet<>();

    /** Starts a new request, dropping whatever was pending before. */
    void begin(PermissionManager.RequestPermissionsSuccessCallback callback) {
        this.callback = callback;
        this.results = new HashMap<>();
        this.awaitedCodes.clear();
    }

    /** The status per permission group gathered so far. */
    Map<Integer, Integer> results() {
        return results;
    }

    /** Records that a system page was opened whose result arrives under {@code requestCode}. */
    void await(int requestCode) {
        awaitedCodes.add(requestCode);
    }

    boolean isAwaiting(int requestCode) {
        return callback != null && awaitedCodes.contains(requestCode);
    }

    /** Marks the result of {@code requestCode} as received; answers the caller if it was the last. */
    void received(int requestCode) {
        awaitedCodes.remove(requestCode);
        completeIfSettled();
    }

    /** Answers the caller when nothing is outstanding. Runs the callback at most once. */
    void completeIfSettled() {
        if (callback == null || !awaitedCodes.isEmpty()) {
            return;
        }
        final PermissionManager.RequestPermissionsSuccessCallback answered = callback;
        final Map<Integer, Integer> settled = results;
        abandon();
        answered.onSuccess(settled);
    }

    /** Forgets the request without answering (the caller already got an error). */
    void abandon() {
        begin(null);
    }
}
