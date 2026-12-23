#include <pthread.h>
#include <stdint.h>
#include <stdlib.h>

typedef struct {
    intptr_t *result;
    void *context;
    void (*resume)(void *);
} Continuation;

static pthread_t worker;

static void *complete(void *pointer) {
    Continuation *continuation = pointer;
    continuation->resume(continuation->context);
    return NULL;
}

void external_increment(intptr_t value, Continuation *continuation) {
    *continuation->result = value + 1;
    if (value == 19) {
        complete(continuation);
    } else if (pthread_create(&worker, NULL, complete, continuation)) {
        abort();
    }
}

void external_join(void) {
    if (pthread_join(worker, NULL)) abort();
}
