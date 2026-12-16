#include <SDL2/SDL.h>
#include <stdio.h>
#include <stdlib.h>

static void check(int ok, const char *step) {
    if (!ok) {
        fprintf(stderr, "fixture failed at %s: %s\n", step, SDL_GetError());
        exit(1);
    }
}

static void await_input(int stage) {
    const SDL_Keycode key = SDLK_a + stage;
    const Uint32 start = SDL_GetTicks();
    int motion = 0, down = 0, up = 0;
    while (!motion || !up) {
        Uint32 elapsed = SDL_GetTicks() - start;
        if (elapsed >= 10000) {
            fprintf(stderr, "fixture input timeout at stage %d: motion=%d key=%c down=%d up=%d\n",
                    stage + 1, motion, (int)key, down, up);
            exit(1);
        }
        SDL_Event event;
        if (!SDL_WaitEventTimeout(&event, 10000 - (int)elapsed))
            continue;
        if (event.type == SDL_MOUSEMOTION && event.motion.x == 100 + stage && event.motion.y == 90)
            motion = 1;
        if (event.type == SDL_KEYDOWN && event.key.keysym.sym == key && !event.key.repeat)
            down = 1;
        if (event.type == SDL_KEYUP && event.key.keysym.sym == key && down)
            up = 1;
        if (event.type == SDL_QUIT || (event.type == SDL_WINDOWEVENT && event.window.event == SDL_WINDOWEVENT_CLOSE)) {
            fprintf(stderr, "fixture closed at stage %d\n", stage + 1);
            exit(1);
        }
    }
    printf("fixture input %d\n", stage + 1);
}

int main(void) {
    setvbuf(stdout, NULL, _IOLBF, 0);
    puts("fixture started");
    SDL_SetHint(SDL_HINT_VIDEODRIVER, "x11");
    SDL_SetHint(SDL_HINT_FRAMEBUFFER_ACCELERATION, "0");
    SDL_SetHint(SDL_HINT_RENDER_DRIVER, "software");
    SDL_SetHint(SDL_HINT_VIDEO_ALLOW_SCREENSAVER, "1");
    check(SDL_Init(SDL_INIT_VIDEO) == 0, "SDL_Init");
    printf("fixture video driver %s\n", SDL_GetCurrentVideoDriver());
    SDL_Window *window = SDL_CreateWindow("Launch test", 0, 0, 240, 160, SDL_WINDOW_BORDERLESS);
    check(window != NULL, "SDL_CreateWindow");
    puts("fixture window created");
    SDL_RaiseWindow(window);
    const Uint8 colors[][3] = {{227, 73, 42}, {42, 187, 103}, {41, 101, 217}};
    for (int stage = 0; stage < 3; ++stage) {
        if (stage == 1) {
            SDL_SetWindowSize(window, 512, 320);
            SDL_SetWindowPosition(window, 0, 0);
            SDL_SetWindowTitle(window, "Interactive test");
        }
        SDL_Surface *surface = SDL_GetWindowSurface(window);
        check(surface != NULL, "SDL_GetWindowSurface");
        printf("fixture surface %dx%d\n", surface->w, surface->h);
        const Uint8 *rgb = colors[stage];
        Uint32 color = SDL_MapRGB(surface->format, rgb[0], rgb[1], rgb[2]);
        check(SDL_FillRect(surface, NULL, color) == 0, "SDL_FillRect");
        printf("fixture filled %d\n", stage + 1);
        check(SDL_UpdateWindowSurface(window) == 0, "SDL_UpdateWindowSurface");
        printf("fixture drew %d\n", stage + 1);
        await_input(stage);
    }
    SDL_DestroyWindow(window);
    SDL_Quit();
    puts("fixture complete");
    return 0;
}
