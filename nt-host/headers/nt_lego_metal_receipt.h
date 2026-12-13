#pragma once
#include <pthread.h>
#include <stdint.h>

enum { NT_LEGO_RECEIPT_CAP = 64 };
typedef struct { uint64_t frame, ticket; unsigned valid; } nt_lego_receipt;
typedef struct {
    pthread_mutex_t lock;
    nt_lego_receipt slot[NT_LEGO_RECEIPT_CAP];
} nt_lego_receipts;
#define NT_LEGO_RECEIPTS_INIT {.lock = PTHREAD_MUTEX_INITIALIZER}

static inline void nt_lego_receipt_put(nt_lego_receipts *r, uint64_t frame, uint64_t ticket) {
    pthread_mutex_lock(&r->lock);
    nt_lego_receipt *s = &r->slot[frame % NT_LEGO_RECEIPT_CAP];
    // Late completion must not replace a newer frame sharing this ring slot.
    if (!s->valid || frame >= s->frame) *s = (nt_lego_receipt){frame, ticket, 1};
    pthread_mutex_unlock(&r->lock);
}

static inline nt_lego_receipt nt_lego_receipt_get(nt_lego_receipts *r, uint64_t frame) {
    pthread_mutex_lock(&r->lock);
    nt_lego_receipt s = r->slot[frame % NT_LEGO_RECEIPT_CAP];
    pthread_mutex_unlock(&r->lock);
    return s.frame == frame ? s : (nt_lego_receipt){0};
}
