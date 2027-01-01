#ifndef MOTOR_MOTOR_PROGRAM_DEFINITION_H
#define MOTOR_MOTOR_PROGRAM_DEFINITION_H

#include <stddef.h>

#include "units/motor_enums.h"
#include "motor/motor_programs.h"

class c_motor_request;
struct s_animation_control_data;
struct s_animation_state_change_settings;
struct real_matrix4x3;
struct real_orientation;
template <long k_maximum_count> class c_static_flags;

// Motor program callback table and task definitions; g_program_definition (motor_programs.cpp)
// indexes these by e_motor_program.
class c_motor_program_definition
{
public:
    s_motor_task_definition *find_task_definition(e_motor_task task);

    bool (*activate)(long object_index);
    void (*deactivate)(long object_index);
    void (*dispose)(long object_index); // mover_delete
    e_motor_result (*submit)(long object_index, const c_motor_request *request);
    bool (*update)(long object_index, s_animation_control_data *animation_control);
    e_motor_program (*move)(long object_index, c_motor_request *request);
    void (*handle_deleted_object)(long object_index, long deleted_object_index);
    bool (*in_airborne_state)(long object_index);
    short (*relaxation_state)(long object_index);
    void (*fix_transform_to_physics)(long object_index, real_matrix4x3 *matrix);
    void (*fix_transform_from_physics)(long object_index, real_matrix4x3 *matrix);
    void (*preprocess_node_orientations)(long object_index, const c_static_flags<255> *node_flags, long node_count,
                                         real_orientation *orientations);
    void (*preprocess_root_node_matrix)(long object_index, real_matrix4x3 *matrix);
    void (*reset_program)(long object_index);
    bool (*state_change)(long object_index, s_animation_state_change_settings *settings);
    void (*render_debug)(long object_index);
    s_motor_task_definition **tasks;
    short task_count;
};

#if defined(_M_PPCBE) || defined(_XBOX)
static_assert(sizeof(void *) != 4 || (sizeof(c_motor_program_definition) == 0x48), "motor_program_definition_size");
static_assert(sizeof(void *) != 4 || (offsetof(c_motor_program_definition, move) == 0x14),
              "motor_program_definition_move_offset");
static_assert(sizeof(void *) != 4 || (offsetof(c_motor_program_definition, fix_transform_from_physics) == 0x28),
              "motor_program_definition_from_physics_offset");
static_assert(sizeof(void *) != 4 || (offsetof(c_motor_program_definition, preprocess_root_node_matrix) == 0x30),
              "motor_program_definition_root_offset");
static_assert(sizeof(void *) != 4 || (offsetof(c_motor_program_definition, tasks) == 0x40),
              "motor_program_definition_tasks_offset");
#endif

#endif // MOTOR_MOTOR_PROGRAM_DEFINITION_H
