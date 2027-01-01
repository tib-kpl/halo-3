#ifndef PORT_RUNTIME_VULKAN_DRIVER_ANDROID_H
#define PORT_RUNTIME_VULKAN_DRIVER_ANDROID_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Opens the active Vulkan loader on Android (custom driver via isolated linker namespace
 * when configured, falling back automatically to system libvulkan.so on failure). */
void *port_android_vk_load_library(void);

/* Safely closes a loader handle opened by port_android_vk_load_library. */
void port_android_vk_unload_library(void *library);

/* Clears the custom-driver startup crash guard after the first frame presents cleanly. */
void port_android_vk_notify_frame_presented(void);

/* Writes a canonical signature of the currently configured driver into `out`
 * ("" for System Default, or "<id>|<dir>|<lib>" for a custom driver). */
void port_android_vk_active_config_key(char *out, size_t cap);

/* Writes the display name of the currently active custom driver (or "" for System Default). */
void port_android_vk_active_driver_name(char *out, size_t cap);

/* Returns 1 if the most recent port_android_vk_load_library() call loaded a custom driver. */
int port_android_vk_is_custom_loaded(void);

#ifdef __cplusplus
}
#endif

#endif /* PORT_RUNTIME_VULKAN_DRIVER_ANDROID_H */
