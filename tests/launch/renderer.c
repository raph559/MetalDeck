#define _GNU_SOURCE
#include <errno.h>
#include <pthread.h>
#include <semaphore.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/epoll.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <unistd.h>

static volatile char marker[] = "zg";
static sem_t ready, done;

struct channels {
    int browser, worker;
};

static void check(int ok, int code, const char *step) {
    if (!ok) {
        fprintf(stderr, "fixture renderer failed at %s (%d)\n", step, code);
        _exit(code);
    }
}

static void *companion(void *unused) {
    (void)unused;
    check(sem_post(&ready) == 0, 10, "companion ready");
    check(sem_wait(&done) == 0, 11, "companion wait");
    return NULL;
}

static void *exchange(void *argument) {
    const struct channels *channels = argument;
    int ep = epoll_create1(EPOLL_CLOEXEC);
    struct epoll_event event = {.events = EPOLLIN, .data.fd = channels->browser};
    check(ep >= 0 && epoll_ctl(ep, EPOLL_CTL_ADD, channels->browser, &event) == 0, 12, "watch browser");
    for (char request = 'a'; request <= 'e'; ++request) {
        check(send(channels->browser, &request, 1, MSG_NOSIGNAL) == 1, 13, "request");
        printf("fixture renderer waiting %c\n", request);
        int n;
        do {
            n = epoll_wait(ep, &event, 1, -1);
        } while (n < 0 && errno == EINTR);
        check(n == 1 && (event.events & EPOLLIN) && event.data.fd == channels->browser, 14, "epoll");
        char reply;
        check(recv(channels->browser, &reply, 1, 0) == 1 && reply == request - 'a' + 'A', 15, "reply");
        check(marker[0] == 'z' && marker[1] == 'G', 16, "renderer private data");
        check(send(channels->worker, &request, 1, MSG_NOSIGNAL) == 1, 17, "worker notification");
        printf("fixture renderer replied %c\n", reply);
    }
    close(ep);
    check(sem_post(&done) == 0, 18, "companion release");
    return NULL;
}

static void render(struct channels channels) {
    marker[1] = 'G';
    pthread_t idle, io;
    check(sem_init(&ready, 0, 0) == 0 && sem_init(&done, 0, 0) == 0, 19, "semaphores");
    int rc = pthread_create(&idle, NULL, companion, NULL);
    check(rc == 0, rc, "start companion");
    rc = sem_wait(&ready);
    check(rc == 0, errno, "wait for companion");
    rc = pthread_create(&io, NULL, exchange, &channels);
    check(rc == 0, rc, "start IO");
    check(pthread_join(io, NULL) == 0 && pthread_join(idle, NULL) == 0, 22, "join");
    sem_destroy(&ready);
    sem_destroy(&done);
}

int main(int argc, char **argv) {
    setvbuf(stdout, NULL, _IOLBF, 0);
    check(argc == 5 && (!strcmp(argv[1], "fork") || !strcmp(argv[1], "direct")), 2, "arguments");
    int launcher = atoi(argv[2]);
    struct channels channels = {atoi(argv[3]), atoi(argv[4])};
    char command[2];
    check(recv(launcher, command, sizeof(command), 0) == 1 && command[0] == 'F', 3, "launch command");
    if (!strcmp(argv[1], "direct")) {
        puts("fixture renderer direct");
        check(send(launcher, "P", 1, MSG_NOSIGNAL) == 1, 4, "direct launch");
        render(channels);
    } else {
        pid_t child = fork();
        check(child >= 0, 5, "fork");
        if (!child) {
            close(launcher);
            puts("fixture renderer fork");
            render(channels);
            _exit(0);
        }
        marker[0] = 'Z';
        check(send(launcher, "P", 1, MSG_NOSIGNAL) == 1, 6, "fork reply");
        close(channels.browser);
        close(channels.worker);
        int status;
        check(waitpid(child, &status, 0) == child && WIFEXITED(status) && WEXITSTATUS(status) == 0, 7, "child exit");
        check(marker[0] == 'Z' && marker[1] == 'g', 8, "parent private data");
    }
    puts("fixture renderer complete");
    check(send(launcher, "D", 1, MSG_NOSIGNAL) == 1, 9, "completion");
    return 0;
}
