// Hook shared library (libhalo3_vk_hook.so) loaded with RTLD_GLOBAL into an isolated
// linker namespace before a unique instance of /system/lib64/libvulkan.so. Intercepts
// Android's Vulkan HAL loading calls (android_dlopen_ext, android_load_sphal_library,
// dlopen) for "vulkan.*.so" and redirects them to a user-selected custom driver (.so)
// inside a dedicated driver linker namespace.
#define _GNU_SOURCE
#include <android/dlext.h>
#include <android/log.h>
#include <dlfcn.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#define HOOK_EXPORT __attribute__((visibility("default")))
#define HOOK_LOG_TAG "Halo3VkHook"

#define HALO3_NS_TYPE_ISOLATED 1ULL
#define HALO3_NS_TYPE_SHARED 2ULL

typedef void *(*pfn_loader_dlopen)(const char *filename, int flags, const void *caller_addr);
typedef void *(*pfn_loader_dlopen_ext)(const char *filename, int flags,
                                       const android_dlextinfo *extinfo, const void *caller_addr);
typedef struct android_namespace_t *(*pfn_loader_create_ns)(
    const char *name, const char *ld_library_path, const char *default_library_path,
    uint64_t type, const char *permitted_when_isolated_path,
    struct android_namespace_t *parent, const void *caller_addr);
typedef struct android_namespace_t *(*pfn_create_ns_6)(
    const char *name, const char *ld_library_path, const char *default_library_path,
    uint64_t type, const char *permitted_when_isolated_path,
    struct android_namespace_t *parent);
typedef bool (*pfn_link_ns)(struct android_namespace_t *from, struct android_namespace_t *to,
                            const char *shared_libs_sonames);
typedef bool (*pfn_link_ns_all)(struct android_namespace_t *from, struct android_namespace_t *to);
typedef struct android_namespace_t *(*pfn_get_exported_ns)(const char *name);
typedef void *(*pfn_load_sphal_library)(const char *name, int flag);

typedef struct halo3_vk_hook_config {
    const char *driver_dir;
    const char *driver_lib;
    const char *redirect_dir;
    pfn_loader_dlopen loader_dlopen;
    pfn_loader_dlopen_ext loader_dlopen_ext;
    pfn_loader_create_ns loader_create_ns;
    pfn_create_ns_6 create_ns_6;
    pfn_link_ns link_ns;
    pfn_link_ns_all link_ns_all;
    pfn_get_exported_ns get_exported_ns;
    const void *sys_caller_addr;
} halo3_vk_hook_config;

static pthread_mutex_t g_hook_lock = PTHREAD_MUTEX_INITIALIZER;
static char g_driver_dir[1024];
static char g_driver_lib[256];
static char g_redirect_dir[1024];
static char g_last_error[512];
static pfn_loader_dlopen g_loader_dlopen;
static pfn_loader_dlopen_ext g_loader_dlopen_ext;
static pfn_loader_create_ns g_loader_create_ns;
static pfn_create_ns_6 g_create_ns_6;
static pfn_link_ns g_link_ns;
static pfn_link_ns_all g_link_ns_all;
static pfn_get_exported_ns g_get_exported_ns;
static pfn_load_sphal_library g_real_load_sphal;
static const void *g_sys_caller_addr;
static int g_intercepted;
static int g_loaded;
static unsigned g_ns_counter;

static void copy_str(char *dst, size_t cap, const char *src)
{
    if (!dst || cap == 0) return;
    if (!src) {
        dst[0] = '\0';
        return;
    }
    size_t len = strlen(src);
    if (len >= cap) len = cap - 1;
    memcpy(dst, src, len);
    dst[len] = '\0';
}

static bool is_vulkan_hal_name(const char *path)
{
    if (!path || !*path) return false;
    const char *base = strrchr(path, '/');
    base = base ? base + 1 : path;
    return strncmp(base, "vulkan.", 7) == 0;
}

static struct android_namespace_t *create_driver_namespace_locked(const char *driver_dir)
{
    struct android_namespace_t *sphal_ns =
        g_get_exported_ns ? g_get_exported_ns("sphal") : NULL;
    struct android_namespace_t *default_ns =
        g_get_exported_ns ? g_get_exported_ns("default") : NULL;
    struct android_namespace_t *parent_ns = sphal_ns ? sphal_ns : default_ns;

    char ns_name[64];
    snprintf(ns_name, sizeof(ns_name), "halo3-vk-drv-%u", ++g_ns_counter);

    struct android_namespace_t *ns = NULL;
    if (g_loader_create_ns) {
        ns = g_loader_create_ns(ns_name, driver_dir, driver_dir,
                                HALO3_NS_TYPE_SHARED, driver_dir,
                                parent_ns, g_sys_caller_addr);
    } else if (g_create_ns_6) {
        ns = g_create_ns_6(ns_name, driver_dir, driver_dir,
                           HALO3_NS_TYPE_SHARED, driver_dir, parent_ns);
    }
    if (!ns) return NULL;

    // Ensure platform system libraries (libnativewindow, liblog, libc, libz, libandroid, etc.)
    // are always visible to the custom driver even when sphal is the parent namespace.
    if (default_ns && default_ns != parent_ns) {
        bool linked = false;
        if (g_link_ns_all)
            linked = g_link_ns_all(ns, default_ns);
        if (!linked && g_link_ns) {
            g_link_ns(ns, default_ns,
                      "libc.so:libm.so:libdl.so:liblog.so:libz.so:libandroid.so:"
                      "libnativewindow.so:libsync.so:libhardware.so:libvndksupport.so:"
                      "libcutils.so:libutils.so:libbase.so:libdmabufheap.so:libion.so");
        }
    }
    if (sphal_ns && sphal_ns != parent_ns) {
        if (g_link_ns_all)
            g_link_ns_all(ns, sphal_ns);
    }
    return ns;
}

static void *load_custom_driver(const char *requested, int flag)
{
    pthread_mutex_lock(&g_hook_lock);
    g_intercepted = 1;
    g_loaded = 0;
    g_last_error[0] = '\0';

    char driver_dir[sizeof(g_driver_dir)];
    char driver_lib[sizeof(g_driver_lib)];
    copy_str(driver_dir, sizeof(driver_dir), g_driver_dir);
    copy_str(driver_lib, sizeof(driver_lib), g_driver_lib);

    if (!driver_dir[0] || !driver_lib[0] || !g_loader_dlopen_ext) {
        copy_str(g_last_error, sizeof(g_last_error), "Custom driver hook not configured.");
        pthread_mutex_unlock(&g_hook_lock);
        return NULL;
    }

    struct android_namespace_t *driver_ns = create_driver_namespace_locked(driver_dir);
    pfn_loader_dlopen_ext fn_ext = g_loader_dlopen_ext;
    const void *caller = g_sys_caller_addr;
    pthread_mutex_unlock(&g_hook_lock);

    if (!driver_ns) {
        const char *err = dlerror();
        pthread_mutex_lock(&g_hook_lock);
        copy_str(g_last_error, sizeof(g_last_error),
                 err && *err ? err : "Could not create isolated linker namespace for driver.");
        pthread_mutex_unlock(&g_hook_lock);
        __android_log_print(ANDROID_LOG_ERROR, HOOK_LOG_TAG,
                            "Failed to create driver namespace for '%s' (requested '%s'): %s",
                            driver_lib, requested ? requested : "", err ? err : "unknown");
        return NULL;
    }

    android_dlextinfo ext;
    memset(&ext, 0, sizeof(ext));
    ext.flags = ANDROID_DLEXT_USE_NAMESPACE;
    ext.library_namespace = driver_ns;

    int open_flags = (flag & ~(RTLD_GLOBAL)) | RTLD_LOCAL;
    if ((open_flags & (RTLD_NOW | RTLD_LAZY)) == 0)
        open_flags |= RTLD_NOW;

    // Clear stale dlerror before loading.
    (void)dlerror();
    void *handle = fn_ext(driver_lib, open_flags, &ext, caller);
    if (!handle) {
        char full_path[1300];
        snprintf(full_path, sizeof(full_path), "%s/%s", driver_dir, driver_lib);
        handle = fn_ext(full_path, open_flags, &ext, caller);
    }

    if (!handle) {
        const char *err = dlerror();
        pthread_mutex_lock(&g_hook_lock);
        copy_str(g_last_error, sizeof(g_last_error),
                 err && *err ? err : "dlopen failed for custom Vulkan driver.");
        g_loaded = 0;
        pthread_mutex_unlock(&g_hook_lock);
        __android_log_print(ANDROID_LOG_ERROR, HOOK_LOG_TAG,
                            "Failed to load custom driver '%s/%s': %s",
                            driver_dir, driver_lib, err ? err : "unknown");
        return NULL;
    }

    pthread_mutex_lock(&g_hook_lock);
    g_loaded = 1;
    g_last_error[0] = '\0';
    pthread_mutex_unlock(&g_hook_lock);
    __android_log_print(ANDROID_LOG_INFO, HOOK_LOG_TAG,
                        "Loaded custom Vulkan HAL '%s/%s' (intercepted '%s')",
                        driver_dir, driver_lib, requested ? requested : "");
    return handle;
}

HOOK_EXPORT void halo3_vk_hook_init(const halo3_vk_hook_config *cfg)
{
    if (!cfg) return;
    pthread_mutex_lock(&g_hook_lock);
    copy_str(g_driver_dir, sizeof(g_driver_dir), cfg->driver_dir);
    copy_str(g_driver_lib, sizeof(g_driver_lib), cfg->driver_lib);
    copy_str(g_redirect_dir, sizeof(g_redirect_dir), cfg->redirect_dir);
    g_loader_dlopen = cfg->loader_dlopen;
    g_loader_dlopen_ext = cfg->loader_dlopen_ext;
    g_loader_create_ns = cfg->loader_create_ns;
    g_create_ns_6 = cfg->create_ns_6;
    g_link_ns = cfg->link_ns;
    g_link_ns_all = cfg->link_ns_all;
    g_get_exported_ns = cfg->get_exported_ns;
    g_sys_caller_addr = cfg->sys_caller_addr;
    g_intercepted = 0;
    g_loaded = 0;
    g_last_error[0] = '\0';
    pthread_mutex_unlock(&g_hook_lock);
}

HOOK_EXPORT void halo3_vk_hook_get_status(int *out_intercepted, int *out_loaded,
                                          char *err_buf, size_t err_cap)
{
    pthread_mutex_lock(&g_hook_lock);
    if (out_intercepted) *out_intercepted = g_intercepted;
    if (out_loaded) *out_loaded = g_loaded;
    if (err_buf && err_cap > 0) copy_str(err_buf, err_cap, g_last_error);
    pthread_mutex_unlock(&g_hook_lock);
}

HOOK_EXPORT void *android_dlopen_ext(const char *filename, int flag,
                                     const android_dlextinfo *extinfo)
{
    if (is_vulkan_hal_name(filename))
        return load_custom_driver(filename, flag);
    pfn_loader_dlopen_ext fn = g_loader_dlopen_ext;
    if (fn)
        return fn(filename, flag, extinfo, __builtin_return_address(0));
    return NULL;
}

HOOK_EXPORT void *dlopen(const char *filename, int flag)
{
    if (is_vulkan_hal_name(filename))
        return load_custom_driver(filename, flag);
    pfn_loader_dlopen fn = g_loader_dlopen;
    if (fn)
        return fn(filename, flag, __builtin_return_address(0));
    return NULL;
}

HOOK_EXPORT void *android_load_sphal_library(const char *name, int flag)
{
    if (is_vulkan_hal_name(name))
        return load_custom_driver(name, flag);

    pthread_mutex_lock(&g_hook_lock);
    pfn_load_sphal_library real_fn = g_real_load_sphal;
    if (!real_fn && g_loader_dlopen && g_sys_caller_addr) {
        void *vndk = g_loader_dlopen("libvndksupport.so", RTLD_NOW | RTLD_LOCAL, g_sys_caller_addr);
        if (vndk) {
            real_fn = (pfn_load_sphal_library)dlsym(vndk, "android_load_sphal_library");
            g_real_load_sphal = real_fn;
        }
    }
    pthread_mutex_unlock(&g_hook_lock);

    if (real_fn)
        return real_fn(name, flag);
    return NULL;
}
