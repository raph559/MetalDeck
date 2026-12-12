#include <X11/Xlib.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <unistd.h>

static void check(int ok, const char *step) {
    if (!ok) {
        fprintf(stderr, "fixture failed at %s\n", step);
        exit(1);
    }
}

static pid_t start_worker(int *channel, int turns) {
    int pair[2];
    check(socketpair(AF_UNIX, SOCK_STREAM, 0, pair) == 0, "channel");
    pid_t pid = fork();
    check(pid >= 0, "worker");
    if (!pid) {
        close(pair[0]);
        for (char stage = 1; stage <= turns; ++stage) {
            char request;
            if (write(pair[1], &stage, 1) != 1 || read(pair[1], &request, 1) != 1 || request != stage)
                _exit(2);
        }
        _exit(0);
    }
    close(pair[1]);
    *channel = pair[0];
    return pid;
}

static void receive_request(int channel, char expected) {
    char ready;
    check(read(channel, &ready, 1) == 1 && ready == expected, "worker ready");
}

static void reply(int channel, char value) {
    check(write(channel, &value, 1) == 1, "worker reply");
}

int main(int argc, char **argv) {
    setbuf(stdout, NULL);
    check(argc == 2, "mode");
    const int sync = !strcmp(argv[1], "sync");
    const int flush = !strcmp(argv[1], "flush");
    const int burst = sync || !strcmp(argv[1], "burst");
    const int twice = burst || flush || !strcmp(argv[1], "worker");
    const int turns = twice ? 2 : !strcmp(argv[1], "once") ? 1 : 0;
    const int interactive = burst ? 1 : turns;
    check(turns || !strcmp(argv[1], "direct"), "unknown mode");
    Display *display = XOpenDisplay(NULL);
    check(display != NULL, "open display");
    Window window = XCreateSimpleWindow(display, DefaultRootWindow(display), 0, 0, 240, 160, 0, 0, 0);
    XStoreName(display, window, "Launch test");
    XSelectInput(display, window, PointerMotionMask);
    XMapWindow(display, window);
    GC gc = XCreateGC(display, window, 0, NULL);
    const unsigned long colors[] = {0xe3492a, 0x2abb67, 0x2965d9};
    pid_t worker = 0;
    int channel = -1;
    for (int stage = 0; stage < 3; ++stage) {
        if (stage == 1) {
            XResizeWindow(display, window, 512, 320);
            XStoreName(display, window, "Interactive test");
        }
        XSetForeground(display, gc, colors[stage]);
        XFillRectangle(display, window, gc, 0, 0, 512, 320);
        if (flush && stage == 1)
            XFlush(display);
        else
            XSync(display, False);
        printf("fixture drew %d\n", stage + 1);
        if (!stage && turns)
            worker = start_worker(&channel, turns);
        if (stage < interactive)
            receive_request(channel, stage + 1);
        XEvent event;
        do {
            XNextEvent(display, &event);
        } while (event.type != MotionNotify || event.xmotion.x != 100 + stage || event.xmotion.y != 90);
        printf("fixture input %d\n", stage + 1);
        if (stage < interactive)
            reply(channel, stage + 1);
        if (stage + 1 == interactive) {
            if (burst) {
                if (sync)
                    XSync(display, False);
                receive_request(channel, 2);
                reply(channel, 2);
            }
            int status;
            check(waitpid(worker, &status, 0) == worker && WIFEXITED(status) && WEXITSTATUS(status) == 0, "worker exit");
            close(channel);
        }
    }
    XFreeGC(display, gc);
    XDestroyWindow(display, window);
    XCloseDisplay(display);
    puts("fixture complete");
    return 0;
}
