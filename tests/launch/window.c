#define _GNU_SOURCE
#include <X11/Xlib.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <poll.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/eventfd.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <unistd.h>

#ifdef TEST_GLX
#include <GL/glx.h>
#endif

static void check(int ok, const char *step) {
    if (!ok) {
        fprintf(stderr, "fixture failed at %s\n", step);
        exit(1);
    }
}

static void check_executable_path(void) {
    char link[PATH_MAX];
    ssize_t size = readlink("/proc/self/exe", link, sizeof(link));
    check(size > 0 && (size_t)size < sizeof(link), "read executable path");
    link[size] = '\0';
    char *expected = realpath(link, NULL);
    check(expected != NULL, "resolve executable link target");
    puts("fixture executable target resolved");
    char *resolved = realpath("/proc/self/exe", NULL);
    if (!resolved) {
        fprintf(stderr, "fixture executable path failed with errno %d\n", errno);
        exit(1);
    }
    check(!strcmp(expected, resolved), "match executable paths");
    free(resolved);
    free(expected);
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

static void collect(pid_t child) {
    int status;
    check(waitpid(child, &status, 0) == child && WIFEXITED(status) && WEXITSTATUS(status) == 0, "worker exit");
}

static void *relay_thread(void *argument) {
    int channel = *(const int *)argument;
    puts("fixture relay thread running");
    if (channel >= 0)
        reply(channel, 'x');
    return argument;
}

#ifdef TEST_GLX
static Window make_gl_window(Display *display) {
    int config[] = {GLX_RGBA, GLX_DOUBLEBUFFER, None};
    XVisualInfo *visual = glXChooseVisual(display, DefaultScreen(display), config);
    check(visual != NULL, "GLX visual");
    Window root = DefaultRootWindow(display);
    XSetWindowAttributes attributes = {.colormap = XCreateColormap(display, root, visual->visual, AllocNone)};
    Window window = XCreateWindow(display, root, 550, 330, 64, 64, 0, visual->depth, InputOutput,
                                  visual->visual, CWColormap, &attributes);
    GLXContext context = glXCreateContext(display, visual, NULL, True);
    XFree(visual);
    XMapWindow(display, window);
    XSync(display, False);
    check(context && glXMakeCurrent(display, window, context), "GLX context");
    printf("fixture GL renderer %s\n", glGetString(GL_RENDERER));
    XFreeColormap(display, attributes.colormap);
    return window;
}

static void draw_gl(Display *display, Window window, int second) {
    unsigned char rgba[4] = {0};
    printf("fixture GL draw %d\n", second + 1);
    glClearColor(!second, second, 0, 1);
    glClear(GL_COLOR_BUFFER_BIT);
    glReadPixels(32, 32, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, rgba);
    check(glGetError() == GL_NO_ERROR && rgba[second] > 240 && rgba[!second] < 15 && rgba[2] < 15, "GL pixel");
    glXSwapBuffers(display, window);
    glFinish();
    printf("fixture GL verified %d\n", second + 1);
}

static void close_gl_window(Display *display, Window window) {
    GLXContext context = glXGetCurrentContext();
    glXMakeCurrent(display, None, NULL);
    glXDestroyContext(display, context);
    XDestroyWindow(display, window);
}

struct chain {
    int command[2], stream[2], launched[2], view[2];
    pthread_t launcher, io;
    pid_t worker, helper;
    Window gl_window;
};

static void *launch_renderer(void *argument) {
    struct chain *c = argument;
    receive_request(c->command[0], 'P');
    puts("fixture chain launched");
    reply(c->launched[1], 'P');
    return NULL;
}

static void *serve_renderer(void *argument) {
    struct chain *c = argument;
    for (char request = 'a'; request <= 'e'; ++request) {
        receive_request(c->stream[0], request);
        printf("fixture chain request %c\n", request);
        if (request == 'c')
            receive_request(c->launched[0], 'P');
        if (request >= 'd') {
            reply(c->view[1], request);
            printf("fixture chain sent %c to window\n", request);
            receive_request(c->view[1], request);
        }
        reply(c->stream[0], request - 'a' + 'A');
    }
    return NULL;
}

static void start_chain(struct chain *c, Display *display, int argc, char **argv) {
    c->gl_window = make_gl_window(display);
    draw_gl(display, c->gl_window, 0);
    int packet[2];
    check(socketpair(AF_UNIX, SOCK_SEQPACKET, 0, packet) == 0 &&
          socketpair(AF_UNIX, SOCK_SEQPACKET, 0, c->command) == 0 &&
          socketpair(AF_UNIX, SOCK_STREAM, 0, c->stream) == 0 &&
          socketpair(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0, c->view) == 0 &&
          pipe2(c->launched, O_CLOEXEC) == 0, "chain channels");
    check(pthread_create(&c->launcher, NULL, launch_renderer, c) == 0 &&
          pthread_create(&c->io, NULL, serve_renderer, c) == 0, "chain threads");
    c->worker = fork();
    check(c->worker >= 0, "chain worker");
    if (!c->worker) {
        close(packet[0]);
        for (int i = 0; i < 2; i++) {
            close(c->command[i]);
            close(c->stream[i]);
            close(c->view[i]);
            close(c->launched[i]);
        }
        int wake = eventfd(0, EFD_CLOEXEC);
        struct pollfd fds[] = {{packet[1], POLLIN, 0}, {wake, POLLIN, 0}};
        for (const char *next = "!abcde"; *next; next++) {
            char byte;
            if (wake < 0 || ppoll(fds, 2, NULL, NULL) != 1 || !(fds[0].revents & POLLIN) ||
                read(packet[1], &byte, 1) != 1 || byte != *next)
                _exit(2);
        }
        _exit(0);
    }
    close(packet[1]);
    char command[16], stream[16], notify[16];
    snprintf(command, sizeof(command), "%d", c->command[1]);
    snprintf(stream, sizeof(stream), "%d", c->stream[1]);
    snprintf(notify, sizeof(notify), "%d", packet[0]);
    const char *kind = !strcmp(argv[1], "relay-gl-fork") ? "fork" : "direct";
    c->helper = fork();
    check(c->helper >= 0, "chain helper");
    if (!c->helper) {
        close(c->command[0]);
        close(c->stream[0]);
        if (argc == 5)
            execl(argv[3], argv[3], "--library-path", argv[4], argv[2], kind, command, stream, notify, NULL);
        else
            execl(argv[2], argv[2], kind, command, stream, notify, NULL);
        _exit(3);
    }
    close(c->command[1]);
    close(c->stream[1]);
    draw_gl(display, c->gl_window, 1);
    reply(packet[0], '!');
    close(packet[0]);
    puts("fixture chain command");
    reply(c->command[0], 'F');
    receive_request(c->view[0], 'd');
    puts("fixture chain window received d");
}

static void finish_chain(struct chain *c, Display *display) {
    reply(c->view[0], 'e');
    check(pthread_join(c->launcher, NULL) == 0 && pthread_join(c->io, NULL) == 0, "join chain threads");
    receive_request(c->command[0], 'D');
    collect(c->worker);
    collect(c->helper);
    close(c->command[0]);
    close(c->stream[0]);
    for (int i = 0; i < 2; i++) {
        close(c->view[i]);
        close(c->launched[i]);
    }
    close_gl_window(display, c->gl_window);
    puts("fixture chain collected");
}
#endif

static void run_relay(const char *mode, Display *display) {
    const int graphics = !strcmp(mode, "relay-gl") || !strcmp(mode, "relay-gl-after");
#ifdef TEST_GLX
    Window gl_window = 0;
    if (graphics) {
        gl_window = make_gl_window(display);
        draw_gl(display, gl_window, 0);
    }
#else
    (void)display;
    check(!graphics, "GLX unavailable");
#endif
    const int thread_reply = !strcmp(mode, "relay-thread");
    const int spawn = graphics || thread_reply || !strcmp(mode, "relay-spawn");
    const int release = spawn || !strcmp(mode, "relay-unmap");
    const int memory = release || !strcmp(mode, "relay-retain");
    const size_t size = 64 * 1024;
    volatile unsigned char *region = NULL;
    if (memory) {
        region = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
        check(region != MAP_FAILED, "private mapping");
        for (size_t i = 0; i < size; i += 4096)
            region[i] = 1 + i / 4096;
    }
    int packet[2], command[2];
    check(socketpair(AF_UNIX, SOCK_SEQPACKET, 0, packet) == 0, "packet channel");
    pid_t worker = fork();
    check(worker >= 0, "packet worker");
    if (!worker) {
        close(packet[0]);
        int wake = eventfd(0, EFD_CLOEXEC);
        struct pollfd fds[] = {{packet[1], POLLIN, 0}, {wake, POLLIN, 0}};
        char byte;
        if (wake < 0 || ppoll(fds, 2, NULL, NULL) != 1 || !(fds[0].revents & POLLIN) ||
            read(packet[1], &byte, 1) != 1 || byte != 'y')
            _exit(2);
        if (memory) {
            for (size_t i = 0; i < size; i += 4096)
                if (region[i] != 1 + i / 4096)
                    _exit(5);
            puts("fixture worker mapping intact");
        }
        _exit(0);
    }
    close(packet[1]);
    check(socketpair(AF_UNIX, SOCK_SEQPACKET, 0, command) == 0, "relay channel");
    pid_t relay = fork();
    check(relay >= 0, "relay");
    if (!relay) {
        close(command[0]);
        if (dup2(command[1], STDIN_FILENO) < 0 || dup2(packet[0], STDOUT_FILENO) < 0)
            _exit(3);
        close(command[1]);
        close(packet[0]);
        execl("/bin/bash", "bash", "-c", "read -r -n1 cmd && test \"$cmd\" = x && printf y", (char *)NULL);
        _exit(4);
    }
    close(command[1]);
    puts("fixture relay started");
    Display *second = NULL;
    if (strcmp(mode, "relay")) {
        second = XOpenDisplay(NULL);
        check(second != NULL, "second display");
        XSync(second, False);
        if (!memory)
            XCloseDisplay(second);
        puts("fixture relay display ready");
    }
    if (release) {
        puts("fixture relay unmap started");
        check(munmap((void *)region, size) == 0, "parent unmap");
        puts("fixture relay unmap complete");
    }
    pthread_t thread;
    int channel = thread_reply ? command[0] : -1;
    if (spawn) {
        puts("fixture relay thread requested");
        check(pthread_create(&thread, NULL, relay_thread, &channel) == 0, "parent thread creation");
        puts("fixture relay thread created");
    }
#ifdef TEST_GLX
    if (graphics && !strcmp(mode, "relay-gl"))
        draw_gl(display, gl_window, 1);
#endif
    if (!thread_reply) {
        if (graphics)
            puts("fixture relay command");
        reply(command[0], 'x');
        close(command[0]);
    }
    collect(worker);
    collect(relay);
    if (spawn) {
        void *result;
        check(pthread_join(thread, &result) == 0 && result == &channel, "parent thread join");
        puts("fixture relay thread joined");
    }
    if (thread_reply)
        close(command[0]);
#ifdef TEST_GLX
    if (graphics) {
        if (!strcmp(mode, "relay-gl-after"))
            draw_gl(display, gl_window, 1);
        close_gl_window(display, gl_window);
    }
#endif
    close(packet[0]);
    if (memory) {
        if (!release)
            check(munmap((void *)region, size) == 0, "parent cleanup");
        XCloseDisplay(second);
    }
    puts("fixture relay complete");
}

int main(int argc, char **argv) {
    // One write per line: puts on an unbuffered stream writes the newline separately, and another process's
    // output can land between the two in the shared log.
    setvbuf(stdout, NULL, _IOLBF, 0);
    int chain = 0;
#ifdef TEST_GLX
    struct chain session = {0};
    chain = argc > 1 && (!strcmp(argv[1], "relay-gl-fork") || !strcmp(argv[1], "relay-gl-direct"));
#endif
    check(chain ? (argc == 3 || argc == 5) : argc == 2, "mode");
    const int sync = !strcmp(argv[1], "sync");
    const int flush = !strcmp(argv[1], "flush");
    const int burst = sync || !strcmp(argv[1], "burst");
    const int twice = burst || flush || !strcmp(argv[1], "worker");
    const int turns = twice ? 2 : !strcmp(argv[1], "once") ? 1 : 0;
    const int interactive = burst ? 1 : turns;
    const int relay = !strcmp(argv[1], "relay-x11") || !strcmp(argv[1], "relay") ||
                      !strcmp(argv[1], "relay-retain") || !strcmp(argv[1], "relay-unmap") ||
                      !strcmp(argv[1], "relay-spawn") || !strcmp(argv[1], "relay-thread") ||
                      !strcmp(argv[1], "relay-gl") || !strcmp(argv[1], "relay-gl-after");
    if (!strcmp(argv[1], "path"))
        check_executable_path();
    else
        check(turns || relay || chain || !strcmp(argv[1], "direct"), "unknown mode");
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
#ifdef TEST_GLX
        if (chain) {
            if (stage == 0)
                start_chain(&session, display, argc, argv);
            else if (stage == 1) {
                reply(session.view[0], 'd');
                receive_request(session.view[0], 'e');
                puts("fixture chain window received e");
            } else
                finish_chain(&session, display);
        }
#endif
        if (!stage && relay)
            run_relay(argv[1], display);
        if (stage < interactive)
            reply(channel, stage + 1);
        if (stage + 1 == interactive) {
            if (burst) {
                if (sync)
                    XSync(display, False);
                receive_request(channel, 2);
                reply(channel, 2);
            }
            collect(worker);
            close(channel);
        }
    }
    XFreeGC(display, gc);
    XDestroyWindow(display, window);
    XCloseDisplay(display);
    puts("fixture complete");
    return 0;
}
