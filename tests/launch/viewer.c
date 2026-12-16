#include "RFB.h"
#include <stdio.h>
#include <stdlib.h>
#include <sys/socket.h>

static int stage;
static int keyboard;

static int matches(const uint8_t *pixel) {
    // The app requests RGB565, then expands it to BGRA.
    static const int expected[][3] = {{42, 73, 227}, {103, 187, 42}, {217, 101, 41}};
    for (int i = 0; i < 3; ++i)
        if (abs(pixel[i] - expected[stage][i]) > 8)
            return 0;
    return 1;
}

static void frame(void *context, unsigned width, unsigned height, const uint8_t *pixels) {
    PinguinRFB *viewer = context;
    if (stage == 3 || width < 512 || height < 320)
        return;
    if (!matches(pixels + 4 * (width * 50 + 50)))
        return;
    if (matches(pixels + 4 * (width * 300 + 490)) != (stage != 0))
        return;
    printf("viewer confirmed %d\n", stage + 1);
    if (pinguin_rfb_pointer(viewer, 100 + stage, 90, 0) != 0)
        exit(1);
    if (keyboard && (pinguin_rfb_key(viewer, 'a' + stage, 1) != 0 ||
                     pinguin_rfb_key(viewer, 'a' + stage, 0) != 0))
        exit(1);
    if (++stage == 3)
        shutdown(viewer->fd, SHUT_RD);
}

int main(int argc, char **argv) {
    (void)argv;
    keyboard = argc == 2;
    setvbuf(stdout, NULL, _IOLBF, 0);
    PinguinRFB *viewer = pinguin_rfb_new(0);
    if (!viewer)
        return 1;
    char error[256] = {0};
    pinguin_rfb_run(viewer, frame, viewer, error, sizeof(error));
    pinguin_rfb_free(viewer);
    if (stage != 3)
        fprintf(stderr, "viewer stopped after %d frames: %s\n", stage, error);
    return stage == 3 ? 0 : 1;
}
