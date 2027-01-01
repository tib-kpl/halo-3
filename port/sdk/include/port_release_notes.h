// Single source of truth for the current PC release version and its launch MOTD popup card.
// Leave the first heading empty for a hotfix without a launch popup.
#pragma once

#define PORT_RELEASE_VERSION "v0.14.1"
#define PORT_RELEASE_MOTD_HEADER "HALO 3 UPDATED"
#define PORT_RELEASE_MOTD_SUBTITLE "TITLE UPDATE " PORT_RELEASE_VERSION

typedef struct {
    const char *heading;
    const char *detail;
} port_release_note_item;

static const port_release_note_item k_port_release_notes[] = {
    { "ANDROID GPU FIXES", "Fixed Adreno 740 culling and Z-fighting, Mali-G57 missing geometry, and Adreno 6xx black screens." },
    { "CUSTOM VULKAN DRIVERS", "Import custom Turnip or Vulkan GPU drivers directly in the Android launcher with automatic fallback." },
    { "SMOOTHER 30 FPS & INPUT", "Fixed Android 30 FPS stalls, added USB/Bluetooth keyboard and mouse support, and added .zip save backups." },
    { "", "" },
};
