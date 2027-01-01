#pragma once

// Only Play continues to game initialization. All other results are exit codes.
enum { PORT_LAUNCH_PLAY = -1 };
int port_launcher(void);
