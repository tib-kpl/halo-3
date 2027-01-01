#ifndef HS_HS_THREAD_TYPES_H
#define HS_HS_THREAD_TYPES_H

enum e_hs_thread_type
{
    _hs_thread_type_script,
    _hs_thread_type_global_initialize,
    _hs_thread_type_console,
    _hs_thread_type_runtime_evaluate,
    _hs_thread_type_command_script,
    k_hs_thread_type_count
};

enum e_hs_thread_flags
{
    _hs_thread_flag_initialize = 1 << 0,
    _hs_thread_flag_in_sleep_override = 1 << 1,
    _hs_thread_flag_print_result = 1 << 2,
    _hs_thread_flag_debug_print = 1 << 4,
    _hs_thread_flag_woken = 1 << 5,
    _hs_thread_flag_terminate = 1 << 6,
    _hs_thread_flag_cleanup_started = 1 << 7,
};

enum e_hs_thread_cs_flags
{
    _hs_thread_cs_flag_abort_on_damage = 1 << 0,
    _hs_thread_cs_flag_abort_on_alert = 1 << 1,
    _hs_thread_cs_flag_abort_on_combat_status = 1 << 2,
    _hs_thread_cs_flag_abort_on_vehicle_exit = 1 << 3,
    _hs_thread_cs_flag_running_cleanup = 1 << 4,
};

// A script thread: the datum of the "det hs thread" and "non-det hs thread" arrays (0x524 bytes). Names follow
struct hs_thread
{
    unsigned short identifier;
    short script_index;
    short cleanup_script_index;
    short padding6;
    long sleep_until;
    long previous_sleep_until;
    short stack_offset;
    short padding12;
    long result;
    long thread_index;
    unsigned char type;
    unsigned char flags;
    unsigned char flags2;
    unsigned char abort_combat_status;
    long ai_index;
    char stack[0x500];
};

static_assert((offsetof(hs_thread, result)) == 0x14, "hs_thread_result_offset");
static_assert((offsetof(hs_thread, thread_index)) == 0x18, "hs_thread_index_offset");
static_assert((offsetof(hs_thread, abort_combat_status)) == 0x1f, "hs_thread_abort_offset");
static_assert((offsetof(hs_thread, ai_index)) == 0x20, "hs_thread_ai_index_offset");
static_assert(sizeof(hs_thread) == 0x524, "hs_thread_size");

#endif // HS_HS_THREAD_TYPES_H
