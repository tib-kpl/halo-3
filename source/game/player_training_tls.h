#ifndef INCLUDE_GAME_PLAYER_TRAINING_TLS_H
#define INCLUDE_GAME_PLAYER_TRAINING_TLS_H

struct s_player_training_globals;

extern __declspec(thread) s_player_training_globals *player_training_globals;

#endif // INCLUDE_GAME_PLAYER_TRAINING_TLS_H
