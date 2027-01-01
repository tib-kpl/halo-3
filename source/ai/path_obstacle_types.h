#ifndef AI_PATH_OBSTACLE_TYPES_H
#define AI_PATH_OBSTACLE_TYPES_H

#include "math/real_math_types.h"

// Obstacle disc list built by path_obstacles.cpp (obstacles_new / obstacles_add_disc / obstacles_recompute).
// The list holds up to 256 discs.

enum
{
    MAXIMUM_DISC_COUNT = 256
};

struct obstacle_disc
{
    mutable short flags; // path_new marks goal-penetrating discs through a const list
    short obstacle_index; // NONE until obstacles_recompute groups overlapping discs
    long object_index;
    real_point2d center;
    float radius;
};

struct obstacles
{
    short obstacle_count;
    short disc_count;
    short ignorable_disc_count;   // discs added with flag bit 0
    short destroyable_disc_count; // discs added with flag bit 3
    short unused;
    obstacle_disc discs[MAXIMUM_DISC_COUNT];
};

static_assert(sizeof(obstacle_disc) == 0x14, "obstacle_disc_size");
static_assert(sizeof(obstacles) == 0xc + 0x14 * MAXIMUM_DISC_COUNT, "obstacles_size");

#endif // AI_PATH_OBSTACLE_TYPES_H
