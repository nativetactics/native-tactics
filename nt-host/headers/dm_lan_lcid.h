#pragma once
#include "hle.h"
#include <string.h>

// ApplicationControlProperty::LocalCommunicationId is an array of little-endian u64 values.
enum { DM_LAN_NACP_LCID_OFFSET = 0x30b0 };

// A caller may request just the first slot or the whole list. Keep the primary
// ID consistent when a short file contains the first slot but no complete list.
static inline void dm_lan_read_lcids(uint64_t *ids, size_t count, uint64_t program_id) {
    size_t bytes = count * sizeof(*ids);
    int status = dm_control_read(DM_LAN_NACP_LCID_OFFSET, ids, bytes, NULL, 0);
    if (status != 0) {
        memset(ids, 0, bytes);
        uint64_t first;
        if (status == -2 && count > 1 &&
            dm_control_read(DM_LAN_NACP_LCID_OFFSET, &first, sizeof(first), NULL, 0) == 0) {
            ids[0] = first;
        }
    }

    // Zero is unused. Auto (-1) selects a network and cannot name one itself.
    if (ids[0] == 0 || ids[0] == UINT64_MAX) {
        ids[0] = program_id;
    }
}
