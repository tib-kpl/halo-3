#include "game/game_globals_storage.h"
#include "memory/tls_globals.h"
#include "game/cheats.h"
#include "game/game_skulls.h"

extern "C"
{
    unsigned char ice_cream_flavor_available(int skull)
    {
        int skulls = tls_game_globals()->options.game_mode == _game_mode_campaign ? tls_game_globals()->options.primary_skulls : 0;
        bool result = false;
        if (!skull_out_of_range(skull, k_campaign_skull_primary_count))
            result = (((1 << skull) & skulls) != 0);
        return result;
    }
}
