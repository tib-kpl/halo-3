#ifndef UNITS_UNIT_SEAT_SOURCE_H
#define UNITS_UNIT_SEAT_SOURCE_H

#include <stddef.h>

struct unit_seat;

// A seat on a unit: the unit index, the seat index, and the seat definition.
struct unit_seat_source
{
    long unit_index;
    short seat_index;
    const unit_seat *definition;
};

// every role. Only the latter value is named by the current script callers.
enum e_vehicle_seat_desire
{
    _vehicle_seat_desire_any = 4
};

enum e_unit_seat_occupancy_type
{
    _unit_seat_occupancy_any = 0,
    _unit_seat_occupancy_occupied = 1,
    _unit_seat_occupancy_empty = 2
};

static_assert(sizeof(void *) != 4 || sizeof(unit_seat_source) == 12, "unit_seat_source_size");
static_assert(offsetof(unit_seat_source, seat_index) == 4, "unit_seat_source_index_offset");
static_assert(sizeof(void *) != 4 || (offsetof(unit_seat_source, definition) == 8),
              "unit_seat_source_definition_offset");

#endif // UNITS_UNIT_SEAT_SOURCE_H
