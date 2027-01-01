// Native Windows auto-updater for Halo 3 / Halo 3: ODST PC ports.
// Replaces PowerShell update-windows.ps1 with in-process WinHTTP + CNG SHA-256 + bundled inflate.
// Pure parsing / version / ZIP helpers compile on both Windows and POSIX for unit testing.
#ifndef PORT_UPDATER_WINDOWS_H
#define PORT_UPDATER_WINDOWS_H

#include <stddef.h>
#include <stdint.h>

#ifdef _WIN32
#include <windows.h>
#endif

#ifdef __cplusplus
extern "C" {
#endif

#define UPDATER_MAX_PRE_TOKENS 16
#define UPDATER_MAX_RELEASES   20

typedef struct {
    int     is_num;
    int64_t num;
    char    str[32];
} UpdaterPreToken;

typedef struct {
    int64_t         major;
    int64_t         minor;
    int64_t         patch;
    int64_t         hotfix;
    int             is_stable;
    int             token_count;
    UpdaterPreToken tokens[UPDATER_MAX_PRE_TOKENS];
    int64_t         dist;
} UpdaterParsedVer;

typedef struct {
    char tag_name[64];
    int  draft;
    int  prerelease;
    char pkg_name[144];
    char pkg_browser_url[512];
    char pkg_api_url[512];
    char sha_name[144];
    char sha_browser_url[512];
    char sha_api_url[512];
} UpdaterRelease;

typedef struct {
    const char *default_repo;
    const char *env_prefix;
    const char *user_agent;
    const char *portable_zip_name;
    const char *legacy_zip_name;
    const char *wrapped_root_1;
    const char *wrapped_root_2;
    const char *msi_name;
#ifdef _WIN32
    const wchar_t *launcher_exe;
    const wchar_t *tool_bin_rel;
    const wchar_t *shader_pack_rel;
    const wchar_t *lock_name;
    const wchar_t *temp_prefix;
    const wchar_t *uninst_reg_key;
    const wchar_t *msi_reg_key;
    const wchar_t *upgrade_code;
    const wchar_t *uninstall_link;
#endif
} UpdaterProduct;

typedef enum {
    UPDATER_PORTABLE, // Unregistered copies keep using ZIPs.
    UPDATER_MSI,
    UPDATER_MIGRATE   // NSIS, or an old updater overlaid a ZIP on an MSI.
} UpdaterInstallMode;

// Pure cross-platform helpers (unit-tested on Linux and used on Windows)
void updater_normalize_tag(const char *text, char *out, size_t cap);
int  updater_parse_version(const char *text, UpdaterParsedVer *out);
int  updater_compare_version(const UpdaterParsedVer *a, const UpdaterParsedVer *b);
int  updater_parse_sha256_text(const char *text, char out_hex[65]);
int  updater_parse_releases_json(const char *json, size_t json_len,
                                 const UpdaterProduct *prod,
                                 UpdaterInstallMode mode, UpdaterRelease *out, int max_out);
int  updater_validate_zip_relpath(const char *raw, char *clean, size_t cap);
int  updater_extract_zip_file_utf8(const char *zip_path, const char *dest_dir);

#ifdef _WIN32
UpdaterInstallMode updater_win_install_mode(const UpdaterProduct *prod, const wchar_t *dir,
                                             const wchar_t *version);
void updater_win_finish_migration(const UpdaterProduct *prod, const wchar_t *dir,
                                  const wchar_t *version);

// Queries GitHub Releases via WinHTTP and returns count of available releases (up to max_out).
int updater_win_list_versions(const UpdaterProduct *prod, const wchar_t *install_dir,
                              const wchar_t *current_version, wchar_t tags[][64],
                              int is_pre[], int max_out);

// Checks for and applies an update (or explicit version switch) in-process.
// Returns:
//   10 = update applied successfully (caller should relaunch)
//    0 = already up-to-date / no update needed / skipped
//    1 = failed (only returned when target_version is explicitly specified or force_error)
int updater_win_run_update(const UpdaterProduct *prod,
                           const wchar_t *install_dir,
                           const wchar_t *current_version,
                           const wchar_t *target_version,
                           const wchar_t *pinned_version_file,
                           int include_prereleases,
                           int force_check,
                           volatile LONG *cancel_requested);

#endif

#ifdef __cplusplus
}
#endif

#endif // PORT_UPDATER_WINDOWS_H
