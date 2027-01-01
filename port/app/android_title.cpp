// The Android title uses the UI tick from the desktop probe without its
// headless scenarios or IPC transport (unless dev-only HALO3_ANDROID_SIM is enabled).
extern "C" {
bool h3_ipc_active = false;
#ifdef HALO3_ANDROID_SIM
void h3_ipc_frame() {}
#endif
}

#ifndef HALO3_ANDROID_SIM
void port_ui_mouse_tick();

void port_sim_scenario_tick(long, float)
{
    port_ui_mouse_tick();
}
#endif
