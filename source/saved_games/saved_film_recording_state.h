#ifndef SAVED_GAMES_SAVED_FILM_RECORDING_STATE_H
#define SAVED_GAMES_SAVED_FILM_RECORDING_STATE_H

// Save-flow states, named for the operations in saved_film_update_save_flow.
enum e_saved_film_recording_state
{
    _saved_film_recording_none = 0,
    _saved_film_recording_pending = 1,
    _saved_film_recording_starting = 2,
    _saved_film_recording_waiting_for_start_tick = 3,
    _saved_film_recording_recording = 4,
    _saved_film_recording_stopping = 5,
    _saved_film_recording_stopped = 6,
    _saved_film_recording_prompt_name = 7,
    _saved_film_recording_waiting_for_name = 8,
    _saved_film_recording_prompt_description = 9,
    _saved_film_recording_waiting_for_description = 10,
    _saved_film_recording_copy = 11,
    _saved_film_recording_waiting_for_copy = 12,
    _saved_film_recording_update_metadata = 13,
    _saved_film_recording_waiting_for_metadata = 14,
    _saved_film_recording_waiting_for_playback = 15,
};

enum e_saved_film_mode
{
    _saved_film_mode_none = -1,
    _saved_film_mode_read = 0,
    _saved_film_mode_write = 1,
};

#endif
