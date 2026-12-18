// Single source of truth for the current PC release version and its launch MOTD popup card.
// Shown once per version on interactive main-menu launch (set HALO3_SHOW_UPDATE_TOAST=1 to preview again,
// or 0 to suppress).
#pragma once

#define PORT_RELEASE_VERSION "v0.13.2"
#define PORT_RELEASE_MOTD_HEADER "HALO 3 UPDATED"
#define PORT_RELEASE_MOTD_SUBTITLE "TITLE UPDATE " PORT_RELEASE_VERSION

typedef struct {
    const char *heading;
    const char *detail;
} port_release_note_item;

static const port_release_note_item k_port_release_notes[] = {
    { "Faster Loads",
      "Cut loading hitches between level areas (2x-3x faster transitions) and sped up map decompression." },
    { "Cooler Android Play",
      "Improved frame pacing, lower heat and reduced memory pressure on mobile." },
    { "Lower GPU Overhead",
      "Moved FXAA and SMAA onto the graphics pass and skipped unneeded depth copies on Vulkan." },
    { "Controller Zoom Fix",
      "Fixed thumbstick click zoom sensitivity at 60 FPS and higher." },
};
