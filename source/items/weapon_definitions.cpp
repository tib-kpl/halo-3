#include "tag_files/tag_groups.h"
#include "items/weapon_definitions.h"
#include "objects/weapon_first_person_interface_definition_types.h"

namespace
{
enum e_weapon_fp_character_type
{
    _weapon_fp_character_sp_masterchief = 0,
    _weapon_fp_character_sp_dervish = 1,
    _weapon_fp_character_mp_masterchief = 2,
    _weapon_fp_character_mp_elite = 3,
    _weapon_fp_character_coop_elite = 4
};
} // namespace

const weapon_first_person_interface_definition *
weapon_definition_get_first_person_interface_by_character(const weapon_definition *definition, long character_type)
{
    const weapon_first_person_interface_definition *result = 0;
    long interface_index = 0;
    switch (character_type)
    {
    case _weapon_fp_character_sp_masterchief:
    case _weapon_fp_character_mp_masterchief:
        interface_index = 0;
        break;
    case _weapon_fp_character_sp_dervish:
    case _weapon_fp_character_mp_elite:
    case _weapon_fp_character_coop_elite:
        interface_index = 1;
        break;
    default:
        break;
    }

    if (interface_index >= 0 && interface_index < definition->first_person_interfaces.count)
        result = (const weapon_first_person_interface_definition *)tag_block_get_element_with_size(
            &definition->first_person_interfaces, interface_index, sizeof(weapon_first_person_interface_definition));
    else if (definition->first_person_interfaces.count > 0)
        result = (const weapon_first_person_interface_definition *)tag_block_get_element_with_size(
            &definition->first_person_interfaces, 0, sizeof(weapon_first_person_interface_definition));
    return result;
}
