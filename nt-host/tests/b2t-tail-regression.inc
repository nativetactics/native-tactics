    // Registered source ends exactly on the final pixel. All bytes exist in the
    // real allocation; the tested upload footprint ends at the NVN pool boundary.
    const size_t pool_len = (size_t)getpagesize();
    const size_t row = 64;
    const size_t payload = (H - 1) * row + W * 4;
    uint8_t *backing = NULL;
    require(!posix_memalign((void **)&backing, pool_len, pool_len), "tail pool allocated");
    NVNmemoryPool tail_pool = {0};
    P(nvnMemoryPoolBuilderSetDefaults)(&pb);
    P(nvnMemoryPoolBuilderSetDevice)(&pb, &device);
    P(nvnMemoryPoolBuilderSetStorage)(&pb, backing, pool_len);
    P(nvnMemoryPoolBuilderSetFlags)(&pb, NVN_MEMORY_POOL_FLAGS_CPU_UNCACHED | NVN_MEMORY_POOL_FLAGS_GPU_CACHED);
    require(P(nvnMemoryPoolInitialize)(&tail_pool, &pb), "tail pool registered");
    NVNbuffer source = {0};
    P(nvnBufferBuilderSetDefaults)(&bb);
    P(nvnBufferBuilderSetDevice)(&bb, &device);
    P(nvnBufferBuilderSetStorage)(&bb, &tail_pool, pool_len - payload, payload);
    require(P(nvnBufferInitialize)(&source, &bb), "tail source registered");
    NVNbufferAddress source_address = P(nvnBufferGetAddress)(&source);
    uint8_t *mapped = P(nvnBufferMap)(&source);
    require(mapped && source_address, "tail buffer mapped");

    NVNbuffer gpu_source = {0};
    P(nvnBufferBuilderSetDefaults)(&bb);
    P(nvnBufferBuilderSetDevice)(&bb, &device);
    P(nvnBufferBuilderSetStorage)(&bb, &pool, GPU_SRC, payload);
    require(P(nvnBufferInitialize)(&gpu_source, &bb), "GPU copy source registered");
    NVNbufferAddress gpu_source_address = P(nvnBufferGetAddress)(&gpu_source);
    uint8_t *gpu_source_map = P(nvnBufferMap)(&gpu_source);
    require(gpu_source_map && gpu_source_address, "GPU copy source mapped");

    for (unsigned mode = 0; mode < 2; mode++) {
        uint8_t expected[BYTES];
        uint8_t gpu_upload[(H - 1) * 64 + W * 4];
        memset(gpu_upload, 0x31, sizeof gpu_upload);
        for (size_t y = 0; y < H; y++) {
            for (size_t x = 0; x < W * 4; x++)
                expected[y * W * 4 + x] = (uint8_t)(x + 23 * y + 17 + mode);
            memcpy(gpu_upload + y * row, expected + y * W * 4, W * 4);
        }
        if (mode == 0) memcpy(mapped, gpu_upload, payload);
        else {
            memset(mapped, 0x4a, payload);
            memcpy(gpu_source_map, gpu_upload, payload);
        }
        memset(memory + OUTPUT, 0x76, BYTES + 16);
        const uint64_t use_before = g_b2ts_used, gpu_before = g_b2ts_gpu;
        P(nvnCommandBufferBeginRecording)(&cmd);
        if (mode == 1) {
            // The GPU writes every source pixel before the upload in the same submission.
            // Source and destination of this buffer copy are both completely mapped.
            P(nvnCommandBufferCopyBufferToBuffer)(&cmd, gpu_source_address, source_address, payload, 0);
        }
        P(nvnCommandBufferSetCopyRowStride)(&cmd, (ptrdiff_t)row);
        P(nvnCommandBufferCopyBufferToTexture)(&cmd, source_address, &tex_dst, NULL, &region, 0);
        P(nvnCommandBufferSetCopyRowStride)(&cmd, 0);
        P(nvnCommandBufferCopyTextureToBuffer)(&cmd, &tex_dst, NULL, &region, output_addr, 0);
        submit_and_finish(P(nvnCommandBufferEndRecording)(&cmd));

        size_t matches = 0, guard = 0;
        for (size_t i = 0; i < BYTES; i++) matches += memory[OUTPUT + i] == expected[i];
        for (size_t i = 0; i < 16; i++) guard += memory[OUTPUT + BYTES + i] == 0x76;
        printf("tail snap=%d mode=%u bytes=%zu/%d guard=%zu/16 snapshot=%llu gpu=%llu\n",
               snap_on, mode, matches, BYTES, guard,
               (unsigned long long)(g_b2ts_used - use_before), (unsigned long long)(g_b2ts_gpu - gpu_before));
        CHECK(matches == BYTES && guard == 16 &&
              g_b2ts_used - use_before == (unsigned)(snap_on && mode == 0) &&
              g_b2ts_gpu - gpu_before == (unsigned)(snap_on && mode == 1),
              "tail upload and same-submission write order");
    }
    P(nvnBufferFinalize)(&gpu_source);
    P(nvnBufferFinalize)(&source);
    P(nvnMemoryPoolFinalize)(&tail_pool);
    free(backing);
    return failures != 0;
}}
