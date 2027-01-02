//! Standalone pure-Zig microbenchmark suite for `gdzig` hot paths.
//!
//! Runs with zero Godot process dependency using faithful `noinline` C-ABI stubs
//! for GDExtension callbacks and `std.mem.doNotOptimizeAway` on inputs & outputs
//! so compiler dead-code elimination cannot skew measurements.

const SampleCount = 5;

fn nowNs() i96 {
    return std.Io.Timestamp.now(std.Io.Threaded.global_single_threaded.io(), .awake).nanoseconds;
}

fn measure(comptime name: []const u8, comptime iters: usize, comptime func: anytype) void {
    // Warmup
    const warmup = @max(@as(usize, 1), iters / 10);
    std.mem.doNotOptimizeAway(func(warmup));

    var samples: [SampleCount]f64 = undefined;
    var sink: u64 = 0;
    for (0..SampleCount) |s| {
        const t0 = nowNs();
        sink +%= func(iters);
        const t1 = nowNs();
        const elapsed: f64 = @floatFromInt(t1 - t0);
        samples[s] = elapsed / @as(f64, @floatFromInt(iters));
    }
    std.mem.doNotOptimizeAway(sink);
    std.mem.sort(f64, &samples, {}, std.sort.asc(f64));
    const med = samples[SampleCount / 2];
    const mops = if (med > 0.0) 1000.0 / med else 0.0;
    std.debug.print("{s:<32} | {d:>9.2} ns/op | {d:>8.2} M ops/s | iters={d}\n", .{ name, med, mops, iters });
}

// ============================================================================
// Faithful C-ABI GDExtension Fake Engine (Zero Godot Process)
// ============================================================================

const FakeStr = struct {
    buf: [256]u32 = @splat(0),
    len: i64 = 0,
};

const FakeEngine = struct {
    const max_sn = 1024;
    var sn_keys: [max_sn][]const u8 = undefined;
    var sn_count: usize = 0;

    var tmp_str_pool: [16]FakeStr = undefined;
    var tmp_str_cursor: usize = 0;

    var captured_get_virtual: c.GDExtensionClassGetVirtual2 = null;
    var captured_class_userdata: ?*anyopaque = null;
    var custom_tag_sentinel: u8 = 0;
    var node3d_tag_sentinel: u8 = 0;

    var fake_obj_storage: [64]u8 align(8) = @splat(0);
    var fake_instance_ptr: ?*anyopaque = null;
    var fake_instance_token: ?*anyopaque = null;
    var fake_method_bind_sentinel: u8 = 0;
    var fake_xf_pool: [8]Transform3d = @splat(.identity);
    var fake_xf_cursor: usize = 0;
    var fake_variant_from_type_calls: usize = 0;
    var ffi_ctor_lookups: usize = 0;
    var ffi_method_lookups: usize = 0;
    var ffi_op_lookups: usize = 0;
    var ffi_util_lookups: usize = 0;
    var ffi_math_stub_calls: usize = 0;

    fn resetInlineMathCounters() void {
        ffi_ctor_lookups = 0;
        ffi_method_lookups = 0;
        ffi_op_lookups = 0;
        ffi_util_lookups = 0;
        ffi_math_stub_calls = 0;
    }

    fn install() void {
        gdzig.init(.{
            .get_proc_address = &stubGetProcAddress,
            .library = @ptrFromInt(0x1000),
        }) catch @panic("fake init failed");
        gdzig.raw.stringNameNewWithLatin1Chars = &stubStringNameNewLatin1;
        gdzig.raw.stringOperatorIndexConst = &stubStringIndexConst;
        gdzig.raw.packedVector3ArrayOperatorIndex = &stubPackedVec3Index;
        gdzig.raw.packedVector3ArrayOperatorIndexConst = &stubPackedVec3IndexConst;
        gdzig.raw.variantGetPtrConstructor = &stubVariantGetPtrCtor;
        gdzig.raw.variantGetPtrDestructor = &stubVariantGetPtrDtor;
        gdzig.raw.variantGetPtrBuiltinMethod = &stubVariantGetPtrBuiltinMethod;
        gdzig.raw.variantGetPtrOperatorEvaluator = &stubVariantGetPtrOpEval;
        gdzig.raw.variantGetPtrUtilityFunction = &stubVariantGetPtrUtilFn;
        gdzig.raw.getVariantToTypeConstructor = &stubGetVariantToType;
        gdzig.raw.getVariantFromTypeConstructor = &stubGetVariantFromType;
        gdzig.raw.variantBooleanize = &stubVariantBooleanize;
        gdzig.raw.variantEvaluate = &stubVariantEvaluate;
        gdzig.raw.variantDestroy = &stubVariantDestroy;
        gdzig.raw.variantGetObjectInstanceId = &stubVariantGetObjectInstanceId;
        gdzig.raw.classdbGetClassTag = &stubClassdbGetClassTag;
        gdzig.raw.classdbGetMethodBind = &stubClassdbGetMethodBind;
        gdzig.raw.objectMethodBindCall = &stubObjectMethodBindCall;
        gdzig.raw.objectCastTo = &stubObjectCastTo;
        gdzig.raw.objectGetInstanceFromId = &stubObjectGetInstanceFromId;
        gdzig.raw.objectGetInstanceBinding = &stubObjectGetInstanceBinding;
        gdzig.raw.objectSetInstance = &stubObjectSetInstance;
        gdzig.raw.objectSetInstanceBinding = &stubObjectSetInstanceBinding;
        gdzig.raw.classdbRegisterExtensionClass6 = &stubRegisterClass6;
        gdzig.raw.classdbUnregisterExtensionClass = &stubUnregisterClass;
    }

    noinline fn stubGetProcAddress(name_c: [*c]const u8) callconv(.c) c.GDExtensionInterfaceFunctionPtr {
        const name = std.mem.span(name_c);
        if (std.mem.eql(u8, name, "get_godot_version")) return @ptrCast(&stubGetGodotVersion);
        if (std.mem.eql(u8, name, "get_godot_version2")) return @ptrCast(&stubGetGodotVersion2);
        return &stubInert;
    }

    noinline fn stubGetGodotVersion(out: [*c]c.GDExtensionGodotVersion) callconv(.c) void {
        out[0] = .{ .major = 4, .minor = 8, .patch = 0, .string = "4.8.0" };
    }

    noinline fn stubGetGodotVersion2(out: [*c]c.GDExtensionGodotVersion2) callconv(.c) void {
        out[0] = .{ .major = 4, .minor = 8, .patch = 0, .hex = 0x040800, .status = "stable", .build = "official", .hash = "", .timestamp = 0, .string = "4.8.0" };
    }

    noinline fn stubInert(...) callconv(.c) void {}
    noinline fn stubUnregisterClass(_: c.GDExtensionClassLibraryPtr, _: c.GDExtensionConstStringNamePtr) callconv(.c) void {}

    inline fn readOpaqueWord(ptr: ?*const anyopaque) usize {
        const bytes: [*]const u8 = @ptrCast(ptr.?);
        return std.mem.bytesToValue(usize, bytes[0..@sizeOf(usize)]);
    }

    inline fn writeOpaqueWord(ptr: ?*anyopaque, val: usize) void {
        const bytes: [*]u8 = @ptrCast(ptr.?);
        @memcpy(bytes[0..@sizeOf(usize)], &std.mem.toBytes(val));
    }

    noinline fn stubStringNameNewLatin1(r_dest: c.GDExtensionUninitializedStringNamePtr, p_contents: [*c]const u8, _: c.GDExtensionBool) callconv(.c) void {
        const text = std.mem.span(p_contents);
        var slot: usize = sn_count;
        for (0..sn_count) |i| {
            if (std.mem.eql(u8, sn_keys[i], text)) {
                slot = i;
                break;
            }
        }
        if (slot == sn_count) {
            if (sn_count < max_sn) {
                sn_keys[sn_count] = text;
                sn_count += 1;
            } else {
                slot = max_sn - 1;
            }
        }
        writeOpaqueWord(r_dest, @intFromPtr(&sn_keys[slot]));
    }

    noinline fn stubStringFromSn(p_base: c.GDExtensionUninitializedTypePtr, p_args: [*c]const c.GDExtensionConstTypePtr) callconv(.c) void {
        const sn_addr = readOpaqueWord(p_args[0]);
        const text: []const u8 = if (sn_addr != 0) @as(*const []const u8, @ptrFromInt(sn_addr)).* else "";
        const idx = tmp_str_cursor & 15;
        tmp_str_cursor +%= 1;
        var fs = &tmp_str_pool[idx];
        const n = @min(text.len, fs.buf.len);
        for (0..n) |i| fs.buf[i] = text[i];
        fs.len = @intCast(n);
        writeOpaqueWord(p_base, @intFromPtr(fs));
    }

    noinline fn stubStringDtor(p_base: c.GDExtensionTypePtr) callconv(.c) void {
        writeOpaqueWord(p_base, 0);
    }

    noinline fn stubStringLength(p_base: c.GDExtensionTypePtr, _: [*c]const c.GDExtensionConstTypePtr, r_ret: c.GDExtensionTypePtr, _: c_int) callconv(.c) void {
        const addr = readOpaqueWord(p_base);
        const len: i64 = if (addr != 0) @as(*const FakeStr, @ptrFromInt(addr)).len else 0;
        @as(*i64, @ptrCast(@alignCast(r_ret))).* = len;
    }

    noinline fn stubStringIndexConst(p_self: c.GDExtensionConstStringPtr, p_index: c.GDExtensionInt) callconv(.c) [*c]const c.char32_t {
        const addr = readOpaqueWord(p_self);
        const fs: *const FakeStr = @ptrFromInt(addr);
        return @ptrCast(&fs.buf[@intCast(p_index)]);
    }

    noinline fn stubCopyVec3(p_base: c.GDExtensionUninitializedTypePtr, p_args: [*c]const c.GDExtensionConstTypePtr) callconv(.c) void {
        ffi_math_stub_calls +%= 1;
        @as(*Vector3, @ptrCast(@alignCast(p_base))).* = @as(*const Vector3, @ptrCast(@alignCast(p_args[0]))).*;
    }
    noinline fn stubCopyBasis(p_base: c.GDExtensionUninitializedTypePtr, p_args: [*c]const c.GDExtensionConstTypePtr) callconv(.c) void {
        ffi_math_stub_calls +%= 1;
        @as(*Basis, @ptrCast(@alignCast(p_base))).* = @as(*const Basis, @ptrCast(@alignCast(p_args[0]))).*;
    }
    noinline fn stubCopyTransform3d(p_base: c.GDExtensionUninitializedTypePtr, p_args: [*c]const c.GDExtensionConstTypePtr) callconv(.c) void {
        ffi_math_stub_calls +%= 1;
        @as(*Transform3d, @ptrCast(@alignCast(p_base))).* = @as(*const Transform3d, @ptrCast(@alignCast(p_args[0]))).*;
    }

    noinline fn stubVariantGetPtrCtor(vtype: c.GDExtensionVariantType, _: i32) callconv(.c) c.GDExtensionPtrConstructor {
        ffi_ctor_lookups +%= 1;
        return switch (vtype) {
            c.GDEXTENSION_VARIANT_TYPE_VECTOR3 => &stubCopyVec3,
            c.GDEXTENSION_VARIANT_TYPE_BASIS => &stubCopyBasis,
            c.GDEXTENSION_VARIANT_TYPE_TRANSFORM3D => &stubCopyTransform3d,
            else => &stubStringFromSn,
        };
    }

    noinline fn stubVariantGetPtrDtor(_: c.GDExtensionVariantType) callconv(.c) c.GDExtensionPtrDestructor {
        return &stubStringDtor;
    }

    noinline fn stubVec3Dot(p_base: c.GDExtensionTypePtr, p_args: [*c]const c.GDExtensionConstTypePtr, r_ret: c.GDExtensionTypePtr, _: c_int) callconv(.c) void {
        const a: *const Vector3 = @ptrCast(@alignCast(p_base));
        const b: *const Vector3 = @ptrCast(@alignCast(p_args[0]));
        @as(*f64, @ptrCast(@alignCast(r_ret))).* = @as(f64, a.x * b.x + a.y * b.y + a.z * b.z);
    }
    noinline fn stubVec3Cross(p_base: c.GDExtensionTypePtr, p_args: [*c]const c.GDExtensionConstTypePtr, r_ret: c.GDExtensionTypePtr, _: c_int) callconv(.c) void {
        const a: *const Vector3 = @ptrCast(@alignCast(p_base));
        const b: *const Vector3 = @ptrCast(@alignCast(p_args[0]));
        @as(*Vector3, @ptrCast(@alignCast(r_ret))).* = .{
            .x = a.y * b.z - a.z * b.y,
            .y = a.z * b.x - a.x * b.z,
            .z = a.x * b.y - a.y * b.x,
        };
    }
    noinline fn stubVec3Normalized(p_base: c.GDExtensionTypePtr, _: [*c]const c.GDExtensionConstTypePtr, r_ret: c.GDExtensionTypePtr, _: c_int) callconv(.c) void {
        const a: *const Vector3 = @ptrCast(@alignCast(p_base));
        const l2 = a.x * a.x + a.y * a.y + a.z * a.z;
        if (l2 == 0) {
            @as(*Vector3, @ptrCast(@alignCast(r_ret))).* = .{ .x = 0, .y = 0, .z = 0 };
        } else {
            const inv = 1.0 / @sqrt(l2);
            @as(*Vector3, @ptrCast(@alignCast(r_ret))).* = .{ .x = a.x * inv, .y = a.y * inv, .z = a.z * inv };
        }
    }
    noinline fn stubVec3Lerp(p_base: c.GDExtensionTypePtr, p_args: [*c]const c.GDExtensionConstTypePtr, r_ret: c.GDExtensionTypePtr, _: c_int) callconv(.c) void {
        const a: *const Vector3 = @ptrCast(@alignCast(p_base));
        const b: *const Vector3 = @ptrCast(@alignCast(p_args[0]));
        const t: f32 = @floatCast(@as(*const f64, @ptrCast(@alignCast(p_args[1]))).*);
        @as(*Vector3, @ptrCast(@alignCast(r_ret))).* = .{
            .x = a.x + (b.x - a.x) * t,
            .y = a.y + (b.y - a.y) * t,
            .z = a.z + (b.z - a.z) * t,
        };
    }
    noinline fn stubQuatNormalized(p_base: c.GDExtensionTypePtr, _: [*c]const c.GDExtensionConstTypePtr, r_ret: c.GDExtensionTypePtr, _: c_int) callconv(.c) void {
        const q: *const Quaternion = @ptrCast(@alignCast(p_base));
        const inv = 1.0 / @sqrt(q.x * q.x + q.y * q.y + q.z * q.z + q.w * q.w);
        @as(*Quaternion, @ptrCast(@alignCast(r_ret))).* = .{ .x = q.x * inv, .y = q.y * inv, .z = q.z * inv, .w = q.w * inv };
    }
    noinline fn stubXformInverse(p_base: c.GDExtensionTypePtr, _: [*c]const c.GDExtensionConstTypePtr, r_ret: c.GDExtensionTypePtr, _: c_int) callconv(.c) void {
        const xf: *const Transform3d = @ptrCast(@alignCast(p_base));
        const b = Basis{
            .x = .{ .x = xf.basis.x.x, .y = xf.basis.y.x, .z = xf.basis.z.x },
            .y = .{ .x = xf.basis.x.y, .y = xf.basis.y.y, .z = xf.basis.z.y },
            .z = .{ .x = xf.basis.x.z, .y = xf.basis.y.z, .z = xf.basis.z.z },
        };
        const no = Vector3{ .x = -xf.origin.x, .y = -xf.origin.y, .z = -xf.origin.z };
        @as(*Transform3d, @ptrCast(@alignCast(r_ret))).* = .{
            .basis = b,
            .origin = .{
                .x = b.x.x * no.x + b.x.y * no.y + b.x.z * no.z,
                .y = b.y.x * no.x + b.y.y * no.y + b.y.z * no.z,
                .z = b.z.x * no.x + b.z.y * no.y + b.z.z * no.z,
            },
        };
    }
    noinline fn stubColorLerp(p_base: c.GDExtensionTypePtr, p_args: [*c]const c.GDExtensionConstTypePtr, r_ret: c.GDExtensionTypePtr, _: c_int) callconv(.c) void {
        const a: *const Color = @ptrCast(@alignCast(p_base));
        const b: *const Color = @ptrCast(@alignCast(p_args[0]));
        const t: f32 = @floatCast(@as(*const f64, @ptrCast(@alignCast(p_args[1]))).*);
        @as(*Color, @ptrCast(@alignCast(r_ret))).* = .{
            .r = a.r + (b.r - a.r) * t,
            .g = a.g + (b.g - a.g) * t,
            .b = a.b + (b.b - a.b) * t,
            .a = a.a + (b.a - a.a) * t,
        };
    }
    noinline fn stubColorInverted(p_base: c.GDExtensionTypePtr, _: [*c]const c.GDExtensionConstTypePtr, r_ret: c.GDExtensionTypePtr, _: c_int) callconv(.c) void {
        const c0: *const Color = @ptrCast(@alignCast(p_base));
        @as(*Color, @ptrCast(@alignCast(r_ret))).* = .{ .r = 1.0 - c0.r, .g = 1.0 - c0.g, .b = 1.0 - c0.b, .a = c0.a };
    }

    var fake_packed_vec3_buf: [1024]Vector3 = undefined;

    noinline fn stubPackedVec3Size(_: c.GDExtensionTypePtr, _: [*c]const c.GDExtensionConstTypePtr, r_ret: c.GDExtensionTypePtr, _: c_int) callconv(.c) void {
        @as(*i64, @ptrCast(@alignCast(r_ret))).* = fake_packed_vec3_buf.len;
    }

    noinline fn stubPackedVec3Index(_: c.GDExtensionTypePtr, idx: c.GDExtensionInt) callconv(.c) c.GDExtensionTypePtr {
        return @ptrCast(&fake_packed_vec3_buf[@intCast(idx)]);
    }

    noinline fn stubPackedVec3IndexConst(_: c.GDExtensionConstTypePtr, idx: c.GDExtensionInt) callconv(.c) c.GDExtensionTypePtr {
        return @ptrCast(&fake_packed_vec3_buf[@intCast(idx)]);
    }

    noinline fn stubVariantGetPtrBuiltinMethod(vtype: c.GDExtensionVariantType, p_method: c.GDExtensionConstStringNamePtr, _: c.GDExtensionInt) callconv(.c) c.GDExtensionPtrBuiltInMethod {
        ffi_method_lookups +%= 1;
        const sn_addr = readOpaqueWord(p_method);
        const name: []const u8 = if (sn_addr != 0) @as(*const []const u8, @ptrFromInt(sn_addr)).* else "";
        if (vtype == c.GDEXTENSION_VARIANT_TYPE_PACKED_VECTOR3_ARRAY and std.mem.eql(u8, name, "size")) {
            return &stubPackedVec3Size;
        }
        if (vtype == c.GDEXTENSION_VARIANT_TYPE_VECTOR3) {
            if (std.mem.eql(u8, name, "dot")) return &stubVec3Dot;
            if (std.mem.eql(u8, name, "cross")) return &stubVec3Cross;
            if (std.mem.eql(u8, name, "normalized")) return &stubVec3Normalized;
            if (std.mem.eql(u8, name, "lerp")) return &stubVec3Lerp;
        } else if (vtype == c.GDEXTENSION_VARIANT_TYPE_QUATERNION) {
            if (std.mem.eql(u8, name, "normalized")) return &stubQuatNormalized;
        } else if (vtype == c.GDEXTENSION_VARIANT_TYPE_TRANSFORM3D) {
            if (std.mem.eql(u8, name, "inverse") or std.mem.eql(u8, name, "affine_inverse")) return &stubXformInverse;
        } else if (vtype == c.GDEXTENSION_VARIANT_TYPE_COLOR) {
            if (std.mem.eql(u8, name, "lerp")) return &stubColorLerp;
            if (std.mem.eql(u8, name, "inverted")) return &stubColorInverted;
        }
        return &stubStringLength;
    }

    noinline fn stubOpVec3Add(a: c.GDExtensionConstTypePtr, b: c.GDExtensionConstTypePtr, r: c.GDExtensionTypePtr) callconv(.c) void {
        const va: *const Vector3 = @ptrCast(@alignCast(a));
        const vb: *const Vector3 = @ptrCast(@alignCast(b));
        @as(*Vector3, @ptrCast(@alignCast(r))).* = .{ .x = va.x + vb.x, .y = va.y + vb.y, .z = va.z + vb.z };
    }
    noinline fn stubOpVec3MulFloat(a: c.GDExtensionConstTypePtr, b: c.GDExtensionConstTypePtr, r: c.GDExtensionTypePtr) callconv(.c) void {
        const va: *const Vector3 = @ptrCast(@alignCast(a));
        const s: f32 = @floatCast(@as(*const f64, @ptrCast(@alignCast(b))).*);
        @as(*Vector3, @ptrCast(@alignCast(r))).* = .{ .x = va.x * s, .y = va.y * s, .z = va.z * s };
    }
    noinline fn stubOpXformMulVec3(a: c.GDExtensionConstTypePtr, b: c.GDExtensionConstTypePtr, r: c.GDExtensionTypePtr) callconv(.c) void {
        const xf: *const Transform3d = @ptrCast(@alignCast(a));
        const v: *const Vector3 = @ptrCast(@alignCast(b));
        @as(*Vector3, @ptrCast(@alignCast(r))).* = .{
            .x = xf.basis.x.x * v.x + xf.basis.x.y * v.y + xf.basis.x.z * v.z + xf.origin.x,
            .y = xf.basis.y.x * v.x + xf.basis.y.y * v.y + xf.basis.y.z * v.z + xf.origin.y,
            .z = xf.basis.z.x * v.x + xf.basis.z.y * v.y + xf.basis.z.z * v.z + xf.origin.z,
        };
    }
    noinline fn stubOpXformMulXform(a: c.GDExtensionConstTypePtr, b: c.GDExtensionConstTypePtr, r: c.GDExtensionTypePtr) callconv(.c) void {
        const xa: *const Transform3d = @ptrCast(@alignCast(a));
        const xb: *const Transform3d = @ptrCast(@alignCast(b));
        const ba = xa.basis;
        const bb = xb.basis;
        const nb = Basis{
            .x = .{
                .x = ba.x.x * bb.x.x + ba.x.y * bb.y.x + ba.x.z * bb.z.x,
                .y = ba.x.x * bb.x.y + ba.x.y * bb.y.y + ba.x.z * bb.z.y,
                .z = ba.x.x * bb.x.z + ba.x.y * bb.y.z + ba.x.z * bb.z.z,
            },
            .y = .{
                .x = ba.y.x * bb.x.x + ba.y.y * bb.y.x + ba.y.z * bb.z.x,
                .y = ba.y.x * bb.x.y + ba.y.y * bb.y.y + ba.y.z * bb.z.y,
                .z = ba.y.x * bb.x.z + ba.y.y * bb.y.z + ba.y.z * bb.z.z,
            },
            .z = .{
                .x = ba.z.x * bb.x.x + ba.z.y * bb.y.x + ba.z.z * bb.z.x,
                .y = ba.z.x * bb.x.y + ba.z.y * bb.y.y + ba.z.z * bb.z.y,
                .z = ba.z.x * bb.x.z + ba.z.y * bb.y.z + ba.z.z * bb.z.z,
            },
        };
        const o = xb.origin;
        @as(*Transform3d, @ptrCast(@alignCast(r))).* = .{
            .basis = nb,
            .origin = .{
                .x = ba.x.x * o.x + ba.x.y * o.y + ba.x.z * o.z + xa.origin.x,
                .y = ba.y.x * o.x + ba.y.y * o.y + ba.y.z * o.z + xa.origin.y,
                .z = ba.z.x * o.x + ba.z.y * o.y + ba.z.z * o.z + xa.origin.z,
            },
        };
    }
    noinline fn stubOpQuatMulQuat(a: c.GDExtensionConstTypePtr, b: c.GDExtensionConstTypePtr, r: c.GDExtensionTypePtr) callconv(.c) void {
        const qa: *const Quaternion = @ptrCast(@alignCast(a));
        const qb: *const Quaternion = @ptrCast(@alignCast(b));
        @as(*Quaternion, @ptrCast(@alignCast(r))).* = .{
            .x = qa.w * qb.x + qa.x * qb.w + qa.y * qb.z - qa.z * qb.y,
            .y = qa.w * qb.y + qa.y * qb.w + qa.z * qb.x - qa.x * qb.z,
            .z = qa.w * qb.z + qa.z * qb.w + qa.x * qb.y - qa.y * qb.x,
            .w = qa.w * qb.w - qa.x * qb.x - qa.y * qb.y - qa.z * qb.z,
        };
    }
    noinline fn stubOpQuatMulVec3(a: c.GDExtensionConstTypePtr, b: c.GDExtensionConstTypePtr, r: c.GDExtensionTypePtr) callconv(.c) void {
        const q: *const Quaternion = @ptrCast(@alignCast(a));
        const v: *const Vector3 = @ptrCast(@alignCast(b));
        const uvx = q.y * v.z - q.z * v.y;
        const uvy = q.z * v.x - q.x * v.z;
        const uvz = q.x * v.y - q.y * v.x;
        const uuvx = q.y * uvz - q.z * uvy;
        const uuvy = q.z * uvx - q.x * uvz;
        const uuvz = q.x * uvy - q.y * uvx;
        @as(*Vector3, @ptrCast(@alignCast(r))).* = .{
            .x = v.x + (uvx * q.w + uuvx) * 2.0,
            .y = v.y + (uvy * q.w + uuvy) * 2.0,
            .z = v.z + (uvz * q.w + uuvz) * 2.0,
        };
    }
    noinline fn stubOpColorAdd(a: c.GDExtensionConstTypePtr, b: c.GDExtensionConstTypePtr, r: c.GDExtensionTypePtr) callconv(.c) void {
        const ca: *const Color = @ptrCast(@alignCast(a));
        const cb: *const Color = @ptrCast(@alignCast(b));
        @as(*Color, @ptrCast(@alignCast(r))).* = .{ .r = ca.r + cb.r, .g = ca.g + cb.g, .b = ca.b + cb.b, .a = ca.a + cb.a };
    }
    noinline fn stubOpColorMulFloat(a: c.GDExtensionConstTypePtr, b: c.GDExtensionConstTypePtr, r: c.GDExtensionTypePtr) callconv(.c) void {
        const ca: *const Color = @ptrCast(@alignCast(a));
        const s: f32 = @floatCast(@as(*const f64, @ptrCast(@alignCast(b))).*);
        @as(*Color, @ptrCast(@alignCast(r))).* = .{ .r = ca.r * s, .g = ca.g * s, .b = ca.b * s, .a = ca.a * s };
    }
    noinline fn stubOpSnEql(a: c.GDExtensionConstTypePtr, b: c.GDExtensionConstTypePtr, r: c.GDExtensionTypePtr) callconv(.c) void {
        @as(*u8, @ptrCast(r)).* = @intFromBool(readOpaqueWord(a) == readOpaqueWord(b));
    }
    noinline fn stubOpSnNotEql(a: c.GDExtensionConstTypePtr, b: c.GDExtensionConstTypePtr, r: c.GDExtensionTypePtr) callconv(.c) void {
        @as(*u8, @ptrCast(r)).* = @intFromBool(readOpaqueWord(a) != readOpaqueWord(b));
    }
    noinline fn stubOpProjMulVec4(a: c.GDExtensionConstTypePtr, b: c.GDExtensionConstTypePtr, r: c.GDExtensionTypePtr) callconv(.c) void {
        ffi_math_stub_calls +%= 1;
        const p: *const Projection = @ptrCast(@alignCast(a));
        const v: *const Vector4 = @ptrCast(@alignCast(b));
        @as(*Vector4, @ptrCast(@alignCast(r))).* = .{
            .x = p.x.x * v.x + p.y.x * v.y + p.z.x * v.z + p.w.x * v.w,
            .y = p.x.y * v.x + p.y.y * v.y + p.z.y * v.z + p.w.y * v.w,
            .z = p.x.z * v.x + p.y.z * v.y + p.z.z * v.z + p.w.z * v.w,
            .w = p.x.w * v.x + p.y.w * v.y + p.z.w * v.z + p.w.w * v.w,
        };
    }
    noinline fn stubOpProjMulProj(a: c.GDExtensionConstTypePtr, b: c.GDExtensionConstTypePtr, r: c.GDExtensionTypePtr) callconv(.c) void {
        ffi_math_stub_calls +%= 1;
        const pa: *const Projection = @ptrCast(@alignCast(a));
        const pb: *const Projection = @ptrCast(@alignCast(b));
        const mulCol = struct {
            fn f(p: *const Projection, v: Vector4) Vector4 {
                return .{
                    .x = p.x.x * v.x + p.y.x * v.y + p.z.x * v.z + p.w.x * v.w,
                    .y = p.x.y * v.x + p.y.y * v.y + p.z.y * v.z + p.w.y * v.w,
                    .z = p.x.z * v.x + p.y.z * v.y + p.z.z * v.z + p.w.z * v.w,
                    .w = p.x.w * v.x + p.y.w * v.y + p.z.w * v.z + p.w.w * v.w,
                };
            }
        }.f;
        @as(*Projection, @ptrCast(@alignCast(r))).* = .{
            .x = mulCol(pa, pb.x),
            .y = mulCol(pa, pb.y),
            .z = mulCol(pa, pb.z),
            .w = mulCol(pa, pb.w),
        };
    }

    noinline fn stubVariantGetPtrOpEval(op: c.GDExtensionVariantOperator, a: c.GDExtensionVariantType, b: c.GDExtensionVariantType) callconv(.c) c.GDExtensionPtrOperatorEvaluator {
        ffi_op_lookups +%= 1;
        if (a == c.GDEXTENSION_VARIANT_TYPE_PROJECTION and op == c.GDEXTENSION_VARIANT_OP_MULTIPLY and b == c.GDEXTENSION_VARIANT_TYPE_VECTOR4) return &stubOpProjMulVec4;
        if (a == c.GDEXTENSION_VARIANT_TYPE_PROJECTION and op == c.GDEXTENSION_VARIANT_OP_MULTIPLY and b == c.GDEXTENSION_VARIANT_TYPE_PROJECTION) return &stubOpProjMulProj;
        if (a == c.GDEXTENSION_VARIANT_TYPE_VECTOR3 and op == c.GDEXTENSION_VARIANT_OP_ADD) return &stubOpVec3Add;
        if (a == c.GDEXTENSION_VARIANT_TYPE_VECTOR3 and op == c.GDEXTENSION_VARIANT_OP_MULTIPLY and b == c.GDEXTENSION_VARIANT_TYPE_FLOAT) return &stubOpVec3MulFloat;
        if (a == c.GDEXTENSION_VARIANT_TYPE_TRANSFORM3D and op == c.GDEXTENSION_VARIANT_OP_MULTIPLY and b == c.GDEXTENSION_VARIANT_TYPE_VECTOR3) return &stubOpXformMulVec3;
        if (a == c.GDEXTENSION_VARIANT_TYPE_TRANSFORM3D and op == c.GDEXTENSION_VARIANT_OP_MULTIPLY and b == c.GDEXTENSION_VARIANT_TYPE_TRANSFORM3D) return &stubOpXformMulXform;
        if (a == c.GDEXTENSION_VARIANT_TYPE_QUATERNION and op == c.GDEXTENSION_VARIANT_OP_MULTIPLY and b == c.GDEXTENSION_VARIANT_TYPE_QUATERNION) return &stubOpQuatMulQuat;
        if (a == c.GDEXTENSION_VARIANT_TYPE_QUATERNION and op == c.GDEXTENSION_VARIANT_OP_MULTIPLY and b == c.GDEXTENSION_VARIANT_TYPE_VECTOR3) return &stubOpQuatMulVec3;
        if (a == c.GDEXTENSION_VARIANT_TYPE_COLOR and op == c.GDEXTENSION_VARIANT_OP_ADD) return &stubOpColorAdd;
        if (a == c.GDEXTENSION_VARIANT_TYPE_COLOR and op == c.GDEXTENSION_VARIANT_OP_MULTIPLY and b == c.GDEXTENSION_VARIANT_TYPE_FLOAT) return &stubOpColorMulFloat;
        if (a == c.GDEXTENSION_VARIANT_TYPE_STRING_NAME and op == c.GDEXTENSION_VARIANT_OP_EQUAL) return &stubOpSnEql;
        if (a == c.GDEXTENSION_VARIANT_TYPE_STRING_NAME and op == c.GDEXTENSION_VARIANT_OP_NOT_EQUAL) return &stubOpSnNotEql;
        return &stubOpVec3Add;
    }

    noinline fn stubUtilLerpf(r: c.GDExtensionTypePtr, args: [*c]const c.GDExtensionConstTypePtr, _: c_int) callconv(.c) void {
        const a = @as(*const f64, @ptrCast(@alignCast(args[0]))).*;
        const b = @as(*const f64, @ptrCast(@alignCast(args[1]))).*;
        const t = @as(*const f64, @ptrCast(@alignCast(args[2]))).*;
        @as(*f64, @ptrCast(@alignCast(r))).* = a + (b - a) * t;
    }
    noinline fn stubUtilClampf(r: c.GDExtensionTypePtr, args: [*c]const c.GDExtensionConstTypePtr, _: c_int) callconv(.c) void {
        const v = @as(*const f64, @ptrCast(@alignCast(args[0]))).*;
        const lo = @as(*const f64, @ptrCast(@alignCast(args[1]))).*;
        const hi = @as(*const f64, @ptrCast(@alignCast(args[2]))).*;
        @as(*f64, @ptrCast(@alignCast(r))).* = if (v < lo) lo else if (v > hi) hi else v;
    }
    noinline fn stubUtilSmoothstep(r: c.GDExtensionTypePtr, args: [*c]const c.GDExtensionConstTypePtr, _: c_int) callconv(.c) void {
        const from = @as(*const f64, @ptrCast(@alignCast(args[0]))).*;
        const to = @as(*const f64, @ptrCast(@alignCast(args[1]))).*;
        const x = @as(*const f64, @ptrCast(@alignCast(args[2]))).*;
        if (from == to) {
            @as(*f64, @ptrCast(@alignCast(r))).* = if (x < from) 0.0 else 1.0;
            return;
        }
        const y = std.math.clamp((x - from) / (to - from), 0.0, 1.0);
        @as(*f64, @ptrCast(@alignCast(r))).* = y * y * (3.0 - 2.0 * y);
    }
    noinline fn stubUtilDegToRad(r: c.GDExtensionTypePtr, args: [*c]const c.GDExtensionConstTypePtr, _: c_int) callconv(.c) void {
        const d = @as(*const f64, @ptrCast(@alignCast(args[0]))).*;
        @as(*f64, @ptrCast(@alignCast(r))).* = d * (std.math.pi / 180.0);
    }
    noinline fn stubUtilMoveToward(r: c.GDExtensionTypePtr, args: [*c]const c.GDExtensionConstTypePtr, _: c_int) callconv(.c) void {
        const a = @as(*const f64, @ptrCast(@alignCast(args[0]))).*;
        const b = @as(*const f64, @ptrCast(@alignCast(args[1]))).*;
        const d = @as(*const f64, @ptrCast(@alignCast(args[2]))).*;
        @as(*f64, @ptrCast(@alignCast(r))).* = if (@abs(b - a) <= d) b else a + (if (b > a) d else -d);
    }
    noinline fn stubUtilIsZeroApprox(r: c.GDExtensionTypePtr, args: [*c]const c.GDExtensionConstTypePtr, _: c_int) callconv(.c) void {
        const v = @as(*const f64, @ptrCast(@alignCast(args[0]))).*;
        @as(*u8, @ptrCast(r)).* = @intFromBool(@abs(v) < 1e-5);
    }

    noinline fn stubVariantGetPtrUtilFn(p_name: c.GDExtensionConstStringNamePtr, _: c.GDExtensionInt) callconv(.c) c.GDExtensionPtrUtilityFunction {
        ffi_util_lookups +%= 1;
        const sn_addr = readOpaqueWord(p_name);
        const name: []const u8 = if (sn_addr != 0) @as(*const []const u8, @ptrFromInt(sn_addr)).* else "";
        if (std.mem.eql(u8, name, "lerpf")) return &stubUtilLerpf;
        if (std.mem.eql(u8, name, "clampf")) return &stubUtilClampf;
        if (std.mem.eql(u8, name, "smoothstep")) return &stubUtilSmoothstep;
        if (std.mem.eql(u8, name, "deg_to_rad")) return &stubUtilDegToRad;
        if (std.mem.eql(u8, name, "move_toward")) return &stubUtilMoveToward;
        if (std.mem.eql(u8, name, "is_zero_approx")) return &stubUtilIsZeroApprox;
        return &stubUtilLerpf;
    }

    noinline fn stubVariantToTransform3d(r_dst: c.GDExtensionUninitializedTypePtr, p_var: c.GDExtensionVariantPtr) callconv(.c) void {
        const v: *const Variant = @ptrCast(@alignCast(p_var));
        @as(*Transform3d, @ptrCast(@alignCast(r_dst))).* = v.data.transform3d.*;
    }

    noinline fn stubVariantToBasis(r_dst: c.GDExtensionUninitializedTypePtr, p_var: c.GDExtensionVariantPtr) callconv(.c) void {
        const v: *const Variant = @ptrCast(@alignCast(p_var));
        @as(*Basis, @ptrCast(@alignCast(r_dst))).* = v.data.basis.*;
    }

    noinline fn stubVariantToAabb(r_dst: c.GDExtensionUninitializedTypePtr, p_var: c.GDExtensionVariantPtr) callconv(.c) void {
        const v: *const Variant = @ptrCast(@alignCast(p_var));
        @as(*Aabb, @ptrCast(@alignCast(r_dst))).* = v.data.aabb.*;
    }

    noinline fn stubGetVariantToType(vtype: c.GDExtensionVariantType) callconv(.c) c.GDExtensionTypeFromVariantConstructorFunc {
        return switch (vtype) {
            c.GDEXTENSION_VARIANT_TYPE_TRANSFORM3D => &stubVariantToTransform3d,
            c.GDEXTENSION_VARIANT_TYPE_BASIS => &stubVariantToBasis,
            c.GDEXTENSION_VARIANT_TYPE_AABB => &stubVariantToAabb,
            else => &stubVariantToTransform3d,
        };
    }

    noinline fn stubVariantFromString(r_var: c.GDExtensionUninitializedVariantPtr, p_src: c.GDExtensionTypePtr) callconv(.c) void {
        fake_variant_from_type_calls +%= 1;
        const out: *Variant = @ptrCast(@alignCast(r_var));
        const word = readOpaqueWord(p_src);
        out.* = .{ .tag = .string, .data = .{ .string = .{ ._ = std.mem.toBytes(word) } } };
    }

    noinline fn stubVariantFromTransform3d(r_var: c.GDExtensionUninitializedVariantPtr, p_src: c.GDExtensionTypePtr) callconv(.c) void {
        fake_variant_from_type_calls +%= 1;
        const out: *Variant = @ptrCast(@alignCast(r_var));
        const idx = fake_xf_cursor & 7;
        fake_xf_cursor +%= 1;
        fake_xf_pool[idx] = @as(*const Transform3d, @ptrCast(@alignCast(p_src))).*;
        out.* = .{ .tag = .transform3d, .data = .{ .transform3d = &fake_xf_pool[idx] } };
    }

    noinline fn stubGetVariantFromType(vtype: c.GDExtensionVariantType) callconv(.c) c.GDExtensionVariantFromTypeConstructorFunc {
        return switch (vtype) {
            c.GDEXTENSION_VARIANT_TYPE_STRING => &stubVariantFromString,
            c.GDEXTENSION_VARIANT_TYPE_TRANSFORM3D => &stubVariantFromTransform3d,
            else => &stubVariantFromString,
        };
    }

    noinline fn stubVariantGetObjectInstanceId(p_self: c.GDExtensionConstVariantPtr) callconv(.c) c.GDObjectInstanceID {
        const v: *const Variant = @ptrCast(@alignCast(p_self));
        if (v.tag != .object) return 0;
        return @backingInt(v.data.object.id);
    }

    noinline fn stubClassdbGetMethodBind(_: c.GDExtensionConstStringNamePtr, _: c.GDExtensionConstStringNamePtr, _: c.GDExtensionInt) callconv(.c) c.GDExtensionMethodBindPtr {
        return @ptrCast(&fake_method_bind_sentinel);
    }

    noinline fn stubObjectMethodBindCall(_: c.GDExtensionMethodBindPtr, _: c.GDExtensionObjectPtr, p_args: [*c]const c.GDExtensionConstVariantPtr, p_arg_count: c.GDExtensionInt, r_ret: c.GDExtensionUninitializedVariantPtr, r_err: [*c]c.GDExtensionCallError) callconv(.c) void {
        if (r_err != null) r_err[0] = .{ .@"error" = c.GDEXTENSION_CALL_OK, .argument = 0, .expected = 0 };
        var sum: i64 = 0;
        const n: usize = @intCast(@max(0, p_arg_count));
        for (0..n) |i| {
            const v: *const Variant = @ptrCast(@alignCast(p_args[i]));
            sum +%= @backingInt(v.tag);
        }
        std.mem.doNotOptimizeAway(sum);
        if (r_ret != null) {
            const out: *Variant = @ptrCast(@alignCast(r_ret));
            out.* = Variant.init(i64, 0); // Error.ok
        }
    }

    noinline fn stubVariantBooleanize(p_self: c.GDExtensionConstVariantPtr) callconv(.c) c.GDExtensionBool {
        const v: *const Variant = @ptrCast(@alignCast(p_self));
        return @intFromBool(switch (v.tag) {
            .nil => false,
            .bool => v.data.bool,
            .int => v.data.int != 0,
            .float => v.data.float != 0.0,
            .vector3 => v.data.vector3.x != 0 or v.data.vector3.y != 0 or v.data.vector3.z != 0,
            .color => v.data.color.r != 0 or v.data.color.g != 0 or v.data.color.b != 0 or v.data.color.a != 1.0,
            else => true,
        });
    }

    noinline fn stubVariantEvaluate(op: c.GDExtensionVariantOperator, p_a: c.GDExtensionConstVariantPtr, p_b: c.GDExtensionConstVariantPtr, r_ret: c.GDExtensionVariantPtr, r_valid: [*c]c.GDExtensionBool) callconv(.c) void {
        const a: *const Variant = @ptrCast(@alignCast(p_a));
        const b: *const Variant = @ptrCast(@alignCast(p_b));
        const out: *Variant = @ptrCast(@alignCast(r_ret));
        r_valid.* = 1;
        switch (op) {
            c.GDEXTENSION_VARIANT_OP_EQUAL => {
                const eq = if (a.tag == b.tag) switch (a.tag) {
                    .int => a.data.int == b.data.int,
                    .float => a.data.float == b.data.float,
                    .bool => a.data.bool == b.data.bool,
                    .string_name => a.data.string_name.rawBits() == b.data.string_name.rawBits(),
                    .vector3 => a.data.vector3.x == b.data.vector3.x and a.data.vector3.y == b.data.vector3.y and a.data.vector3.z == b.data.vector3.z,
                    .color => a.data.color.r == b.data.color.r and a.data.color.g == b.data.color.g and a.data.color.b == b.data.color.b and a.data.color.a == b.data.color.a,
                    else => true,
                } else false;
                out.* = Variant.init(bool, eq);
            },
            c.GDEXTENSION_VARIANT_OP_LESS => {
                const res = if (a.tag == .int and b.tag == .int)
                    a.data.int < b.data.int
                else if (a.tag == .float and b.tag == .float)
                    a.data.float < b.data.float
                else if (a.tag == .int and b.tag == .float)
                    @as(f64, @floatFromInt(a.data.int)) < b.data.float
                else if (a.tag == .vector3 and b.tag == .vector3)
                    (a.data.vector3.x < b.data.vector3.x or (a.data.vector3.x == b.data.vector3.x and (a.data.vector3.y < b.data.vector3.y or (a.data.vector3.y == b.data.vector3.y and a.data.vector3.z < b.data.vector3.z))))
                else
                    false;
                out.* = Variant.init(bool, res);
            },
            c.GDEXTENSION_VARIANT_OP_LESS_EQUAL => {
                const res = if (a.tag == .int and b.tag == .int) a.data.int <= b.data.int else if (a.tag == .float and b.tag == .float) a.data.float <= b.data.float else false;
                out.* = Variant.init(bool, res);
            },
            c.GDEXTENSION_VARIANT_OP_GREATER => {
                const res = if (a.tag == .int and b.tag == .int) a.data.int > b.data.int else if (a.tag == .float and b.tag == .float) a.data.float > b.data.float else false;
                out.* = Variant.init(bool, res);
            },
            c.GDEXTENSION_VARIANT_OP_GREATER_EQUAL => {
                const res = if (a.tag == .int and b.tag == .int) a.data.int >= b.data.int else if (a.tag == .float and b.tag == .float) a.data.float >= b.data.float else false;
                out.* = Variant.init(bool, res);
            },
            c.GDEXTENSION_VARIANT_OP_ADD => {
                if (a.tag == .int and b.tag == .int) {
                    out.* = Variant.init(i64, a.data.int +% b.data.int);
                } else if (a.tag == .float and b.tag == .float) {
                    out.* = Variant.init(f64, a.data.float + b.data.float);
                } else if (a.tag == .vector3 and b.tag == .vector3) {
                    out.* = Variant.init(Vector3, .{ .x = a.data.vector3.x + b.data.vector3.x, .y = a.data.vector3.y + b.data.vector3.y, .z = a.data.vector3.z + b.data.vector3.z });
                } else out.* = Variant.nil;
            },
            c.GDEXTENSION_VARIANT_OP_SUBTRACT => {
                if (a.tag == .int and b.tag == .int) {
                    out.* = Variant.init(i64, a.data.int -% b.data.int);
                } else if (a.tag == .float and b.tag == .float) {
                    out.* = Variant.init(f64, a.data.float - b.data.float);
                } else out.* = Variant.nil;
            },
            c.GDEXTENSION_VARIANT_OP_MULTIPLY => {
                if (a.tag == .int and b.tag == .int) {
                    out.* = Variant.init(i64, a.data.int *% b.data.int);
                } else if (a.tag == .float and b.tag == .float) {
                    out.* = Variant.init(f64, a.data.float * b.data.float);
                } else out.* = Variant.nil;
            },
            c.GDEXTENSION_VARIANT_OP_NEGATE => {
                if (a.tag == .int) out.* = Variant.init(i64, -%a.data.int) else if (a.tag == .float) out.* = Variant.init(f64, -a.data.float) else out.* = Variant.nil;
            },
            c.GDEXTENSION_VARIANT_OP_BIT_AND => out.* = Variant.init(i64, a.data.int & b.data.int),
            c.GDEXTENSION_VARIANT_OP_BIT_OR => out.* = Variant.init(i64, a.data.int | b.data.int),
            c.GDEXTENSION_VARIANT_OP_BIT_XOR => out.* = Variant.init(i64, a.data.int ^ b.data.int),
            c.GDEXTENSION_VARIANT_OP_AND => out.* = Variant.init(bool, a.booleanize() and b.booleanize()),
            c.GDEXTENSION_VARIANT_OP_NOT => out.* = Variant.init(bool, !a.booleanize()),
            else => out.* = Variant.nil,
        }
    }

    noinline fn stubVariantDestroy(_: c.GDExtensionVariantPtr) callconv(.c) void {}

    noinline fn stubClassdbGetClassTag(p_name: c.GDExtensionConstStringNamePtr) callconv(.c) ?*anyopaque {
        const sn_addr = readOpaqueWord(p_name);
        const text: []const u8 = if (sn_addr != 0) @as(*const []const u8, @ptrFromInt(sn_addr)).* else "";
        if (std.mem.eql(u8, text, "Node3D")) return @ptrCast(&node3d_tag_sentinel);
        return @ptrCast(&custom_tag_sentinel);
    }

    noinline fn stubObjectCastTo(p_obj: c.GDExtensionConstObjectPtr, p_tag: ?*anyopaque) callconv(.c) c.GDExtensionObjectPtr {
        if (p_obj == null or p_tag == null) return null;
        return @constCast(p_obj);
    }

    noinline fn stubObjectGetInstanceFromId(id: c.GDObjectInstanceID) callconv(.c) c.GDExtensionObjectPtr {
        return if (id == 42) @ptrCast(&fake_obj_storage) else null;
    }

    noinline fn stubObjectGetInstanceBinding(p_obj: c.GDExtensionObjectPtr, p_token: ?*anyopaque, _: [*c]const c.GDExtensionInstanceBindingCallbacks) callconv(.c) ?*anyopaque {
        if (p_obj == @as(c.GDExtensionObjectPtr, @ptrCast(&fake_obj_storage)) and p_token == fake_instance_token) {
            return fake_instance_ptr;
        }
        return null;
    }

    noinline fn stubObjectSetInstance(_: c.GDExtensionObjectPtr, _: c.GDExtensionConstStringNamePtr, _: c.GDExtensionClassInstancePtr) callconv(.c) void {}

    noinline fn stubObjectSetInstanceBinding(_: c.GDExtensionObjectPtr, p_token: ?*anyopaque, p_binding: ?*anyopaque, _: [*c]const c.GDExtensionInstanceBindingCallbacks) callconv(.c) void {
        fake_instance_token = p_token;
        fake_instance_ptr = p_binding;
    }

    noinline fn stubRegisterClass6(_: c.GDExtensionClassLibraryPtr, _: c.GDExtensionConstStringNamePtr, _: c.GDExtensionConstStringNamePtr, p_info: [*c]const c.GDExtensionClassCreationInfo6) callconv(.c) void {
        captured_get_virtual = p_info.*.get_virtual_func;
        captured_class_userdata = p_info.*.class_userdata;
    }
};

// ============================================================================
// Sample Custom Class & VTable for Trampoline / Property / Downcast Benchmarks
// ============================================================================

const BenchEnum = enum(i32) { a = 0, b = 1, c = 2 };
const BenchFlags = packed struct(u32) { f0: bool = false, f1: bool = false, _pad: u30 = 0, };

const BenchNode = struct {
    base: *Node3d,
    health: i64 = 100,
    speed: f64 = 3.5,
    pos: Vector3 = .{ .x = 1, .y = 2, .z = 3 },

    pub fn create() !*BenchNode {
        unreachable;
    }
    pub fn destroy(_: *BenchNode) void {}

    pub fn compute(self: *BenchNode, a: i64, b: f64, c_flag: bool, d: i64) i64 {
        const bonus: i64 = if (c_flag) d else -d;
        self.health +%= a +% bonus +% @as(i64, @intFromFloat(b));
        return self.health;
    }

    pub fn _enterTree(_: *BenchNode) void {}
    pub fn _exitTree(_: *BenchNode) void {}
    pub fn _ready(_: *BenchNode) void {}
    pub fn _process(self: *BenchNode, dt: f64) void {
        self.speed += dt * 0.0001;
    }
    pub fn _physicsProcess(self: *BenchNode, dt: f64) void {
        self.speed -= dt * 0.0001;
    }
    pub fn _input(_: *BenchNode, _: i64) void {}
    pub fn _unhandledInput(_: *BenchNode, _: i64) void {}
    pub fn _shortcutInput(_: *BenchNode, _: i64) void {}
    pub fn _draw(_: *BenchNode) void {}
    pub fn _getConfigurationWarnings(_: *BenchNode) i64 {
        return 0;
    }
    pub fn _probeScalars(self: *BenchNode, a: i32, b: u32, cf: f32, d: bool, e: BenchEnum, f: BenchFlags) i32 {
        self.health +%= @as(i64, a) +% @as(i64, b);
        return @as(i32, @intFromFloat(cf)) +% @intFromBool(d) +% @backingInt(e) +% @intFromBool(f.f1);
    }
};

const BenchVTable = gdzig.class.VTable(BenchNode, .{
    "_enterTree",      "_exitTree",                 "_ready",          "_process",
    "_physicsProcess", "_input",                    "_unhandledInput", "_shortcutInput",
    "_draw",           "_getConfigurationWarnings", "_probeScalars",
});

var g_bench_node: BenchNode = undefined;
var g_ascii_str: FakeStr = .{};
var g_cjk_str: FakeStr = .{};
var g_latin_str: FakeStr = .{};

fn initFakeStrings() void {
    const ascii = "res://assets/world/qinghe/chunks/chunk_012_034_lod0_buildings_courtyard_southern_market_alley_flagstone_v2.res";
    for (ascii, 0..) |ch, i| g_ascii_str.buf[i] = ch;
    g_ascii_str.len = @intCast(ascii.len);

    // 96-codepoint mixed CJK + ASCII dialogue string
    const cjk_cps = [_]u32{
        0x6E05, 0x6CB3, 0x5E9C, 0x5357, 0x6E21, 0x6751, 0x7530, ':',    ' ',    'c',    'h',    'u', 'n', 'k', '_', '0',
        0x4E1C, 0x5CAD, 0x5C71, 0x5BE8, 0x6311, 0x62C5, 0x519C, 0x592B, ' ',    '(',    '2',    '9', '2', ',', '3', '4',
        0x957F, 0x5B89, 0x897F, 0x5E02, 0x8336, 0x697C, 0x9152, 0x8086, ' ',    'v',    'e',    'n', 'u', 'e', '_', '1',
        0x79CB, 0x666F, 0x843D, 0x53F6, 0x96EA, 0x5730, 0x811A, 0x5370, ' ',    's',    'n',    'o', 'w', '_', 'o', 'k',
        0x9A91, 0x9A6C, 0x8D76, 0x8F66, 0x4E4C, 0x7BF7, 0x6447, 0x6A79, ' ',    'r',    'i',    'd', 'e', '_', '0', '9',
        0x6D6E, 0x751F, 0x5377, 0x5F00, 0x653E, 0x4E16, 0x754C, 0x5E02, 0x4E95, 0x6C99, 0x76D2, '!', ' ', 'o', 'k', '!',
    };
    for (cjk_cps, 0..) |cp, i| g_cjk_str.buf[i] = cp;
    g_cjk_str.len = @intCast(cjk_cps.len);

    for (0..128) |i| {
        g_latin_str.buf[i] = if ((i & 15) == 15) 0x00E9 else @as(u32, @intCast('a' + (i % 26)));
    }
    g_latin_str.len = 128;
}

fn makeFakeString(fs: *const FakeStr) String {
    return .{ ._ = std.mem.toBytes(@intFromPtr(fs)) };
}

fn snHandle(sn: StringName) usize {
    return sn.rawBits();
}

// ============================================================================
// 1. ptrcall & Trampolines & Properties
// ============================================================================

fn benchPtrcallScalars(iters: usize) u64 {
    var s_i32: i64 = -12345;
    var s_u32: i64 = 4_000_000_000;
    var s_f32: f64 = 3.5;
    var s_bool: u8 = 1;
    var s_enum: i64 = 2;
    var s_flags: i64 = 0b10;
    var ret_slot: i64 = 0;
    var acc: u64 = 0;
    for (0..iters) |i| {
        s_i32 = @intCast(i & 1023);
        std.mem.doNotOptimizeAway(&s_i32);
        const a = ptrcall.readArg(i32, &s_i32);
        const b = ptrcall.readArg(u32, &s_u32);
        const cf = ptrcall.readArg(f32, &s_f32);
        const d = ptrcall.readArg(bool, &s_bool);
        const e = ptrcall.readArg(BenchEnum, &s_enum);
        const f = ptrcall.readArg(BenchFlags, &s_flags);
        const out: i32 = a +% @as(i32, @intCast(b & 255)) +% @as(i32, @intFromFloat(cf)) +% @intFromBool(d) +% @backingInt(e) +% @intFromBool(f.f1);
        ptrcall.writeReturn(i32, &ret_slot, out);
        std.mem.doNotOptimizeAway(&ret_slot);
        acc +%= @bitCast(ret_slot);
    }
    return acc;
}

fn benchVTableTrampoline(iters: usize) u64 {
    const wrapper = BenchVTable.get("_probe_scalars").?;
    var s_i32: i64 = 11;
    var s_u32: i64 = 22;
    var s_f32: f64 = 3.5;
    var s_bool: u8 = 1;
    var s_enum: i64 = 1;
    var s_flags: i64 = 0b10;
    var args = [_]c.GDExtensionConstTypePtr{ &s_i32, &s_u32, &s_f32, &s_bool, &s_enum, &s_flags };
    var ret: i64 = 0;
    var acc: u64 = 0;
    for (0..iters) |i| {
        s_i32 = @intCast(i & 255);
        std.mem.doNotOptimizeAway(&s_i32);
        wrapper(@ptrCast(&g_bench_node), &args, @ptrCast(&ret));
        std.mem.doNotOptimizeAway(&ret);
        acc +%= @bitCast(ret);
    }
    return acc;
}

const compute_cfg = MethodConfig(BenchNode).fromName("compute", "compute", .{});
const health_get = MethodConfig(BenchNode).getter("get_health", "health");
const health_set = MethodConfig(BenchNode).setter("set_health", "health");
const pos_get = MethodConfig(BenchNode).getter("get_pos", "pos");
const pos_set = MethodConfig(BenchNode).setter("set_pos", "pos");

fn benchMethodPtrcallTrampoline(iters: usize) u64 {
    const ptr_fn = compute_cfg.ptr_call.?;
    var a: i64 = 7;
    var b: f64 = 2.0;
    var flag: u8 = 1;
    var d: i64 = 5;
    var args = [_]*const anyopaque{ &a, &b, &flag, &d };
    var ret: i64 = 0;
    var acc: u64 = 0;
    for (0..iters) |i| {
        a = @intCast(i & 63);
        std.mem.doNotOptimizeAway(&a);
        ptr_fn(&g_bench_node, &args, &ret);
        std.mem.doNotOptimizeAway(&ret);
        acc +%= @bitCast(ret);
    }
    return acc;
}

fn benchMethodVarcallTrampoline(iters: usize) u64 {
    const var_fn = compute_cfg.call.?;
    var va = Variant.init(i64, 7);
    const vb = Variant.init(f64, 2.0);
    const vc = Variant.init(bool, true);
    const vd = Variant.init(i64, 5);
    const args = [_]*const Variant{ &va, &vb, &vc, &vd };
    var acc: u64 = 0;
    for (0..iters) |i| {
        va = Variant.init(i64, @intCast(i & 63));
        std.mem.doNotOptimizeAway(&va);
        const res = var_fn(&g_bench_node, &args) catch unreachable;
        std.mem.doNotOptimizeAway(res);
        acc +%= @bitCast(res.data.int);
    }
    return acc;
}

fn benchPropertyPtrcallGetSet(iters: usize) u64 {
    const g_h = health_get.ptr_call.?;
    const s_h = health_set.ptr_call.?;
    const g_p = pos_get.ptr_call.?;
    const s_p = pos_set.ptr_call.?;
    var in_h: i64 = 0;
    var out_h: i64 = 0;
    var in_p: Vector3 = .{ .x = 1, .y = 2, .z = 3 };
    var out_p: Vector3 = .{ .x = 0, .y = 0, .z = 0 };
    var h_args = [_]*const anyopaque{&in_h};
    var p_args = [_]*const anyopaque{&in_p};
    var acc: u64 = 0;
    for (0..iters) |i| {
        in_h = @intCast(i);
        in_p.x = @floatFromInt(i & 255);
        std.mem.doNotOptimizeAway(&in_h);
        s_h(&g_bench_node, &h_args, null);
        g_h(&g_bench_node, null, &out_h);
        s_p(&g_bench_node, &p_args, null);
        g_p(&g_bench_node, null, &out_p);
        std.mem.doNotOptimizeAway(&out_p);
        acc +%= @as(u64, @bitCast(out_h)) +% @as(u32, @bitCast(out_p.x));
    }
    return acc;
}

fn benchPropertyVarcallGetSet(iters: usize) u64 {
    const g_h = health_get.call.?;
    const s_h = health_set.call.?;
    var vh = Variant.init(i64, 0);
    const set_args = [_]*const Variant{&vh};
    const empty_args = [_]*const Variant{};
    var acc: u64 = 0;
    for (0..iters) |i| {
        vh = Variant.init(i64, @intCast(i));
        std.mem.doNotOptimizeAway(&vh);
        _ = s_h(&g_bench_node, &set_args) catch unreachable;
        const got = g_h(&g_bench_node, &empty_args) catch unreachable;
        std.mem.doNotOptimizeAway(got);
        acc +%= @bitCast(got.data.int);
    }
    return acc;
}

// ============================================================================
// 2. Variant Hot Paths
// ============================================================================

fn benchVariantPodRoundtrip(iters: usize) u64 {
    var acc: u64 = 0;
    for (0..iters) |i| {
        const iv: i64 = @intCast(i);
        std.mem.doNotOptimizeAway(iv);
        const vi = Variant.init(i64, iv);
        const vc = vi.clone();
        const x = vc.as(i64).?;
        vc.deinit();
        vi.deinit();
        const vv = Variant.init(Vector3, .{ .x = @floatFromInt(i & 15), .y = 1.5, .z = -2.0 });
        const v3 = vv.as(Vector3).?;
        vv.deinit();
        acc +%= @as(u64, @bitCast(x)) +% @as(u32, @bitCast(v3.x));
    }
    return acc;
}

fn benchVariantPtrBuiltinAs(iters: usize) u64 {
    var xf: Transform3d = .identity;
    xf.origin = .{ .x = 3, .y = 4, .z = 5 };
    var bs: Basis = .identity;
    var ab: Aabb = .{ .position = .{ .x = 1, .y = 2, .z = 3 }, .size = .{ .x = 4, .y = 5, .z = 6 } };
    var acc: u64 = 0;
    for (0..iters) |i| {
        xf.origin.x = @floatFromInt(i & 127);
        std.mem.doNotOptimizeAway(&xf);
        const vxf = Variant.wrap(Transform3d, &xf);
        const vbs = Variant.wrap(Basis, &bs);
        const vab = Variant.wrap(Aabb, &ab);
        const rxf = vxf.as(Transform3d).?;
        const rbs = vbs.as(Basis).?;
        const rab = vab.as(Aabb).?;
        std.mem.doNotOptimizeAway(rxf);
        acc +%= @as(u32, @bitCast(rxf.origin.x)) +% @as(u32, @bitCast(rbs.x.x)) +% @as(u32, @bitCast(rab.size.z));
    }
    return acc;
}

fn benchVariantBooleanizePod(iters: usize) u64 {
    var vars = [_]Variant{
        Variant.nil,
        Variant.init(bool, true),
        Variant.init(i64, 42),
        Variant.init(f64, 3.14),
        Variant.init(Vector3, .{ .x = 0, .y = 1, .z = 0 }),
        Variant.init(Color, .{ .r = 0, .g = 0, .b = 0, .a = 0 }),
    };
    var acc: u64 = 0;
    for (0..iters) |i| {
        vars[2].data.int = @intCast(i & 3);
        std.mem.doNotOptimizeAway(&vars);
        var b: u64 = 0;
        for (vars) |v| b += @intFromBool(v.booleanize());
        acc +%= b;
    }
    return acc;
}

fn benchVariantEqlPod(iters: usize) u64 {
    var a1 = Variant.init(i64, 100);
    var b1 = Variant.init(i64, 100);
    const a2 = Variant.init(f64, 2.5);
    const b2 = Variant.init(f64, 2.5);
    const a3 = Variant.init(Vector3, .{ .x = 1, .y = 2, .z = 3 });
    const b3 = Variant.init(Vector3, .{ .x = 1, .y = 2, .z = 3 });
    var acc: u64 = 0;
    for (0..iters) |i| {
        b1.data.int = 100 + @as(i64, @intCast(i & 1));
        std.mem.doNotOptimizeAway(&b1);
        acc +%= @intFromBool(a1.eql(b1));
        acc +%= @intFromBool(a2.eql(b2));
        acc +%= @intFromBool(a3.eql(b3));
    }
    return acc;
}

fn benchVariantIsInlinePod(iters: usize) u64 {
    const tags = comptime std.enums.values(Variant.Tag);
    var acc: u64 = 0;
    for (0..iters) |i| {
        var idx = i;
        std.mem.doNotOptimizeAway(&idx);
        const t = tags[idx % tags.len];
        acc +%= @intFromBool(t.isInlinePod());
    }
    return acc;
}

// ============================================================================
// 3. String / StringName Hot Paths
// ============================================================================

fn benchStringUtf8Ascii(iters: usize) u64 {
    const s = makeFakeString(&g_ascii_str);
    var buf: [256]u8 = undefined;
    var acc: u64 = 0;
    for (0..iters) |i| {
        std.mem.doNotOptimizeAway(i);
        const len = s.utf8Len();
        const slice = s.toUtf8Buf(&buf);
        std.mem.doNotOptimizeAway(slice.ptr);
        acc +%= len +% slice.len +% slice[i % slice.len];
    }
    return acc;
}

fn benchStringUtf8CjkMixed(iters: usize) u64 {
    const s = makeFakeString(&g_cjk_str);
    var buf: [512]u8 = undefined;
    var acc: u64 = 0;
    for (0..iters) |i| {
        std.mem.doNotOptimizeAway(i);
        const len = s.utf8Len();
        const slice = s.toUtf8Buf(&buf);
        std.mem.doNotOptimizeAway(slice.ptr);
        acc +%= len +% slice.len +% slice[i % slice.len];
    }
    return acc;
}

fn benchStringLatin1(iters: usize) u64 {
    const s = makeFakeString(&g_latin_str);
    var buf: [256]u8 = undefined;
    var acc: u64 = 0;
    for (0..iters) |i| {
        std.mem.doNotOptimizeAway(i);
        const slice = s.toLatin1Buf(&buf);
        std.mem.doNotOptimizeAway(slice.ptr);
        acc +%= slice.len +% slice[i % slice.len];
    }
    return acc;
}

fn benchStringNameComptimeHit(iters: usize) u64 {
    var acc: u64 = 0;
    for (0..iters) |i| {
        std.mem.doNotOptimizeAway(i);
        const sn1 = StringName.fromComptimeLatin1("position");
        const sn2 = StringName.fromComptimeLatin1("rotation");
        const sn3 = StringName.fromComptimeLatin1("global_transform");
        const sn4 = StringName.fromComptimeLatin1("visible");
        acc +%= snHandle(sn1) +% snHandle(sn2) +% snHandle(sn3) +% snHandle(sn4);
    }
    return acc;
}

// ============================================================================
// 4. classTag / downcast / instanceFromId / VTable
// ============================================================================

fn benchClassTagCached(iters: usize) u64 {
    var acc: u64 = 0;
    for (0..iters) |i| {
        std.mem.doNotOptimizeAway(i);
        const t1 = gdzig.class.classTag(Node3d);
        const t2 = gdzig.class.classTag(BenchNode);
        acc +%= @intFromPtr(t1) +% @intFromPtr(t2);
    }
    return acc;
}

fn benchDowncastCustom(iters: usize) u64 {
    var obj: *Object = @ptrCast(@alignCast(&FakeEngine.fake_obj_storage));
    var acc: u64 = 0;
    for (0..iters) |i| {
        std.mem.doNotOptimizeAway(&obj);
        const a = gdzig.class.downcast(*BenchNode, obj);
        const b = gdzig.class.instanceFromId(*BenchNode, 42 + (i & 0));
        acc +%= @intFromPtr(a) +% @intFromPtr(b);
    }
    return acc;
}

fn benchVTableLookupStr(iters: usize) u64 {
    const names = [_][]const u8{ "_ready", "_process", "_physics_process", "_input", "_draw", "_missing_a", "_missing_b", "_enter_tree" };
    var acc: u64 = 0;
    for (0..iters) |i| {
        var idx = i;
        std.mem.doNotOptimizeAway(&idx);
        const hit = BenchVTable.get(names[idx & 7]);
        acc +%= @intFromPtr(hit);
    }
    return acc;
}

fn benchGetVirtualByStringName(iters: usize) u64 {
    const get_virt = FakeEngine.captured_get_virtual.?;
    const sns = [_]StringName{
        .fromComptimeLatin1("_ready"),
        .fromComptimeLatin1("_process"),
        .fromComptimeLatin1("_physics_process"),
        .fromComptimeLatin1("_input"),
        .fromComptimeLatin1("_draw"),
        .fromComptimeLatin1("_not_here"),
        .fromComptimeLatin1("_enter_tree"),
        .fromComptimeLatin1("_exit_tree"),
    };
    var acc: u64 = 0;
    for (0..iters) |i| {
        var idx = i;
        std.mem.doNotOptimizeAway(&idx);
        const sn = &sns[idx & 7];
        const fn_ptr = get_virt(FakeEngine.captured_class_userdata, @ptrCast(sn), 0);
        acc +%= @intFromPtr(fn_ptr);
    }
    return acc;
}

// ============================================================================
// 5. gdzig.async Scheduler & Fiber Benchmarks
// ============================================================================

fn benchAsyncTickIdle(iters: usize) u64 {
    var sched = Scheduler.init(null);
    defer sched.shutdown();
    for (0..iters) |i| {
        std.mem.doNotOptimizeAway(i);
        sched.tickProcess(0.016);
    }
    return sched.epoch;
}

fn waitForeverStep(_: *TaskContext) TaskResult {
    return .{ .wait = async_mod.waitSeconds(1e9, .process) };
}

fn benchAsyncTickSparse2(iters: usize) u64 {
    var sched = Scheduler.init(null);
    defer sched.shutdown();
    _ = sched.start(null, &waitForeverStep, null) catch unreachable;
    _ = sched.start(null, &waitForeverStep, null) catch unreachable;
    sched.tickProcess(0.016);
    for (0..iters) |i| {
        std.mem.doNotOptimizeAway(i);
        sched.tickProcess(0.016);
    }
    return sched.epoch;
}

fn benchAsyncTickDense64(iters: usize) u64 {
    var sched = Scheduler.init(null);
    defer sched.shutdown();
    for (0..64) |_| _ = sched.start(null, &waitForeverStep, null) catch unreachable;
    sched.tickProcess(0.016);
    for (0..iters) |i| {
        std.mem.doNotOptimizeAway(i);
        sched.tickProcess(0.016);
    }
    return sched.epoch;
}

fn immediateDoneStep(ctx: *TaskContext) TaskResult {
    const cnt: *u64 = @ptrCast(@alignCast(ctx.userData().?));
    cnt.* += 1;
    return .done;
}

fn benchAsyncStartFinishCycle(iters: usize) u64 {
    var sched = Scheduler.init(null);
    defer sched.shutdown();
    var count: u64 = 0;
    for (0..iters) |_| {
        _ = sched.start(null, &immediateDoneStep, @ptrCast(&count)) catch unreachable;
        sched.tickProcess(0.016);
    }
    return count;
}

fn benchAsyncWaitGroup(comptime is_all: bool, iters: usize) u64 {
    var sched = Scheduler.init(null);
    defer sched.shutdown();
    var children: [16]TaskHandle = undefined;
    for (0..16) |k| children[k] = sched.start(null, &waitForeverStep, null) catch unreachable;
    const ParentCtx = struct {
        children: [16]TaskHandle,
        armed: bool = false,
        fn step(ctx: *TaskContext) TaskResult {
            const self: *@This() = @ptrCast(@alignCast(ctx.userData().?));
            if (!self.armed) {
                self.armed = true;
                return .{ .wait = if (is_all) async_mod.waitAll(&self.children) else async_mod.waitAny(&self.children) };
            }
            return .done;
        }
    };
    var pctx: ParentCtx = .{ .children = children };
    _ = sched.start(null, &ParentCtx.step, @ptrCast(&pctx)) catch unreachable;
    sched.tickProcess(0.016);
    for (0..iters) |i| {
        std.mem.doNotOptimizeAway(i);
        sched.tickProcess(0.016);
    }
    return sched.epoch;
}

fn benchAsyncWaitAll16(iters: usize) u64 {
    return benchAsyncWaitGroup(true, iters);
}

fn benchAsyncWaitAny16(iters: usize) u64 {
    return benchAsyncWaitGroup(false, iters);
}

fn benchAsyncFiberSwitch(iters: usize) u64 {
    var sched = Scheduler.init(null);
    defer sched.shutdown();
    var count: u64 = 0;
    const body = struct {
        fn run(co: *Coroutine, c_ptr: *u64) !void {
            while (true) {
                c_ptr.* += 1;
                try co.waitProcessFrame();
            }
        }
    }.run;
    _ = sched.spawn(null, body, &count) catch unreachable;
    for (0..iters) |_| sched.tickProcess(0.016);
    return count;
}

fn benchAsyncFiberSpawnChurn(iters: usize) u64 {
    var sched = Scheduler.init(null);
    defer sched.shutdown();
    var count: u64 = 0;
    const body = struct {
        fn run(co: *Coroutine, c_ptr: *u64) !void {
            c_ptr.* += 1;
            try co.waitProcessFrame();
            c_ptr.* += 1;
        }
    }.run;
    for (0..iters) |_| {
        _ = sched.spawn(null, body, &count) catch unreachable;
        sched.tickProcess(0.016);
        sched.tickProcess(0.016);
    }
    return count;
}

// ============================================================================
// 6. Variant Ops, Signal Emit, String Alloc, Guard & Fibers
// ============================================================================

fn benchVariantComparePod(iters: usize) u64 {
    var a1 = Variant.init(i64, 10);
    var b1 = Variant.init(i64, 20);
    const a2 = Variant.init(f64, 1.5);
    const b2 = Variant.init(f64, 2.5);
    const a3 = Variant.init(Vector3, .{ .x = 1, .y = 2, .z = 3 });
    const b3 = Variant.init(Vector3, .{ .x = 1, .y = 2, .z = 4 });
    var acc: u64 = 0;
    for (0..iters) |i| {
        a1.data.int = @intCast(i & 31);
        std.mem.doNotOptimizeAway(&a1);
        acc +%= @intFromBool(a1.lessThan(b1));
        acc +%= @intFromBool(a2.lessThanOrEql(b2));
        acc +%= @intFromBool(b1.greaterThan(a1));
        acc +%= @intFromBool(a3.lessThan(b3));
    }
    return acc;
}

fn benchVariantArithPod(iters: usize) u64 {
    var a1 = Variant.init(i64, 10);
    const b1 = Variant.init(i64, 7);
    const a2 = Variant.init(f64, 3.25);
    const b2 = Variant.init(f64, 1.5);
    const v1 = Variant.init(Vector3, .{ .x = 1, .y = 2, .z = 3 });
    const v2 = Variant.init(Vector3, .{ .x = 4, .y = 5, .z = 6 });
    var acc: u64 = 0;
    for (0..iters) |i| {
        a1.data.int = @intCast(i & 1023);
        std.mem.doNotOptimizeAway(&a1);
        const r1 = a1.add(b1) catch unreachable;
        const r2 = a2.mul(b2) catch unreachable;
        const r3 = v1.add(v2) catch unreachable;
        const r4 = r1.neg() catch unreachable;
        acc +%= @as(u64, @bitCast(r4.data.int)) +% @as(u64, @bitCast(r2.data.float)) +% @as(u32, @bitCast(r3.data.vector3.x));
    }
    return acc;
}

fn benchVariantBitwiseLogical(iters: usize) u64 {
    var a = Variant.init(i64, 0xFF0F);
    const b = Variant.init(i64, 0x0F33);
    const t = Variant.init(bool, true);
    const f = Variant.init(bool, false);
    var acc: u64 = 0;
    for (0..iters) |i| {
        a.data.int = @intCast(i);
        std.mem.doNotOptimizeAway(&a);
        const r1 = a.bitAnd(b) catch unreachable;
        const r2 = r1.bitXor(b) catch unreachable;
        const r3 = t.logicalAnd(f) catch unreachable;
        const r4 = r3.logicalNot() catch unreachable;
        acc +%= @as(u64, @bitCast(r2.data.int)) +% @intFromBool(r4.data.bool);
    }
    return acc;
}

fn benchVariantEqlStringName(iters: usize) u64 {
    const sn_a = StringName.fromComptimeLatin1("position");
    const sn_b = StringName.fromComptimeLatin1("position");
    const sn_c = StringName.fromComptimeLatin1("rotation");
    var va = Variant.wrap(StringName, &sn_a);
    const vb = Variant.wrap(StringName, &sn_b);
    const vc = Variant.wrap(StringName, &sn_c);
    var acc: u64 = 0;
    for (0..iters) |i| {
        std.mem.doNotOptimizeAway(&va);
        acc +%= @intFromBool(va.eql(vb)) +% @intFromBool(va.eql(vc)) +% (i & 0);
    }
    return acc;
}

fn benchVariantGetObjectId(iters: usize) u64 {
    var obj_var: Variant = .{
        .tag = .object,
        .data = .{ .object = .{ .id = @fromBackingInt(@intCast(42)), .object = @ptrCast(@alignCast(&FakeEngine.fake_obj_storage)) } },
    };
    const int_var = Variant.init(i64, 7);
    var acc: u64 = 0;
    for (0..iters) |i| {
        obj_var.data.object.id = @fromBackingInt(@intCast(42 + (i & 7)));
        std.mem.doNotOptimizeAway(&obj_var);
        acc +%= @backingInt(obj_var.getObjectInstanceId()) +% @backingInt(int_var.getObjectInstanceId());
    }
    return acc;
}

fn benchStringUtf8AllocCjk(iters: usize) u64 {
    const s = makeFakeString(&g_cjk_str);
    var acc: u64 = 0;
    for (0..iters) |i| {
        std.mem.doNotOptimizeAway(i);
        const owned = s.toUtf8Alloc(std.heap.smp_allocator) catch unreachable;
        acc +%= owned.len +% owned[i % owned.len];
        std.heap.smp_allocator.free(owned);
    }
    return acc;
}

const BenchSignal = struct {
    entity_id: i64,
    speed: f64,
    pos: Vector3,
    label: String,
    xform: Transform3d,
};

fn benchObjectEmitSignal(iters: usize) u64 {
    const obj: *Object = @ptrCast(@alignCast(&FakeEngine.fake_obj_storage));
    var sig: BenchSignal = .{
        .entity_id = 1,
        .speed = 3.5,
        .pos = .{ .x = 1, .y = 2, .z = 3 },
        .label = makeFakeString(&g_ascii_str),
        .xform = .identity,
    };
    const before_ffi = FakeEngine.fake_variant_from_type_calls;
    var acc: u64 = 0;
    for (0..iters) |i| {
        sig.entity_id = @intCast(i);
        std.mem.doNotOptimizeAway(&sig);
        obj.emit(BenchSignal, sig) catch unreachable;
        acc +%= 1;
    }
    std.debug.assert(FakeEngine.fake_variant_from_type_calls == before_ffi);
    return acc;
}

fn benchDestroyGuardCycle(iters: usize) u64 {
    const obj: *const anyopaque = @ptrCast(&FakeEngine.fake_obj_storage);
    var acc: u64 = 0;
    for (0..iters) |i| {
        std.mem.doNotOptimizeAway(i);
        var g = DestroyGuard.beginUserDestroy(obj).?;
        const pre = PredeleteTracker.consume(obj);
        g.end();
        acc +%= @intFromBool(!pre);
    }
    return acc;
}

fn benchFiberColdCreate(iters: usize) u64 {
    var sched = Scheduler.init(null);
    defer sched.shutdown();
    var count: u64 = 0;
    const body = struct {
        fn run(co: *Coroutine, c_ptr: *u64) !void {
            c_ptr.* += 1;
            try co.waitProcessFrame();
            c_ptr.* += 1;
        }
    }.run;
    for (0..iters) |_| {
        // Non-default stack size bypasses the fiber pool and measures cold Fiber.create + destroy.
        _ = sched.spawnWithOptions(null, body, &count, .{ .stack_size = 32 * 1024 }) catch unreachable;
        sched.tickProcess(0.016);
        sched.tickProcess(0.016);
    }
    return count;
}

// ============================================================================
// 7. Reflection, Declarative Registration & Hot-Reload Teardown
// ============================================================================

fn benchUnregisterLevelN(comptime N: usize, iters: usize) u64 {
    const Counter = struct {
        const Self = @This();
        count: u64 = 0,
        last_depth: usize = std.math.maxInt(usize),
        last_order: usize = std.math.maxInt(usize),

        fn onUnregister(raw_ctx: *anyopaque) void {
            const slot: *Slot = @ptrCast(@alignCast(raw_ctx));
            const c_ptr = slot.counter;
            // Verify strict descending (depth, order) invariant on every callback.
            std.debug.assert(slot.depth < c_ptr.last_depth or
                (slot.depth == c_ptr.last_depth and slot.order < c_ptr.last_order));
            c_ptr.last_depth = slot.depth;
            c_ptr.last_order = slot.order;
            c_ptr.count +%= 1;
        }

        const Slot = struct {
            counter: *Self,
            depth: usize,
            order: usize,
        };
    };

    var counter: Counter = .{};
    var slots: [N]Counter.Slot = undefined;
    var entries: [N]UnregisterEntry = undefined;
    for (0..N) |i| {
        const depth = 1 + ((i *% 7) & 15);
        slots[i] = .{ .counter = &counter, .depth = depth, .order = i };
        entries[i] = .{
            .level = 2,
            .depth = depth,
            .order = i,
            .registered = true,
            .context = @ptrCast(&slots[i]),
            .unregister_fn = &Counter.onUnregister,
        };
    }

    var acc: u64 = 0;
    for (0..iters) |_| {
        counter.last_depth = std.math.maxInt(usize);
        counter.last_order = std.math.maxInt(usize);
        for (&entries) |*e| e.registered = true;
        std.mem.doNotOptimizeAway(&entries);
        const removed = unregisterLevel(&entries, 2);
        std.debug.assert(removed == N);
        acc +%= removed;
    }
    return acc +% counter.count;
}

fn benchUnregisterLevel1024(iters: usize) u64 {
    return benchUnregisterLevelN(1024, iters);
}

fn benchUnregisterLevel4096(iters: usize) u64 {
    return benchUnregisterLevelN(4096, iters);
}

fn benchPredeleteFifoBatch64(iters: usize) u64 {
    var objs: [80]u64 = undefined;
    for (&objs, 0..) |*o, i| o.* = i;
    PredeleteTracker.reset();
    defer PredeleteTracker.reset();

    var acc: u64 = 0;
    for (0..iters) |_| {
        // Mark 64 objects (full capacity), probe, then mark 16 more (FIFO eviction), then consume remaining 64 in FIFO order.
        for (0..64) |i| PredeleteTracker.mark(&objs[i]);
        for (0..64) |i| acc +%= @intFromBool(PredeleteTracker.isMarked(&objs[i]));
        for (64..80) |i| PredeleteTracker.mark(&objs[i]);
        // First 16 were evicted; 16..80 remain.
        for (0..16) |i| acc +%= @intFromBool(!PredeleteTracker.consume(&objs[i]));
        for (16..80) |i| acc +%= @intFromBool(PredeleteTracker.consume(&objs[i]));
    }
    return acc;
}

const BenchBigEnum = blk: {
    @setEvalBranchQuota(200_000);
    var names: [256][:0]const u8 = undefined;
    var values: [256]i32 = undefined;
    for (0..256) |i| {
        names[i] = std.fmt.comptimePrint("const_item_{d:0>3}", .{i});
        values[i] = @intCast(i);
    }
    break :blk @Enum(i32, .exhaustive, &names, &values);
};

const BenchBigFlags = packed struct(u32) {
    f00: bool = false,
    f01: bool = false,
    f02: bool = false,
    f03: bool = false,
    f04: bool = false,
    f05: bool = false,
    f06: bool = false,
    f07: bool = false,
    f08: bool = false,
    f09: bool = false,
    f10: bool = false,
    f11: bool = false,
    f12: bool = false,
    f13: bool = false,
    f14: bool = false,
    f15: bool = false,
    f16: bool = false,
    f17: bool = false,
    f18: bool = false,
    f19: bool = false,
    f20: bool = false,
    f21: bool = false,
    f22: bool = false,
    f23: bool = false,
    f24: bool = false,
    f25: bool = false,
    f26: bool = false,
    f27: bool = false,
    f28: bool = false,
    f29: bool = false,
    f30: bool = false,
    f31: bool = false,
};

fn benchRegistryEnumConstDedup(iters: usize) u64 {
    @setEvalBranchQuota(20_000);
    var acc: u64 = 0;
    for (0..iters) |_| {
        var reg = Registry.init(std.heap.smp_allocator);
        defer reg.deinit();
        const cls = reg.createClass(BenchNode, {}, .auto);
        // First registration inserts 256 + 32 = 288 unique constants;
        // 8 duplicate passes simulate heavy repeated registration / dedup checks.
        for (0..9) |_| {
            cls.addEnum(BenchBigEnum);
            cls.addFlags(BenchBigFlags);
        }
        acc +%= cls.constants.items.len +%
            @intFromBool(cls.hasConstant("const_item_000")) +%
            @intFromBool(cls.hasConstant("const_item_255")) +%
            @intFromBool(!cls.hasConstant("nonexistent_const"));
    }
    return acc;
}

const RichBenchNode = struct {
    base: *Node,
    p00: i64 = 0,
    p01: i64 = 0,
    p02: i64 = 0,
    p03: i64 = 0,
    p04: i64 = 0,
    p05: i64 = 0,
    p06: i64 = 0,
    p07: i64 = 0,
    p08: i64 = 0,
    p09: i64 = 0,
    p10: i64 = 0,
    p11: i64 = 0,
    p12: i64 = 0,
    p13: i64 = 0,
    p14: i64 = 0,
    p15: i64 = 0,
    p16: i64 = 0,
    p17: i64 = 0,
    p18: i64 = 0,
    p19: i64 = 0,
    p20: i64 = 0,
    p21: i64 = 0,
    p22: i64 = 0,
    p23: i64 = 0,
    p24: i64 = 0,
    p25: i64 = 0,
    p26: i64 = 0,
    p27: i64 = 0,
    p28: i64 = 0,
    p29: i64 = 0,
    p30: i64 = 0,
    p31: i64 = 0,

    pub fn create() !*RichBenchNode {
        unreachable;
    }
    pub fn destroy(_: *RichBenchNode) void {}

    pub fn m00(_: *RichBenchNode) void {}
    pub fn m01(_: *RichBenchNode) void {}
    pub fn m02(_: *RichBenchNode) void {}
    pub fn m03(_: *RichBenchNode) void {}
    pub fn m04(_: *RichBenchNode) void {}
    pub fn m05(_: *RichBenchNode) void {}
    pub fn m06(_: *RichBenchNode) void {}
    pub fn m07(_: *RichBenchNode) void {}
    pub fn m08(_: *RichBenchNode) void {}
    pub fn m09(_: *RichBenchNode) void {}
    pub fn m10(_: *RichBenchNode) void {}
    pub fn m11(_: *RichBenchNode) void {}
    pub fn m12(_: *RichBenchNode) void {}
    pub fn m13(_: *RichBenchNode) void {}
    pub fn m14(_: *RichBenchNode) void {}
    pub fn m15(_: *RichBenchNode) void {}
    pub fn m16(_: *RichBenchNode) void {}
    pub fn m17(_: *RichBenchNode) void {}
    pub fn m18(_: *RichBenchNode) void {}
    pub fn m19(_: *RichBenchNode) void {}
    pub fn m20(_: *RichBenchNode) void {}
    pub fn m21(_: *RichBenchNode) void {}
    pub fn m22(_: *RichBenchNode) void {}
    pub fn m23(_: *RichBenchNode) void {}
    pub fn m24(_: *RichBenchNode) void {}
    pub fn m25(_: *RichBenchNode) void {}
    pub fn m26(_: *RichBenchNode) void {}
    pub fn m27(_: *RichBenchNode) void {}
    pub fn m28(_: *RichBenchNode) void {}
    pub fn m29(_: *RichBenchNode) void {}
    pub fn m30(_: *RichBenchNode) void {}
    pub fn m31(_: *RichBenchNode) void {}
};

fn BenchSig(comptime id: usize) type {
    return struct {
        pub const marker = id;
        val: i64,
    };
}

fn benchRegistryMemberDedupLookup(iters: usize) u64 {
    @setEvalBranchQuota(50_000);
    const prop_names = [_][:0]const u8{
        "p00", "p01", "p02", "p03", "p04", "p05", "p06", "p07",
        "p08", "p09", "p10", "p11", "p12", "p13", "p14", "p15",
        "p16", "p17", "p18", "p19", "p20", "p21", "p22", "p23",
        "p24", "p25", "p26", "p27", "p28", "p29", "p30", "p31",
    };
    const method_names = [_][:0]const u8{
        "m00", "m01", "m02", "m03", "m04", "m05", "m06", "m07",
        "m08", "m09", "m10", "m11", "m12", "m13", "m14", "m15",
        "m16", "m17", "m18", "m19", "m20", "m21", "m22", "m23",
        "m24", "m25", "m26", "m27", "m28", "m29", "m30", "m31",
    };
    var reg = Registry.init(std.heap.smp_allocator);
    defer reg.deinit();
    const cls = reg.createClass(RichBenchNode, {}, .auto);
    const grp = cls.createGroup("Stats");
    const sub = grp.createSubgroup("Detail");
    inline for (prop_names[0..10]) |pn| cls.addProperty(pn, .auto);
    inline for (prop_names[10..20]) |pn| grp.addProperty(pn, .auto);
    inline for (prop_names[20..32]) |pn| sub.addProperty(pn, .auto);
    inline for (method_names) |mn| cls.addMethod(mn, .auto);
    cls.addEnum(BenchBigEnum);

    var acc: u64 = 0;
    for (0..iters) |_| {
        // Duplicate registrations + lookups across properties (incl. group/subgroup), methods, and constants.
        inline for (prop_names) |pn| {
            cls.addProperty(pn, .auto);
            acc +%= @intFromBool(cls.hasProperty(pn));
        }
        inline for (method_names) |mn| {
            cls.addMethod(mn, .auto);
            acc +%= @intFromBool(cls.findMethod(mn) != null);
        }
        acc +%= @intFromBool(!cls.hasProperty("missing_prop")) +%
            @intFromBool(cls.findMethod("missing_method") == null) +%
            @intFromBool(cls.hasConstant("const_item_255")) +%
            @intFromBool(!cls.hasConstant("missing_const"));
    }
    return acc;
}

fn BenchDummyClass(comptime id: usize) type {
    return struct {
        base: *Node,
        pub const tag_id = id;
        pub fn create() !*@This() {
            unreachable;
        }
        pub fn destroy(_: *@This()) void {}
    };
}

fn benchRegistryRemoveClass256(iters: usize) u64 {
    @setEvalBranchQuota(30_000);
    var reg = Registry.init(std.heap.smp_allocator);
    defer reg.deinit();
    // Populate 256 class entries (8 groups of 32 types; type 0 sits at earliest slots).
    for (0..8) |_| {
        inline for (0..32) |i| {
            _ = reg.createClass(BenchDummyClass(i), {}, .auto);
        }
    }
    var acc: u64 = 0;
    for (0..iters) |_| {
        inline for (0..32) |i| {
            reg.removeClass(BenchDummyClass(i));
            acc +%= 1;
        }
    }
    return acc;
}

fn verifyRegistryAndHotReloadEdgeCases() !void {
    // 1) Empty Registry exit/deinit & duplicate member/constant dedup + runtime string lookup parity
    {
        var empty_reg = Registry.init(std.heap.smp_allocator);
        empty_reg.exit(.scene);
        empty_reg.deinit();
    }
    {
        var reg = Registry.init(std.heap.smp_allocator);
        defer reg.deinit();
        const cls = reg.createClass(RichBenchNode, {}, .auto);
        const grp = cls.createGroup("Vitals");
        const sub = grp.createSubgroup("Inner");
        cls.addProperty("p00", .auto);
        cls.addProperty("p00", .auto);
        grp.addProperty("p01", .auto);
        grp.addProperty("p01", .auto);
        grp.addProperty("p00", .auto);
        sub.addProperty("p02", .auto);
        sub.addProperty("p02", .auto);
        sub.addProperty("p01", .auto);

        // Verify runtime-constructed buffers match comptime-prehashed map buckets identically,
        // and that prefix slices sharing the same pointer never collide.
        var dyn_buf: [16]u8 = undefined;
        const p02_dyn = std.fmt.bufPrint(&dyn_buf, "p{d:0>2}", .{@as(usize, 2)}) catch unreachable;
        std.debug.assert(cls.hasProperty(p02_dyn));
        std.debug.assert(!cls.hasProperty(p02_dyn[0..2]));
        std.debug.assert(!cls.hasProperty("p00"[0..2]));
        std.debug.assert(grp.hasProperty(p02_dyn));
        std.debug.assert(sub.hasProperty(p02_dyn));
        std.debug.assert(!grp.hasProperty("p00"));
        std.debug.assert(!sub.hasProperty("p01"));
        std.debug.assert(sub.properties.items.len == 1);

        cls.addMethod("m00", .auto);
        cls.addMethod("m00", .auto);
        const m00_dyn = std.fmt.bufPrint(&dyn_buf, "m{d:0>2}", .{@as(usize, 0)}) catch unreachable;
        std.debug.assert(cls.methods.items.len == 1);
        std.debug.assert(cls.findMethod(m00_dyn) != null);
        std.debug.assert(cls.findMethod("missing_m") == null);

        cls.addSignal(BenchSignal);
        cls.addSignal(BenchSignal);
        const sig_dyn = std.fmt.bufPrint(&dyn_buf, "bench_{s}", .{"signal"}) catch unreachable;
        std.debug.assert(cls.signals.items.len == 1);
        std.debug.assert(cls.hasSignal(sig_dyn));
        std.debug.assert(cls.findSignal(sig_dyn) != null);
        std.debug.assert(!cls.hasSignal("bench_sig"));

        cls.addEnum(BenchBigEnum);
        cls.addEnum(BenchBigEnum);
        cls.addFlags(BenchBigFlags);
        cls.addFlags(BenchBigFlags);
        std.debug.assert(cls.constants.items.len == 288);
        const c_dyn = std.fmt.bufPrint(&dyn_buf, "const_item_{d:0>3}", .{@as(usize, 255)}) catch unreachable;
        std.debug.assert(cls.hasConstant(c_dyn));
        std.debug.assert(!cls.hasConstant("const_item_999"));

        // Duplicate class entries & unregistered removeClass no-op
        _ = reg.createClass(BenchDummyClass(0), {}, .auto);
        _ = reg.createClass(BenchDummyClass(0), {}, .auto);
        reg.removeClass(BenchDummyClass(0));
        reg.exit(.scene);
    }
    // 2) PredeleteTracker empty / FIFO eviction / middle removal / freed-object churn
    {
        PredeleteTracker.reset();
        defer PredeleteTracker.reset();
        var objs: [96]u64 = undefined;
        for (&objs, 0..) |*o, i| o.* = i;
        std.debug.assert(!PredeleteTracker.isMarked(&objs[0]));
        std.debug.assert(!PredeleteTracker.consume(&objs[0]));
        for (0..64) |i| PredeleteTracker.mark(&objs[i]);
        PredeleteTracker.mark(&objs[64]); // evicts objs[0]
        std.debug.assert(!PredeleteTracker.isMarked(&objs[0]));
        std.debug.assert(PredeleteTracker.isMarked(&objs[1]));
        std.debug.assert(PredeleteTracker.consume(&objs[32]));
        std.debug.assert(!PredeleteTracker.consume(&objs[32]));
        for (1..65) |i| {
            if (i == 32) continue;
            std.debug.assert(PredeleteTracker.consume(&objs[i]));
        }
        std.debug.assert(!PredeleteTracker.isMarked(&objs[64]));
    }
}

// ============================================================================
// 8. Inline Builtin Math & gdzig.math Scalar Utilities
// ============================================================================

fn benchBuiltinVec3Ops(iters: usize) u64 {
    var a: Vector3 = .{ .x = 1.25, .y = -2.5, .z = 3.75 };
    const b: Vector3 = .{ .x = -0.5, .y = 4.0, .z = 1.5 };
    var acc: u64 = 0;
    for (0..iters) |i| {
        a.x = 1.0 + @as(f32, @floatFromInt(i & 63)) * 0.05;
        std.mem.doNotOptimizeAway(&a);
        const s = a.add(b).mulFloat(0.5);
        const c_v = s.cross(b);
        const n = c_v.normalized();
        const l = n.lerp(a, 0.25);
        const d = l.dot(b);
        acc +%= @as(u64, @bitCast(d)) +% @as(u32, @bitCast(l.x));
    }
    return acc;
}

fn benchBuiltinTransform3dXform(iters: usize) u64 {
    var xf1: Transform3d = .identity;
    xf1.origin = .{ .x = 3.0, .y = 1.5, .z = -4.0 };
    const xf2: Transform3d = .{
        .basis = .{
            .x = .{ .x = 0.0, .y = 0.0, .z = 1.0 },
            .y = .{ .x = 0.0, .y = 1.0, .z = 0.0 },
            .z = .{ .x = -1.0, .y = 0.0, .z = 0.0 },
        },
        .origin = .{ .x = -1.0, .y = 2.0, .z = 0.5 },
    };
    const p: Vector3 = .{ .x = 2.0, .y = -1.0, .z = 5.0 };
    var acc: u64 = 0;
    for (0..iters) |i| {
        xf1.origin.x = 1.0 + @as(f32, @floatFromInt(i & 31)) * 0.1;
        std.mem.doNotOptimizeAway(&xf1);
        const comp = xf1.mul(xf2);
        const inv = comp.inverse();
        const wp = comp.mulVector3(p);
        const lp = inv.mulVector3(wp);
        acc +%= @as(u32, @bitCast(lp.x)) +% @as(u32, @bitCast(lp.z));
    }
    return acc;
}

fn benchBuiltinQuatRotateMul(iters: usize) u64 {
    var q1: Quaternion = .{ .x = 0.0, .y = 0.38268343, .z = 0.0, .w = 0.92387953 };
    const q2: Quaternion = .{ .x = 0.25881904, .y = 0.0, .z = 0.0, .w = 0.96592583 };
    const v: Vector3 = .{ .x = 1.0, .y = 2.0, .z = -3.0 };
    var acc: u64 = 0;
    for (0..iters) |i| {
        q1.x = @as(f32, @floatFromInt(i & 15)) * 0.01;
        std.mem.doNotOptimizeAway(&q1);
        const q = q1.mul(q2).normalized();
        const rv = q.mulVector3(v);
        acc +%= @as(u32, @bitCast(rv.x)) +% @as(u32, @bitCast(rv.z));
    }
    return acc;
}

fn benchBuiltinColorLerpOps(iters: usize) u64 {
    var c1: Color = .{ .r = 0.2, .g = 0.4, .b = 0.6, .a = 1.0 };
    const c2: Color = .{ .r = 0.8, .g = 0.3, .b = 0.1, .a = 0.9 };
    var acc: u64 = 0;
    for (0..iters) |i| {
        c1.r = @as(f32, @floatFromInt(i & 31)) * 0.02;
        std.mem.doNotOptimizeAway(&c1);
        const mix = c1.lerp(c2, 0.35).add(c1.mulFloat(0.25)).inverted();
        acc +%= @as(u32, @bitCast(mix.r)) +% @as(u32, @bitCast(mix.g));
    }
    return acc;
}

fn benchBuiltinStringNameEql(iters: usize) u64 {
    var a = StringName.fromComptimeLatin1("position");
    const b = StringName.fromComptimeLatin1("position");
    const c_sn = StringName.fromComptimeLatin1("rotation");
    var acc: u64 = 0;
    for (0..iters) |_| {
        std.mem.doNotOptimizeAway(&a);
        acc +%= @as(u64, @intFromBool(a.eql(b))) + @as(u64, @intFromBool(a.notEql(c_sn)));
    }
    return acc;
}

fn benchBuiltinPodCopyCtor(iters: usize) u64 {
    var v: Vector3 = .{ .x = 1, .y = 2, .z = 3 };
    var bs: Basis = .identity;
    var xf: Transform3d = .identity;
    var acc: u64 = 0;
    for (0..iters) |i| {
        v.x = @floatFromInt(i & 63);
        std.mem.doNotOptimizeAway(&v);
        std.mem.doNotOptimizeAway(&bs);
        std.mem.doNotOptimizeAway(&xf);
        const vc = Vector3.copy(v);
        const bc = Basis.copy(bs);
        const xc = Transform3d.copy(xf);
        acc +%= @as(u32, @bitCast(vc.x)) +% @as(u32, @bitCast(bc.x.x)) +% @as(u32, @bitCast(xc.origin.x));
    }
    return acc;
}

fn benchMathScalarUtilities(iters: usize) u64 {
    var acc: u64 = 0;
    for (0..iters) |i| {
        var x: f64 = @as(f64, @floatFromInt(i & 255)) * 0.01;
        std.mem.doNotOptimizeAway(&x);
        const a = gdzig.math.lerpf(f64, 1.0, 10.0, x);
        const b = gdzig.math.clampf(f64, a, 2.0, 8.0);
        const s = gdzig.math.smoothstep(f64, 0.0, 2.5, x);
        const rad = gdzig.math.degToRad(f64, b * 10.0);
        const mv = gdzig.math.moveToward(f64, s, rad, 0.15);
        const z = gdzig.math.isZeroApprox(mv - 0.15);
        acc +%= @as(u64, @bitCast(mv)) +% @intFromBool(z);
    }
    return acc;
}

fn verifyInlineMathZeroFfiAndSemantics() !void {
    // Prime comptime StringName literals before zeroing FFI counters.
    _ = StringName.fromComptimeLatin1("position");
    _ = StringName.fromComptimeLatin1("rotation");
    FakeEngine.resetInlineMathCounters();

    const s1 = benchBuiltinVec3Ops(16);
    const s2 = benchBuiltinTransform3dXform(16);
    const s3 = benchBuiltinQuatRotateMul(16);
    const s4 = benchBuiltinColorLerpOps(16);
    const s5 = benchBuiltinStringNameEql(16);
    const s6 = benchBuiltinPodCopyCtor(16);
    const s7 = benchMathScalarUtilities(16);
    std.mem.doNotOptimizeAway(s1 ^ s2 ^ s3 ^ s4 ^ s5 ^ s6 ^ s7);

    // Every operation in all 7 inline builtin math benchmarks must execute 100% inline in Zig (0 FFI calls),
    // enforced in both Debug and ReleaseFast builds.
    if (FakeEngine.ffi_ctor_lookups != 0 or
        FakeEngine.ffi_method_lookups != 0 or
        FakeEngine.ffi_op_lookups != 0 or
        FakeEngine.ffi_util_lookups != 0 or
        FakeEngine.ffi_math_stub_calls != 0)
    {
        return error.UnexpectedFfiCall;
    }
    if (s5 != 32) return error.UnexpectedStringNameEqlResult;
}

pub fn main() !void {
    FakeEngine.install();
    initFakeStrings();
    try verifyRegistryAndHotReloadEdgeCases();
    try verifyInlineMathZeroFfiAndSemantics();

    g_bench_node = .{ .base = @ptrCast(@alignCast(&FakeEngine.fake_obj_storage)) };
    var registry = gdzig.extension.Registry.init(std.heap.page_allocator);
    defer registry.deinit();
    _ = registry.createClass(BenchNode, {}, .auto);
    registry.enter(.scene);
    defer registry.exit(.scene);
    Object.upcast(&g_bench_node).setInstance(BenchNode, &g_bench_node);

    std.debug.print("\n=== gdzig Pure-Zig Microbenchmarks (median of {d} samples) ===\n", .{SampleCount});
    std.debug.print("{s:<32} | {s:>15} | {s:>16} | {s}\n", .{ "Benchmark", "Latency", "Throughput", "Iterations" });
    std.debug.print("--------------------------------------------------------------------------------------\n", .{});

    measure("ptrcall_scalars_6arg", 2_000_000, benchPtrcallScalars);
    measure("vtable_trampoline_call", 2_000_000, benchVTableTrampoline);
    measure("method_ptrcall_trampoline", 2_000_000, benchMethodPtrcallTrampoline);
    measure("method_varcall_trampoline", 2_000_000, benchMethodVarcallTrampoline);
    measure("property_ptrcall_get_set", 2_000_000, benchPropertyPtrcallGetSet);
    measure("property_varcall_get_set", 2_000_000, benchPropertyVarcallGetSet);

    measure("variant_pod_roundtrip", 2_000_000, benchVariantPodRoundtrip);
    measure("variant_ptr_builtin_as", 2_000_000, benchVariantPtrBuiltinAs);
    measure("variant_booleanize_pod", 2_000_000, benchVariantBooleanizePod);
    measure("variant_eql_pod", 2_000_000, benchVariantEqlPod);
    measure("variant_is_inline_pod", 4_000_000, benchVariantIsInlinePod);

    measure("string_utf8_ascii_128", 500_000, benchStringUtf8Ascii);
    measure("string_utf8_cjk_mixed", 500_000, benchStringUtf8CjkMixed);
    measure("string_latin1_128", 500_000, benchStringLatin1);
    measure("stringname_comptime_hit", 4_000_000, benchStringNameComptimeHit);

    measure("classtag_cached_lookup", 4_000_000, benchClassTagCached);
    measure("downcast_custom_class", 2_000_000, benchDowncastCustom);
    measure("vtable_lookup_str", 2_000_000, benchVTableLookupStr);
    measure("vtable_get_virtual_sn", 500_000, benchGetVirtualByStringName);

    measure("async_tick_idle", 500_000, benchAsyncTickIdle);
    measure("async_tick_sparse_2", 500_000, benchAsyncTickSparse2);
    measure("async_tick_dense_64", 100_000, benchAsyncTickDense64);
    measure("async_start_finish_cycle", 500_000, benchAsyncStartFinishCycle);
    measure("async_wait_all_16", 200_000, benchAsyncWaitAll16);
    measure("async_wait_any_16", 200_000, benchAsyncWaitAny16);
    measure("async_fiber_switch_yield", 50_000, benchAsyncFiberSwitch);
    measure("async_fiber_spawn_churn", 2_000, benchAsyncFiberSpawnChurn);

    measure("variant_compare_pod", 1_000_000, benchVariantComparePod);
    measure("variant_arith_pod", 1_000_000, benchVariantArithPod);
    measure("variant_bitwise_logical", 1_000_000, benchVariantBitwiseLogical);
    measure("variant_eql_stringname", 2_000_000, benchVariantEqlStringName);
    measure("variant_get_object_id", 2_000_000, benchVariantGetObjectId);
    measure("string_utf8_alloc_cjk", 200_000, benchStringUtf8AllocCjk);
    measure("object_emit_signal_pod_str", 500_000, benchObjectEmitSignal);
    measure("destroy_guard_cycle", 2_000_000, benchDestroyGuardCycle);
    measure("fiber_cold_create_destroy", 500, benchFiberColdCreate);

    measure("hot_reload_unregister_1024", 1_000, benchUnregisterLevel1024);
    measure("hot_reload_unregister_4096", 100, benchUnregisterLevel4096);
    measure("predelete_fifo_batch_64", 100_000, benchPredeleteFifoBatch64);
    measure("registry_enum_const_dedup", 200, benchRegistryEnumConstDedup);
    measure("registry_member_dedup_lookup", 20_000, benchRegistryMemberDedupLookup);
    measure("registry_remove_class_256", 50_000, benchRegistryRemoveClass256);

    measure("builtin_vec3_ops_dot_cross", 2_000_000, benchBuiltinVec3Ops);
    measure("builtin_transform3d_xform", 1_000_000, benchBuiltinTransform3dXform);
    measure("builtin_quat_rotate_mul", 1_000_000, benchBuiltinQuatRotateMul);
    measure("builtin_color_lerp_ops", 2_000_000, benchBuiltinColorLerpOps);
    measure("builtin_stringname_eql", 4_000_000, benchBuiltinStringNameEql);
    measure("builtin_pod_copy_ctor", 2_000_000, benchBuiltinPodCopyCtor);
    measure("math_scalar_utilities", 2_000_000, benchMathScalarUtilities);

    initFourChannelBuffers();
    try verifyFourChannelZeroFfiAndSimdParity();
    measure("four_channel_vec4_ops_clamp", 2_000_000, benchFourChannelVec4OpsClamp);
    measure("four_channel_vec4i_ops_clamp", 2_000_000, benchFourChannelVec4iOpsClamp);
    measure("four_channel_color_rgba_ops", 2_000_000, benchFourChannelColorRgbaOps);
    measure("four_channel_quat_mul_ops", 2_000_000, benchFourChannelQuatMulOps);
    measure("four_channel_proj_mul_vec4", 1_000_000, benchFourChannelProjMulVec4);
    measure("four_channel_batch_xform3d_1024_ffi", 2_000, benchFourChannelBatchXform3d1024Ffi);
    measure("four_channel_batch_xform3d_1024_scalar", 20_000, benchFourChannelBatchXform3d1024Scalar);
    measure("four_channel_batch_xform3d_1024_simd", 20_000, benchFourChannelBatchXform3d1024Simd);
    measure("four_channel_batch_aabb_1024_scalar", 20_000, benchFourChannelBatchAabb1024Scalar);
    measure("four_channel_batch_aabb_1024_simd", 20_000, benchFourChannelBatchAabb1024Simd);
    measure("four_channel_batch_norm3d_1024_scalar", 10_000, benchFourChannelBatchNorm3d1024Scalar);
    measure("four_channel_batch_norm3d_1024_simd", 10_000, benchFourChannelBatchNorm3d1024Simd);
    measure("four_channel_batch_color_lerp_1024_scl", 20_000, benchFourChannelBatchColorLerp1024Scalar);
    measure("four_channel_batch_color_lerp_1024_simd", 20_000, benchFourChannelBatchColorLerp1024Simd);
    measure("four_channel_batch_packed_xform_1024", 20_000, benchFourChannelBatchPackedXform1024);

    initSpatialBuffers();
    try verifySpatialZeroFfiAndSimdParity();
    measure("spatial_aabb_xform_cull_inline", 1_000_000, benchSpatialAabbXformCull);
    measure("spatial_rect2_spatial_inline", 2_000_000, benchSpatialRect2Spatial);
    measure("spatial_quat_slerp_color_blend", 500_000, benchSpatialQuatSlerpColorBlend);
    measure("spatial_batch_xform2d_1024_scalar", 20_000, benchSpatialBatchXform2d1024Scalar);
    measure("spatial_batch_xform2d_1024_simd", 20_000, benchSpatialBatchXform2d1024Simd);
    measure("spatial_batch_rect2_1024_scalar", 20_000, benchSpatialBatchRect21024Scalar);
    measure("spatial_batch_rect2_1024_simd", 20_000, benchSpatialBatchRect21024Simd);
    measure("spatial_batch_lerp4_1024_scalar", 20_000, benchSpatialBatchLerp41024Scalar);
    measure("spatial_batch_lerp4_1024_simd", 20_000, benchSpatialBatchLerp41024Simd);
    measure("spatial_batch_f32_sum_mm_1024_scl", 20_000, benchSpatialBatchF32SumMinMaxScalar);
    measure("spatial_batch_f32_sum_mm_1024_simd", 20_000, benchSpatialBatchF32SumMinMaxSimd);
    measure("spatial_batch_f32_clamp_1024_scl", 20_000, benchSpatialBatchF32ClampScalar);
    measure("spatial_batch_f32_clamp_1024_simd", 20_000, benchSpatialBatchF32ClampSimd);

    initCullingBuffers();
    try verifyCullingZeroFfiAndSimdParity();
    measure("rotation_basis_quat_rot_inline", 500_000, benchRotationBasisQuatRotInline);
    measure("rotation_plane_aabb_color_inline", 500_000, benchRotationPlaneAabbColorInline);
    measure("rotation_batch_cull_1024_scalar", 10_000, benchRotationBatchCull1024Scalar);
    measure("rotation_batch_cull_1024_simd", 10_000, benchRotationBatchCull1024Simd);
    measure("rotation_batch_overlap_1024_scalar", 20_000, benchRotationBatchOverlap1024Scalar);
    measure("rotation_batch_overlap_1024_simd", 20_000, benchRotationBatchOverlap1024Simd);
    measure("rotation_batch_quat_nlerp_1024_scl", 10_000, benchRotationBatchQuatNlerp1024Scalar);
    measure("rotation_batch_quat_nlerp_1024_simd", 10_000, benchRotationBatchQuatNlerp1024Simd);
}

// ============================================================================
// 9. Explicit @Vector(4) SIMD & Batch SIMD (1024 elements)
// ============================================================================

var g_four_channel_vec4: [64]Vector4 = undefined;
var g_four_channel_vec4i: [64]Vector4i = undefined;
var g_four_channel_colors_a: [1024]Color = undefined;
var g_four_channel_colors_b: [1024]Color = undefined;
var g_four_channel_colors_dst: [1024]Color = undefined;
var g_four_channel_quats: [64]Quaternion = undefined;
var g_four_channel_projs: [16]Projection = undefined;
var g_four_channel_pts_src: [1024]Vector3 = undefined;
var g_four_channel_pts_dst: [1024]Vector3 = undefined;
var g_four_channel_packed: PackedVector3Array = std.mem.zeroes(PackedVector3Array);

fn initFourChannelBuffers() void {
    for (0..64) |i| {
        const f: f32 = @floatFromInt(i);
        g_four_channel_vec4[i] = .{ .x = 0.5 + f * 0.13, .y = -1.2 + f * 0.07, .z = 2.4 - f * 0.05, .w = 1.0 + f * 0.03 };
        g_four_channel_vec4i[i] = .{ .x = @as(i32, @intCast(i)) * 3 - 40, .y = 100 - @as(i32, @intCast(i)) * 2, .z = @as(i32, @intCast(i)) - 32, .w = 7 - @as(i32, @intCast(i)) };
        g_four_channel_quats[i] = (Quaternion{ .x = 0.1 + f * 0.01, .y = 0.35 - f * 0.004, .z = -0.2 + f * 0.006, .w = 0.9 }).normalized();
    }
    for (0..16) |i| {
        const f: f32 = @floatFromInt(i);
        g_four_channel_projs[i] = .{
            .x = .{ .x = 1.2 + f * 0.01, .y = 0.05, .z = -0.02, .w = 0.0 },
            .y = .{ .x = -0.03, .y = 1.8 - f * 0.01, .z = 0.04, .w = 0.0 },
            .z = .{ .x = 0.02, .y = -0.01, .z = -1.01, .w = -1.0 },
            .w = .{ .x = 0.1 * f, .y = -0.05 * f, .z = -0.2, .w = 1.0 },
        };
    }
    for (0..1024) |i| {
        const f: f32 = @floatFromInt(i);
        g_four_channel_pts_src[i] = .{ .x = @sin(f * 0.07) * 50.0, .y = @cos(f * 0.05) * 12.0 + 3.0, .z = @sin(f * 0.11 + 1.0) * 50.0 };
        FakeEngine.fake_packed_vec3_buf[i] = g_four_channel_pts_src[i];
        g_four_channel_colors_a[i] = .{ .r = @mod(f * 0.013, 1.0), .g = @mod(f * 0.029, 1.0), .b = @mod(f * 0.041, 1.0), .a = 0.85 };
        g_four_channel_colors_b[i] = .{ .r = @mod(f * 0.037, 1.0), .g = @mod(f * 0.019, 1.0), .b = @mod(f * 0.023, 1.0), .a = 0.95 };
    }
}

fn benchFourChannelVec4OpsClamp(iters: usize) u64 {
    const lo: Vector4 = .{ .x = -2.0, .y = -2.0, .z = -2.0, .w = -2.0 };
    const hi: Vector4 = .{ .x = 3.0, .y = 3.0, .z = 3.0, .w = 3.0 };
    var acc: u64 = 0;
    std.mem.doNotOptimizeAway(&g_four_channel_vec4);
    for (0..iters) |i| {
        const a = g_four_channel_vec4[i & 63];
        const b = g_four_channel_vec4[(i +% 17) & 63];
        const r = a.add(b).mul(a).lerp(b, 0.35).clamp(lo, hi);
        const d = r.dot(b);
        acc +%= @as(u64, @bitCast(d)) +% @as(u32, @bitCast(r.x));
    }
    return acc;
}

fn benchFourChannelVec4iOpsClamp(iters: usize) u64 {
    const lo: Vector4i = .{ .x = -50, .y = -50, .z = -50, .w = -50 };
    const hi: Vector4i = .{ .x = 80, .y = 80, .z = 80, .w = 80 };
    var acc: u64 = 0;
    std.mem.doNotOptimizeAway(&g_four_channel_vec4i);
    for (0..iters) |i| {
        const a = g_four_channel_vec4i[i & 63];
        const b = g_four_channel_vec4i[(i +% 11) & 63];
        const r = a.add(b).sub(a.mulInt(2)).abs().clamp(lo, hi);
        acc +%= @as(u32, @bitCast(r.x +% r.y +% r.z +% r.w));
    }
    return acc;
}

fn benchFourChannelColorRgbaOps(iters: usize) u64 {
    var acc: u64 = 0;
    std.mem.doNotOptimizeAway(&g_four_channel_colors_a);
    std.mem.doNotOptimizeAway(&g_four_channel_colors_b);
    for (0..iters) |i| {
        const a = g_four_channel_colors_a[i & 63];
        const b = g_four_channel_colors_b[(i +% 9) & 63];
        const r = a.lerp(b, 0.4).add(a.mulFloat(0.25)).lightened(0.15).darkened(0.1).inverted();
        acc +%= @as(u32, @bitCast(r.r)) +% @as(u32, @bitCast(r.b));
    }
    return acc;
}

fn benchFourChannelQuatMulOps(iters: usize) u64 {
    var acc: u64 = 0;
    std.mem.doNotOptimizeAway(&g_four_channel_quats);
    for (0..iters) |i| {
        const qa = g_four_channel_quats[i & 63];
        const qb = g_four_channel_quats[(i +% 13) & 63];
        const q = qa.mul(qb).mul(qa.inverse());
        const d = q.dot(qb);
        acc +%= @as(u64, @bitCast(d)) +% @as(u32, @bitCast(q.w));
    }
    return acc;
}

fn benchFourChannelProjMulVec4(iters: usize) u64 {
    var acc: u64 = 0;
    std.mem.doNotOptimizeAway(&g_four_channel_projs);
    std.mem.doNotOptimizeAway(&g_four_channel_vec4);
    for (0..iters) |i| {
        const pa = g_four_channel_projs[i & 15];
        const pb = g_four_channel_projs[(i +% 5) & 15];
        const v = g_four_channel_vec4[i & 63];
        const prod = pa.mul(pb);
        const out = prod.mulVector4(v);
        acc +%= @as(u32, @bitCast(out.x)) +% @as(u32, @bitCast(out.w));
    }
    return acc;
}

const four_channel_bench_xf: Transform3d = .{
    .basis = .{
        .x = .{ .x = 0.8660254, .y = -0.25, .z = 0.4330127 },
        .y = .{ .x = 0.5, .y = 0.4330127, .z = -0.75 },
        .z = .{ .x = 0.0, .y = 0.8660254, .z = 0.5 },
    },
    .origin = .{ .x = 128.5, .y = -14.25, .z = 342.75 },
};

fn benchFourChannelBatchXform3d1024Ffi(iters: usize) u64 {
    var xf = four_channel_bench_xf;
    var acc: u64 = 0;
    std.mem.doNotOptimizeAway(&xf);
    for (0..iters) |_| {
        const n: usize = @intCast(g_four_channel_packed.size());
        for (0..n) |k| {
            const p_ptr = g_four_channel_packed.indexConst(k);
            var out: Vector3 = undefined;
            FakeEngine.stubOpXformMulVec3(@ptrCast(&xf), @ptrCast(p_ptr), @ptrCast(&out));
            g_four_channel_pts_dst[k] = out;
        }
        std.mem.doNotOptimizeAway(&g_four_channel_pts_dst);
        acc +%= @as(u32, @bitCast(g_four_channel_pts_dst[511].x));
    }
    return acc;
}

fn benchFourChannelBatchXform3d1024Scalar(iters: usize) u64 {
    var xf = four_channel_bench_xf;
    var acc: u64 = 0;
    std.mem.doNotOptimizeAway(&xf);
    std.mem.doNotOptimizeAway(&g_four_channel_pts_src);
    for (0..iters) |_| {
        for (g_four_channel_pts_src, 0..) |p, k| {
            g_four_channel_pts_dst[k] = xf.mulVector3(p);
        }
        std.mem.doNotOptimizeAway(&g_four_channel_pts_dst);
        acc +%= @as(u32, @bitCast(g_four_channel_pts_dst[511].x));
    }
    return acc;
}

fn verifyFourChannelZeroFfiAndSimdParity() !void {
    FakeEngine.resetInlineMathCounters();
    const w1 = benchFourChannelVec4OpsClamp(16);
    const w2 = benchFourChannelVec4iOpsClamp(16);
    const w3 = benchFourChannelColorRgbaOps(16);
    const w4 = benchFourChannelQuatMulOps(16);
    const w5 = benchFourChannelProjMulVec4(16);
    std.mem.doNotOptimizeAway(w1 ^ w2 ^ w3 ^ w4 ^ w5);

    if (FakeEngine.ffi_ctor_lookups != 0 or
        FakeEngine.ffi_method_lookups != 0 or
        FakeEngine.ffi_op_lookups != 0 or
        FakeEngine.ffi_util_lookups != 0 or
        FakeEngine.ffi_math_stub_calls != 0)
    {
        return error.UnexpectedFourChannelFfiCall;
    }

    // Verify gdzig.simd batch results match scalar references element-for-element.
    gdzig.simd.transformPoints3d(four_channel_bench_xf, &g_four_channel_pts_src, &g_four_channel_pts_dst);
    for (g_four_channel_pts_src, g_four_channel_pts_dst) |p, got| {
        if (!got.isEqualApprox(four_channel_bench_xf.mulVector3(p))) return error.SimdTransformMismatch;
    }
    const simd_box = gdzig.simd.computeAabb3d(&g_four_channel_pts_src) orelse return error.SimdAabbMissing;
    var mn = g_four_channel_pts_src[0];
    var mx = g_four_channel_pts_src[0];
    for (g_four_channel_pts_src[1..]) |p| {
        mn = mn.min(p);
        mx = mx.max(p);
    }
    if (!simd_box.position.isEqualApprox(mn) or !simd_box.size.isEqualApprox(mx.sub(mn))) {
        return error.SimdAabbMismatch;
    }
    gdzig.simd.normalizeVec3(&g_four_channel_pts_src, &g_four_channel_pts_dst);
    for (g_four_channel_pts_src, g_four_channel_pts_dst) |p, got| {
        if (!got.isEqualApprox(p.normalized())) return error.SimdNormalizeMismatch;
    }
    gdzig.simd.lerpColor(&g_four_channel_colors_a, &g_four_channel_colors_b, 0.35, &g_four_channel_colors_dst);
    for (0..1024) |k| {
        if (!g_four_channel_colors_dst[k].isEqualApprox(g_four_channel_colors_a[k].lerp(g_four_channel_colors_b[k], 0.35))) {
            return error.SimdColorLerpMismatch;
        }
    }
}

fn benchFourChannelBatchXform3d1024Simd(iters: usize) u64 {
    var xf = four_channel_bench_xf;
    var acc: u64 = 0;
    std.mem.doNotOptimizeAway(&xf);
    std.mem.doNotOptimizeAway(&g_four_channel_pts_src);
    for (0..iters) |_| {
        gdzig.simd.transformPoints3d(xf, &g_four_channel_pts_src, &g_four_channel_pts_dst);
        std.mem.doNotOptimizeAway(&g_four_channel_pts_dst);
        acc +%= @as(u32, @bitCast(g_four_channel_pts_dst[511].x));
    }
    return acc;
}

fn benchFourChannelBatchAabb1024Scalar(iters: usize) u64 {
    var acc: u64 = 0;
    std.mem.doNotOptimizeAway(&g_four_channel_pts_src);
    for (0..iters) |_| {
        var mn = g_four_channel_pts_src[0];
        var mx = g_four_channel_pts_src[0];
        for (g_four_channel_pts_src[1..]) |p| {
            mn = mn.min(p);
            mx = mx.max(p);
        }
        const box: Aabb = .{ .position = mn, .size = mx.sub(mn) };
        std.mem.doNotOptimizeAway(box);
        acc +%= @as(u32, @bitCast(box.size.x)) +% @as(u32, @bitCast(box.position.z));
    }
    return acc;
}

fn benchFourChannelBatchAabb1024Simd(iters: usize) u64 {
    var acc: u64 = 0;
    std.mem.doNotOptimizeAway(&g_four_channel_pts_src);
    for (0..iters) |_| {
        const box = gdzig.simd.computeAabb3d(&g_four_channel_pts_src).?;
        std.mem.doNotOptimizeAway(box);
        acc +%= @as(u32, @bitCast(box.size.x)) +% @as(u32, @bitCast(box.position.z));
    }
    return acc;
}

fn benchFourChannelBatchNorm3d1024Scalar(iters: usize) u64 {
    var acc: u64 = 0;
    std.mem.doNotOptimizeAway(&g_four_channel_pts_src);
    for (0..iters) |_| {
        for (g_four_channel_pts_src, 0..) |p, k| {
            g_four_channel_pts_dst[k] = p.normalized();
        }
        std.mem.doNotOptimizeAway(&g_four_channel_pts_dst);
        acc +%= @as(u32, @bitCast(g_four_channel_pts_dst[511].x));
    }
    return acc;
}

fn benchFourChannelBatchNorm3d1024Simd(iters: usize) u64 {
    var acc: u64 = 0;
    std.mem.doNotOptimizeAway(&g_four_channel_pts_src);
    for (0..iters) |_| {
        gdzig.simd.normalizeVec3(&g_four_channel_pts_src, &g_four_channel_pts_dst);
        std.mem.doNotOptimizeAway(&g_four_channel_pts_dst);
        acc +%= @as(u32, @bitCast(g_four_channel_pts_dst[511].x));
    }
    return acc;
}

fn benchFourChannelBatchColorLerp1024Scalar(iters: usize) u64 {
    var acc: u64 = 0;
    std.mem.doNotOptimizeAway(&g_four_channel_colors_a);
    std.mem.doNotOptimizeAway(&g_four_channel_colors_b);
    for (0..iters) |_| {
        for (0..1024) |k| {
            g_four_channel_colors_dst[k] = g_four_channel_colors_a[k].lerp(g_four_channel_colors_b[k], 0.35);
        }
        std.mem.doNotOptimizeAway(&g_four_channel_colors_dst);
        acc +%= @as(u32, @bitCast(g_four_channel_colors_dst[511].r));
    }
    return acc;
}

fn benchFourChannelBatchColorLerp1024Simd(iters: usize) u64 {
    var acc: u64 = 0;
    std.mem.doNotOptimizeAway(&g_four_channel_colors_a);
    std.mem.doNotOptimizeAway(&g_four_channel_colors_b);
    for (0..iters) |_| {
        gdzig.simd.lerpColor(&g_four_channel_colors_a, &g_four_channel_colors_b, 0.35, &g_four_channel_colors_dst);
        std.mem.doNotOptimizeAway(&g_four_channel_colors_dst);
        acc +%= @as(u32, @bitCast(g_four_channel_colors_dst[511].r));
    }
    return acc;
}

fn benchFourChannelBatchPackedXform1024(iters: usize) u64 {
    // AFTER: single PackedVector3Array.asSlice() FFI lookup + SoA SIMD batch transform
    var xf = four_channel_bench_xf;
    var acc: u64 = 0;
    std.mem.doNotOptimizeAway(&xf);
    for (0..iters) |_| {
        gdzig.simd.transformPackedPoints3d(xf, &g_four_channel_packed);
        std.mem.doNotOptimizeAway(&FakeEngine.fake_packed_vec3_buf);
        acc +%= @as(u32, @bitCast(FakeEngine.fake_packed_vec3_buf[511].x));
    }
    return acc;
}

// ============================================================================
// 10. Inline Spatial, Quaternion, and Color Math + 2D/4D/f32 Batch SIMD
// ============================================================================

var g_spatial_pts2_src: [1024]Vector2 = undefined;
var g_spatial_pts2_dst: [1024]Vector2 = undefined;
var g_spatial_v4_a: [1024]Vector4 = undefined;
var g_spatial_v4_b: [1024]Vector4 = undefined;
var g_spatial_v4_dst: [1024]Vector4 = undefined;
var g_spatial_f32_src: [1024]f32 = undefined;
var g_spatial_f32_dst: [1024]f32 = undefined;
var g_spatial_aabbs: [64]Aabb = undefined;
var g_spatial_rects: [64]Rect2 = undefined;

const spatial_bench_xf2: Transform2d = .{
    .x = .{ .x = 0.8660254, .y = 0.5 },
    .y = .{ .x = -0.5, .y = 0.8660254 },
    .origin = .{ .x = 42.5, .y = -18.25 },
};

fn initSpatialBuffers() void {
    for (0..1024) |i| {
        const f: f32 = @floatFromInt(i);
        g_spatial_pts2_src[i] = .{ .x = @sin(f * 0.09) * 80.0, .y = @cos(f * 0.07) * 60.0 - 5.0 };
        g_spatial_v4_a[i] = .{ .x = @sin(f * 0.05), .y = @cos(f * 0.03), .z = f * 0.01, .w = 1.0 };
        g_spatial_v4_b[i] = .{ .x = @cos(f * 0.04), .y = @sin(f * 0.06), .z = 2.0 - f * 0.005, .w = 0.5 };
        g_spatial_f32_src[i] = @sin(f * 0.13) * 12.0 - 1.5;
    }
    for (0..64) |i| {
        const f: f32 = @floatFromInt(i);
        g_spatial_aabbs[i] = .{
            .position = .{ .x = f * 1.5 - 30.0, .y = -2.0, .z = f * 0.8 - 20.0 },
            .size = .{ .x = 4.0 + @mod(f, 3.0), .y = 3.5, .z = 5.0 + @mod(f, 4.0) },
        };
        g_spatial_rects[i] = .{
            .position = .{ .x = f * 2.0 - 40.0, .y = f * 1.2 - 25.0 },
            .size = .{ .x = 8.0 + @mod(f, 5.0), .y = 6.0 + @mod(f, 4.0) },
        };
    }
}

fn benchSpatialAabbXformCull(iters: usize) u64 {
    var xf = four_channel_bench_xf;
    var acc: u64 = 0;
    std.mem.doNotOptimizeAway(&xf);
    std.mem.doNotOptimizeAway(&g_spatial_aabbs);
    for (0..iters) |i| {
        const a = g_spatial_aabbs[i & 63];
        const b = g_spatial_aabbs[(i +% 7) & 63];
        const xa = xf.mulAabb(a);
        const m = xa.merge(b).grow(0.5);
        const hit = m.intersects(b);
        const inter = m.intersection(b);
        acc +%= @as(u64, @intFromBool(hit)) +% @as(u32, @bitCast(inter.size.x)) +% @as(u64, @intCast(m.getLongestAxisIndex()));
    }
    return acc;
}

fn benchSpatialRect2Spatial(iters: usize) u64 {
    var xf2 = spatial_bench_xf2;
    var acc: u64 = 0;
    std.mem.doNotOptimizeAway(&xf2);
    std.mem.doNotOptimizeAway(&g_spatial_rects);
    for (0..iters) |i| {
        const a = g_spatial_rects[i & 63];
        const b = g_spatial_rects[(i +% 5) & 63];
        const xr = xf2.mulRect2(a);
        const m = xr.merge(b).grow(1.25);
        const hit = m.intersects(b, .{ .include_borders = true });
        const inter = m.intersection(b);
        acc +%= @as(u64, @intFromBool(hit)) +% @as(u32, @bitCast(inter.size.x));
    }
    return acc;
}

fn benchSpatialQuatSlerpColorBlend(iters: usize) u64 {
    var acc: u64 = 0;
    std.mem.doNotOptimizeAway(&g_four_channel_quats);
    std.mem.doNotOptimizeAway(&g_four_channel_colors_a);
    std.mem.doNotOptimizeAway(&g_four_channel_colors_b);
    for (0..iters) |i| {
        const qa = g_four_channel_quats[i & 63];
        const qb = g_four_channel_quats[(i +% 11) & 63];
        const qs = qa.slerp(qb, 0.35);
        const ang = qs.angleTo(qb);
        const ca = g_four_channel_colors_a[i & 63];
        const cb = g_four_channel_colors_b[(i +% 3) & 63];
        const cm = ca.blend(cb).clamp(.{});
        acc +%= @as(u64, @bitCast(ang)) +% @as(u32, @bitCast(cm.r));
    }
    return acc;
}

fn verifySpatialZeroFfiAndSimdParity() !void {
    FakeEngine.resetInlineMathCounters();
    const s1 = benchSpatialAabbXformCull(16);
    const s2 = benchSpatialRect2Spatial(16);
    const s3 = benchSpatialQuatSlerpColorBlend(16);
    // Exercise additional inline constructors, operators, and methods.
    const q_aa = Quaternion.initAxisAngle(.{ .x = 0, .y = 1, .z = 0 }, 0.75);
    const xf3_c = Transform3d.initXAxisYAxisZAxisOrigin(.{ .x = 1, .y = 0, .z = 0 }, .{ .x = 0, .y = 1, .z = 0 }, .{ .x = 0, .y = 0, .z = 1 }, .{ .x = 1, .y = 2, .z = 3 });
    const xf3_p = Transform3d.fromProjection(Projection.fromTransform3d(xf3_c));
    const aabb_u = g_spatial_aabbs[0];
    const aabb_ok = aabb_u.hasSurface() and aabb_u.encloses(aabb_u) and aabb_u.expand(.{ .x = 50, .y = 0, .z = 0 }).size.x > aabb_u.size.x;
    const aabb_sup = aabb_u.getSupport(.{ .x = 1, .y = 1, .z = 1 });
    const aabb_ep = aabb_u.getEndpoint(7);
    const aabb_sh = aabb_u.getShortestAxisIndex();
    const aabb_inv = aabb_u.mulTransform3d(xf3_p);
    const xf2 = Transform2d.initRotationPosition(0.5, .{ .x = 3, .y = -4 }).rotated(0.25).rotatedLocal(0.0);
    const rot = xf2.getRotation();
    const scl = xf2.getScale();
    const r2_u = g_spatial_rects[0].growSide(0, 1.0).growIndividual(0.5, 0.5, 0.5, 0.5).mulTransform2d(xf2);
    const r2_sup = r2_u.getSupport(.{ .x = 1, .y = 1 });
    const r2i_a: Rect2i = .{ .position = .{ .x = 2, .y = 3 }, .size = .{ .x = 10, .y = 8 } };
    const r2i_b: Rect2i = .{ .position = .{ .x = 8, .y = 5 }, .size = .{ .x = 6, .y = 6 } };
    const r2i_inter = r2i_a.intersection(r2i_b);
    const v2_ops = Vector2.fromAngle(0.5).inverse().minf(10.0).maxf(-10.0).bounce(.{ .x = 0, .y = 1 }).reflect(.{ .x = 1, .y = 0 }).limitLength(.{}).mulTransform2d(xf2);
    const v3_lim = (Vector3{ .x = 3, .y = 4, .z = 0 }).limitLength(.{ .length = 2.0 });
    const v3_ops = v3_lim.minf(1.5).maxf(-1.5).bounce(.{ .x = 0, .y = 1, .z = 0 }).reflect(.{ .x = 1, .y = 0, .z = 0 }).mulQuaternion(q_aa).mulBasis(xf3_c.basis).mulTransform3d(xf3_c);
    const v4_tie = (Vector4{ .x = 1, .y = 1, .z = 1, .w = 1 }).minAxisIndex();
    const v4_sign = (Vector4{ .x = -1, .y = 0, .z = 2, .w = 1 }).minf(1.0).maxf(-0.5).sign();
    const c_rgba8 = Color.fromRgba8(3, 6, 7, .{ .a8 = 12 });
    std.mem.doNotOptimizeAway(s1 ^ s2 ^ s3);
    std.mem.doNotOptimizeAway(aabb_ok);
    std.mem.doNotOptimizeAway(aabb_sup);
    std.mem.doNotOptimizeAway(aabb_ep);
    std.mem.doNotOptimizeAway(aabb_sh);
    std.mem.doNotOptimizeAway(aabb_inv);
    std.mem.doNotOptimizeAway(r2_sup);
    std.mem.doNotOptimizeAway(v2_ops);
    std.mem.doNotOptimizeAway(v3_ops);
    std.mem.doNotOptimizeAway(v4_sign);
    std.mem.doNotOptimizeAway(scl);
    std.mem.doNotOptimizeAway(c_rgba8);

    if (FakeEngine.ffi_ctor_lookups != 0 or
        FakeEngine.ffi_method_lookups != 0 or
        FakeEngine.ffi_op_lookups != 0 or
        FakeEngine.ffi_util_lookups != 0 or
        FakeEngine.ffi_math_stub_calls != 0)
    {
        return error.UnexpectedSpatialFfiCall;
    }
    if (!aabb_ok or v4_tie != 3 or c_rgba8.r != @as(f32, 3.0) / 255.0 or c_rgba8.a != @as(f32, 12.0) / 255.0) {
        return error.UnexpectedSpatialMathResult;
    }
    if (!r2i_a.intersects(r2i_b) or r2i_inter.size.x != 4 or r2i_inter.size.y != 6) {
        return error.UnexpectedRect2iResult;
    }
    if (@abs(v3_lim.length() - 2.0) > 1e-4 or @abs(rot - 0.75) > 1e-4) {
        return error.UnexpectedSpatialMathResult;
    }

    gdzig.simd.transformPoints2d(spatial_bench_xf2, &g_spatial_pts2_src, &g_spatial_pts2_dst);
    for (g_spatial_pts2_src, g_spatial_pts2_dst) |p, got| {
        if (!got.isEqualApprox(spatial_bench_xf2.mulVector2(p))) return error.SimdXform2dMismatch;
    }
    const r2 = gdzig.simd.computeRect2(&g_spatial_pts2_src) orelse return error.SimdRect2Missing;
    var mn2 = g_spatial_pts2_src[0];
    var mx2 = g_spatial_pts2_src[0];
    for (g_spatial_pts2_src[1..]) |p| {
        mn2 = mn2.min(p);
        mx2 = mx2.max(p);
    }
    if (!r2.position.isEqualApprox(mn2) or !r2.size.isEqualApprox(mx2.sub(mn2))) return error.SimdRect2Mismatch;

    gdzig.simd.lerpVec4(&g_spatial_v4_a, &g_spatial_v4_b, 0.35, &g_spatial_v4_dst);
    for (0..1024) |k| {
        if (!g_spatial_v4_dst[k].isEqualApprox(g_spatial_v4_a[k].lerp(g_spatial_v4_b[k], 0.35))) return error.SimdLerp4Mismatch;
    }
    gdzig.simd.clampF32(&g_spatial_f32_src, -4.0, 4.0, &g_spatial_f32_dst);
    for (0..1024) |k| {
        const ref_c: f32 = if (g_spatial_f32_src[k] < -4.0) -4.0 else if (g_spatial_f32_src[k] > 4.0) 4.0 else g_spatial_f32_src[k];
        if (g_spatial_f32_dst[k] != ref_c) return error.SimdClampF32Mismatch;
    }
}

fn benchSpatialBatchXform2d1024Scalar(iters: usize) u64 {
    var xf2 = spatial_bench_xf2;
    var acc: u64 = 0;
    std.mem.doNotOptimizeAway(&xf2);
    std.mem.doNotOptimizeAway(&g_spatial_pts2_src);
    for (0..iters) |_| {
        for (g_spatial_pts2_src, 0..) |p, k| g_spatial_pts2_dst[k] = xf2.mulVector2(p);
        std.mem.doNotOptimizeAway(&g_spatial_pts2_dst);
        acc +%= @as(u32, @bitCast(g_spatial_pts2_dst[511].x));
    }
    return acc;
}

fn benchSpatialBatchXform2d1024Simd(iters: usize) u64 {
    var xf2 = spatial_bench_xf2;
    var acc: u64 = 0;
    std.mem.doNotOptimizeAway(&xf2);
    std.mem.doNotOptimizeAway(&g_spatial_pts2_src);
    for (0..iters) |_| {
        gdzig.simd.transformPoints2d(xf2, &g_spatial_pts2_src, &g_spatial_pts2_dst);
        std.mem.doNotOptimizeAway(&g_spatial_pts2_dst);
        acc +%= @as(u32, @bitCast(g_spatial_pts2_dst[511].x));
    }
    return acc;
}

fn benchSpatialBatchRect21024Scalar(iters: usize) u64 {
    var acc: u64 = 0;
    std.mem.doNotOptimizeAway(&g_spatial_pts2_src);
    for (0..iters) |_| {
        var mn = g_spatial_pts2_src[0];
        var mx = g_spatial_pts2_src[0];
        for (g_spatial_pts2_src[1..]) |p| {
            mn = mn.min(p);
            mx = mx.max(p);
        }
        const r: Rect2 = .{ .position = mn, .size = mx.sub(mn) };
        std.mem.doNotOptimizeAway(r);
        acc +%= @as(u32, @bitCast(r.size.x)) +% @as(u32, @bitCast(r.position.y));
    }
    return acc;
}

fn benchSpatialBatchRect21024Simd(iters: usize) u64 {
    var acc: u64 = 0;
    std.mem.doNotOptimizeAway(&g_spatial_pts2_src);
    for (0..iters) |_| {
        const r = gdzig.simd.computeRect2(&g_spatial_pts2_src).?;
        std.mem.doNotOptimizeAway(r);
        acc +%= @as(u32, @bitCast(r.size.x)) +% @as(u32, @bitCast(r.position.y));
    }
    return acc;
}

fn benchSpatialBatchLerp41024Scalar(iters: usize) u64 {
    var acc: u64 = 0;
    std.mem.doNotOptimizeAway(&g_spatial_v4_a);
    std.mem.doNotOptimizeAway(&g_spatial_v4_b);
    for (0..iters) |_| {
        for (0..1024) |k| g_spatial_v4_dst[k] = g_spatial_v4_a[k].lerp(g_spatial_v4_b[k], 0.35);
        std.mem.doNotOptimizeAway(&g_spatial_v4_dst);
        acc +%= @as(u32, @bitCast(g_spatial_v4_dst[511].x));
    }
    return acc;
}

fn benchSpatialBatchLerp41024Simd(iters: usize) u64 {
    var acc: u64 = 0;
    std.mem.doNotOptimizeAway(&g_spatial_v4_a);
    std.mem.doNotOptimizeAway(&g_spatial_v4_b);
    for (0..iters) |_| {
        gdzig.simd.lerpVec4(&g_spatial_v4_a, &g_spatial_v4_b, 0.35, &g_spatial_v4_dst);
        std.mem.doNotOptimizeAway(&g_spatial_v4_dst);
        acc +%= @as(u32, @bitCast(g_spatial_v4_dst[511].x));
    }
    return acc;
}

fn benchSpatialBatchF32SumMinMaxScalar(iters: usize) u64 {
    var acc: u64 = 0;
    std.mem.doNotOptimizeAway(&g_spatial_f32_src);
    for (0..iters) |_| {
        var s: f64 = 0.0;
        var mn: f32 = g_spatial_f32_src[0];
        var mx: f32 = g_spatial_f32_src[0];
        for (g_spatial_f32_src) |v| {
            s += v;
            mn = @min(mn, v);
            mx = @max(mx, v);
        }
        std.mem.doNotOptimizeAway(s);
        acc +%= @as(u64, @bitCast(s)) +% @as(u32, @bitCast(mx - mn));
    }
    return acc;
}

fn benchSpatialBatchF32SumMinMaxSimd(iters: usize) u64 {
    var acc: u64 = 0;
    std.mem.doNotOptimizeAway(&g_spatial_f32_src);
    for (0..iters) |_| {
        const s = gdzig.simd.sumF32(&g_spatial_f32_src);
        const mm = gdzig.simd.minMaxF32(&g_spatial_f32_src).?;
        std.mem.doNotOptimizeAway(s);
        acc +%= @as(u64, @bitCast(s)) +% @as(u32, @bitCast(mm.max - mm.min));
    }
    return acc;
}

fn benchSpatialBatchF32ClampScalar(iters: usize) u64 {
    var acc: u64 = 0;
    std.mem.doNotOptimizeAway(&g_spatial_f32_src);
    for (0..iters) |_| {
        for (g_spatial_f32_src, 0..) |v, k| {
            g_spatial_f32_dst[k] = if (v < -4.0) -4.0 else if (v > 4.0) 4.0 else v;
        }
        std.mem.doNotOptimizeAway(&g_spatial_f32_dst);
        acc +%= @as(u32, @bitCast(g_spatial_f32_dst[511]));
    }
    return acc;
}

fn benchSpatialBatchF32ClampSimd(iters: usize) u64 {
    var acc: u64 = 0;
    std.mem.doNotOptimizeAway(&g_spatial_f32_src);
    for (0..iters) |_| {
        gdzig.simd.clampF32(&g_spatial_f32_src, -4.0, 4.0, &g_spatial_f32_dst);
        std.mem.doNotOptimizeAway(&g_spatial_f32_dst);
        acc +%= @as(u32, @bitCast(g_spatial_f32_dst[511]));
    }
    return acc;
}

// ============================================================================
// 11. Inline Basis, Quaternion, Plane, and Color Math + Culling & Quaternion SIMD
// ============================================================================

var g_rotation_boxes: [1024]Aabb = undefined;
var g_rotation_out_idx: [1024]u32 = undefined;
var g_rotation_quats_a: [1024]Quaternion = undefined;
var g_rotation_quats_b: [1024]Quaternion = undefined;
var g_rotation_quats_dst: [1024]Quaternion = undefined;

const rotation_frustum = [_]Plane{
    .{ .normal = .{ .x = 1, .y = 0, .z = 0 }, .d = 24.0 },
    .{ .normal = .{ .x = -1, .y = 0, .z = 0 }, .d = 24.0 },
    .{ .normal = .{ .x = 0, .y = 1, .z = 0 }, .d = 12.0 },
    .{ .normal = .{ .x = 0, .y = -1, .z = 0 }, .d = 12.0 },
    .{ .normal = .{ .x = 0, .y = 0, .z = 1 }, .d = 30.0 },
    .{ .normal = .{ .x = 0, .y = 0, .z = -1 }, .d = 30.0 },
};

const rotation_query_aabb: Aabb = .{
    .position = .{ .x = -18.0, .y = -6.0, .z = -18.0 },
    .size = .{ .x = 36.0, .y = 12.0, .z = 36.0 },
};

fn initCullingBuffers() void {
    for (0..1024) |i| {
        const f: f32 = @floatFromInt(i);
        g_rotation_boxes[i] = .{
            .position = .{ .x = @sin(f * 0.17) * 60.0, .y = @cos(f * 0.11) * 14.0, .z = @cos(f * 0.13) * 60.0 },
            .size = .{ .x = 3.0 + @mod(f, 3.0), .y = 2.5, .z = 3.0 + @mod(f, 4.0) },
        };
        g_rotation_quats_a[i] = (Quaternion{ .x = @sin(f * 0.05), .y = @cos(f * 0.07), .z = @sin(f * 0.09), .w = 0.9 }).normalized();
        g_rotation_quats_b[i] = (Quaternion{ .x = @cos(f * 0.03), .y = -@sin(f * 0.05), .z = 0.25, .w = 0.85 }).normalized();
    }
}

fn benchRotationBasisQuatRotInline(iters: usize) u64 {
    var ax: Vector3 = .{ .x = 0, .y = 1, .z = 0 };
    var acc: u64 = 0;
    for (0..iters) |i| {
        var ang: f64 = @as(f64, @floatFromInt(i & 63)) * 0.05;
        std.mem.doNotOptimizeAway(&ang);
        std.mem.doNotOptimizeAway(&ax);
        const b = Basis.initAxisAngle(ax, ang).rotated(.{ .x = 1, .y = 0, .z = 0 }, 0.2).orthonormalized();
        const q = Quaternion.fromBasis(b);
        const s = b.getScale();
        const rv = (Vector3{ .x = 1, .y = 2, .z = 3 }).rotated(ax, ang);
        acc +%= @as(u32, @bitCast(q.w)) +% @as(u32, @bitCast(s.x)) +% @as(u32, @bitCast(rv.x));
    }
    return acc;
}

fn benchRotationPlaneAabbColorInline(iters: usize) u64 {
    var xf = four_channel_bench_xf;
    std.mem.doNotOptimizeAway(&xf);
    var acc: u64 = 0;
    for (0..iters) |i| {
        const pl = rotation_frustum[i % rotation_frustum.len];
        const b = g_rotation_boxes[i & 63];
        const hit = b.intersectsPlane(pl);
        const pl2 = xf.mulPlane(pl);
        const col = g_four_channel_colors_a[i & 63].srgbToLinear().linearToSrgb();
        acc +%= @as(u64, @intFromBool(hit)) +% @as(u32, @bitCast(pl2.d)) +% @as(u32, @bitCast(col.r));
    }
    return acc;
}

fn verifyCullingZeroFfiAndSimdParity() !void {
    FakeEngine.resetInlineMathCounters();
    const s1 = benchRotationBasisQuatRotInline(16);
    const s2 = benchRotationPlaneAabbColorInline(16);
    const b = Basis.initAxisAngle(.{ .x = 0, .y = 1, .z = 0 }, 0.6);
    const q = b.getRotationQuaternion();
    const q_ni = q.slerpni(g_rotation_quats_b[0], 0.3);
    const q_ang = q.getAngle();
    const q_ax = q.getAxis();
    const xf3 = four_channel_bench_xf.orthonormalized().rotated(.{ .x = 0, .y = 1, .z = 0 }, 0.2).rotatedLocal(.{ .x = 1, .y = 0, .z = 0 }, 0.1);
    const pl = Plane.initPoint1Point2Point3(.{ .x = 0, .y = 1, .z = 0 }, .{ .x = 1, .y = 1, .z = 0 }, .{ .x = 0, .y = 1, .z = 1 });
    const pl_ok = pl.hasPoint(.{ .x = 2, .y = 1, .z = 3 }, .{});
    const pl_inv = pl.mulTransform3d(xf3);
    const box = g_rotation_boxes[0];
    const la = box.getLongestAxis();
    const ls = box.getLongestAxisSize();
    const sa = box.getShortestAxis();
    const ss = box.getShortestAxisSize();
    const v3a = (Vector3{ .x = 1, .y = 0, .z = 0 }).angleTo(.{ .x = 0, .y = 1, .z = 0 });
    const v3sa = (Vector3{ .x = 1, .y = 0, .z = 0 }).signedAngleTo(.{ .x = 0, .y = 0, .z = -1 }, .{ .x = 0, .y = 1, .z = 0 });
    const v3out = (Vector3{ .x = 1, .y = 2, .z = 3 }).outer(.{ .x = 4, .y = 5, .z = 6 });
    const v2a = (Vector2{ .x = 1, .y = 0 }).angleTo(.{ .x = 0, .y = 1 });
    const v2ap = (Vector2{ .x = 0, .y = 0 }).angleToPoint(.{ .x = 1, .y = 1 });
    std.mem.doNotOptimizeAway(s1 ^ s2);
    std.mem.doNotOptimizeAway(q_ni);
    std.mem.doNotOptimizeAway(q_ang);
    std.mem.doNotOptimizeAway(q_ax);
    std.mem.doNotOptimizeAway(pl_inv);
    std.mem.doNotOptimizeAway(la);
    std.mem.doNotOptimizeAway(ls);
    std.mem.doNotOptimizeAway(sa);
    std.mem.doNotOptimizeAway(ss);
    std.mem.doNotOptimizeAway(v3a);
    std.mem.doNotOptimizeAway(v3sa);
    std.mem.doNotOptimizeAway(v3out);
    std.mem.doNotOptimizeAway(v2a);
    std.mem.doNotOptimizeAway(v2ap);

    if (FakeEngine.ffi_ctor_lookups != 0 or
        FakeEngine.ffi_method_lookups != 0 or
        FakeEngine.ffi_op_lookups != 0 or
        FakeEngine.ffi_util_lookups != 0 or
        FakeEngine.ffi_math_stub_calls != 0)
    {
        return error.UnexpectedCullingFfiCall;
    }
    if (!pl_ok or !b.isOrthonormal()) return error.UnexpectedCullingMathResult;

    const hits = gdzig.simd.intersectAabbs3d(rotation_query_aabb, &g_rotation_boxes, &g_rotation_out_idx);
    var exp_hits: usize = 0;
    for (g_rotation_boxes) |bx| {
        if (bx.intersects(rotation_query_aabb)) exp_hits += 1;
    }
    if (hits.len != exp_hits) return error.SimdOverlapMismatch;

    const vis = gdzig.simd.cullAabbsByPlanes(&rotation_frustum, &g_rotation_boxes, &g_rotation_out_idx);
    var exp_vis: usize = 0;
    for (g_rotation_boxes) |bx| {
        const b1 = bx.position.add(bx.size);
        var ok = true;
        for (rotation_frustum) |fp| {
            const px = if (fp.normal.x >= 0) bx.position.x else b1.x;
            const py = if (fp.normal.y >= 0) bx.position.y else b1.y;
            const pz = if (fp.normal.z >= 0) bx.position.z else b1.z;
            if (fp.normal.x * px + fp.normal.y * py + fp.normal.z * pz > fp.d) {
                ok = false;
                break;
            }
        }
        if (ok) exp_vis += 1;
    }
    if (vis.len != exp_vis) return error.SimdCullMismatch;
}

fn benchRotationBatchCull1024Scalar(iters: usize) u64 {
    var acc: u64 = 0;
    std.mem.doNotOptimizeAway(&g_rotation_boxes);
    for (0..iters) |_| {
        var out_n: usize = 0;
        for (g_rotation_boxes, 0..) |b, k| {
            const b1 = b.position.add(b.size);
            var ok = true;
            for (rotation_frustum) |fp| {
                const px = if (fp.normal.x >= 0) b.position.x else b1.x;
                const py = if (fp.normal.y >= 0) b.position.y else b1.y;
                const pz = if (fp.normal.z >= 0) b.position.z else b1.z;
                if (fp.normal.x * px + fp.normal.y * py + fp.normal.z * pz > fp.d) {
                    ok = false;
                    break;
                }
            }
            if (ok) {
                g_rotation_out_idx[out_n] = @intCast(k);
                out_n += 1;
            }
        }
        std.mem.doNotOptimizeAway(&g_rotation_out_idx);
        acc +%= out_n;
    }
    return acc;
}

fn benchRotationBatchCull1024Simd(iters: usize) u64 {
    var acc: u64 = 0;
    std.mem.doNotOptimizeAway(&g_rotation_boxes);
    for (0..iters) |_| {
        const vis = gdzig.simd.cullAabbsByPlanes(&rotation_frustum, &g_rotation_boxes, &g_rotation_out_idx);
        std.mem.doNotOptimizeAway(&g_rotation_out_idx);
        acc +%= vis.len;
    }
    return acc;
}

fn benchRotationBatchOverlap1024Scalar(iters: usize) u64 {
    var acc: u64 = 0;
    std.mem.doNotOptimizeAway(&g_rotation_boxes);
    for (0..iters) |_| {
        var out_n: usize = 0;
        for (g_rotation_boxes, 0..) |b, k| {
            if (b.intersects(rotation_query_aabb)) {
                g_rotation_out_idx[out_n] = @intCast(k);
                out_n += 1;
            }
        }
        std.mem.doNotOptimizeAway(&g_rotation_out_idx);
        acc +%= out_n;
    }
    return acc;
}

fn benchRotationBatchOverlap1024Simd(iters: usize) u64 {
    var acc: u64 = 0;
    std.mem.doNotOptimizeAway(&g_rotation_boxes);
    for (0..iters) |_| {
        const hits = gdzig.simd.intersectAabbs3d(rotation_query_aabb, &g_rotation_boxes, &g_rotation_out_idx);
        std.mem.doNotOptimizeAway(&g_rotation_out_idx);
        acc +%= hits.len;
    }
    return acc;
}

fn benchRotationBatchQuatNlerp1024Scalar(iters: usize) u64 {
    var acc: u64 = 0;
    std.mem.doNotOptimizeAway(&g_rotation_quats_a);
    std.mem.doNotOptimizeAway(&g_rotation_quats_b);
    for (0..iters) |_| {
        for (0..1024) |k| {
            const a = g_rotation_quats_a[k];
            var b = g_rotation_quats_b[k];
            if (a.dot(b) < 0.0) b = b.negate();
            g_rotation_quats_dst[k] = a.add(b.sub(a).mulFloat(0.35)).normalized();
        }
        std.mem.doNotOptimizeAway(&g_rotation_quats_dst);
        acc +%= @as(u32, @bitCast(g_rotation_quats_dst[511].w));
    }
    return acc;
}

fn benchRotationBatchQuatNlerp1024Simd(iters: usize) u64 {
    var acc: u64 = 0;
    std.mem.doNotOptimizeAway(&g_rotation_quats_a);
    std.mem.doNotOptimizeAway(&g_rotation_quats_b);
    for (0..iters) |_| {
        gdzig.simd.nlerpQuat(&g_rotation_quats_a, &g_rotation_quats_b, 0.35, &g_rotation_quats_dst);
        std.mem.doNotOptimizeAway(&g_rotation_quats_dst);
        acc +%= @as(u32, @bitCast(g_rotation_quats_dst[511].w));
    }
    return acc;
}


const std = @import("std");

const gdzig = @import("gdzig");
const Aabb = gdzig.builtin.Aabb;
const async_mod = gdzig.async;
const Basis = gdzig.builtin.Basis;
const c = gdzig.c;
const Color = gdzig.builtin.Color;
const Coroutine = async_mod.Coroutine;
const DestroyGuard = gdzig.extension.hot_reload.DestroyGuard;
const MethodConfig = gdzig.extension.testing.MethodConfig;
const Node = gdzig.class.Node;
const Node3d = gdzig.class.Node3d;
const Object = gdzig.class.Object;
const PackedVector3Array = gdzig.builtin.PackedVector3Array;
const Plane = gdzig.builtin.Plane;
const PredeleteTracker = gdzig.extension.hot_reload.PredeleteTracker;
const Projection = gdzig.builtin.Projection;
const ptrcall = gdzig.ptrcall;
const Quaternion = gdzig.builtin.Quaternion;
const Rect2 = gdzig.builtin.Rect2;
const Rect2i = gdzig.builtin.Rect2i;
const Registry = gdzig.extension.Registry;
const Scheduler = async_mod.Scheduler;
const String = gdzig.builtin.String;
const StringName = gdzig.builtin.StringName;
const TaskContext = async_mod.TaskContext;
const TaskHandle = async_mod.TaskHandle;
const TaskResult = async_mod.TaskResult;
const Transform2d = gdzig.builtin.Transform2d;
const Transform3d = gdzig.builtin.Transform3d;
const UnregisterEntry = gdzig.extension.hot_reload.UnregisterEntry;
const unregisterLevel = gdzig.extension.hot_reload.unregisterLevel;
const Variant = gdzig.builtin.Variant;
const Vector2 = gdzig.builtin.Vector2;
const Vector3 = gdzig.builtin.Vector3;
const Vector4 = gdzig.builtin.Vector4;
const Vector4i = gdzig.builtin.Vector4i;
