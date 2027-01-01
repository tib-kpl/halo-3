// Fallback no-op hook symbols used in standard builds when no external
// automation or test harness is linked.
void port_ui_mouse_tick();
void port_sim_scenario_tick(long, float) { port_ui_mouse_tick(); }
extern "C" bool h3_ipc_active = false;
extern "C" void mp_bot_auto_hopper_update(void) {}
