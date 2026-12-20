        // Simulate a device index still claiming descriptors it no longer serves.
        // Leave the game's canonical three-part IX3 map intact. Read genuine Metal archives.
        @autoreleasepool {
            NSString *copy = [root stringByAppendingPathComponent:@"nt-shadow-device.mtl4a"];
            BOOL ok = [NSFileManager.defaultManager copyItemAtPath:[parted stringByAppendingPathComponent:partNames[1]] toPath:copy error:nil];
            id<MTL4Archive> dev = ok ? arch_open(copy, NULL) : nil;
            EXPECT("nt shadow: independent file", 1, dev && !arch_is_bundle(dev));
            if (!dev) return 1;
            arch_compat_attach(dev, nil, 1, 0);
            ArchCompat *dc = objc_getAssociatedObject(dev, &g_arch_compat_tag);
            dc->no_fast = 1; // exercise direct archive calls and never compile on the test's behalf
            nvn_hmap priorMap = g_arch_ix;
            memset(&g_arch_ix, 0, sizeof g_arch_ix);
            g_arch_ix.klen = sizeof(uint64_t);
            for (int kind = 0; kind < 2; ++kind) {
                MTL4PipelineDescriptor *pd = kind ? (MTL4PipelineDescriptor *)cp : pre_desc(@"v1", @"f1", 0);
                uint64_t k2 = arch_key(pd), k3 = arch_key3(pd);
                id<MTL4Archive> good = g_arch_bundles[kind ? 2 : 0];
                ArchCompat *bc = objc_getAssociatedObject(good, &g_arch_compat_tag);
                EXPECT("nt shadow: usable indexes", 1, k2 && k3 && bc && arch_index_find(pd, NULL) == good);
                if (!k2 || !k3 || !bc) return 1;
                int saved = atomic_load(&bc->state), savedFast = bc->no_fast;
                bc->no_fast = 1;
                nvn_hm_put(&g_arch_ix, &k2, (__bridge void *)dev);
                for (int st = 0; st <= 1; ++st) {
                    atomic_store(&dc->state, st); atomic_store(&bc->state, 0);
                    EXPECT("nt shadow: device wins initial lookup", 1, arch_index_find(pd, NULL) == dev);
                    int run = -1, bundle = -1;
                    uint64_t asks = atomic_load(&g_arch_asks);
                    id state = arch_lookup_ex(pd, 1, &run, &bundle);
                    uint64_t calls = atomic_load(&g_arch_asks) - asks;
                    fprintf(stderr, "NT_SHADOW kind=%s state=%d hit=%d bundle=%d run=%d asks=%llu device=%d app=%d\n",
                            kind ? "compute" : "render", st, state != nil, bundle, run, (unsigned long long)calls,
                            atomic_load(&dc->state), atomic_load(&bc->state));
                    EXPECT("nt shadow: IX3 hit in this lookup", 1, state && bundle == 1 && run == 0 && calls == 2);
                    EXPECT("nt shadow: compatibility", 1, atomic_load(&dc->state) == (st ? 1 : -1) && atomic_load(&bc->state) == 1);
                    atomic_store(&dc->state, st); atomic_store(&bc->state, -1);
                    asks = atomic_load(&g_arch_asks);
                    state = arch_lookup_ex(pd, 1, &run, &bundle);
                    EXPECT("nt shadow: refuse incompatible bundle", 1, !state && !run && !bundle && atomic_load(&g_arch_asks) == asks+1);
                }
                atomic_store(&dc->state, 0); atomic_store(&bc->state, 0);
                uint64_t out2 = 0, out3 = 0;
                int compact = -1;
                int covered = arch_index_has_ex(pd, 1, &compact, &out2, &out3);
                fprintf(stderr, "NT_SHADOW_PROBE kind=%s hit=%d device=%d app=%d compact=%d key3=%d\n",
                        kind ? "compute" : "render", covered, atomic_load(&dc->state), atomic_load(&bc->state), compact, out3==k3);
                EXPECT("nt shadow: warm probe falls back", 1, covered && !compact && atomic_load(&dc->state) == -1 && atomic_load(&bc->state) == 1 && out3 == k3);
                EXPECT("nt shadow: warm record ignores refused device", 1, !out2 && warm_keys_lookup_pair((warm_key_pair_t){out2,out3}) == good);
                uint64_t same = atomic_load(&g_arch_asks);
                out2 = out3 = 0;
                covered = arch_index_has_ex(pd, 1, &compact, &out2, &out3);
                EXPECT("nt shadow: second probe hits the bundle without talking to Metal", 1, covered && !compact && !out2 && out3 == k3 && atomic_load(&g_arch_asks) == same);
                // Removing the claimed key must not turn a miss into a sweep of unrelated archives.
                nvn_hm_del(&g_arch_ix3, &k3);
                atomic_store(&dc->state, 1);
                int r = -1, b = -1;
                EXPECT("nt shadow: no other key", 1, !arch_lookup_ex(pd, 1, &r, &b) && !r && !b && atomic_load(&g_arch_asks) == same + 1);
                nvn_hm_put(&g_arch_ix3, &k3, (__bridge void *)good);
                nvn_hm_del(&g_arch_ix, &k2);
                atomic_store(&bc->state, saved); bc->no_fast = savedFast;
            }
            MTL4PipelineDescriptor *own = pre_desc(@"v1", @"f2", 0);
            uint64_t key = arch_key(own), asks = atomic_load(&g_arch_asks);
            nvn_hm_put(&g_arch_ix, &key, (__bridge void *)dev);
            atomic_store(&dc->state, 0);
            int run = -1, bundle = -1;
            id ps = arch_lookup_ex(own, 0, &run, &bundle);
            EXPECT("nt shadow: valid device first, one call", 1, ps && !bundle && atomic_load(&g_arch_asks)==asks+1);
            nvn_hm_clear(&g_arch_ix, NULL);
            g_arch_ix = priorMap;
        }
