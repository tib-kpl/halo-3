#include "platform_android.h"
#include "config_host.h"
#include "../online/live_android.h"
#include "../kernel/storage_host.h"
#include "port_config.h"
#include "port_runtime.h"
#include "port_window.h"

#include <android/asset_manager.h>
#include <android/asset_manager_jni.h>
#include <stdbool.h>
#include <android/log.h>
#include <android_native_app_glue.h>
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/system_properties.h>
#include <unistd.h>

int PORT_MS_ABI main(void);

static const char *g_files_directory;
static const char *g_content_directory;
static AAssetManager *g_assets;
static int g_started;

const char *port_android_files_directory(void) { return g_files_directory; }
const char *port_android_content_directory(void) { return g_content_directory; }

unsigned int port_android_read_asset(const char *name, void *buffer, unsigned int capacity)
{
    AAsset *asset = AAssetManager_open(g_assets, name, AASSET_MODE_BUFFER);
    if (!asset)
        return 0;
    const off64_t length = AAsset_getLength64(asset);
    const int read = length > 0 && length <= capacity ? AAsset_read(asset, buffer, (size_t)length) : 0;
    AAsset_close(asset);
    return read > 0 && read == length ? (unsigned int)read : 0;
}

int port_gpu_prewarm_pack(const char *pack, const char *cache_file, uint64_t stamp,
                                   bool (*progress)(void *, unsigned, unsigned), void *context);
int port_gpu_prewarm_pack_chunk(const char *pack, const char *cache_file, uint64_t stamp,
                                uint32_t chunk_begin, uint32_t chunk_size,
                                uint32_t prior_built, uint32_t prior_failures,
                                uint32_t *out_next, uint32_t *out_total,
                                uint32_t *out_built, uint32_t *out_failures,
                                bool (*progress)(void *, unsigned, unsigned), void *context);
const char *port_gpu_prewarm_last_error(void);

struct launcher_callback {
    JNIEnv *env;
    jobject listener;
    jmethodID method;
    bool canceled;
};

static bool launcher_progress(void *context, unsigned done, unsigned total)
{
    struct launcher_callback *cb = context;
    bool keep_going = (*cb->env)->CallBooleanMethod(cb->env, cb->listener, cb->method, (jint)done, (jint)total) &&
                      !(*cb->env)->ExceptionCheck(cb->env);
    if (!keep_going) cb->canceled = true;
    return keep_going;
}

// Called on the launcher's single file worker. The game owns separate globals in its :game process.
JNIEXPORT jint JNICALL Java_io_github_summers_1aaron_halo3_PipelinePrewarm_compile(
    JNIEnv *env, jclass type, jobject assets, jstring pack, jstring data, jstring content, jlong stamp, jobject listener)
{
    (void)type;
    jclass cls = (*env)->GetObjectClass(env, listener);
    struct launcher_callback cb = { env, listener, cls ? (*env)->GetMethodID(env, cls, "progress", "(II)Z") : NULL, false };
    if (!cb.method) return 0;
    const char *path = (*env)->GetStringUTFChars(env, pack, NULL);
    if (!path) return 0;
    g_files_directory = (*env)->GetStringUTFChars(env, data, NULL);
    if (g_files_directory) g_content_directory = (*env)->GetStringUTFChars(env, content, NULL);
    int result = 0;
    if (g_content_directory) {
        g_assets = AAssetManager_fromJava(env, assets);
        if (g_assets) result = port_gpu_prewarm_pack(path, NULL, (uint64_t)stamp, launcher_progress, &cb);
        g_assets = NULL;
        (*env)->ReleaseStringUTFChars(env, content, g_content_directory);
        g_content_directory = NULL;
    }
    if (g_files_directory) (*env)->ReleaseStringUTFChars(env, data, g_files_directory);
    g_files_directory = NULL;
    (*env)->ReleaseStringUTFChars(env, pack, path);
    if (result == 0 && !cb.canceled && !(*env)->ExceptionCheck(env)) {
        const char *detail = port_gpu_prewarm_last_error();
        if (detail && *detail)
            (*env)->ThrowNew(env, (*env)->FindClass(env, "java/io/IOException"), detail);
    }
    return result;
}

// Single-chunk prewarm called inside the isolated :prewarm process.
// out[0]=nextBegin, out[1]=total, out[2]=built, out[3]=failures.
// Returns: 0=error/canceled, 1=finished, 2=empty, 3=more chunks remain.
JNIEXPORT jint JNICALL Java_io_github_summers_1aaron_halo3_PipelinePrewarm_compileChunk(
    JNIEnv *env, jclass type, jobject assets, jstring pack, jstring data, jstring content, jlong stamp,
    jint chunk_begin, jint chunk_size, jint prior_built, jint prior_failures, jintArray out, jobject listener)
{
    (void)type;
    jclass cls = (*env)->GetObjectClass(env, listener);
    struct launcher_callback cb = { env, listener, cls ? (*env)->GetMethodID(env, cls, "progress", "(II)Z") : NULL, false };
    if (!cb.method) return 0;
    const char *path = (*env)->GetStringUTFChars(env, pack, NULL);
    if (!path) return 0;
    g_files_directory = (*env)->GetStringUTFChars(env, data, NULL);
    if (g_files_directory) g_content_directory = (*env)->GetStringUTFChars(env, content, NULL);
    int result = 0;
    uint32_t next_begin = (uint32_t)chunk_begin, total = 0, built = 0, failures = 0;
    if (g_content_directory) {
        g_assets = AAssetManager_fromJava(env, assets);
        if (g_assets)
            result = port_gpu_prewarm_pack_chunk(
                path, NULL, (uint64_t)stamp,
                (uint32_t)chunk_begin, (uint32_t)chunk_size,
                (uint32_t)prior_built, (uint32_t)prior_failures,
                &next_begin, &total, &built, &failures,
                launcher_progress, &cb);
        g_assets = NULL;
        (*env)->ReleaseStringUTFChars(env, content, g_content_directory);
        g_content_directory = NULL;
    }
    if (g_files_directory) (*env)->ReleaseStringUTFChars(env, data, g_files_directory);
    g_files_directory = NULL;
    (*env)->ReleaseStringUTFChars(env, pack, path);
    if (out && (*env)->GetArrayLength(env, out) >= 4) {
        jint vals[4] = { (jint)next_begin, (jint)total, (jint)built, (jint)failures };
        (*env)->SetIntArrayRegion(env, out, 0, 4, vals);
    }
    if (result == 0 && !cb.canceled && !(*env)->ExceptionCheck(env)) {
        const char *detail = port_gpu_prewarm_last_error();
        if (detail && *detail)
            (*env)->ThrowNew(env, (*env)->FindClass(env, "java/io/IOException"), detail);
    }
    return result;
}

#define PORT_ANDROID_LOG_MAX_BYTES (16u * 1024u * 1024u)

static int g_log_fd = -1;
static size_t g_log_bytes;

static void write_log_fd(int fd, const char *text, size_t len)
{
    size_t done = 0;
    while (done < len) {
        ssize_t n = write(fd, text + done, len - done);
        if (n < 0) {
            if (errno == EINTR) continue;
            break;
        }
        if (n == 0) break;
        done += (size_t)n;
    }
}

static void open_log_file(void)
{
    const char *dir = getenv("HALO3_DATA");
    if (!dir || !*dir) dir = g_files_directory;
    if (!dir || !*dir) return;
    char path[1024], prev[1024];
    int n1 = snprintf(path, sizeof(path), "%s/halo3.log", dir);
    int n2 = snprintf(prev, sizeof(prev), "%s/halo3.prev.log", dir);
    if (n1 <= 0 || (size_t)n1 >= sizeof(path) || n2 <= 0 || (size_t)n2 >= sizeof(prev))
        return;
    struct stat st;
    if (stat(path, &st) == 0 && st.st_size > 0)
        (void)rename(path, prev);
    int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC | O_APPEND | O_CLOEXEC, 0644);
    if (fd < 0) return;
    __atomic_store_n(&g_log_bytes, 0, __ATOMIC_RELAXED);
    __atomic_store_n(&g_log_fd, fd, __ATOMIC_RELEASE);
    char model[PROP_VALUE_MAX] = {0};
    char release[PROP_VALUE_MAX] = {0};
    char sdk[PROP_VALUE_MAX] = {0};
    __system_property_get("ro.product.model", model);
    __system_property_get("ro.build.version.release", release);
    __system_property_get("ro.build.version.sdk", sdk);
    char header[256];
    int hn = snprintf(header, sizeof(header), "port: Android session start (device=%s, Android=%s, API=%s)\n",
                      model[0] ? model : "unknown", release[0] ? release : "?", sdk[0] ? sdk : "?");
    if (hn > 0 && (size_t)hn < sizeof(header)) {
        write_log_fd(fd, header, (size_t)hn);
        __atomic_fetch_add(&g_log_bytes, (size_t)hn, __ATOMIC_RELAXED);
    }
}

void PORT_MS_ABI port_write_error(const char *text)
{
    if (!text || !*text) return;
    __android_log_write(ANDROID_LOG_INFO, "Halo3", text);
    // Async-signal-safe tee into halo3.log so crash dumps (crash_linux.c) are captured too.
    int fd = __atomic_load_n(&g_log_fd, __ATOMIC_ACQUIRE);
    if (fd >= 0) {
        size_t len = 0;
        while (text[len]) len++;
        size_t prev = __atomic_fetch_add(&g_log_bytes, len, __ATOMIC_RELAXED);
        if (prev < PORT_ANDROID_LOG_MAX_BYTES)
            write_log_fd(fd, text, len);
    }
}

void PORT_MS_ABI port_exit(int code)
{
    if (code == 0) port_android_window_end();
    _exit(code);
}

void PORT_MS_ABI port_run_atexit(void) {}

static void import_debug_property(const char *property, const char *variable)
{
    char value[PROP_VALUE_MAX];
    if (__system_property_get(property, value) > 0)
        setenv(variable, value, 0);
}

static void *run_game(void *unused)
{
    (void)unused;
    import_debug_property("debug.halo3.frame_stats", "HALO3_FRAME_STATS");
    import_debug_property("debug.halo3.frame_trace", "HALO3_FRAME_TRACE");
    import_debug_property("debug.halo3.gpu_pass_trace", "HALO3_GPU_PASS_TRACE");
    import_debug_property("debug.halo3.no_bc", "HALO3_VULKAN_NO_BC");
    import_debug_property("debug.halo3.live_log", "HALO3_LIVE_LOG");
#ifdef HALO3_ANDROID_SIM
    import_debug_property("debug.halo3.scenario", "HALO3_SCENARIO");
    import_debug_property("debug.halo3.campaign_bot", "HALO3_CAMPAIGN_BOT");
    import_debug_property("debug.halo3.probe_map", "HALO3_PROBE_MAP");
    import_debug_property("debug.halo3.probe_insertion", "HALO3_PROBE_INSERTION");
    import_debug_property("debug.halo3.skip_intro", "HALO3_SKIP_INTRO");
#endif
    port_config_init();
    port_android_adpf_register_thread();
    port_write_error("port: entering Android game main\n");
    const int result = main();
    port_android_window_end();
    port_exit_flush();
    exit(result);
}

static int32_t input_event(struct android_app *app, AInputEvent *event)
{
    (void)app;
    return port_android_input(event);
}

static void read_display_mode(ANativeActivity *activity);

static void app_command(struct android_app *app, int32_t command)
{
    switch (command) {
    case APP_CMD_INIT_WINDOW:
        // Storage may be unmounted between the launcher's readiness check and the first window.
        if (!g_content_directory || access(g_content_directory, R_OK) != 0) {
            port_write_error("port: Android game storage is unavailable\n");
            ANativeActivity_finish(app->activity);
            break;
        }
        read_display_mode(app->activity);
        port_android_window_set(app->window);
        if (!g_started) {
            // Bionic defaults secondary pthreads to a 1 MiB stack, while the game's BSP/visibility/lighting
            // call chains have 120-272 KiB frames on ARM64. Match Linux/macOS with an 8 MiB stack.
            pthread_t thread;
            pthread_attr_t attr;
            pthread_attr_init(&attr);
            pthread_attr_setstacksize(&attr, 8u * 1024u * 1024u);
            const int failed = pthread_create(&thread, &attr, run_game, 0);
            pthread_attr_destroy(&attr);
            if (failed != 0) {
                port_write_error("port: cannot start Android game thread\n");
                port_window_close();
                ANativeActivity_finish(app->activity);
                break;
            }
            pthread_detach(thread);
            g_started = 1;
        }
        break;
    case APP_CMD_CONFIG_CHANGED:
        read_display_mode(app->activity);
        port_android_window_resize();
        break;
    case APP_CMD_WINDOW_RESIZED:
    case APP_CMD_CONTENT_RECT_CHANGED:
        port_android_window_resize();
        break;
    case APP_CMD_GAINED_FOCUS:
        port_android_window_focus(1);
        break;
    case APP_CMD_RESUME:
        port_android_window_resumed(1);
        break;
    case APP_CMD_PAUSE:
        port_android_window_resumed(0);
        break;
    case APP_CMD_LOST_FOCUS:
        port_android_window_focus(0);
        break;
    case APP_CMD_TERM_WINDOW:
        port_android_window_terminate();
        break;
    case APP_CMD_DESTROY:
        port_android_window_end();
        break;
    case APP_CMD_LOW_MEMORY: {
        extern void port_vk_request_trim_memory(void);
        port_vk_request_trim_memory();
        break;
    }
    default:
        break;
    }
}

static uint64_t g_physical_mode;
static pthread_mutex_t g_activity_lock = PTHREAD_MUTEX_INITIALIZER;
static ANativeActivity *g_native_activity;

void port_android_update_display_fps(unsigned long fps_cap)
{
    pthread_mutex_lock(&g_activity_lock);
    ANativeActivity *activity = g_native_activity;
    if (!activity || !activity->vm || !activity->clazz) {
        pthread_mutex_unlock(&g_activity_lock);
        return;
    }
    JNIEnv *env = NULL;
    jint status = (*activity->vm)->GetEnv(activity->vm, (void **)&env, JNI_VERSION_1_6);
    if (status == JNI_EDETACHED) {
        if ((*activity->vm)->AttachCurrentThread(activity->vm, &env, NULL) != JNI_OK) {
            pthread_mutex_unlock(&g_activity_lock);
            return;
        }
    } else if (status != JNI_OK) {
        pthread_mutex_unlock(&g_activity_lock);
        return;
    }
    jclass cls = (*env)->GetObjectClass(env, activity->clazz);
    jmethodID method = cls ? (*env)->GetMethodID(env, cls, "updateTargetFpsCap", "(I)V") : NULL;
    if (method)
        (*env)->CallVoidMethod(env, activity->clazz, method, (jint)fps_cap);
    if ((*env)->ExceptionCheck(env)) (*env)->ExceptionClear(env);
    if (cls) (*env)->DeleteLocalRef(env, cls);
    if (status == JNI_EDETACHED) (*activity->vm)->DetachCurrentThread(activity->vm);
    pthread_mutex_unlock(&g_activity_lock);
}

static void read_display_mode(ANativeActivity *activity)
{
    JNIEnv *env = NULL;
    jint status = (*activity->vm)->GetEnv(activity->vm, (void **)&env, JNI_VERSION_1_6);
    if (status == JNI_EDETACHED) {
        if ((*activity->vm)->AttachCurrentThread(activity->vm, &env, NULL) != JNI_OK) return;
    } else if (status != JNI_OK) return;
    jclass cls = (*env)->GetObjectClass(env, activity->clazz);
    jmethodID method = cls ? (*env)->GetMethodID(env, cls, "physicalDisplaySize", "()J") : NULL;
    jlong size = method ? (*env)->CallLongMethod(env, activity->clazz, method) : 0;
    if ((*env)->ExceptionCheck(env)) (*env)->ExceptionClear(env);
    else __atomic_store_n(&g_physical_mode, (uint64_t)size, __ATOMIC_RELEASE);
    if (cls) (*env)->DeleteLocalRef(env, cls);
    if (status == JNI_EDETACHED) (*activity->vm)->DetachCurrentThread(activity->vm);
}

void port_config_host_display_mode(port_display_mode *mode)
{
    uint64_t size = __atomic_load_n(&g_physical_mode, __ATOMIC_ACQUIRE);
    mode->width = (unsigned)(size >> 32);
    mode->height = (unsigned)size;
    mode->hz = 0;
    if (!mode->width || !mode->height) port_window_extent(&mode->width, &mode->height, 0);
}

void android_main(struct android_app *app)
{
    g_files_directory = app->activity->internalDataPath;
    g_content_directory = app->activity->externalDataPath;
    g_assets = app->activity->assetManager;
    open_log_file();
    port_install_crash_handler();
    port_protect_poisoned_data();
    pthread_mutex_lock(&g_activity_lock);
    g_native_activity = app->activity;
    pthread_mutex_unlock(&g_activity_lock);
    live_android_init(app->activity);
    app->onAppCmd = app_command;
    app->onInputEvent = input_event;
    while (!app->destroyRequested) {
        struct android_poll_source *source = 0;
        int result = ALooper_pollOnce(-1, 0, 0, (void **)&source);
        if (source)
            source->process(app, source);
        if (result == ALOOPER_POLL_ERROR)
            break;
    }
    pthread_mutex_lock(&g_activity_lock);
    g_native_activity = NULL;
    pthread_mutex_unlock(&g_activity_lock);
    if (!app->destroyRequested) port_android_window_end();
    if (g_started) {
        // The frame pump flushes game state and shuts the device down on quit.
        // Bound the framework's destroy callback if the title is stalled in I/O.
        sleep(2);
        _exit(0);
    }
}
