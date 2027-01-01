// Android rootless custom Vulkan driver loader (AdrenoTools-compatible .zip packages).
//
// When no custom driver is configured (System Default), this delegates directly to
// dlopen("libvulkan.so", RTLD_NOW | RTLD_LOCAL) with zero overhead or linker tricks.
//
// When a custom driver is configured in <filesDir>/gpu_drivers/active.conf (or env),
// this creates an isolated Bionic linker namespace, loads libhalo3_vk_hook.so with
// RTLD_GLOBAL, patches a unique DT_SONAME copy of /system/lib64/libvulkan.so into an
// anonymous memfd (with temp-file fallback on older kernels), opens it via
// android_dlopen_ext, and verifies that the custom Vulkan HAL loaded cleanly. Any
// failure logs a diagnostic, records last_fallback.txt for the launcher, and falls
// back seamlessly to System Default libvulkan.so.
#define _GNU_SOURCE
#include "vulkan_driver_android.h"

#include <android/dlext.h>
#include <android/log.h>
#include <dlfcn.h>
#include <elf.h>
#include <errno.h>
#include <fcntl.h>
#include <link.h>
#include <linux/memfd.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <unistd.h>

#define VK_DRV_TAG "Halo3"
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

typedef void (*pfn_hook_init)(const halo3_vk_hook_config *cfg);
typedef void (*pfn_hook_get_status)(int *out_intercepted, int *out_loaded,
                                    char *err_buf, size_t err_cap);

typedef void *(*pfn_vk_get_instance_proc_addr)(void *instance, const char *name);
typedef int32_t (*pfn_vk_enum_instance_exts)(const char *layer, uint32_t *count, void *props);

typedef struct linker_api {
    int resolved;
    pfn_loader_dlopen loader_dlopen;
    pfn_loader_dlopen_ext loader_dlopen_ext;
    pfn_loader_create_ns loader_create_ns;
    pfn_create_ns_6 create_ns_6;
    pfn_link_ns link_ns;
    pfn_link_ns_all link_ns_all;
    pfn_get_exported_ns get_exported_ns;
    const void *sys_caller_addr;
} linker_api;

typedef struct active_driver_cfg {
    int enabled;
    char id[128];
    char name[256];
    char dir[1024];
    char lib[256];
    char redirect_dir[1024];
} active_driver_cfg;

static pthread_mutex_t g_drv_lock = PTHREAD_MUTEX_INITIALIZER;
static linker_api g_linker;
static void *g_last_custom_handle;
static int g_last_custom_loaded;
static unsigned g_vk_instance_seq;
static int g_frame_presented_cleared;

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

static const char *get_files_dir(void)
{
    const char *dir = getenv("HALO3_ANDROID_FILES_DIR");
    if (dir && *dir) return dir;
    dir = getenv("HALO3_DATA");
    if (dir && *dir) return dir;
    return NULL;
}

static void trim_crlf(char *line)
{
    size_t n = strlen(line);
    while (n > 0 && (line[n - 1] == '\n' || line[n - 1] == '\r'))
        line[--n] = '\0';
}

static void read_active_config(active_driver_cfg *cfg)
{
    memset(cfg, 0, sizeof(*cfg));

    // Prefer the authoritative on-disk active.conf so changes made in the launcher
    // take effect immediately across probes without stale environment values.
    const char *files_dir = get_files_dir();
    if (files_dir) {
        char conf_path[1200];
        snprintf(conf_path, sizeof(conf_path), "%s/gpu_drivers/active.conf", files_dir);
        FILE *f = fopen(conf_path, "rb");
        if (f) {
            char line[1200];
            while (fgets(line, sizeof(line), f)) {
                trim_crlf(line);
                char *eq = strchr(line, '=');
                if (!eq) continue;
                *eq = '\0';
                const char *key = line;
                const char *val = eq + 1;
                if (strcmp(key, "id") == 0) copy_str(cfg->id, sizeof(cfg->id), val);
                else if (strcmp(key, "name") == 0) copy_str(cfg->name, sizeof(cfg->name), val);
                else if (strcmp(key, "dir") == 0) copy_str(cfg->dir, sizeof(cfg->dir), val);
                else if (strcmp(key, "library") == 0) copy_str(cfg->lib, sizeof(cfg->lib), val);
            }
            fclose(f);
            if (cfg->dir[0] && cfg->lib[0]) {
                cfg->enabled = 1;
                if (cfg->id[0]) {
                    snprintf(cfg->redirect_dir, sizeof(cfg->redirect_dir),
                             "%s/gpu_drivers/redirect/%s", files_dir, cfg->id);
                }
                return;
            }
        }
    }

    // Fallback to explicit environment variables (e.g. if active.conf path env isn't set).
    const char *env_dir = getenv("HALO3_GPU_DRIVER_DIR");
    const char *env_lib = getenv("HALO3_GPU_DRIVER_LIB");
    if (env_dir && *env_dir && env_lib && *env_lib) {
        cfg->enabled = 1;
        copy_str(cfg->dir, sizeof(cfg->dir), env_dir);
        copy_str(cfg->lib, sizeof(cfg->lib), env_lib);
        copy_str(cfg->id, sizeof(cfg->id), getenv("HALO3_GPU_DRIVER_ID"));
        copy_str(cfg->name, sizeof(cfg->name), getenv("HALO3_GPU_DRIVER_NAME"));
        if (files_dir && cfg->id[0]) {
            snprintf(cfg->redirect_dir, sizeof(cfg->redirect_dir),
                     "%s/gpu_drivers/redirect/%s", files_dir, cfg->id);
        }
    }
}

static void record_fallback_reason(const active_driver_cfg *cfg, const char *reason)
{
    const char *files_dir = get_files_dir();
    if (!files_dir || !reason || !*reason) return;
    char path[1200];
    snprintf(path, sizeof(path), "%s/gpu_drivers/last_fallback.txt", files_dir);
    FILE *f = fopen(path, "wb");
    if (!f) return;
    const char *label = cfg && cfg->name[0] ? cfg->name : (cfg && cfg->lib[0] ? cfg->lib : "Custom driver");
    fprintf(f, "Custom GPU driver \"%s\" could not load (%s). Using System Default.\n", label, reason);
    fclose(f);
}

static int find_system_caller_cb(struct dl_phdr_info *info, size_t size, void *data)
{
    (void)size;
    const void **out = (const void **)data;
    if (!info->dlpi_name || !info->dlpi_name[0]) return 0;
    if (strncmp(info->dlpi_name, "/system/lib64/", 14) != 0) return 0;
    if (strstr(info->dlpi_name, "linker") != NULL) return 0;
    for (ElfW(Half) i = 0; i < info->dlpi_phnum; ++i) {
        const ElfW(Phdr) *ph = &info->dlpi_phdr[i];
        if (ph->p_type == PT_LOAD && (ph->p_flags & PF_X) != 0) {
            *out = (const void *)(uintptr_t)(info->dlpi_addr + ph->p_vaddr);
            return 1;
        }
    }
    return 0;
}

static const void *find_system_caller_addr(void)
{
    // __android_log_write resides in /system/lib64/liblog.so (the default system namespace).
    void *sym = dlsym(RTLD_DEFAULT, "__android_log_write");
    if (sym) {
        Dl_info info;
        if (dladdr(sym, &info) != 0 && info.dli_fname &&
            strncmp(info.dli_fname, "/system/", 8) == 0) {
            return sym;
        }
    }
    const void *found = NULL;
    dl_iterate_phdr(find_system_caller_cb, &found);
    return found;
}

static void *lookup_loader_sym(void *libdl_h, void *ld_android_h, const char *name)
{
    void *s = dlsym(RTLD_DEFAULT, name);
    if (!s && libdl_h) s = dlsym(libdl_h, name);
    if (!s && ld_android_h) s = dlsym(ld_android_h, name);
    return s;
}

static int resolve_linker_api_locked(void)
{
    if (g_linker.resolved)
        return g_linker.resolved > 0 ? 1 : 0;

    g_linker.sys_caller_addr = find_system_caller_addr();
    if (!g_linker.sys_caller_addr) {
        __android_log_print(ANDROID_LOG_WARN, VK_DRV_TAG,
                            "gpu_driver: could not locate system namespace caller address");
        g_linker.resolved = -1;
        return 0;
    }

    void *libdl_h = dlopen("libdl.so", RTLD_NOW | RTLD_NOLOAD);
    void *ld_android_h = dlopen("ld-android.so", RTLD_NOW | RTLD_NOLOAD);

    g_linker.loader_dlopen = (pfn_loader_dlopen)lookup_loader_sym(libdl_h, ld_android_h, "__loader_dlopen");
    g_linker.loader_dlopen_ext = (pfn_loader_dlopen_ext)lookup_loader_sym(libdl_h, ld_android_h, "__loader_android_dlopen_ext");
    g_linker.loader_create_ns = (pfn_loader_create_ns)lookup_loader_sym(libdl_h, ld_android_h, "__loader_android_create_namespace");
    g_linker.link_ns = (pfn_link_ns)lookup_loader_sym(libdl_h, ld_android_h, "__loader_android_link_namespaces");
    g_linker.link_ns_all = (pfn_link_ns_all)lookup_loader_sym(libdl_h, ld_android_h, "__loader_android_link_namespaces_all_libs");
    g_linker.get_exported_ns = (pfn_get_exported_ns)lookup_loader_sym(libdl_h, ld_android_h, "__loader_android_get_exported_namespace");

    // If any namespace symbol wasn't directly reachable via libdl/ld-android, open libdl_android.so
    // from the default system namespace via __loader_dlopen with our system caller address.
    if (g_linker.loader_dlopen &&
        (!g_linker.loader_create_ns || !g_linker.get_exported_ns || !g_linker.link_ns)) {
        void *dl_android = g_linker.loader_dlopen("libdl_android.so", RTLD_NOW | RTLD_LOCAL,
                                                  g_linker.sys_caller_addr);
        if (dl_android) {
            if (!g_linker.loader_create_ns)
                g_linker.loader_create_ns = (pfn_loader_create_ns)dlsym(dl_android, "__loader_android_create_namespace");
            if (!g_linker.loader_create_ns)
                g_linker.create_ns_6 = (pfn_create_ns_6)dlsym(dl_android, "android_create_namespace");
            if (!g_linker.link_ns)
                g_linker.link_ns = (pfn_link_ns)dlsym(dl_android, "__loader_android_link_namespaces");
            if (!g_linker.link_ns)
                g_linker.link_ns = (pfn_link_ns)dlsym(dl_android, "android_link_namespaces");
            if (!g_linker.link_ns_all)
                g_linker.link_ns_all = (pfn_link_ns_all)dlsym(dl_android, "__loader_android_link_namespaces_all_libs");
            if (!g_linker.link_ns_all)
                g_linker.link_ns_all = (pfn_link_ns_all)dlsym(dl_android, "android_link_namespaces_all_libs");
            if (!g_linker.get_exported_ns)
                g_linker.get_exported_ns = (pfn_get_exported_ns)dlsym(dl_android, "__loader_android_get_exported_namespace");
            if (!g_linker.get_exported_ns)
                g_linker.get_exported_ns = (pfn_get_exported_ns)dlsym(dl_android, "android_get_exported_namespace");
        }
    }

    if (!g_linker.loader_dlopen || !g_linker.loader_dlopen_ext ||
        (!g_linker.loader_create_ns && !g_linker.create_ns_6)) {
        __android_log_print(ANDROID_LOG_WARN, VK_DRV_TAG,
                            "gpu_driver: Android linker namespace symbols unavailable on this device");
        g_linker.resolved = -1;
        return 0;
    }

    g_linker.resolved = 1;
    return 1;
}

static bool patch_elf64_soname(uint8_t *buf, size_t size, const char *replacement, size_t repl_len)
{
    if (size < sizeof(Elf64_Ehdr)) return false;
    const Elf64_Ehdr *eh = (const Elf64_Ehdr *)buf;
    if (memcmp(eh->e_ident, ELFMAG, SELFMAG) != 0 ||
        eh->e_ident[EI_CLASS] != ELFCLASS64 ||
        eh->e_ident[EI_DATA] != ELFDATA2LSB)
        return false;
    if (eh->e_phoff == 0 || eh->e_phentsize < sizeof(Elf64_Phdr) || eh->e_phnum == 0)
        return false;
    const uint64_t ph_table_end = eh->e_phoff + (uint64_t)eh->e_phnum * eh->e_phentsize;
    if (ph_table_end > size) return false;

    const Elf64_Phdr *dyn_ph = NULL;
    for (Elf64_Half i = 0; i < eh->e_phnum; ++i) {
        const Elf64_Phdr *ph = (const Elf64_Phdr *)(buf + eh->e_phoff + (size_t)i * eh->e_phentsize);
        if (ph->p_type == PT_DYNAMIC) {
            dyn_ph = ph;
            break;
        }
    }
    if (!dyn_ph || dyn_ph->p_offset + dyn_ph->p_filesz > size) return false;

    uint64_t strtab_vaddr = 0;
    uint64_t soname_off = 0;
    int has_strtab = 0, has_soname = 0;
    const size_t dyn_count = dyn_ph->p_filesz / sizeof(Elf64_Dyn);
    const Elf64_Dyn *dyns = (const Elf64_Dyn *)(buf + dyn_ph->p_offset);
    for (size_t i = 0; i < dyn_count; ++i) {
        if (dyns[i].d_tag == DT_NULL) break;
        if (dyns[i].d_tag == DT_STRTAB) {
            strtab_vaddr = dyns[i].d_un.d_ptr;
            has_strtab = 1;
        } else if (dyns[i].d_tag == DT_SONAME) {
            soname_off = dyns[i].d_un.d_val;
            has_soname = 1;
        }
    }
    if (!has_strtab || !has_soname) return false;

    uint64_t strtab_file_off = 0;
    int mapped = 0;
    for (Elf64_Half i = 0; i < eh->e_phnum; ++i) {
        const Elf64_Phdr *ph = (const Elf64_Phdr *)(buf + eh->e_phoff + (size_t)i * eh->e_phentsize);
        if (ph->p_type == PT_LOAD && strtab_vaddr >= ph->p_vaddr &&
            strtab_vaddr < ph->p_vaddr + ph->p_filesz) {
            strtab_file_off = ph->p_offset + (strtab_vaddr - ph->p_vaddr);
            mapped = 1;
            break;
        }
    }
    if (!mapped || strtab_file_off + soname_off >= size) return false;

    char *soname = (char *)(buf + strtab_file_off + soname_off);
    const size_t max_avail = size - (size_t)(strtab_file_off + soname_off);
    const size_t old_len = strnlen(soname, max_avail);
    if (old_len == max_avail || repl_len > old_len) return false;

    memcpy(soname, replacement, repl_len);
    memset(soname + repl_len, 0, old_len - repl_len);
    return true;
}

static bool write_all_fd(int fd, const uint8_t *buf, size_t size)
{
    size_t done = 0;
    while (done < size) {
        ssize_t n = write(fd, buf + done, size - done);
        if (n < 0) {
            if (errno == EINTR) continue;
            return false;
        }
        if (n == 0) return false;
        done += (size_t)n;
    }
    return true;
}

static void *dlopen_unique_libvulkan(struct android_namespace_t *hook_ns,
                                     char *err_out, size_t err_cap)
{
    const char *src_path = "/system/lib64/libvulkan.so";
    int src_fd = open(src_path, O_RDONLY | O_CLOEXEC);
    if (src_fd < 0) {
        copy_str(err_out, err_cap, "Could not open /system/lib64/libvulkan.so");
        return NULL;
    }
    struct stat st;
    if (fstat(src_fd, &st) != 0 || st.st_size <= 0 || st.st_size > 32 * 1024 * 1024) {
        close(src_fd);
        copy_str(err_out, err_cap, "Invalid /system/lib64/libvulkan.so size");
        return NULL;
    }
    const size_t size = (size_t)st.st_size;
    uint8_t *buf = (uint8_t *)malloc(size);
    if (!buf) {
        close(src_fd);
        copy_str(err_out, err_cap, "Out of memory reading libvulkan.so");
        return NULL;
    }
    size_t got = 0;
    while (got < size) {
        ssize_t n = read(src_fd, buf + got, size - got);
        if (n < 0) {
            if (errno == EINTR) continue;
            break;
        }
        if (n == 0) break;
        got += (size_t)n;
    }
    close(src_fd);
    if (got != size) {
        free(buf);
        copy_str(err_out, err_cap, "Short read on /system/lib64/libvulkan.so");
        return NULL;
    }

    char unique_name[32];
    const unsigned seq = ++g_vk_instance_seq % 100u;
    snprintf(unique_name, sizeof(unique_name), "libvk_c%02u.so", seq);
    if (!patch_elf64_soname(buf, size, unique_name, strlen(unique_name))) {
        __android_log_print(ANDROID_LOG_WARN, VK_DRV_TAG,
                            "gpu_driver: could not patch libvulkan.so DT_SONAME, continuing with FORCE_LOAD");
    }

    void *handle = NULL;

    // Primary path (Android 10+ / API 29-36 W^X-compliant): anonymous memfd + ANDROID_DLEXT_USE_LIBRARY_FD.
#ifdef __NR_memfd_create
    int mfd = (int)syscall(__NR_memfd_create, unique_name, MFD_CLOEXEC);
    if (mfd >= 0) {
        if (write_all_fd(mfd, buf, size) && lseek(mfd, 0, SEEK_SET) == 0) {
            android_dlextinfo ext;
            memset(&ext, 0, sizeof(ext));
            ext.flags = ANDROID_DLEXT_USE_LIBRARY_FD |
                        ANDROID_DLEXT_USE_NAMESPACE |
                        ANDROID_DLEXT_FORCE_LOAD;
            ext.library_fd = mfd;
            ext.library_namespace = hook_ns;
            (void)dlerror();
            handle = g_linker.loader_dlopen_ext(unique_name, RTLD_NOW | RTLD_LOCAL,
                                                &ext, g_linker.sys_caller_addr);
            if (!handle) {
                const char *err = dlerror();
                copy_str(err_out, err_cap, err && *err ? err : "memfd android_dlopen_ext failed");
            }
        }
        close(mfd);
    }
#endif

    // Fallback path (API 28 or kernels restricting memfd execution): private cache temp file,
    // immediately unlinked after dlopen_ext maps it.
    if (!handle) {
        const char *cache_dir = getenv("HALO3_ANDROID_CACHE_DIR");
        if (cache_dir && *cache_dir) {
            char tmp_dir[1100];
            char tmp_file[1200];
            snprintf(tmp_dir, sizeof(tmp_dir), "%s/vk_tmp", cache_dir);
            mkdir(tmp_dir, 0700);
            snprintf(tmp_file, sizeof(tmp_file), "%s/%s", tmp_dir, unique_name);
            int fd = open(tmp_file, O_CREAT | O_TRUNC | O_RDWR | O_CLOEXEC, 0700);
            if (fd >= 0) {
                const bool wrote = write_all_fd(fd, buf, size);
                close(fd);
                if (wrote) {
                    android_dlextinfo ext;
                    memset(&ext, 0, sizeof(ext));
                    ext.flags = ANDROID_DLEXT_USE_NAMESPACE | ANDROID_DLEXT_FORCE_LOAD;
                    ext.library_namespace = hook_ns;
                    (void)dlerror();
                    handle = g_linker.loader_dlopen_ext(tmp_file, RTLD_NOW | RTLD_LOCAL,
                                                        &ext, g_linker.sys_caller_addr);
                    if (!handle) {
                        const char *err = dlerror();
                        copy_str(err_out, err_cap, err && *err ? err : "cache android_dlopen_ext failed");
                    }
                }
                unlink(tmp_file);
            }
        }
    }

    free(buf);
    return handle;
}

static void *try_open_custom_vulkan_locked(const active_driver_cfg *cfg,
                                           char *err_out, size_t err_cap)
{
    char full_driver[1300];
    snprintf(full_driver, sizeof(full_driver), "%s/%s", cfg->dir, cfg->lib);
    if (access(full_driver, R_OK) != 0) {
        copy_str(err_out, err_cap, "Driver file not found");
        return NULL;
    }

    if (!resolve_linker_api_locked()) {
        copy_str(err_out, err_cap, "Android linker namespace API unavailable");
        return NULL;
    }

    const char *hook_paths = getenv("HALO3_ANDROID_HOOK_PATHS");
    if (!hook_paths || !*hook_paths) {
        copy_str(err_out, err_cap, "Hook library path not configured");
        return NULL;
    }

    char hook_ns_name[64];
    snprintf(hook_ns_name, sizeof(hook_ns_name), "halo3-vk-hook-%u", g_vk_instance_seq + 1u);

    struct android_namespace_t *default_ns =
        g_linker.get_exported_ns ? g_linker.get_exported_ns("default") : NULL;
    struct android_namespace_t *hook_ns = NULL;
    if (g_linker.loader_create_ns) {
        hook_ns = g_linker.loader_create_ns(hook_ns_name, hook_paths, hook_paths,
                                            HALO3_NS_TYPE_SHARED, hook_paths,
                                            default_ns, g_linker.sys_caller_addr);
    } else if (g_linker.create_ns_6) {
        hook_ns = g_linker.create_ns_6(hook_ns_name, hook_paths, hook_paths,
                                       HALO3_NS_TYPE_SHARED, hook_paths, default_ns);
    }
    if (!hook_ns) {
        copy_str(err_out, err_cap, "Could not create Vulkan hook namespace");
        return NULL;
    }

    android_dlextinfo hook_ext;
    memset(&hook_ext, 0, sizeof(hook_ext));
    hook_ext.flags = ANDROID_DLEXT_USE_NAMESPACE;
    hook_ext.library_namespace = hook_ns;

    (void)dlerror();
    void *hook_handle = g_linker.loader_dlopen_ext("libhalo3_vk_hook.so",
                                                   RTLD_NOW | RTLD_GLOBAL,
                                                   &hook_ext, g_linker.sys_caller_addr);
    if (!hook_handle) {
        const char *err = dlerror();
        copy_str(err_out, err_cap, err && *err ? err : "Could not load libhalo3_vk_hook.so");
        return NULL;
    }

    pfn_hook_init hook_init = (pfn_hook_init)dlsym(hook_handle, "halo3_vk_hook_init");
    pfn_hook_get_status hook_status = (pfn_hook_get_status)dlsym(hook_handle, "halo3_vk_hook_get_status");
    if (!hook_init || !hook_status) {
        copy_str(err_out, err_cap, "libhalo3_vk_hook.so missing entry points");
        return NULL;
    }

    halo3_vk_hook_config hcfg;
    memset(&hcfg, 0, sizeof(hcfg));
    hcfg.driver_dir = cfg->dir;
    hcfg.driver_lib = cfg->lib;
    hcfg.redirect_dir = cfg->redirect_dir;
    hcfg.loader_dlopen = g_linker.loader_dlopen;
    hcfg.loader_dlopen_ext = g_linker.loader_dlopen_ext;
    hcfg.loader_create_ns = g_linker.loader_create_ns;
    hcfg.create_ns_6 = g_linker.create_ns_6;
    hcfg.link_ns = g_linker.link_ns;
    hcfg.link_ns_all = g_linker.link_ns_all;
    hcfg.get_exported_ns = g_linker.get_exported_ns;
    hcfg.sys_caller_addr = g_linker.sys_caller_addr;
    hook_init(&hcfg);

    void *vk_lib = dlopen_unique_libvulkan(hook_ns, err_out, err_cap);
    if (!vk_lib)
        return NULL;

    // Trigger Android libvulkan's lazy EnsureInitialized() -> Hal::Open() right now so we can
    // confirm our hook intercepted the HAL load and the custom driver .so loaded cleanly.
    pfn_vk_get_instance_proc_addr get_proc =
        (pfn_vk_get_instance_proc_addr)dlsym(vk_lib, "vkGetInstanceProcAddr");
    if (!get_proc) {
        copy_str(err_out, err_cap, "Unique libvulkan.so missing vkGetInstanceProcAddr");
        return NULL;
    }
    pfn_vk_enum_instance_exts enum_exts =
        (pfn_vk_enum_instance_exts)get_proc(NULL, "vkEnumerateInstanceExtensionProperties");
    if (enum_exts) {
        uint32_t ext_count = 0;
        (void)enum_exts(NULL, &ext_count, NULL);
    }

    int intercepted = 0, loaded = 0;
    char hook_err[512];
    hook_err[0] = '\0';
    hook_status(&intercepted, &loaded, hook_err, sizeof(hook_err));
    if (!intercepted) {
        copy_str(err_out, err_cap, "Vulkan loader did not invoke HAL redirect hook");
        return NULL;
    }
    if (!loaded) {
        copy_str(err_out, err_cap, hook_err[0] ? hook_err : "Custom driver library failed to load");
        return NULL;
    }

    __android_log_print(ANDROID_LOG_INFO, VK_DRV_TAG,
                        "gpu_driver: active custom Vulkan driver '%s' (%s)",
                        cfg->name[0] ? cfg->name : cfg->lib, cfg->lib);
    return vk_lib;
}

void *port_android_vk_load_library(void)
{
    active_driver_cfg cfg;
    read_active_config(&cfg);

    pthread_mutex_lock(&g_drv_lock);
    g_last_custom_loaded = 0;
    if (cfg.enabled) {
        char err[512];
        err[0] = '\0';
        void *custom = try_open_custom_vulkan_locked(&cfg, err, sizeof(err));
        if (custom) {
            g_last_custom_handle = custom;
            g_last_custom_loaded = 1;
            pthread_mutex_unlock(&g_drv_lock);
            return custom;
        }
        __android_log_print(ANDROID_LOG_WARN, VK_DRV_TAG,
                            "gpu_driver: custom driver '%s' failed (%s); falling back to System Default",
                            cfg.name[0] ? cfg.name : cfg.lib, err[0] ? err : "unknown error");
        record_fallback_reason(&cfg, err[0] ? err : "unknown error");
    }
    pthread_mutex_unlock(&g_drv_lock);

    return dlopen("libvulkan.so", RTLD_NOW | RTLD_LOCAL);
}

void port_android_vk_unload_library(void *library)
{
    if (!library) return;
    pthread_mutex_lock(&g_drv_lock);
    // Avoid dlclose() on custom driver namespaces; many Android Vulkan drivers (Turnip & Qualcomm)
    // register thread-local/process hooks that crash if unmapped mid-process.
    const bool is_custom = (library == g_last_custom_handle);
    pthread_mutex_unlock(&g_drv_lock);
    if (!is_custom)
        dlclose(library);
}

void port_android_vk_notify_frame_presented(void)
{
    if (__atomic_exchange_n(&g_frame_presented_cleared, 1, __ATOMIC_ACQ_REL) != 0)
        return;
    const char *files_dir = get_files_dir();
    if (!files_dir) return;
    char boot_path[1200];
    snprintf(boot_path, sizeof(boot_path), "%s/gpu_drivers/pending.boot", files_dir);
    if (unlink(boot_path) == 0) {
        __android_log_print(ANDROID_LOG_INFO, VK_DRV_TAG,
                            "gpu_driver: cleared startup crash guard after first presented frame");
    }
}

void port_android_vk_active_config_key(char *out, size_t cap)
{
    if (!out || cap == 0) return;
    active_driver_cfg cfg;
    read_active_config(&cfg);
    if (!cfg.enabled) {
        out[0] = '\0';
        return;
    }
    snprintf(out, cap, "%s|%s|%s", cfg.id, cfg.dir, cfg.lib);
}

void port_android_vk_active_driver_name(char *out, size_t cap)
{
    if (!out || cap == 0) return;
    active_driver_cfg cfg;
    read_active_config(&cfg);
    if (!cfg.enabled) {
        out[0] = '\0';
        return;
    }
    copy_str(out, cap, cfg.name[0] ? cfg.name : cfg.lib);
}

int port_android_vk_is_custom_loaded(void)
{
    pthread_mutex_lock(&g_drv_lock);
    int v = g_last_custom_loaded;
    pthread_mutex_unlock(&g_drv_lock);
    return v;
}
