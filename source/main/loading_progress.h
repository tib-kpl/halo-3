#ifndef MAIN_LOADING_PROGRESS_H
#define MAIN_LOADING_PROGRESS_H

struct loading_progress_globals
{
    const char *scenario_path;
    bool tag_load_in_progress;
    char alignment[3];
    unsigned long tag_load_start_time;
    bool visible;
    long stage;
    float maximum[3];
    float current[3];
    float progress;
    char pad30;
    bool active;
};

extern "C" loading_progress_globals g_loading_progress;

#endif // MAIN_LOADING_PROGRESS_H
