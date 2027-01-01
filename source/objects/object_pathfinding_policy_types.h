#ifndef OBJECTS_OBJECT_PATHFINDING_POLICY_TYPES_H
#define OBJECTS_OBJECT_PATHFINDING_POLICY_TYPES_H

enum e_object_pathfinding_policy
{
    _object_pathfinding_policy_none_invalid = -1,
    _object_pathfinding_policy_cut_out = 0,
    _object_pathfinding_policy_static = 1,
    _object_pathfinding_policy_dynamic = 2,
    _object_pathfinding_policy_none = 3,
    k_object_pathfinding_policy_count = 4
};

enum e_scenario_pathfinding_policy
{
    _scenario_pathfinding_policy_tag_default = 0,
    _scenario_pathfinding_policy_dynamic = 1,
    _scenario_pathfinding_policy_cut_out = 2,
    _scenario_pathfinding_policy_standard = 3,
    _scenario_pathfinding_policy_none = 4,
    k_scenario_pathfinding_policy_count = 5
};

enum e_machine_pathfinding_policy
{
    _machine_pathfinding_policy_discs = 0,
    _machine_pathfinding_policy_sectors = 1,
    _machine_pathfinding_policy_cut_out = 2,
    k_machine_pathfinding_policy_count = 3
};

enum e_scenario_machine_pathfinding_policy
{
    _scenario_machine_pathfinding_policy_tag_default = 0,
    _scenario_machine_pathfinding_policy_discs = 1,
    _scenario_machine_pathfinding_policy_sectors = 2,
    _scenario_machine_pathfinding_policy_cut_out = 3,
    k_scenario_machine_pathfinding_policy_count = 4
};

#endif // OBJECTS_OBJECT_PATHFINDING_POLICY_TYPES_H
