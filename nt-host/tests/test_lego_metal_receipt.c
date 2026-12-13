#include "nt_lego_metal_receipt.h"
#include <assert.h>
#include <stdio.h>
static nt_lego_receipts store = NT_LEGO_RECEIPTS_INIT;
static void *late(void *unused) {
    (void)unused;
    for (unsigned i = 0; i < 5000; ++i) nt_lego_receipt_put(&store, 1, 200);
    return NULL;
}
int main(void) {
    assert(!nt_lego_receipt_get(&store, 0).valid);
    nt_lego_receipt_put(&store, 0, 101);
    nt_lego_receipt_put(&store, 1, 0);
    nt_lego_receipt_put(&store, 2, 102);
    nt_lego_receipt_put(&store, 3, 104);
    assert(nt_lego_receipt_get(&store, 0).ticket == 101);
    assert(nt_lego_receipt_get(&store, 1).valid && !nt_lego_receipt_get(&store, 1).ticket);
    assert(nt_lego_receipt_get(&store, 2).ticket == 102);
    assert(nt_lego_receipt_get(&store, 3).ticket == 104);
    assert(!nt_lego_receipt_get(&store, 4).valid);
    nt_lego_receipt_put(&store, 65, 160);
    pthread_t t;
    assert(!pthread_create(&t, 0, late, 0));
    for (unsigned i = 0; i < 5000; ++i) assert(nt_lego_receipt_get(&store, 65).ticket == 160);
    assert(!pthread_join(t, 0));
    assert(!nt_lego_receipt_get(&store, 1).valid);
    assert(nt_lego_receipt_get(&store, 65).ticket == 160);
    puts("receipt ring: zero-based frame, no ticket, skipped ordinal, interleaved ticket, unknown, wrap and delayed concurrent writer passed");
}
