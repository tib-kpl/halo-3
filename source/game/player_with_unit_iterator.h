#ifndef GAME_PLAYER_WITH_UNIT_ITERATOR_H
#define GAME_PLAYER_WITH_UNIT_ITERATOR_H

#include "memory/data_types.h"
#include "game/player_data.h"

struct player_datum;

// Iterates over player datums that currently have a valid unit.
class c_player_with_unit_iterator
{
public:
    __forceinline void begin()
    {
        iterator.data = player_data;
        iterator.absolute_index = -1;
        iterator.index = -1;
    }
    bool next();
    player_datum *get_datum() { return datum; }
    long get_index() { return iterator.index; }
    short get_absolute_index() { return (short)(iterator.index & 0xffff); }

    player_datum *datum;
    s_data_iterator iterator;
};

static_assert(sizeof(void *) != 4 || ((sizeof(c_player_with_unit_iterator) == 0x10)), "player_with_unit_iterator_size");

#endif // GAME_PLAYER_WITH_UNIT_ITERATOR_H
