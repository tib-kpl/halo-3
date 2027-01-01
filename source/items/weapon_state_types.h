#ifndef ITEMS_WEAPON_STATE_TYPES_H
#define ITEMS_WEAPON_STATE_TYPES_H

enum e_weapon_state
{
    _weapon_state_idle = 0,
    _weapon_state_fire_1 = 1,
    _weapon_state_fire_2 = 2,
    _weapon_state_chamber_1 = 3,
    _weapon_state_chamber_2 = 4,
    _weapon_state_reload_1 = 5,
    _weapon_state_reload_2 = 6,
    _weapon_state_charged_1 = 7,
    _weapon_state_charged_2 = 8,
    _weapon_state_ready = 9,
    _weapon_state_put_away = 10,
    k_weapon_state_count = 11
};

enum e_weapon_magazine_state
{
    _weapon_magazine_state_idle = 0,
    _weapon_magazine_state_reloading_single = 1,
    _weapon_magazine_state_reloading_continuously_starting = 2,
    _weapon_magazine_state_reloading_continuously_loading = 3,
    _weapon_magazine_state_reloading_continuously_ending = 4,
    _weapon_magazine_state_chambering_start = 5,
    _weapon_magazine_state_chambering = 6,
    k_weapon_magazine_state_count = 7
};

#endif // ITEMS_WEAPON_STATE_TYPES_H
