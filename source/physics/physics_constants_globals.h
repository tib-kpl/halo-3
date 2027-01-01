#ifndef PHYSICS_PHYSICS_CONSTANTS_GLOBALS_H
#define PHYSICS_PHYSICS_CONSTANTS_GLOBALS_H
#include "physics/physics_constants_tls.h"

#include "physics/physics_constants_types.h"

// physics_constants.cpp.


inline const s_physics_constants *global_physics_constants_get()
{
    return g_physics_constants;
}

inline float global_gravity_get()
{
    return g_physics_constants->gravity;
}

inline float global_water_density_get()
{
    return g_physics_constants->water_density;
}

inline float global_air_density_get()
{
    return g_physics_constants->air_density;
}

#endif // PHYSICS_PHYSICS_CONSTANTS_GLOBALS_H
