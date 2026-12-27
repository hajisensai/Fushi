/*
 * BUG-6483: open (and close) the same local MPD from several threads at once,
 * the way the player and an in-process ffprobe do on Android / iOS.
 *
 * Linked with -Wl,--wrap=xmlCleanupParser: the process-wide libxml2 teardown
 * must never be called by a demuxer. The wrapper still performs the real
 * teardown, so an unpatched build also gets to show its crash; the count makes
 * the verdict deterministic on C libraries that tolerate destroyed locks.
 *
 * Usage: dash_concurrent_open_smoke <manifest.mpd> [threads] [opens-per-thread]
 */
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>

#include "libavformat/avformat.h"

void __real_xmlCleanupParser(void);
void __wrap_xmlCleanupParser(void);

static atomic_int teardowns;
static atomic_int opened;
static atomic_int failed;
static const char *manifest;
static int opens_per_thread = 200;

void __wrap_xmlCleanupParser(void)
{
    atomic_fetch_add(&teardowns, 1);
    __real_xmlCleanupParser();
}

static void *worker(void *arg)
{
    (void)arg;
    for (int i = 0; i < opens_per_thread; i++) {
        AVFormatContext *ctx = NULL;
        int ret = avformat_open_input(&ctx, manifest, NULL, NULL);
        if (ret < 0) {
            if (!atomic_fetch_add(&failed, 1))
                fprintf(stderr, "open failed: %s\n", av_err2str(ret));
            continue;
        }
        atomic_fetch_add(&opened, 1);
        avformat_close_input(&ctx);
    }
    return NULL;
}

int main(int argc, char **argv)
{
    int threads = argc > 2 ? atoi(argv[2]) : 8;
    pthread_t ids[64];

    if (argc < 2 || threads < 1 || threads > 64) {
        fprintf(stderr, "usage: %s <manifest.mpd> [threads] [opens]\n", argv[0]);
        return 2;
    }
    manifest = argv[1];
    if (argc > 3)
        opens_per_thread = atoi(argv[3]);
    av_log_set_level(AV_LOG_FATAL);

    for (int i = 0; i < threads; i++)
        if (pthread_create(&ids[i], NULL, worker, NULL))
            return 2;
    for (int i = 0; i < threads; i++)
        pthread_join(ids[i], NULL);

    printf("dash_concurrent_open_smoke: opened=%d failed=%d xmlCleanupParser=%d\n",
           atomic_load(&opened), atomic_load(&failed), atomic_load(&teardowns));
    return atomic_load(&failed) || atomic_load(&teardowns) ||
           atomic_load(&opened) != threads * opens_per_thread;
}
