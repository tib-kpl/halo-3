// Native Windows auto-updater for Halo 3 / Halo 3: ODST PC ports.
// Uses WinHTTP (HTTPS), CNG BCrypt (SHA-256), and bundled inflate (ZIP extraction) —
// zero PowerShell scripts, zero hidden shells, zero third-party DLLs.

#ifdef _WIN32
#ifndef UNICODE
#define UNICODE
#endif
#ifndef _UNICODE
#define _UNICODE
#endif
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#include <winhttp.h>
#include <msi.h>
#include <msiquery.h>
#include <shlobj.h>
#include <bcrypt.h>
#include <wchar.h>
#endif

#include "updater_windows.h"

#include <assert.h>
#include <ctype.h>
#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "zlib/zlib.h"
#include "launcher_crc.h"

int z_inflateInit2_(z_streamp stream, int window_bits, const char *version, int stream_size);
int z_inflate(z_streamp stream, int flush);
int z_inflateEnd(z_streamp stream);

// ZIP updates run before game initialization. Keep the decoder on the host heap.
static void *zip_alloc(void *opaque, unsigned count, unsigned size) {
    (void)opaque;
    return calloc(count, size);
}

static void zip_free(void *opaque, void *address) {
    (void)opaque;
    free(address);
}

#ifndef _WIN32
#include <sys/stat.h>
#include <sys/types.h>
#endif

#define UPDATER_PATH_CAP     2048
#define UPDATER_JSON_MAX     (2u * 1024u * 1024u)
#define UPDATER_SHA_MAX      4096u
#define UPDATER_PKG_MAX      (512ull * 1024ull * 1024ull)
#define UPDATER_ZIP_FILE_MAX (256u * 1024u * 1024u)

// ============================================================================
// Version parsing & comparison (matches semver + git-describe semantics)
// ============================================================================

static int ascii_tolower(int c) {
    return (c >= 'A' && c <= 'Z') ? (c - 'A' + 'a') : c;
}

#ifdef _WIN32
static int ascii_stricmp(const char *a, const char *b) {
    for (;;) {
        int ca = ascii_tolower((unsigned char)*a);
        int cb = ascii_tolower((unsigned char)*b);
        if (ca != cb || ca == 0) return ca - cb;
        a++;
        b++;
    }
}
#endif

static int is_ascii_hex(char c) {
    return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F');
}

static int parse_nonneg_i64(const char *s, size_t len, int64_t *out) {
    if (len == 0) return 0;
    int64_t v = 0;
    for (size_t i = 0; i < len; ++i) {
        if (s[i] < '0' || s[i] > '9') return 0;
        int d = s[i] - '0';
        if (v > (INT64_MAX - d) / 10) return 0;
        v = v * 10 + d;
    }
    *out = v;
    return 1;
}

void updater_normalize_tag(const char *text, char *out, size_t cap) {
    if (!out || cap == 0) return;
    out[0] = 0;
    if (!text) return;
    while (*text == ' ' || *text == '\t' || *text == '\r' || *text == '\n') text++;
    size_t len = strlen(text);
    while (len > 0 && (text[len - 1] == ' ' || text[len - 1] == '\t' ||
                       text[len - 1] == '\r' || text[len - 1] == '\n')) {
        len--;
    }
    if (len > 0 && (text[0] == 'v' || text[0] == 'V')) {
        text++;
        len--;
    }
    if (len >= cap) len = cap - 1;
    memcpy(out, text, len);
    out[len] = 0;
}

int updater_parse_version(const char *text, UpdaterParsedVer *out) {
    if (!text || !out) return 0;
    memset(out, 0, sizeof(*out));

    while (*text == ' ' || *text == '\t' || *text == '\r' || *text == '\n') text++;
    size_t len = strlen(text);
    while (len > 0 && (text[len - 1] == ' ' || text[len - 1] == '\t' ||
                       text[len - 1] == '\r' || text[len - 1] == '\n')) {
        len--;
    }
    if (len == 0 || len >= 256) return 0;

    char buf[256];
    memcpy(buf, text, len);
    buf[len] = 0;

    // Strip trailing "-dirty"
    if (len >= 6 && strcmp(buf + len - 6, "-dirty") == 0) {
        len -= 6;
        buf[len] = 0;
    }

    // Strip trailing "-<digits>-g<hex>"
    int64_t dist = 0;
    {
        char *g = NULL;
        for (size_t i = len; i >= 2; --i) {
            if (buf[i - 2] == '-' && buf[i - 1] == 'g') {
                g = buf + i - 2;
                break;
            }
        }
        if (g && g[2] != 0) {
            int all_hex = 1;
            for (const char *h = g + 2; *h; ++h) {
                if (!is_ascii_hex(*h)) {
                    all_hex = 0;
                    break;
                }
            }
            if (all_hex) {
                char *d = g;
                while (d > buf && *(d - 1) != '-') d--;
                if (d > buf && *(d - 1) == '-' && d < g) {
                    int64_t dv = 0;
                    if (parse_nonneg_i64(d, (size_t)(g - d), &dv)) {
                        dist = dv;
                        len = (size_t)((d - 1) - buf);
                        buf[len] = 0;
                    }
                }
            }
        }
    }

    char *p = buf;
    if (*p == 'v' || *p == 'V') p++;
    if (!*p) return 0;

    char *dash = strchr(p, '-');
    char *pre = NULL;
    if (dash) {
        *dash = 0;
        pre = dash + 1;
        if (!*pre) return 0;
        for (const char *c = pre; *c; ++c) {
            int ok = (*c >= '0' && *c <= '9') || (*c >= 'A' && *c <= 'Z') ||
                     (*c >= 'a' && *c <= 'z') || *c == '.' || *c == '-';
            if (!ok) return 0;
        }
    }

    // Parse major.minor.patch[.hotfix]
    int64_t nums[4] = {0, 0, 0, 0};
    int nparts = 0;
    char *seg = p;
    for (;;) {
        if (nparts >= 4) return 0;
        char *dot = strchr(seg, '.');
        size_t slen = dot ? (size_t)(dot - seg) : strlen(seg);
        if (!parse_nonneg_i64(seg, slen, &nums[nparts])) return 0;
        nparts++;
        if (!dot) break;
        seg = dot + 1;
    }
    if (nparts < 3 || nparts > 4) return 0;

    out->major = nums[0];
    out->minor = nums[1];
    out->patch = nums[2];
    out->hotfix = (nparts == 4) ? nums[3] : 0;
    out->is_stable = (pre == NULL) ? 1 : 0;
    out->dist = dist;

    if (pre) {
        char *tok = pre;
        for (;;) {
            char *dot = strchr(tok, '.');
            size_t tlen = dot ? (size_t)(dot - tok) : strlen(tok);
            if (tlen == 0) return 0;
            int64_t v = 0;
            if (parse_nonneg_i64(tok, tlen, &v)) {
                if (out->token_count < UPDATER_MAX_PRE_TOKENS) {
                    UpdaterPreToken *t = &out->tokens[out->token_count++];
                    t->is_num = 1;
                    t->num = v;
                }
            } else {
                // Split leading [A-Za-z-]+ and trailing [0-9]+ (e.g., rc1 -> rc, 1)
                size_t k = 0;
                while (k < tlen && ((tok[k] >= 'a' && tok[k] <= 'z') ||
                                    (tok[k] >= 'A' && tok[k] <= 'Z') ||
                                    tok[k] == '-')) {
                    k++;
                }
                int64_t v2 = 0;
                if (k > 0 && k < tlen && parse_nonneg_i64(tok + k, tlen - k, &v2)) {
                    if (out->token_count < UPDATER_MAX_PRE_TOKENS) {
                        UpdaterPreToken *t = &out->tokens[out->token_count++];
                        t->is_num = 0;
                        size_t clen = k < sizeof(t->str) - 1 ? k : sizeof(t->str) - 1;
                        for (size_t i = 0; i < clen; ++i) t->str[i] = (char)ascii_tolower((unsigned char)tok[i]);
                        t->str[clen] = 0;
                    }
                    if (out->token_count < UPDATER_MAX_PRE_TOKENS) {
                        UpdaterPreToken *t = &out->tokens[out->token_count++];
                        t->is_num = 1;
                        t->num = v2;
                    }
                } else {
                    if (out->token_count < UPDATER_MAX_PRE_TOKENS) {
                        UpdaterPreToken *t = &out->tokens[out->token_count++];
                        t->is_num = 0;
                        size_t clen = tlen < sizeof(t->str) - 1 ? tlen : sizeof(t->str) - 1;
                        for (size_t i = 0; i < clen; ++i) t->str[i] = (char)ascii_tolower((unsigned char)tok[i]);
                        t->str[clen] = 0;
                    }
                }
            }
            if (!dot) break;
            tok = dot + 1;
        }
    }
    return 1;
}

int updater_compare_version(const UpdaterParsedVer *a, const UpdaterParsedVer *b) {
    if (a->major != b->major) return (a->major < b->major) ? -1 : 1;
    if (a->minor != b->minor) return (a->minor < b->minor) ? -1 : 1;
    if (a->patch != b->patch) return (a->patch < b->patch) ? -1 : 1;
    if (a->hotfix != b->hotfix) return (a->hotfix < b->hotfix) ? -1 : 1;
    if (a->is_stable != b->is_stable) return a->is_stable ? 1 : -1;

    int count = a->token_count < b->token_count ? a->token_count : b->token_count;
    for (int i = 0; i < count; ++i) {
        const UpdaterPreToken *ta = &a->tokens[i];
        const UpdaterPreToken *tb = &b->tokens[i];
        if (ta->is_num && tb->is_num) {
            if (ta->num != tb->num) return (ta->num < tb->num) ? -1 : 1;
        } else if (ta->is_num != tb->is_num) {
            return ta->is_num ? -1 : 1;
        } else {
            int c = strcmp(ta->str, tb->str);
            if (c != 0) return (c < 0) ? -1 : 1;
        }
    }
    if (a->token_count != b->token_count) return (a->token_count < b->token_count) ? -1 : 1;
    if (a->dist != b->dist) return (a->dist < b->dist) ? -1 : 1;
    return 0;
}

int updater_parse_sha256_text(const char *text, char out_hex[65]) {
    if (!text || !out_hex) return 0;
    out_hex[0] = 0;
    while (*text == ' ' || *text == '\t' || *text == '\r' || *text == '\n') text++;
    for (int i = 0; i < 64; ++i) {
        if (!is_ascii_hex(text[i])) return 0;
        out_hex[i] = (char)ascii_tolower((unsigned char)text[i]);
    }
    out_hex[64] = 0;
    const char *rest = text + 64;
    if (*rest == 0 || *rest == '\r' || *rest == '\n') return 1;
    if (*rest != ' ' && *rest != '\t') return 0;
    while (*rest && *rest != '\r' && *rest != '\n') rest++;
    while (*rest == '\r' || *rest == '\n' || *rest == ' ' || *rest == '\t') rest++;
    return *rest == 0;
}

// ============================================================================
// Minimal RFC-8259 JSON parser for GitHub Releases API
// ============================================================================

typedef struct {
    const char *s;
    size_t      len;
    size_t      pos;
} JsonCur;

static void json_skip_ws(JsonCur *c) {
    while (c->pos < c->len) {
        char ch = c->s[c->pos];
        if (ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n') c->pos++;
        else break;
    }
}

static int json_parse_string(JsonCur *c, char *out, size_t cap) {
    json_skip_ws(c);
    if (c->pos >= c->len || c->s[c->pos] != '"') return 0;
    c->pos++;
    size_t w = 0;
    while (c->pos < c->len) {
        char ch = c->s[c->pos++];
        if (ch == '"') {
            if (out && cap > 0) out[w] = 0;
            return 1;
        }
        if (ch == '\\') {
            if (c->pos >= c->len) return 0;
            char e = c->s[c->pos++];
            char decoded = e;
            switch (e) {
                case '"':  decoded = '"'; break;
                case '\\': decoded = '\\'; break;
                case '/':  decoded = '/'; break;
                case 'b':  decoded = '\b'; break;
                case 'f':  decoded = '\f'; break;
                case 'n':  decoded = '\n'; break;
                case 'r':  decoded = '\r'; break;
                case 't':  decoded = '\t'; break;
                case 'u': {
                    if (c->pos + 4 > c->len) return 0;
                    unsigned code = 0;
                    for (int i = 0; i < 4; ++i) {
                        char h = c->s[c->pos++];
                        unsigned d = 0;
                        if (h >= '0' && h <= '9') d = (unsigned)(h - '0');
                        else if (h >= 'a' && h <= 'f') d = (unsigned)(h - 'a' + 10);
                        else if (h >= 'A' && h <= 'F') d = (unsigned)(h - 'A' + 10);
                        else return 0;
                        code = (code << 4) | d;
                    }
                    if (out && cap > 0) {
                        if (code < 0x80) {
                            if (w + 1 < cap) out[w++] = (char)code;
                        } else if (code < 0x800) {
                            if (w + 2 < cap) {
                                out[w++] = (char)(0xC0 | (code >> 6));
                                out[w++] = (char)(0x80 | (code & 0x3F));
                            }
                        } else {
                            if (w + 3 < cap) {
                                out[w++] = (char)(0xE0 | (code >> 12));
                                out[w++] = (char)(0x80 | ((code >> 6) & 0x3F));
                                out[w++] = (char)(0x80 | (code & 0x3F));
                            }
                        }
                    }
                    continue;
                }
                default: return 0;
            }
            if (out && cap > 0 && w + 1 < cap) out[w++] = decoded;
        } else {
            if (out && cap > 0 && w + 1 < cap) out[w++] = ch;
        }
    }
    return 0;
}

static int json_skip_value(JsonCur *c, int depth);

static int json_skip_value(JsonCur *c, int depth) {
    if (depth > 32) return 0;
    json_skip_ws(c);
    if (c->pos >= c->len) return 0;
    char ch = c->s[c->pos];
    if (ch == '"') {
        return json_parse_string(c, NULL, 0);
    } else if (ch == '{') {
        c->pos++;
        json_skip_ws(c);
        if (c->pos < c->len && c->s[c->pos] == '}') {
            c->pos++;
            return 1;
        }
        for (;;) {
            if (!json_parse_string(c, NULL, 0)) return 0;
            json_skip_ws(c);
            if (c->pos >= c->len || c->s[c->pos] != ':') return 0;
            c->pos++;
            if (!json_skip_value(c, depth + 1)) return 0;
            json_skip_ws(c);
            if (c->pos >= c->len) return 0;
            if (c->s[c->pos] == '}') { c->pos++; return 1; }
            if (c->s[c->pos] != ',') return 0;
            c->pos++;
        }
    } else if (ch == '[') {
        c->pos++;
        json_skip_ws(c);
        if (c->pos < c->len && c->s[c->pos] == ']') {
            c->pos++;
            return 1;
        }
        for (;;) {
            if (!json_skip_value(c, depth + 1)) return 0;
            json_skip_ws(c);
            if (c->pos >= c->len) return 0;
            if (c->s[c->pos] == ']') { c->pos++; return 1; }
            if (c->s[c->pos] != ',') return 0;
            c->pos++;
        }
    } else if (c->pos + 4 <= c->len && memcmp(c->s + c->pos, "true", 4) == 0) {
        c->pos += 4;
        return 1;
    } else if (c->pos + 5 <= c->len && memcmp(c->s + c->pos, "false", 5) == 0) {
        c->pos += 5;
        return 1;
    } else if (c->pos + 4 <= c->len && memcmp(c->s + c->pos, "null", 4) == 0) {
        c->pos += 4;
        return 1;
    } else if (ch == '-' || (ch >= '0' && ch <= '9')) {
        c->pos++;
        while (c->pos < c->len) {
            char n = c->s[c->pos];
            if ((n >= '0' && n <= '9') || n == '.' || n == 'e' || n == 'E' || n == '+' || n == '-') {
                c->pos++;
            } else {
                break;
            }
        }
        return 1;
    }
    return 0;
}

static int json_parse_bool(JsonCur *c, int *out) {
    json_skip_ws(c);
    if (c->pos + 4 <= c->len && memcmp(c->s + c->pos, "true", 4) == 0) {
        c->pos += 4;
        *out = 1;
        return 1;
    }
    if (c->pos + 5 <= c->len && memcmp(c->s + c->pos, "false", 5) == 0) {
        c->pos += 5;
        *out = 0;
        return 1;
    }
    return 0;
}

typedef struct {
    char name[144];
    char browser_url[512];
    char api_url[512];
} JsonAsset;

static int json_parse_release_obj(JsonCur *c, const UpdaterProduct *prod,
                                  UpdaterInstallMode mode, UpdaterRelease *rel) {
    memset(rel, 0, sizeof(*rel));
    json_skip_ws(c);
    if (c->pos >= c->len || c->s[c->pos] != '{') return 0;
    c->pos++;

    JsonAsset *assets = (JsonAsset *)calloc(64, sizeof(JsonAsset));
    if (!assets) return 0;
    int asset_count = 0;

    json_skip_ws(c);
    if (c->pos < c->len && c->s[c->pos] == '}') {
        c->pos++;
        free(assets);
        return 1;
    }

    int parse_ok = 0;
    for (;;) {
        char key[64];
        if (!json_parse_string(c, key, sizeof(key))) goto fail;
        json_skip_ws(c);
        if (c->pos >= c->len || c->s[c->pos] != ':') goto fail;
        c->pos++;
        json_skip_ws(c);

        if (strcmp(key, "tag_name") == 0) {
            if (c->pos < c->len && c->s[c->pos] == '"') {
                if (!json_parse_string(c, rel->tag_name, sizeof(rel->tag_name))) goto fail;
            } else {
                if (!json_skip_value(c, 0)) goto fail;
            }
        } else if (strcmp(key, "draft") == 0) {
            int b = 0;
            if (!json_parse_bool(c, &b)) {
                if (!json_skip_value(c, 0)) goto fail;
            } else {
                rel->draft = b;
            }
        } else if (strcmp(key, "prerelease") == 0) {
            int b = 0;
            if (!json_parse_bool(c, &b)) {
                if (!json_skip_value(c, 0)) goto fail;
            } else {
                rel->prerelease = b;
            }
        } else if (strcmp(key, "assets") == 0 && c->pos < c->len && c->s[c->pos] == '[') {
            c->pos++;
            json_skip_ws(c);
            if (c->pos < c->len && c->s[c->pos] == ']') {
                c->pos++;
            } else {
                for (;;) {
                    json_skip_ws(c);
                    if (c->pos >= c->len) goto fail;
                    if (c->s[c->pos] == '{') {
                        c->pos++;
                        JsonAsset a;
                        memset(&a, 0, sizeof(a));
                        json_skip_ws(c);
                        if (c->pos < c->len && c->s[c->pos] == '}') {
                            c->pos++;
                        } else {
                            for (;;) {
                                char akey[64];
                                if (!json_parse_string(c, akey, sizeof(akey))) goto fail;
                                json_skip_ws(c);
                                if (c->pos >= c->len || c->s[c->pos] != ':') goto fail;
                                c->pos++;
                                json_skip_ws(c);
                                if (strcmp(akey, "name") == 0 && c->pos < c->len && c->s[c->pos] == '"') {
                                    if (!json_parse_string(c, a.name, sizeof(a.name))) goto fail;
                                } else if (strcmp(akey, "browser_download_url") == 0 && c->pos < c->len && c->s[c->pos] == '"') {
                                    if (!json_parse_string(c, a.browser_url, sizeof(a.browser_url))) goto fail;
                                } else if (strcmp(akey, "url") == 0 && c->pos < c->len && c->s[c->pos] == '"') {
                                    if (!json_parse_string(c, a.api_url, sizeof(a.api_url))) goto fail;
                                } else {
                                    if (!json_skip_value(c, 1)) goto fail;
                                }
                                json_skip_ws(c);
                                if (c->pos >= c->len) goto fail;
                                if (c->s[c->pos] == '}') { c->pos++; break; }
                                if (c->s[c->pos] != ',') goto fail;
                                c->pos++;
                            }
                        }
                        if (a.name[0] && asset_count < 64) assets[asset_count++] = a;
                    } else {
                        if (!json_skip_value(c, 1)) goto fail;
                    }
                    json_skip_ws(c);
                    if (c->pos >= c->len) goto fail;
                    if (c->s[c->pos] == ']') { c->pos++; break; }
                    if (c->s[c->pos] != ',') goto fail;
                    c->pos++;
                }
            }
        } else {
            if (!json_skip_value(c, 0)) goto fail;
        }

        json_skip_ws(c);
        if (c->pos >= c->len) goto fail;
        if (c->s[c->pos] == '}') { c->pos++; break; }
        if (c->s[c->pos] != ',') goto fail;
        c->pos++;
    }

    // Match preferred package asset + matching .sha256 asset
    // Never silently convert an installed copy to a ZIP update if the MSI
    // or its checksum is missing, including during manual version selection.
    const char *candidates[2] = {
        mode == UPDATER_PORTABLE ? prod->portable_zip_name : prod->msi_name,
        mode == UPDATER_PORTABLE ? prod->legacy_zip_name : NULL
    };
    for (int ci = 0; ci < 2; ++ci) {
        const char *want = candidates[ci];
        if (!want || !want[0]) continue;
        char want_sha[160];
        int sn = snprintf(want_sha, sizeof(want_sha), "%s.sha256", want);
        if (sn <= 0 || (size_t)sn >= sizeof(want_sha)) continue;

        int pkg_idx = -1, sha_idx = -1;
        for (int i = 0; i < asset_count; ++i) {
            if (pkg_idx < 0 && strcmp(assets[i].name, want) == 0) pkg_idx = i;
            if (sha_idx < 0 && strcmp(assets[i].name, want_sha) == 0) sha_idx = i;
        }
        if (pkg_idx >= 0 && sha_idx >= 0) {
            snprintf(rel->pkg_name, sizeof(rel->pkg_name), "%s", assets[pkg_idx].name);
            snprintf(rel->pkg_browser_url, sizeof(rel->pkg_browser_url), "%s", assets[pkg_idx].browser_url);
            snprintf(rel->pkg_api_url, sizeof(rel->pkg_api_url), "%s", assets[pkg_idx].api_url);
            snprintf(rel->sha_name, sizeof(rel->sha_name), "%s", assets[sha_idx].name);
            snprintf(rel->sha_browser_url, sizeof(rel->sha_browser_url), "%s", assets[sha_idx].browser_url);
            snprintf(rel->sha_api_url, sizeof(rel->sha_api_url), "%s", assets[sha_idx].api_url);
            break;
        }
    }
    parse_ok = 1;
fail:
    free(assets);
    return parse_ok;
}

int updater_parse_releases_json(const char *json, size_t json_len,
                                const UpdaterProduct *prod,
                                UpdaterInstallMode mode, UpdaterRelease *out, int max_out) {
    if (!json || !prod || !out || max_out <= 0) return 0;
    JsonCur cur = { json, json_len, 0 };
    json_skip_ws(&cur);
    if (cur.pos >= cur.len) return 0;

    int count = 0;
    if (cur.s[cur.pos] == '[') {
        cur.pos++;
        json_skip_ws(&cur);
        if (cur.pos < cur.len && cur.s[cur.pos] == ']') return 0;
        for (;;) {
            UpdaterRelease rel;
            if (!json_parse_release_obj(&cur, prod, mode, &rel)) return count;
            if (rel.tag_name[0] && rel.pkg_name[0] && rel.sha_name[0] && count < max_out) {
                out[count++] = rel;
            }
            json_skip_ws(&cur);
            if (cur.pos >= cur.len) break;
            if (cur.s[cur.pos] == ']') break;
            if (cur.s[cur.pos] != ',') break;
            cur.pos++;
        }
    } else if (cur.s[cur.pos] == '{') {
        UpdaterRelease rel;
        if (json_parse_release_obj(&cur, prod, mode, &rel)) {
            if (rel.tag_name[0] && rel.pkg_name[0] && rel.sha_name[0] && count < max_out) {
                out[count++] = rel;
            }
        }
    }
    return count;
}

// ============================================================================
// ZIP extraction (in-process via static zlib, zip-slip hardened, CRC32 checked)
// ============================================================================

int updater_validate_zip_relpath(const char *raw, char *clean, size_t cap) {
    if (!raw || !clean || cap < 2) return 0;
    size_t rlen = strlen(raw);
    if (rlen == 0) return 0;
    if (raw[0] == '/' || raw[0] == '\\') return 0;

    size_t w = 0;
    size_t i = 0;
    while (i < rlen) {
        while (i < rlen && (raw[i] == '/' || raw[i] == '\\')) i++;
        if (i >= rlen) break;
        size_t start = i;
        while (i < rlen && raw[i] != '/' && raw[i] != '\\') {
            unsigned char ch = (unsigned char)raw[i];
            if (ch < 0x20 || ch == ':') return 0;
            i++;
        }
        size_t clen = i - start;
        if (clen == 0) continue;
        if (clen == 1 && raw[start] == '.') continue;
        if (clen == 2 && raw[start] == '.' && raw[start + 1] == '.') return 0;
        if (w > 0) {
            if (w + 1 >= cap) return 0;
            clean[w++] = '/';
        }
        if (w + clen >= cap) return 0;
        memcpy(clean + w, raw + start, clen);
        w += clen;
    }
    clean[w] = 0;
    return w > 0;
}

static uint16_t rd_le16(const uint8_t *p) {
    return (uint16_t)p[0] | ((uint16_t)p[1] << 8);
}

static uint32_t rd_le32(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) |
           ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

#ifdef _WIN32
static void ensure_parent_dirs_w(const wchar_t *file_path) {
    wchar_t tmp[UPDATER_PATH_CAP];
    wcsncpy(tmp, file_path, UPDATER_PATH_CAP - 1);
    tmp[UPDATER_PATH_CAP - 1] = 0;
    for (wchar_t *p = tmp; *p; ++p) {
        if (*p == L'/') *p = L'\\';
    }
    wchar_t *last = wcsrchr(tmp, L'\\');
    if (!last) return;
    *last = 0;
    for (wchar_t *p = tmp + 1; *p; ++p) {
        if (*p == L'\\') {
            if (p > tmp && *(p - 1) == L':') continue;
            *p = 0;
            CreateDirectoryW(tmp, NULL);
            *p = L'\\';
        }
    }
    CreateDirectoryW(tmp, NULL);
}

static int extract_zip_file_w(const wchar_t *zip_path, const wchar_t *dest_dir) {
    FILE *fp = _wfopen(zip_path, L"rb");
    if (!fp) return 0;

    if (_fseeki64(fp, 0, SEEK_END) != 0) { fclose(fp); return 0; }
    int64_t fsize = _ftelli64(fp);
    if (fsize < 22 || (uint64_t)fsize > UPDATER_PKG_MAX) { fclose(fp); return 0; }

    size_t tail_len = (size_t)(fsize < 65557 ? fsize : 65557);
    uint8_t *tail = (uint8_t *)malloc(tail_len);
    if (!tail) { fclose(fp); return 0; }
    if (_fseeki64(fp, fsize - (int64_t)tail_len, SEEK_SET) != 0 ||
        fread(tail, 1, tail_len, fp) != tail_len) {
        free(tail);
        fclose(fp);
        return 0;
    }

    int64_t eocd_off = -1;
    for (int64_t i = (int64_t)tail_len - 22; i >= 0; --i) {
        if (rd_le32(tail + i) == 0x06054b50u) {
            uint16_t comment_len = rd_le16(tail + i + 20);
            if ((size_t)(i + 22 + comment_len) == tail_len) {
                eocd_off = i;
                break;
            }
        }
    }
    if (eocd_off < 0) { free(tail); fclose(fp); return 0; }

    uint16_t total_entries = rd_le16(tail + eocd_off + 10);
    uint32_t cd_size = rd_le32(tail + eocd_off + 12);
    uint32_t cd_off  = rd_le32(tail + eocd_off + 16);
    free(tail);

    if (cd_size == 0 || (uint64_t)cd_off + (uint64_t)cd_size > (uint64_t)fsize) {
        fclose(fp);
        return 0;
    }

    uint8_t *cd = (uint8_t *)malloc(cd_size);
    if (!cd) { fclose(fp); return 0; }
    if (_fseeki64(fp, (int64_t)cd_off, SEEK_SET) != 0 || fread(cd, 1, cd_size, fp) != cd_size) {
        free(cd);
        fclose(fp);
        return 0;
    }

    int ok = 1;
    size_t pos = 0;
    uint8_t *in_buf = (uint8_t *)malloc(65536);
    uint8_t *out_buf = (uint8_t *)malloc(65536);
    if (!in_buf || !out_buf) ok = 0;

    for (uint16_t ei = 0; ok && ei < total_entries; ++ei) {
        if (pos + 46 > cd_size || rd_le32(cd + pos) != 0x02014b50u) { ok = 0; break; }
        uint16_t method  = rd_le16(cd + pos + 10);
        uint32_t exp_crc = rd_le32(cd + pos + 16);
        uint32_t comp_sz = rd_le32(cd + pos + 20);
        uint32_t uncp_sz = rd_le32(cd + pos + 24);
        uint16_t nlen    = rd_le16(cd + pos + 28);
        uint16_t xlen    = rd_le16(cd + pos + 30);
        uint16_t clen    = rd_le16(cd + pos + 32);
        uint32_t lfh_off = rd_le32(cd + pos + 42);
        if (pos + 46u + nlen + xlen + clen > cd_size) { ok = 0; break; }

        char raw_name[1024];
        if (nlen == 0 || nlen >= sizeof(raw_name)) { ok = 0; break; }
        memcpy(raw_name, cd + pos + 46, nlen);
        raw_name[nlen] = 0;
        pos += 46u + nlen + xlen + clen;

        // Directory entry?
        if (raw_name[nlen - 1] == '/' || raw_name[nlen - 1] == '\\') continue;

        char rel[1024];
        if (!updater_validate_zip_relpath(raw_name, rel, sizeof(rel))) { ok = 0; break; }
        if (uncp_sz > UPDATER_ZIP_FILE_MAX) { ok = 0; break; }

        // Read Local File Header
        uint8_t lfh[30];
        if ((uint64_t)lfh_off + 30ull > (uint64_t)fsize ||
            _fseeki64(fp, (int64_t)lfh_off, SEEK_SET) != 0 ||
            fread(lfh, 1, 30, fp) != 30 ||
            rd_le32(lfh) != 0x04034b50u) {
            ok = 0;
            break;
        }
        uint16_t lfh_nlen = rd_le16(lfh + 26);
        uint16_t lfh_xlen = rd_le16(lfh + 28);
        uint64_t data_off = (uint64_t)lfh_off + 30ull + lfh_nlen + lfh_xlen;
        if (data_off + comp_sz > (uint64_t)fsize || _fseeki64(fp, (int64_t)data_off, SEEK_SET) != 0) {
            ok = 0;
            break;
        }

        wchar_t rel_w[1024];
        int nw = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, rel, -1, rel_w, 1024);
        if (nw <= 0) { ok = 0; break; }
        for (wchar_t *q = rel_w; *q; ++q) {
            if (*q == L'/') *q = L'\\';
        }
        wchar_t out_path[UPDATER_PATH_CAP];
        int pn = _snwprintf(out_path, UPDATER_PATH_CAP, L"%ls\\%ls", dest_dir, rel_w);
        if (pn <= 0 || pn >= UPDATER_PATH_CAP) { ok = 0; break; }
        ensure_parent_dirs_w(out_path);

        FILE *ofp = _wfopen(out_path, L"wb");
        if (!ofp) { ok = 0; break; }

        uint32_t crc = 0;
        uint32_t written_total = 0;

        if (method == 0) {
            if (comp_sz != uncp_sz) { ok = 0; }
            uint32_t rem = comp_sz;
            while (ok && rem > 0) {
                size_t chunk = rem < 65536u ? rem : 65536u;
                if (fread(in_buf, 1, chunk, fp) != chunk || fwrite(in_buf, 1, chunk, ofp) != chunk) {
                    ok = 0;
                    break;
                }
                crc = launcher_crc32(crc, in_buf, chunk);
                rem -= (uint32_t)chunk;
                written_total += (uint32_t)chunk;
            }
        } else if (method == 8) {
            z_stream zs;
            memset(&zs, 0, sizeof(zs));
            zs.zalloc = zip_alloc;
            zs.zfree = zip_free;
            if (z_inflateInit2_(&zs, -MAX_WBITS, ZLIB_VERSION, (int)sizeof(zs)) != Z_OK) {
                ok = 0;
            } else {
                uint32_t rem = comp_sz;
                int zret = Z_OK;
                while (ok && zret != Z_STREAM_END) {
                    if (zs.avail_in == 0 && rem > 0) {
                        size_t chunk = rem < 65536u ? rem : 65536u;
                        if (fread(in_buf, 1, chunk, fp) != chunk) { ok = 0; break; }
                        rem -= (uint32_t)chunk;
                        zs.next_in = in_buf;
                        zs.avail_in = (uInt)chunk;
                    }
                    zs.next_out = out_buf;
                    zs.avail_out = 65536u;
                    unsigned before = zs.avail_in;
                    zret = z_inflate(&zs, Z_NO_FLUSH);
                    if (zret != Z_OK && zret != Z_STREAM_END) { ok = 0; break; }
                    size_t produced = 65536u - zs.avail_out;
                    if (!produced && before == zs.avail_in && zret != Z_STREAM_END) { ok = 0; break; }
                    if (produced > 0) {
                        if (written_total + produced > uncp_sz || fwrite(out_buf, 1, produced, ofp) != produced) {
                            ok = 0;
                            break;
                        }
                        crc = launcher_crc32(crc, out_buf, produced);
                        written_total += (uint32_t)produced;
                    }
                }
                if (rem || zs.avail_in) ok = 0;
                z_inflateEnd(&zs);
            }
        } else {
            ok = 0;
        }

        if (fclose(ofp) != 0) ok = 0;
        if (ok && (written_total != uncp_sz || (uint32_t)crc != exp_crc)) ok = 0;
    }

    free(in_buf);
    free(out_buf);
    free(cd);
    fclose(fp);
    return ok;
}

int updater_extract_zip_file_utf8(const char *zip_path, const char *dest_dir) {
    wchar_t wz[UPDATER_PATH_CAP], wd[UPDATER_PATH_CAP];
    if (!MultiByteToWideChar(CP_UTF8, 0, zip_path, -1, wz, UPDATER_PATH_CAP)) return 0;
    if (!MultiByteToWideChar(CP_UTF8, 0, dest_dir, -1, wd, UPDATER_PATH_CAP)) return 0;
    return extract_zip_file_w(wz, wd);
}

#else // POSIX version for Linux unit testing of ZIP extractor

static void ensure_parent_dirs_posix(const char *file_path) {
    char tmp[UPDATER_PATH_CAP];
    snprintf(tmp, sizeof(tmp), "%s", file_path);
    char *last = strrchr(tmp, '/');
    if (!last) return;
    *last = 0;
    for (char *p = tmp + 1; *p; ++p) {
        if (*p == '/') {
            *p = 0;
            mkdir(tmp, 0755);
            *p = '/';
        }
    }
    mkdir(tmp, 0755);
}

int updater_extract_zip_file_utf8(const char *zip_path, const char *dest_dir) {
    FILE *fp = fopen(zip_path, "rb");
    if (!fp) return 0;
    if (fseek(fp, 0, SEEK_END) != 0) { fclose(fp); return 0; }
    long fsize = ftell(fp);
    if (fsize < 22) { fclose(fp); return 0; }

    size_t tail_len = (size_t)(fsize < 65557 ? fsize : 65557);
    uint8_t *tail = (uint8_t *)malloc(tail_len);
    if (!tail) { fclose(fp); return 0; }
    if (fseek(fp, fsize - (long)tail_len, SEEK_SET) != 0 || fread(tail, 1, tail_len, fp) != tail_len) {
        free(tail); fclose(fp); return 0;
    }

    long eocd_off = -1;
    for (long i = (long)tail_len - 22; i >= 0; --i) {
        if (rd_le32(tail + i) == 0x06054b50u) {
            uint16_t comment_len = rd_le16(tail + i + 20);
            if ((size_t)(i + 22 + comment_len) == tail_len) { eocd_off = i; break; }
        }
    }
    if (eocd_off < 0) { free(tail); fclose(fp); return 0; }
    uint16_t total_entries = rd_le16(tail + eocd_off + 10);
    uint32_t cd_size = rd_le32(tail + eocd_off + 12);
    uint32_t cd_off  = rd_le32(tail + eocd_off + 16);
    free(tail);

    if (cd_size == 0 || (uint64_t)cd_off + cd_size > (uint64_t)fsize) { fclose(fp); return 0; }
    uint8_t *cd = (uint8_t *)malloc(cd_size);
    if (!cd) { fclose(fp); return 0; }
    if (fseek(fp, (long)cd_off, SEEK_SET) != 0 || fread(cd, 1, cd_size, fp) != cd_size) {
        free(cd); fclose(fp); return 0;
    }

    int ok = 1;
    size_t pos = 0;
    uint8_t *in_buf = (uint8_t *)malloc(65536);
    uint8_t *out_buf = (uint8_t *)malloc(65536);
    if (!in_buf || !out_buf) ok = 0;

    for (uint16_t ei = 0; ok && ei < total_entries; ++ei) {
        if (pos + 46 > cd_size || rd_le32(cd + pos) != 0x02014b50u) { ok = 0; break; }
        uint16_t method  = rd_le16(cd + pos + 10);
        uint32_t exp_crc = rd_le32(cd + pos + 16);
        uint32_t comp_sz = rd_le32(cd + pos + 20);
        uint32_t uncp_sz = rd_le32(cd + pos + 24);
        uint16_t nlen    = rd_le16(cd + pos + 28);
        uint16_t xlen    = rd_le16(cd + pos + 30);
        uint16_t clen    = rd_le16(cd + pos + 32);
        uint32_t lfh_off = rd_le32(cd + pos + 42);
        if (pos + 46u + nlen + xlen + clen > cd_size) { ok = 0; break; }
        char raw_name[1024];
        if (nlen == 0 || nlen >= sizeof(raw_name)) { ok = 0; break; }
        memcpy(raw_name, cd + pos + 46, nlen);
        raw_name[nlen] = 0;
        pos += 46u + nlen + xlen + clen;
        if (raw_name[nlen - 1] == '/' || raw_name[nlen - 1] == '\\') continue;

        char rel[1024];
        if (!updater_validate_zip_relpath(raw_name, rel, sizeof(rel))) { ok = 0; break; }
        uint8_t lfh[30];
        if (fseek(fp, (long)lfh_off, SEEK_SET) != 0 || fread(lfh, 1, 30, fp) != 30 ||
            rd_le32(lfh) != 0x04034b50u) { ok = 0; break; }
        uint64_t data_off = (uint64_t)lfh_off + 30ull + rd_le16(lfh + 26) + rd_le16(lfh + 28);
        if (fseek(fp, (long)data_off, SEEK_SET) != 0) { ok = 0; break; }

        char out_path[UPDATER_PATH_CAP];
        int pn = snprintf(out_path, sizeof(out_path), "%s/%s", dest_dir, rel);
        if (pn <= 0 || (size_t)pn >= sizeof(out_path)) { ok = 0; break; }
        ensure_parent_dirs_posix(out_path);
        FILE *ofp = fopen(out_path, "wb");
        if (!ofp) { ok = 0; break; }

        uint32_t crc = 0;
        uint32_t written_total = 0;
        if (method == 0) {
            uint32_t rem = comp_sz;
            while (ok && rem > 0) {
                size_t chunk = rem < 65536u ? rem : 65536u;
                if (fread(in_buf, 1, chunk, fp) != chunk || fwrite(in_buf, 1, chunk, ofp) != chunk) { ok = 0; break; }
                crc = launcher_crc32(crc, in_buf, chunk);
                rem -= (uint32_t)chunk;
                written_total += (uint32_t)chunk;
            }
        } else if (method == 8) {
            z_stream zs;
            memset(&zs, 0, sizeof(zs));
            zs.zalloc = zip_alloc;
            zs.zfree = zip_free;
            if (z_inflateInit2_(&zs, -MAX_WBITS, ZLIB_VERSION, (int)sizeof(zs)) != Z_OK) { ok = 0; }
            else {
                uint32_t rem = comp_sz;
                int zret = Z_OK;
                while (ok && zret != Z_STREAM_END) {
                    if (zs.avail_in == 0 && rem > 0) {
                        size_t chunk = rem < 65536u ? rem : 65536u;
                        if (fread(in_buf, 1, chunk, fp) != chunk) { ok = 0; break; }
                        rem -= (uint32_t)chunk;
                        zs.next_in = in_buf;
                        zs.avail_in = (uInt)chunk;
                    }
                    zs.next_out = out_buf;
                    zs.avail_out = 65536u;
                    unsigned before = zs.avail_in;
                    zret = z_inflate(&zs, Z_NO_FLUSH);
                    if (zret != Z_OK && zret != Z_STREAM_END) { ok = 0; break; }
                    size_t produced = 65536u - zs.avail_out;
                    if (!produced && before == zs.avail_in && zret != Z_STREAM_END) { ok = 0; break; }
                    if (produced > 0) {
                        if (written_total + produced > uncp_sz || fwrite(out_buf, 1, produced, ofp) != produced) { ok = 0; break; }
                        crc = launcher_crc32(crc, out_buf, produced);
                        written_total += (uint32_t)produced;
                    }
                }
                if (rem || zs.avail_in) ok = 0;
                z_inflateEnd(&zs);
            }
        } else {
            ok = 0;
        }
        if (fclose(ofp) != 0) ok = 0;
        if (ok && (written_total != uncp_sz || (uint32_t)crc != exp_crc)) ok = 0;
    }

    free(in_buf);
    free(out_buf);
    free(cd);
    fclose(fp);
    return ok;
}
#endif

// ============================================================================
// Windows WinHTTP + BCrypt SHA-256 + Atomic Staged Updater
// ============================================================================

#ifdef _WIN32

static int win_file_exists(const wchar_t *path) {
    DWORD a = GetFileAttributesW(path);
    return (a != INVALID_FILE_ATTRIBUTES) && !(a & FILE_ATTRIBUTE_DIRECTORY);
}

static int win_dir_exists(const wchar_t *path) {
    DWORD a = GetFileAttributesW(path);
    return (a != INVALID_FILE_ATTRIBUTES) && (a & FILE_ATTRIBUTE_DIRECTORY);
}

static int win_path_exists(const wchar_t *path) {
    return GetFileAttributesW(path) != INVALID_FILE_ATTRIBUTES;
}

static int win_join(wchar_t *out, size_t cap, const wchar_t *a, const wchar_t *b) {
    size_t la = wcslen(a), lb = wcslen(b);
    size_t sep = (la > 0 && a[la - 1] != L'\\' && a[la - 1] != L'/') ? 1 : 0;
    if (la + sep + lb >= cap) {
        if (cap) out[0] = 0;
        return 0;
    }
    wmemcpy(out, a, la);
    if (sep) out[la++] = L'\\';
    wmemcpy(out + la, b, lb + 1);
    return 1;
}

static int win_read_text_utf8(const wchar_t *path, char *out, size_t cap) {
    if (!out || cap == 0) return 0;
    out[0] = 0;
    HANDLE h = CreateFileW(path, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE, NULL, OPEN_EXISTING, 0, NULL);
    if (h == INVALID_HANDLE_VALUE) return 0;
    DWORD got = 0;
    BOOL ok = ReadFile(h, out, (DWORD)(cap - 1), &got, NULL);
    CloseHandle(h);
    if (!ok) { out[0] = 0; return 0; }
    out[got] = 0;
    while (got > 0 && (out[got - 1] == '\r' || out[got - 1] == '\n' ||
                       out[got - 1] == ' ' || out[got - 1] == '\t')) {
        out[--got] = 0;
    }
    return 1;
}

static int win_get_env_utf8(const char *prefix, const char *suffix, char *out, size_t cap) {
    char name_a[128];
    if (prefix && prefix[0]) snprintf(name_a, sizeof(name_a), "%s_%s", prefix, suffix);
    else snprintf(name_a, sizeof(name_a), "%s", suffix);
    wchar_t name_w[128];
    if (!MultiByteToWideChar(CP_UTF8, 0, name_a, -1, name_w, 128)) return 0;
    wchar_t val_w[1024];
    DWORD n = GetEnvironmentVariableW(name_w, val_w, 1024);
    if (n == 0 || n >= 1024) return 0;
    int m = WideCharToMultiByte(CP_UTF8, 0, val_w, -1, out, (int)cap, NULL, NULL);
    return m > 1;
}

static void win_remove_tree(const wchar_t *path) {
    DWORD a = GetFileAttributesW(path);
    if (a == INVALID_FILE_ATTRIBUTES) return;
    if (!(a & FILE_ATTRIBUTE_DIRECTORY)) {
        SetFileAttributesW(path, FILE_ATTRIBUTE_NORMAL);
        DeleteFileW(path);
        return;
    }
    wchar_t pattern[UPDATER_PATH_CAP];
    if (win_join(pattern, UPDATER_PATH_CAP, path, L"*")) {
        WIN32_FIND_DATAW fd;
        HANDLE h = FindFirstFileW(pattern, &fd);
        if (h != INVALID_HANDLE_VALUE) {
            do {
                if (wcscmp(fd.cFileName, L".") == 0 || wcscmp(fd.cFileName, L"..") == 0) continue;
                wchar_t child[UPDATER_PATH_CAP];
                if (win_join(child, UPDATER_PATH_CAP, path, fd.cFileName)) {
                    win_remove_tree(child);
                }
            } while (FindNextFileW(h, &fd));
            FindClose(h);
        }
    }
    SetFileAttributesW(path, FILE_ATTRIBUTE_NORMAL);
    RemoveDirectoryW(path);
}

static const wchar_t *const k_obsolete_bin_files[] = {
    L"halo3.exe",
    L"xiso.exe",
    L"xex2pe.exe",
    L"shaderpack.exe",
    L"extract-odst-dlc.exe",
    L"h3botnav.dll",
    L"update.ps1",
    NULL
};

static int win_obsolete_bin_file(const wchar_t *name) {
    for (int i = 0; k_obsolete_bin_files[i]; ++i) {
        if (_wcsicmp(name, k_obsolete_bin_files[i]) == 0) return 1;
    }
    return 0;
}

static int win_release_payload(const UpdaterProduct *prod, const wchar_t *root) {
    const wchar_t *required[] = { prod->launcher_exe, prod->tool_bin_rel, prod->shader_pack_rel };
    for (size_t i = 0; i < sizeof(required) / sizeof(required[0]); ++i) {
        if (!required[i]) continue;
        wchar_t path[UPDATER_PATH_CAP];
        WIN32_FILE_ATTRIBUTE_DATA info;
        if (!win_join(path, UPDATER_PATH_CAP, root, required[i]) ||
            !GetFileAttributesExW(path, GetFileExInfoStandard, &info) ||
            (info.dwFileAttributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT)) ||
            (!info.nFileSizeHigh && !info.nFileSizeLow)) {
            return 0;
        }
    }
    return 1;
}

static int win_copy_tree_filtered(const wchar_t *src, const wchar_t *dst, int skip_obsolete_bin) {
    DWORD a = GetFileAttributesW(src);
    if (a == INVALID_FILE_ATTRIBUTES) return 0;
    if (!(a & FILE_ATTRIBUTE_DIRECTORY)) {
        ensure_parent_dirs_w(dst);
        return CopyFileW(src, dst, FALSE) ? 1 : 0;
    }
    CreateDirectoryW(dst, NULL);
    wchar_t pattern[UPDATER_PATH_CAP];
    if (!win_join(pattern, UPDATER_PATH_CAP, src, L"*")) return 0;
    WIN32_FIND_DATAW fd;
    HANDLE h = FindFirstFileW(pattern, &fd);
    if (h == INVALID_HANDLE_VALUE) return 1;
    int ok = 1;
    do {
        if (wcscmp(fd.cFileName, L".") == 0 || wcscmp(fd.cFileName, L"..") == 0) continue;
        if (_wcsicmp(fd.cFileName, L"update.ps1") == 0) continue;
        if (skip_obsolete_bin && win_obsolete_bin_file(fd.cFileName) &&
            !(fd.dwFileAttributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT))) continue;
        wchar_t cs[UPDATER_PATH_CAP], cd[UPDATER_PATH_CAP];
        if (!win_join(cs, UPDATER_PATH_CAP, src, fd.cFileName) ||
            !win_join(cd, UPDATER_PATH_CAP, dst, fd.cFileName)) {
            ok = 0;
            break;
        }
        if (!win_copy_tree_filtered(cs, cd, 0)) {
            ok = 0;
            break;
        }
    } while (FindNextFileW(h, &fd));
    FindClose(h);
    return ok;
}

static int win_sha256_file(const wchar_t *path, char out_hex[65]) {
    out_hex[0] = 0;
    BCRYPT_ALG_HANDLE hAlg = NULL;
    BCRYPT_HASH_HANDLE hHash = NULL;
    HANDLE hf = INVALID_HANDLE_VALUE;
    uint8_t *buf = NULL;
    int ok = 0;

    if (BCryptOpenAlgorithmProvider(&hAlg, BCRYPT_SHA256_ALGORITHM, NULL, 0) != 0) goto done;
    if (BCryptCreateHash(hAlg, &hHash, NULL, 0, NULL, 0, 0) != 0) goto done;

    hf = CreateFileW(path, GENERIC_READ, FILE_SHARE_READ, NULL, OPEN_EXISTING, FILE_FLAG_SEQUENTIAL_SCAN, NULL);
    if (hf == INVALID_HANDLE_VALUE) goto done;

    buf = (uint8_t *)malloc(65536);
    if (!buf) goto done;

    for (;;) {
        DWORD got = 0;
        if (!ReadFile(hf, buf, 65536, &got, NULL)) goto done;
        if (got == 0) break;
        if (BCryptHashData(hHash, buf, got, 0) != 0) goto done;
    }

    uint8_t digest[32];
    if (BCryptFinishHash(hHash, digest, 32, 0) != 0) goto done;

    static const char hex[] = "0123456789abcdef";
    for (int i = 0; i < 32; ++i) {
        out_hex[i * 2]     = hex[digest[i] >> 4];
        out_hex[i * 2 + 1] = hex[digest[i] & 0xF];
    }
    out_hex[64] = 0;
    ok = 1;

done:
    free(buf);
    if (hf != INVALID_HANDLE_VALUE) CloseHandle(hf);
    if (hHash) BCryptDestroyHash(hHash);
    if (hAlg) BCryptCloseAlgorithmProvider(hAlg, 0);
    return ok;
}

static HINTERNET win_http_open_session(const char *user_agent) {
    wchar_t ua_w[128] = L"halo3-pc-updater";
    if (user_agent && user_agent[0]) {
        MultiByteToWideChar(CP_UTF8, 0, user_agent, -1, ua_w, 128);
    }
    HINTERNET hSession = WinHttpOpen(ua_w, WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY,
                                     WINHTTP_NO_PROXY_NAME, WINHTTP_NO_PROXY_BYPASS, 0);
    if (!hSession) {
        hSession = WinHttpOpen(ua_w, WINHTTP_ACCESS_TYPE_DEFAULT_PROXY,
                               WINHTTP_NO_PROXY_NAME, WINHTTP_NO_PROXY_BYPASS, 0);
    }
    if (hSession) {
        DWORD protos = WINHTTP_FLAG_SECURE_PROTOCOL_TLS1_2 | 0x00002000u; // TLS 1.2 | TLS 1.3
        if (!WinHttpSetOption(hSession, WINHTTP_OPTION_SECURE_PROTOCOLS, &protos, sizeof(protos))) {
            protos = WINHTTP_FLAG_SECURE_PROTOCOL_TLS1_2;
            WinHttpSetOption(hSession, WINHTTP_OPTION_SECURE_PROTOCOLS, &protos, sizeof(protos));
        }
    }
    return hSession;
}

static int win_http_crack(const char *url_utf8, int allow_http,
                          wchar_t host[256], INTERNET_PORT *port,
                          wchar_t path[1024], int *is_https) {
    wchar_t url_w[1536];
    if (!MultiByteToWideChar(CP_UTF8, 0, url_utf8, -1, url_w, 1536)) return 0;

    URL_COMPONENTS uc;
    ZeroMemory(&uc, sizeof(uc));
    uc.dwStructSize = sizeof(uc);
    uc.lpszHostName = host;
    uc.dwHostNameLength = 256;
    uc.lpszUrlPath = path;
    uc.dwUrlPathLength = 1024;
    if (!WinHttpCrackUrl(url_w, 0, 0, &uc)) return 0;
    if (uc.nScheme == INTERNET_SCHEME_HTTPS) {
        *is_https = 1;
    } else if (uc.nScheme == INTERNET_SCHEME_HTTP && allow_http) {
        *is_https = 0;
    } else {
        return 0;
    }
    *port = uc.nPort;
    return host[0] != 0;
}

static int win_http_is_github_api(const wchar_t *host, INTERNET_PORT port, int is_https) {
    return is_https && port == INTERNET_DEFAULT_HTTPS_PORT && _wcsicmp(host, L"api.github.com") == 0;
}

static int win_http_get(const char *user_agent, const char *url_utf8, int allow_http,
                        const char *accept_hdr, const char *token_utf8,
                        int timeout_ms, uint64_t max_bytes,
                        char **out_buf, size_t *out_len, const wchar_t *dest_file,
                        volatile LONG *cancel_requested) {
    wchar_t host[256], path[1024];
    INTERNET_PORT port = 0;
    int is_https = 0;
    if (!win_http_crack(url_utf8, allow_http, host, &port, path, &is_https)) return 0;

    HINTERNET hSession = win_http_open_session(user_agent);
    if (!hSession) return 0;

    WinHttpSetTimeouts(hSession, timeout_ms, timeout_ms, timeout_ms, timeout_ms);

    HINTERNET hConnect = WinHttpConnect(hSession, host, port, 0);
    HINTERNET hRequest = NULL;
    HANDLE hf = INVALID_HANDLE_VALUE;
    char *mem = NULL;
    size_t cap = 0, used = 0;
    int ok = 0;

    if (!hConnect) goto done;

    DWORD req_flags = is_https ? WINHTTP_FLAG_SECURE : 0;
    hRequest = WinHttpOpenRequest(hConnect, L"GET", path, NULL, WINHTTP_NO_REFERER,
                                  WINHTTP_DEFAULT_ACCEPT_TYPES, req_flags);
    if (!hRequest) goto done;

    if (accept_hdr && accept_hdr[0]) {
        wchar_t hdr[256];
        wchar_t acc_w[192];
        if (MultiByteToWideChar(CP_UTF8, 0, accept_hdr, -1, acc_w, 192)) {
            _snwprintf(hdr, 256, L"Accept: %ls\r\n", acc_w);
            hdr[255] = 0;
            WinHttpAddRequestHeaders(hRequest, hdr, (DWORD)-1, WINHTTP_ADDREQ_FLAG_ADD | WINHTTP_ADDREQ_FLAG_REPLACE);
        }
    }
    if (token_utf8 && token_utf8[0] && win_http_is_github_api(host, port, is_https)) {
        wchar_t tok_w[512], hdr[600];
        if (MultiByteToWideChar(CP_UTF8, 0, token_utf8, -1, tok_w, 512)) {
            _snwprintf(hdr, 600, L"Authorization: Bearer %ls\r\n", tok_w);
            hdr[599] = 0;
            WinHttpAddRequestHeaders(hRequest, hdr, (DWORD)-1, WINHTTP_ADDREQ_FLAG_ADD | WINHTTP_ADDREQ_FLAG_REPLACE);
        }
    }

    if (!WinHttpSendRequest(hRequest, WINHTTP_NO_ADDITIONAL_HEADERS, 0, WINHTTP_NO_REQUEST_DATA, 0, 0, 0)) goto done;
    if (!WinHttpReceiveResponse(hRequest, NULL)) goto done;

    DWORD status = 0, status_sz = sizeof(status);
    if (!WinHttpQueryHeaders(hRequest, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
                             WINHTTP_HEADER_NAME_BY_INDEX, &status, &status_sz, WINHTTP_NO_HEADER_INDEX)) goto done;
    if (status < 200 || status >= 300) goto done;

    if (dest_file) {
        hf = CreateFileW(dest_file, GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
        if (hf == INVALID_HANDLE_VALUE) goto done;
    } else {
        cap = 8192;
        mem = (char *)malloc(cap);
        if (!mem) goto done;
    }

    uint64_t total_read = 0;
    uint8_t chunk[32768];
    for (;;) {
        if (cancel_requested && InterlockedCompareExchange(cancel_requested, 0, 0) != 0) goto done;
        DWORD avail = 0;
        if (!WinHttpQueryDataAvailable(hRequest, &avail)) goto done;
        if (avail == 0) break;
        while (avail > 0) {
            if (cancel_requested && InterlockedCompareExchange(cancel_requested, 0, 0) != 0) goto done;
            DWORD to_read = avail < sizeof(chunk) ? avail : (DWORD)sizeof(chunk);
            DWORD got = 0;
            if (!WinHttpReadData(hRequest, chunk, to_read, &got)) goto done;
            if (got == 0) break;
            total_read += got;
            if (total_read > max_bytes) goto done;
            if (dest_file) {
                DWORD wr = 0;
                if (!WriteFile(hf, chunk, got, &wr, NULL) || wr != got) goto done;
            } else {
                if (used + got + 1 > cap) {
                    size_t ncap = cap * 2;
                    while (ncap < used + got + 1) ncap *= 2;
                    char *nmem = (char *)realloc(mem, ncap);
                    if (!nmem) goto done;
                    mem = nmem;
                    cap = ncap;
                }
                memcpy(mem + used, chunk, got);
                used += got;
            }
            avail -= got;
        }
    }

    if (dest_file) {
        CloseHandle(hf);
        hf = INVALID_HANDLE_VALUE;
    } else {
        mem[used] = 0;
        *out_buf = mem;
        *out_len = used;
        mem = NULL;
    }
    ok = 1;

done:
    if (hf != INVALID_HANDLE_VALUE) {
        CloseHandle(hf);
        if (!ok && dest_file) DeleteFileW(dest_file);
    }
    free(mem);
    if (hRequest) WinHttpCloseHandle(hRequest);
    if (hConnect) WinHttpCloseHandle(hConnect);
    WinHttpCloseHandle(hSession);
    return ok;
}

static void win_resolve_api_base(const UpdaterProduct *prod, char api_base[512], char token[512]) {
    api_base[0] = 0;
    token[0] = 0;
    if (win_get_env_utf8(prod->env_prefix, "UPDATE_API_BASE", api_base, 512)) {
        size_t len = strlen(api_base);
        while (len > 0 && api_base[len - 1] == '/') api_base[--len] = 0;
    } else {
        char repo[256];
        if (!win_get_env_utf8(prod->env_prefix, "UPDATE_REPO", repo, sizeof(repo))) {
            snprintf(repo, sizeof(repo), "%s", prod->default_repo);
        }
        snprintf(api_base, 512, "https://api.github.com/repos/%s", repo);
    }
    if (!win_get_env_utf8(prod->env_prefix, "UPDATE_TOKEN", token, 512)) {
        if (!win_get_env_utf8(prod->env_prefix, "GITHUB_TOKEN", token, 512)) {
            win_get_env_utf8(NULL, "GITHUB_TOKEN", token, 512);
        }
    }
}

static int win_is_safe_tag(const char *tag) {
    if (!tag || !tag[0]) return 0;
    for (const char *p = tag; *p; ++p) {
        int ok = (*p >= 'A' && *p <= 'Z') || (*p >= 'a' && *p <= 'z') ||
                 (*p >= '0' && *p <= '9') || *p == '.' || *p == '_' || *p == '-';
        if (!ok) return 0;
    }
    return 1;
}

int updater_win_list_versions(const UpdaterProduct *prod, const wchar_t *install_dir,
                              const wchar_t *current_version, wchar_t tags[][64],
                              int is_pre[], int max_out) {
    if (!prod || !install_dir || !current_version || !tags || !is_pre || max_out <= 0) return 0;
    wchar_t managed[2];
    if (GetEnvironmentVariableW(L"RECOMPLAUNCHER", managed, 2) == 1 && managed[0] == L'1') return 0;

    char api_base[512], token[512], list_url[600];
    win_resolve_api_base(prod, api_base, token);
    snprintf(list_url, sizeof(list_url), "%s/releases?per_page=20", api_base);

    char *json = NULL;
    size_t json_len = 0;
    if (!win_http_get(prod->user_agent, list_url, 1, "application/vnd.github+json",
                      token, 4000, UPDATER_JSON_MAX, &json, &json_len, NULL, NULL)) {
        return 0;
    }

    UpdaterRelease rels[UPDATER_MAX_RELEASES];
    UpdaterInstallMode mode = updater_win_install_mode(prod, install_dir, current_version);
    // Windows Installer blocks downgrades. Only offer supported targets.
    UpdaterParsedVer local;
    char version[128];
    int installed = mode != UPDATER_PORTABLE &&
                    WideCharToMultiByte(CP_UTF8, 0, current_version, -1, version, sizeof(version), NULL, NULL) &&
                    updater_parse_version(version, &local);
    int n = updater_parse_releases_json(json, json_len, prod, mode, rels, UPDATER_MAX_RELEASES);
    free(json);

    int count = 0;
    for (int i = 0; i < n && count < max_out; ++i) {
        if (rels[i].draft || !rels[i].tag_name[0]) continue;
        UpdaterParsedVer candidate;
        if (installed && (!updater_parse_version(rels[i].tag_name, &candidate) ||
                          updater_compare_version(&candidate, &local) < 0)) continue;
        int nw = MultiByteToWideChar(CP_UTF8, 0, rels[i].tag_name, -1, tags[count], 63);
        if (nw <= 0) continue;
        tags[count][63] = 0;
        is_pre[count] = rels[i].prerelease ? 1 : 0;
        count++;
    }
    return count;
}

typedef struct {
    wchar_t orig[UPDATER_PATH_CAP];
    wchar_t backup[UPDATER_PATH_CAP];
    int     had_backup;
} SwapEntry;

// Only a registration for this exact directory owns this launcher. A portable
// copy can coexist with either installer on the same Windows account.
static int win_registered_here(const wchar_t *key, const wchar_t *dir) {
    wchar_t path[UPDATER_PATH_CAP];
    DWORD size = sizeof(path);
    if (RegGetValueW(HKEY_CURRENT_USER, key, L"InstallLocation", RRF_RT_REG_SZ,
                     NULL, path, &size) != ERROR_SUCCESS) return 0;
    size_t n = wcslen(path);
    while (n && (path[n-1] == L'\\' || path[n-1] == L'/')) path[--n] = 0;
    return n && _wcsicmp(path, dir) == 0;
}

UpdaterInstallMode updater_win_install_mode(const UpdaterProduct *prod, const wchar_t *dir,
                                             const wchar_t *version) {
    if (win_registered_here(prod->msi_reg_key, dir)) {
        // The previous native updater can replace an MSI launcher from a ZIP.
        // VERSION then describes the new files, not the installed MSI.
        wchar_t tag[128];
        DWORD size = sizeof(tag);
        if (RegGetValueW(HKEY_CURRENT_USER, prod->msi_reg_key, L"InstalledTag",
                         RRF_RT_REG_SZ, NULL, tag, &size) == ERROR_SUCCESS &&
            version && _wcsicmp(tag, version) == 0) return UPDATER_MSI;
        return UPDATER_MIGRATE;
    }
    if (win_registered_here(prod->uninst_reg_key, dir)) return UPDATER_MIGRATE;
    return UPDATER_PORTABLE;
}

static void win_retire_legacy(const UpdaterProduct *prod, const wchar_t *dir) {
    if (!win_registered_here(prod->uninst_reg_key, dir)) return;
    // Never run the NSIS uninstaller: it would remove the files now owned
    // by Windows Installer. Only retire the obsolete uninstall entry.
    wchar_t path[UPDATER_PATH_CAP];
    if (!win_join(path, UPDATER_PATH_CAP, dir, L"Uninstall.exe")) return;
    if (!DeleteFileW(path) && GetLastError() != ERROR_FILE_NOT_FOUND) return;
    wchar_t programs[MAX_PATH];
    if (SUCCEEDED(SHGetFolderPathW(NULL, CSIDL_PROGRAMS, NULL, SHGFP_TYPE_CURRENT, programs)) &&
        win_join(path, UPDATER_PATH_CAP, programs, prod->uninstall_link)) {
        DeleteFileW(path);
    }
    RegDeleteKeyW(HKEY_CURRENT_USER, prod->uninst_reg_key);
}

void updater_win_finish_migration(const UpdaterProduct *prod, const wchar_t *dir,
                                  const wchar_t *version) {
    UpdaterInstallMode mode = updater_win_install_mode(prod, dir, version);
    wchar_t path[UPDATER_PATH_CAP];
    if (mode == UPDATER_PORTABLE) {
        // Retire legacy multi-exe bin files after a unified portable ZIP is unpacked over an older folder.
        wchar_t bin[UPDATER_PATH_CAP];
        if (!win_join(path, UPDATER_PATH_CAP, dir, L"portable.txt") || !win_file_exists(path) ||
            !win_join(bin, UPDATER_PATH_CAP, dir, L"bin") || !win_dir_exists(bin) ||
            (GetFileAttributesW(bin) & FILE_ATTRIBUTE_REPARSE_POINT) ||
            !win_release_payload(prod, dir)) return;
        for (int i = 0; k_obsolete_bin_files[i]; ++i) {
            if (!win_join(path, UPDATER_PATH_CAP, bin, k_obsolete_bin_files[i])) return;
            DWORD attr = GetFileAttributesW(path);
            if (attr != INVALID_FILE_ATTRIBUTES &&
                !(attr & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT))) {
                DeleteFileW(path);
            }
        }
        return;
    }
    if (mode != UPDATER_MSI) return;
    win_retire_legacy(prod, dir);
    if (win_join(path, UPDATER_PATH_CAP, dir, prod->launcher_exe) &&
        wcslen(path) + 9 < UPDATER_PATH_CAP) {
        size_t n = wcslen(path);
        wcscat(path, L".old"); // Last ZIP update from the previous launcher.
        DeleteFileW(path);
        wcscpy(path + n, L".msi-old");
        DeleteFileW(path);
    }
}

// Read the package as a database, without starting an installation session.
static int win_msi_property(MSIHANDLE db, const wchar_t *sql, const wchar_t *expected) {
    MSIHANDLE view = 0, row = 0;
    wchar_t value[128];
    DWORD n = 128;
    int match = MsiDatabaseOpenViewW(db, sql, &view) == ERROR_SUCCESS &&
                MsiViewExecute(view, 0) == ERROR_SUCCESS &&
                MsiViewFetch(view, &row) == ERROR_SUCCESS &&
                MsiRecordGetStringW(row, 1, value, &n) == ERROR_SUCCESS &&
                _wcsicmp(value, expected) == 0;
    if (row) MsiCloseHandle(row);
    if (view) MsiCloseHandle(view);
    return match;
}

static int win_install_msi(const UpdaterProduct *prod, const wchar_t *dir,
                           const wchar_t *package, const char *tag,
                           const wchar_t *ver_path, volatile LONG *cancel) {
    wchar_t release[128], launcher[UPDATER_PATH_CAP];
    wchar_t backup[UPDATER_PATH_CAP], properties[UPDATER_PATH_CAP + 96];
    if (!MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, tag, -1, release, 128) ||
        !win_join(launcher, UPDATER_PATH_CAP, dir, prod->launcher_exe) ||
        wcschr(dir, L'"') || wcslen(launcher) + 9 >= UPDATER_PATH_CAP) return 0;

    // A stale EXE install must not replace an MSI registered elsewhere.
    if (RegGetValueW(HKEY_CURRENT_USER, prod->msi_reg_key, L"InstallLocation",
                     RRF_RT_REG_SZ, NULL, NULL, NULL) == ERROR_SUCCESS &&
        !win_registered_here(prod->msi_reg_key, dir)) return 0;
    MSIHANDLE db = 0;
    if (MsiOpenDatabaseW(package, MSIDBOPEN_READONLY, &db) != ERROR_SUCCESS) return 0;
    int matches = win_msi_property(db, L"SELECT `Value` FROM `Property` WHERE `Property`='UpgradeCode'",
                                   prod->upgrade_code) &&
                  win_msi_property(db, L"SELECT `Value` FROM `Property` WHERE `Property`='PortReleaseTag'",
                                   release);
    MsiCloseHandle(db);
    if (!matches || (cancel && *cancel)) return 0;

    // Free the launcher filename without touching the previous updater's .old
    // slot. The running image remains mapped until relaunch.
    wcscpy(backup, launcher);
    wcscat(backup, L".msi-old");
    if (!MoveFileW(launcher, backup)) return 0;
    _snwprintf(properties, UPDATER_PATH_CAP + 96,
               L"INSTALLFOLDER=\"%ls\" REBOOT=ReallySuppress REINSTALLMODE=amus", dir);
    INSTALLUILEVEL previous = MsiSetInternalUI(INSTALLUILEVEL_BASIC | INSTALLUILEVEL_PROGRESSONLY, NULL);
    UINT rc = MsiInstallProductW(package, properties);
    MsiSetInternalUI(previous, NULL);
    char installed[128];
    if ((rc != ERROR_SUCCESS && rc != ERROR_SUCCESS_REBOOT_REQUIRED) ||
        !win_release_payload(prod, dir) ||
        !win_read_text_utf8(ver_path, installed, sizeof(installed)) ||
        strcmp(installed, tag) != 0 ||
        updater_win_install_mode(prod, dir, release) != UPDATER_MSI) {
        // MSI rolls back its own changes. Restore the running launcher if
        // Windows Installer did not put one back.
        if (!win_path_exists(launcher)) MoveFileW(backup, launcher);
        return 0;
    }
    win_retire_legacy(prod, dir);
    DeleteFileW(backup); // May be in use until the next launch.
    return 1;
}

int updater_win_run_update(const UpdaterProduct *prod,
                           const wchar_t *install_dir,
                           const wchar_t *current_version_w,
                           const wchar_t *target_version_w,
                           const wchar_t *pinned_version_file,
                           int include_prereleases,
                           int force_check,
                           volatile LONG *cancel_requested) {
    (void)force_check;
    if (!prod || !install_dir || !install_dir[0]) return 0;

    wchar_t managed[2];
    if (GetEnvironmentVariableW(L"RECOMPLAUNCHER", managed, 2) == 1 && managed[0] == L'1') return 0;

    char cur_ver[128] = "unknown";
    if (current_version_w && current_version_w[0]) {
        WideCharToMultiByte(CP_UTF8, 0, current_version_w, -1, cur_ver, sizeof(cur_ver), NULL, NULL);
    }

    UpdaterInstallMode mode = updater_win_install_mode(prod, install_dir, current_version_w ? current_version_w : L"");
    char env_pre[16] = "";
    int include_pre = include_prereleases ||
                      (win_get_env_utf8(prod->env_prefix, "INCLUDE_PRERELEASES", env_pre, sizeof(env_pre)) &&
                       strcmp(env_pre, "1") == 0);

    char desired_tag[64] = "";
    if (target_version_w && target_version_w[0]) {
        WideCharToMultiByte(CP_UTF8, 0, target_version_w, -1, desired_tag, sizeof(desired_tag), NULL, NULL);
    }
    // Trim whitespace on desired_tag
    size_t dlen = strlen(desired_tag);
    while (dlen > 0 && (desired_tag[dlen - 1] == ' ' || desired_tag[dlen - 1] == '\t' ||
                        desired_tag[dlen - 1] == '\r' || desired_tag[dlen - 1] == '\n')) {
        desired_tag[--dlen] = 0;
    }

    int explicit_switch = (desired_tag[0] != 0);
    int fail_code = explicit_switch ? 1 : 0;

    if (ascii_stricmp(desired_tag, "latest") == 0 || ascii_stricmp(desired_tag, "auto") == 0) {
        desired_tag[0] = 0;
        include_pre = 0;
    } else if (ascii_stricmp(desired_tag, "prerelease") == 0 || ascii_stricmp(desired_tag, "pre") == 0) {
        desired_tag[0] = 0;
        include_pre = 1;
    }

    if (!explicit_switch && pinned_version_file && win_file_exists(pinned_version_file)) {
        char pinned[64] = "";
        if (win_read_text_utf8(pinned_version_file, pinned, sizeof(pinned)) && pinned[0]) {
            if (ascii_stricmp(pinned, "prerelease") == 0 || ascii_stricmp(pinned, "pre") == 0) {
                include_pre = 1;
            } else if (ascii_stricmp(pinned, "latest") != 0 && ascii_stricmp(pinned, "auto") != 0) {
                char norm_p[64], norm_c[64];
                updater_normalize_tag(pinned, norm_p, sizeof(norm_p));
                updater_normalize_tag(cur_ver, norm_c, sizeof(norm_c));
                if (strcmp(norm_p, norm_c) == 0 && mode != UPDATER_MIGRATE) return 0;
                snprintf(desired_tag, sizeof(desired_tag), "%s", pinned);
            }
        }
    }

    int allow_any_direction = (desired_tag[0] != 0 || explicit_switch);
    UpdaterParsedVer local_ver;
    int has_local_ver = updater_parse_version(cur_ver, &local_ver);
    if (!allow_any_direction && !has_local_ver) return 0;

    char api_base[512], token[512], api_url[640];
    win_resolve_api_base(prod, api_base, token);
    if (desired_tag[0]) {
        if (!win_is_safe_tag(desired_tag)) return fail_code;
        snprintf(api_url, sizeof(api_url), "%s/releases/tags/%s", api_base, desired_tag);
    } else if (!win_get_env_utf8(prod->env_prefix, "UPDATE_API_URL", api_url, sizeof(api_url))) {
        snprintf(api_url, sizeof(api_url), "%s/releases?per_page=20", api_base);
    }

    int allow_http_assets = (strncmp(api_url, "http://", 7) == 0);

    char *json = NULL;
    size_t json_len = 0;
    if (!win_http_get(prod->user_agent, api_url, 1, "application/vnd.github+json",
                      token, 5000, UPDATER_JSON_MAX, &json, &json_len, NULL, cancel_requested)) {
        return fail_code;
    }

    UpdaterRelease rels[UPDATER_MAX_RELEASES];
    int is_list = 0;
    for (size_t i = 0; i < json_len; ++i) {
        if (json[i] == ' ' || json[i] == '\t' || json[i] == '\r' || json[i] == '\n') continue;
        is_list = (json[i] == '[');
        break;
    }
    int nrels = updater_parse_releases_json(json, json_len, prod, mode, rels, UPDATER_MAX_RELEASES);
    free(json);

    int chosen = -1;
    for (int i = 0; i < nrels; ++i) {
        if (rels[i].draft || (is_list && !include_pre && rels[i].prerelease)) continue;
        if (desired_tag[0] && ascii_stricmp(desired_tag, rels[i].tag_name) != 0) continue;
        chosen = i;
        break;
    }
    if (chosen < 0) return fail_code;

    const UpdaterRelease *rel = &rels[chosen];
    UpdaterParsedVer latest_ver;
    int has_latest_ver = updater_parse_version(rel->tag_name, &latest_ver);

    char norm_rel[64], norm_cur[64];
    updater_normalize_tag(rel->tag_name, norm_rel, sizeof(norm_rel));
    updater_normalize_tag(cur_ver, norm_cur, sizeof(norm_cur));

    // Retry an interrupted handoff on the next normal check. Accept the
    // current MSI or a newer one, even if the original tag was withdrawn.
    int same = strcmp(norm_rel, norm_cur) == 0;
    if (same && mode != UPDATER_MIGRATE) return 0;
    if (mode != UPDATER_PORTABLE && (!has_latest_ver || !has_local_ver ||
        updater_compare_version(&latest_ver, &local_ver) < 0)) return fail_code;
    if (!allow_any_direction && !same &&
        (!has_latest_ver || updater_compare_version(&latest_ver, &local_ver) <= 0)) return 0;

    // Acquire exclusive update lock
    wchar_t lock_path[UPDATER_PATH_CAP];
    if (!win_join(lock_path, UPDATER_PATH_CAP, install_dir, prod->lock_name)) return fail_code;
    HANDLE hLock = CreateFileW(lock_path, GENERIC_READ | GENERIC_WRITE, 0, NULL,
                               OPEN_ALWAYS, FILE_ATTRIBUTE_HIDDEN | FILE_FLAG_DELETE_ON_CLOSE, NULL);
    if (hLock == INVALID_HANDLE_VALUE) return 0;

    int result = fail_code;
    wchar_t temp_dir[UPDATER_PATH_CAP] = {0};
    SwapEntry *swaps = (SwapEntry *)calloc(32, sizeof(SwapEntry));
    int swap_count = 0;
    int swapped = 0;
    int restore_failed = 0;
    if (!swaps) goto cleanup;

    // Re-check installed VERSION under lock
    wchar_t ver_path[UPDATER_PATH_CAP];
    char inst_ver_text[128] = "";
    if (!win_join(ver_path, UPDATER_PATH_CAP, install_dir, L"VERSION") ||
        !win_read_text_utf8(ver_path, inst_ver_text, sizeof(inst_ver_text))) {
        result = 0;
        goto cleanup;
    }
    // Another launcher may have applied this update during the HTTP request.
    if (strcmp(inst_ver_text, cur_ver) != 0 ||
        updater_win_install_mode(prod, install_dir, current_version_w) != mode) {
        result = 0;
        goto cleanup;
    }

    // Create temp directory on the same volume as install_dir for atomic renames
    {
        wchar_t tname[128];
        _snwprintf(tname, 128, L"%ls%lu-%lu", prod->temp_prefix,
                   (unsigned long)GetCurrentProcessId(), (unsigned long)GetTickCount());
        tname[127] = 0;
        if (!win_join(temp_dir, UPDATER_PATH_CAP, install_dir, tname) ||
            !CreateDirectoryW(temp_dir, NULL)) {
            temp_dir[0] = 0;
            goto cleanup;
        }
    }

    // Download .sha256
    const char *sha_url = (token[0] && rel->sha_api_url[0]) ? rel->sha_api_url : rel->sha_browser_url;
    const char *pkg_url = (token[0] && rel->pkg_api_url[0]) ? rel->pkg_api_url : rel->pkg_browser_url;
    char *sha_text = NULL;
    size_t sha_len = 0;
    if (!win_http_get(prod->user_agent, sha_url, allow_http_assets, "application/octet-stream",
                      token, 5000, UPDATER_SHA_MAX, &sha_text, &sha_len, NULL, cancel_requested)) {
        goto cleanup;
    }
    char expected_sha[65];
    int sha_ok = updater_parse_sha256_text(sha_text, expected_sha);
    free(sha_text);
    if (!sha_ok) goto cleanup;

    // Both package types require the corresponding release checksum.
    wchar_t pkg_path[UPDATER_PATH_CAP];
    if (!win_join(pkg_path, UPDATER_PATH_CAP, temp_dir,
                  mode == UPDATER_PORTABLE ? L"package.zip" : L"package.msi")) goto cleanup;
    if (!win_http_get(prod->user_agent, pkg_url, allow_http_assets, "application/octet-stream",
                      token, 120000, UPDATER_PKG_MAX, NULL, NULL, pkg_path, cancel_requested)) {
        goto cleanup;
    }

    // Prevent replacement between the checksum and the installer opening it.
    HANDLE package = CreateFileW(pkg_path, GENERIC_READ, FILE_SHARE_READ, NULL,
                                 OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
    if (package == INVALID_HANDLE_VALUE) goto cleanup;
    char actual_sha[65];
    int verified = win_sha256_file(pkg_path, actual_sha) && strcmp(actual_sha, expected_sha) == 0;
    if (verified && mode != UPDATER_PORTABLE && has_latest_ver &&
        win_install_msi(prod, install_dir, pkg_path, rel->tag_name, ver_path, cancel_requested)) {
        result = 10;
    }
    CloseHandle(package);
    if (!verified || mode != UPDATER_PORTABLE) goto cleanup;

    // Extract ZIP in-process via zlib
    wchar_t extract_dir[UPDATER_PATH_CAP], stage_dir[UPDATER_PATH_CAP], backup_dir[UPDATER_PATH_CAP];
    if (!win_join(extract_dir, UPDATER_PATH_CAP, temp_dir, L"extracted") ||
        !win_join(stage_dir, UPDATER_PATH_CAP, temp_dir, L"stage") ||
        !win_join(backup_dir, UPDATER_PATH_CAP, temp_dir, L"backup")) {
        goto cleanup;
    }
    CreateDirectoryW(extract_dir, NULL);
    CreateDirectoryW(stage_dir, NULL);
    CreateDirectoryW(backup_dir, NULL);

    if (!extract_zip_file_w(pkg_path, extract_dir)) goto cleanup;

    // Resolve optional wrapped root directory
    wchar_t src_root[UPDATER_PATH_CAP];
    wcscpy(src_root, extract_dir);
    const char *wraps[2] = { prod->wrapped_root_1, prod->wrapped_root_2 };
    for (int wi = 0; wi < 2; ++wi) {
        if (!wraps[wi] || !wraps[wi][0]) continue;
        wchar_t wname[128], cand[UPDATER_PATH_CAP];
        if (MultiByteToWideChar(CP_UTF8, 0, wraps[wi], -1, wname, 128) &&
            win_join(cand, UPDATER_PATH_CAP, extract_dir, wname) &&
            win_dir_exists(cand)) {
            wcscpy(src_root, cand);
            break;
        }
    }

    // Verify extracted layout & VERSION
    wchar_t chk_ver[UPDATER_PATH_CAP];
    if (!win_release_payload(prod, src_root) ||
        !win_join(chk_ver, UPDATER_PATH_CAP, src_root, L"VERSION")) {
        goto cleanup;
    }

    char pkg_ver_raw[128] = "";
    if (!win_read_text_utf8(chk_ver, pkg_ver_raw, sizeof(pkg_ver_raw))) goto cleanup;
    UpdaterParsedVer pkg_ver;
    int has_pkg_ver = updater_parse_version(pkg_ver_raw, &pkg_ver);
    if (allow_any_direction) {
        char norm_pkg[64];
        updater_normalize_tag(pkg_ver_raw, norm_pkg, sizeof(norm_pkg));
        if (strcmp(norm_pkg, norm_rel) != 0 &&
            (!has_pkg_ver || !has_latest_ver || updater_compare_version(&pkg_ver, &latest_ver) != 0)) {
            goto cleanup;
        }
    } else {
        if (!has_pkg_ver || !has_latest_ver || updater_compare_version(&pkg_ver, &latest_ver) < 0) {
            goto cleanup;
        }
    }

    // Preserve installed vs portable mode (never drop portable.txt onto an installed copy)
    wchar_t port_marker[UPDATER_PATH_CAP], uninst_exe[UPDATER_PATH_CAP];
    int was_portable = win_join(port_marker, UPDATER_PATH_CAP, install_dir, L"portable.txt") &&
                       win_file_exists(port_marker) &&
                       !(win_join(uninst_exe, UPDATER_PATH_CAP, install_dir, L"Uninstall.exe") &&
                         win_file_exists(uninst_exe));

    // Enumerate top-level entries in src_root (putting VERSION last)
    wchar_t entry_names[32][256];
    int entry_is_dir[32];
    int entry_count = 0;
    int has_version_entry = 0;
    {
        wchar_t pattern[UPDATER_PATH_CAP];
        if (!win_join(pattern, UPDATER_PATH_CAP, src_root, L"*")) goto cleanup;
        WIN32_FIND_DATAW fd;
        HANDLE hf = FindFirstFileW(pattern, &fd);
        if (hf == INVALID_HANDLE_VALUE) goto cleanup;
        do {
            if (wcscmp(fd.cFileName, L".") == 0 || wcscmp(fd.cFileName, L"..") == 0) continue;
            if (!was_portable && _wcsicmp(fd.cFileName, L"portable.txt") == 0) continue;
            if (_wcsicmp(fd.cFileName, L"VERSION") == 0) {
                has_version_entry = 1;
                continue;
            }
            if (entry_count < 31) {
                wcsncpy(entry_names[entry_count], fd.cFileName, 255);
                entry_names[entry_count][255] = 0;
                entry_is_dir[entry_count] = (fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) ? 1 : 0;
                entry_count++;
            }
        } while (FindNextFileW(hf, &fd));
        FindClose(hf);
    }
    if (has_version_entry && entry_count < 32) {
        wcscpy(entry_names[entry_count], L"VERSION");
        entry_is_dir[entry_count] = 0;
        entry_count++;
    }

    // Stage entries (for directories like bin/, preserve existing non-conflicting files minus obsolete binaries)
    for (int i = 0; i < entry_count; ++i) {
        wchar_t existing[UPDATER_PATH_CAP], src_e[UPDATER_PATH_CAP], stg_e[UPDATER_PATH_CAP];
        if (!win_join(existing, UPDATER_PATH_CAP, install_dir, entry_names[i]) ||
            !win_join(src_e, UPDATER_PATH_CAP, src_root, entry_names[i]) ||
            !win_join(stg_e, UPDATER_PATH_CAP, stage_dir, entry_names[i])) {
            goto cleanup;
        }
        int is_bin = (_wcsicmp(entry_names[i], L"bin") == 0);
        if (entry_is_dir[i] && win_dir_exists(existing)) {
            if (!win_copy_tree_filtered(existing, stg_e, is_bin)) goto cleanup;
        }
        if (!win_copy_tree_filtered(src_e, stg_e, 0)) goto cleanup;
    }

    // Prepare launcher .old slot
    wchar_t old_launcher[UPDATER_PATH_CAP];
    {
        wchar_t old_name[128];
        _snwprintf(old_name, 128, L"%ls.old", prod->launcher_exe);
        old_name[127] = 0;
        if (!win_join(old_launcher, UPDATER_PATH_CAP, install_dir, old_name)) goto cleanup;
        if (win_file_exists(old_launcher)) DeleteFileW(old_launcher);
    }

    // Back up existing targets before publishing staged files
    swapped = 1;
    for (int i = 0; i < entry_count; ++i) {
        SwapEntry *sw = &swaps[swap_count];
        memset(sw, 0, sizeof(*sw));
        if (!win_join(sw->orig, UPDATER_PATH_CAP, install_dir, entry_names[i])) goto rollback;
        if (win_path_exists(sw->orig)) {
            if (_wcsicmp(entry_names[i], prod->launcher_exe) == 0) {
                wcscpy(sw->backup, old_launcher);
            } else if (!win_join(sw->backup, UPDATER_PATH_CAP, backup_dir, entry_names[i])) {
                goto rollback;
            }
            if (!MoveFileW(sw->orig, sw->backup)) goto rollback;
            sw->had_backup = 1;
        }
        swap_count++;
    }

    // Move staged entries into install_dir (VERSION is last)
    for (int i = 0; i < entry_count; ++i) {
        wchar_t stg_e[UPDATER_PATH_CAP], dst_e[UPDATER_PATH_CAP];
        if (!win_join(stg_e, UPDATER_PATH_CAP, stage_dir, entry_names[i]) ||
            !win_join(dst_e, UPDATER_PATH_CAP, install_dir, entry_names[i]) ||
            !MoveFileW(stg_e, dst_e)) {
            goto rollback;
        }
    }

    result = 10;
    swapped = 0;
    goto cleanup;

rollback:
    if (swapped) {
        for (int i = swap_count - 1; i >= 0; --i) {
            if (win_path_exists(swaps[i].orig)) win_remove_tree(swaps[i].orig);
            if (swaps[i].had_backup) {
                if (!MoveFileW(swaps[i].backup, swaps[i].orig)) restore_failed = 1;
            }
        }
    }

cleanup:
    free(swaps);
    if (temp_dir[0] && !restore_failed) win_remove_tree(temp_dir);
    CloseHandle(hLock);
    return result;
}

#endif // _WIN32
