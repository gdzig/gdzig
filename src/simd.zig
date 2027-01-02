//! Batch SIMD helpers for Godot math slices and packed arrays (`PackedVector2Array`,
//! `PackedVector3Array`, `PackedColorArray`, `PackedVector4Array`, `PackedFloat32Array`).
//!
//! Processes contiguous slices in SoA (`Vector2` / `Vector3`: 8-wide `f32` / 4-wide `f64`),
//! 4-channel (`Color` / `Vector4` / `Projection`), and 8-wide `f32` `@Vector` blocks with
//! zero heap allocations and exact in-place aliasing safety (`src.ptr == dst.ptr`).

/// Underlying scalar real type of Godot vectors (`f32` in single builds, `f64` in double builds).
pub const Real = @FieldType(Vector3, "x");
/// SIMD lane width for SoA `Vector2` / `Vector3` batches (8-wide for `f32`, 4-wide for `f64`).
pub const vec3_lanes: usize = if (Real == f32) 8 else 4;
pub const vec2_lanes: usize = vec3_lanes;
const VecR = @Vector(vec3_lanes, Real);
const Vec4R = @Vector(4, Real);
const Vec8R = @Vector(8, Real);
const Vec4f = @Vector(4, f32);

inline fn loadSoa2(ptr: [*]const Vector2) struct { VecR, VecR, } {
    var vx: [vec2_lanes]Real = undefined;
    var vy: [vec2_lanes]Real = undefined;
    inline for (0..vec2_lanes) |k| {
        const p = ptr[k];
        vx[k] = p.x;
        vy[k] = p.y;
    }
    return .{ vx, vy };
}

inline fn storeSoa2(ptr: [*]Vector2, vx: VecR, vy: VecR) void {
    const ax: [vec2_lanes]Real = vx;
    const ay: [vec2_lanes]Real = vy;
    inline for (0..vec2_lanes) |k| {
        ptr[k] = .{ .x = ax[k], .y = ay[k] };
    }
}

inline fn loadVec4x2(ptr: [*]const Vector4) Vec8R {
    const a = ptr[0];
    const b = ptr[1];
    return .{ a.x, a.y, a.z, a.w, b.x, b.y, b.z, b.w };
}

inline fn storeVec4x2(ptr: [*]Vector4, v: Vec8R) void {
    ptr[0] = .{ .x = v[0], .y = v[1], .z = v[2], .w = v[3] };
    ptr[1] = .{ .x = v[4], .y = v[5], .z = v[6], .w = v[7] };
}

inline fn loadSoa3(ptr: [*]const Vector3) struct { VecR, VecR, VecR, } {
    var vx: [vec3_lanes]Real = undefined;
    var vy: [vec3_lanes]Real = undefined;
    var vz: [vec3_lanes]Real = undefined;
    inline for (0..vec3_lanes) |k| {
        const p = ptr[k];
        vx[k] = p.x;
        vy[k] = p.y;
        vz[k] = p.z;
    }
    return .{ vx, vy, vz };
}

inline fn storeSoa3(ptr: [*]Vector3, vx: VecR, vy: VecR, vz: VecR) void {
    const ax: [vec3_lanes]Real = vx;
    const ay: [vec3_lanes]Real = vy;
    const az: [vec3_lanes]Real = vz;
    inline for (0..vec3_lanes) |k| {
        ptr[k] = .{ .x = ax[k], .y = ay[k], .z = az[k] };
    }
}

inline fn colorToVec4(col: Color) Vec4f {
    return .{ col.r, col.g, col.b, col.a };
}

inline fn vec4ToColor(v: Vec4f) Color {
    return .{ .r = v[0], .g = v[1], .b = v[2], .a = v[3] };
}

inline fn v4ToSimd(v: Vector4) Vec4R {
    return .{ v.x, v.y, v.z, v.w };
}

inline fn simdToV4(v: Vec4R) Vector4 {
    return .{ .x = v[0], .y = v[1], .z = v[2], .w = v[3] };
}

/// Transforms `min(src.len, dst.len)` 3D points by `xf` (`xf * p`) using SoA SIMD.
/// Safe when `src.ptr == dst.ptr` (in-place).
pub fn transformPoints3d(xf: Transform3d, src: []const Vector3, dst: []Vector3) void {
    const n = @min(src.len, dst.len);
    const b = xf.basis;
    const o = xf.origin;

    const r00: VecR = @splat(b.x.x);
    const r01: VecR = @splat(b.x.y);
    const r02: VecR = @splat(b.x.z);
    const r10: VecR = @splat(b.y.x);
    const r11: VecR = @splat(b.y.y);
    const r12: VecR = @splat(b.y.z);
    const r20: VecR = @splat(b.z.x);
    const r21: VecR = @splat(b.z.y);
    const r22: VecR = @splat(b.z.z);
    const ox: VecR = @splat(o.x);
    const oy: VecR = @splat(o.y);
    const oz: VecR = @splat(o.z);

    var i: usize = 0;
    while (i + vec3_lanes <= n) : (i += vec3_lanes) {
        const vx, const vy, const vz = loadSoa3(src.ptr + i);
        const rx = @mulAdd(VecR, r02, vz, @mulAdd(VecR, r01, vy, @mulAdd(VecR, r00, vx, ox)));
        const ry = @mulAdd(VecR, r12, vz, @mulAdd(VecR, r11, vy, @mulAdd(VecR, r10, vx, oy)));
        const rz = @mulAdd(VecR, r22, vz, @mulAdd(VecR, r21, vy, @mulAdd(VecR, r20, vx, oz)));
        storeSoa3(dst.ptr + i, rx, ry, rz);
    }
    while (i < n) : (i += 1) {
        dst[i] = xf.mulVector3(src[i]);
    }
}

/// Transforms 3D points in-place by `xf`.
pub inline fn transformPoints3dInPlace(xf: Transform3d, points: []Vector3) void {
    transformPoints3d(xf, points, points);
}

/// Transforms `PackedVector3Array` points in-place with a single `asSlice()` FFI lookup.
pub inline fn transformPackedPoints3d(xf: Transform3d, arr: *PackedVector3Array) void {
    transformPoints3dInPlace(xf, arr.asSlice());
}

/// Transforms `min(src.len, dst.len)` 3D direction vectors by `basis` (`basis * v`) using SoA SIMD.
/// Safe when `src.ptr == dst.ptr` (in-place).
pub fn transformDirections3d(basis: Basis, src: []const Vector3, dst: []Vector3) void {
    const n = @min(src.len, dst.len);

    const r00: VecR = @splat(basis.x.x);
    const r01: VecR = @splat(basis.x.y);
    const r02: VecR = @splat(basis.x.z);
    const r10: VecR = @splat(basis.y.x);
    const r11: VecR = @splat(basis.y.y);
    const r12: VecR = @splat(basis.y.z);
    const r20: VecR = @splat(basis.z.x);
    const r21: VecR = @splat(basis.z.y);
    const r22: VecR = @splat(basis.z.z);

    var i: usize = 0;
    while (i + vec3_lanes <= n) : (i += vec3_lanes) {
        const vx, const vy, const vz = loadSoa3(src.ptr + i);
        const rx = @mulAdd(VecR, r02, vz, @mulAdd(VecR, r01, vy, r00 * vx));
        const ry = @mulAdd(VecR, r12, vz, @mulAdd(VecR, r11, vy, r10 * vx));
        const rz = @mulAdd(VecR, r22, vz, @mulAdd(VecR, r21, vy, r20 * vx));
        storeSoa3(dst.ptr + i, rx, ry, rz);
    }
    while (i < n) : (i += 1) {
        dst[i] = basis.mulVector3(src[i]);
    }
}

/// Transforms 3D direction vectors in-place by `basis`.
pub inline fn transformDirections3dInPlace(basis: Basis, dirs: []Vector3) void {
    transformDirections3d(basis, dirs, dirs);
}

/// Transforms `PackedVector3Array` direction vectors in-place with a single `asSlice()` FFI lookup.
pub inline fn transformPackedDirections3d(basis: Basis, arr: *PackedVector3Array) void {
    transformDirections3dInPlace(basis, arr.asSlice());
}

/// Rotates `min(src.len, dst.len)` 3D vectors by unit quaternion `q` (`q * v`) using SoA SIMD.
/// Safe when `src.ptr == dst.ptr` (in-place).
pub fn rotateVectors3d(q: Quaternion, src: []const Vector3, dst: []Vector3) void {
    const n = @min(src.len, dst.len);
    const qx: VecR = @splat(q.x);
    const qy: VecR = @splat(q.y);
    const qz: VecR = @splat(q.z);
    const qw: VecR = @splat(q.w);
    const two: VecR = @splat(2.0);

    var i: usize = 0;
    while (i + vec3_lanes <= n) : (i += vec3_lanes) {
        const vx, const vy, const vz = loadSoa3(src.ptr + i);
        const uvx = qy * vz - qz * vy;
        const uvy = qz * vx - qx * vz;
        const uvz = qx * vy - qy * vx;
        const uuvx = qy * uvz - qz * uvy;
        const uuvy = qz * uvx - qx * uvz;
        const uuvz = qx * uvy - qy * uvx;
        const rx = @mulAdd(VecR, @mulAdd(VecR, uvx, qw, uuvx), two, vx);
        const ry = @mulAdd(VecR, @mulAdd(VecR, uvy, qw, uuvy), two, vy);
        const rz = @mulAdd(VecR, @mulAdd(VecR, uvz, qw, uuvz), two, vz);
        storeSoa3(dst.ptr + i, rx, ry, rz);
    }
    while (i < n) : (i += 1) {
        dst[i] = q.mulVector3(src[i]);
    }
}

/// Rotates 3D vectors in-place by unit quaternion `q`.
pub inline fn rotateVectors3dInPlace(q: Quaternion, vecs: []Vector3) void {
    rotateVectors3d(q, vecs, vecs);
}

/// Rotates `PackedVector3Array` vectors in-place with a single `asSlice()` FFI lookup.
pub inline fn rotatePackedVectors3d(q: Quaternion, arr: *PackedVector3Array) void {
    rotateVectors3dInPlace(q, arr.asSlice());
}

/// Element-wise `dst[i] = a[i] + b[i]` over 3D vector slices using SoA SIMD.
pub fn addVec3(a: []const Vector3, b: []const Vector3, dst: []Vector3) void {
    const n = @min(@min(a.len, b.len), dst.len);
    var i: usize = 0;
    while (i + vec3_lanes <= n) : (i += vec3_lanes) {
        const ax, const ay, const az = loadSoa3(a.ptr + i);
        const bx, const by, const bz = loadSoa3(b.ptr + i);
        storeSoa3(dst.ptr + i, ax + bx, ay + by, az + bz);
    }
    while (i < n) : (i += 1) {
        dst[i] = a[i].add(b[i]);
    }
}

/// Element-wise `dst[i] = a[i] - b[i]` over 3D vector slices using SoA SIMD.
pub fn subVec3(a: []const Vector3, b: []const Vector3, dst: []Vector3) void {
    const n = @min(@min(a.len, b.len), dst.len);
    var i: usize = 0;
    while (i + vec3_lanes <= n) : (i += vec3_lanes) {
        const ax, const ay, const az = loadSoa3(a.ptr + i);
        const bx, const by, const bz = loadSoa3(b.ptr + i);
        storeSoa3(dst.ptr + i, ax - bx, ay - by, az - bz);
    }
    while (i < n) : (i += 1) {
        dst[i] = a[i].sub(b[i]);
    }
}

/// Element-wise `dst[i] = src[i] * scalar` over 3D vector slices using SoA SIMD.
pub fn scaleVec3(src: []const Vector3, scalar: f64, dst: []Vector3) void {
    const n = @min(src.len, dst.len);
    const s: Real = @floatCast(scalar);
    const sv: VecR = @splat(s);
    var i: usize = 0;
    while (i + vec3_lanes <= n) : (i += vec3_lanes) {
        const vx, const vy, const vz = loadSoa3(src.ptr + i);
        storeSoa3(dst.ptr + i, vx * sv, vy * sv, vz * sv);
    }
    while (i < n) : (i += 1) {
        dst[i] = src[i].mulFloat(scalar);
    }
}

/// Element-wise fused `dst[i] = a[i] + b[i] * scalar` over 3D vector slices using SoA SIMD.
pub fn scaleAddVec3(a: []const Vector3, b: []const Vector3, scalar: f64, dst: []Vector3) void {
    const n = @min(@min(a.len, b.len), dst.len);
    const s: Real = @floatCast(scalar);
    const sv: VecR = @splat(s);
    var i: usize = 0;
    while (i + vec3_lanes <= n) : (i += vec3_lanes) {
        const ax, const ay, const az = loadSoa3(a.ptr + i);
        const bx, const by, const bz = loadSoa3(b.ptr + i);
        storeSoa3(dst.ptr + i, @mulAdd(VecR, bx, sv, ax), @mulAdd(VecR, by, sv, ay), @mulAdd(VecR, bz, sv, az));
    }
    while (i < n) : (i += 1) {
        dst[i] = a[i].add(b[i].mulFloat(scalar));
    }
}

/// Element-wise `dst[i] = a[i].lerp(b[i], weight)` over 3D vector slices using SoA SIMD.
pub fn lerpVec3(a: []const Vector3, b: []const Vector3, weight: f64, dst: []Vector3) void {
    const n = @min(@min(a.len, b.len), dst.len);
    const w: Real = @floatCast(weight);
    const wv: VecR = @splat(w);
    var i: usize = 0;
    while (i + vec3_lanes <= n) : (i += vec3_lanes) {
        const ax, const ay, const az = loadSoa3(a.ptr + i);
        const bx, const by, const bz = loadSoa3(b.ptr + i);
        storeSoa3(dst.ptr + i, @mulAdd(VecR, bx - ax, wv, ax), @mulAdd(VecR, by - ay, wv, ay), @mulAdd(VecR, bz - az, wv, az));
    }
    while (i < n) : (i += 1) {
        dst[i] = a[i].lerp(b[i], weight);
    }
}

/// Element-wise `dst[i] = src[i].normalized()` using branchless zero-safe SoA SIMD.
/// Zero-length vectors map cleanly to `(0, 0, 0)` matching Godot `Vector3::normalized()`.
pub fn normalizeVec3(src: []const Vector3, dst: []Vector3) void {
    const n = @min(src.len, dst.len);
    const zero_v: VecR = @splat(0.0);
    const one_v: VecR = @splat(1.0);
    var i: usize = 0;
    while (i + vec3_lanes <= n) : (i += vec3_lanes) {
        const vx, const vy, const vz = loadSoa3(src.ptr + i);
        const l2 = @mulAdd(VecR, vz, vz, @mulAdd(VecR, vy, vy, vx * vx));
        const is_zero = l2 == zero_v;
        const safe_l2 = @select(Real, is_zero, one_v, l2);
        const inv = @select(Real, is_zero, zero_v, one_v / @sqrt(safe_l2));
        storeSoa3(dst.ptr + i, vx * inv, vy * inv, vz * inv);
    }
    while (i < n) : (i += 1) {
        dst[i] = src[i].normalized();
    }
}

/// Normalizes 3D vectors in-place.
pub inline fn normalizeVec3InPlace(vecs: []Vector3) void {
    normalizeVec3(vecs, vecs);
}

/// Normalizes `PackedVector3Array` elements in-place with a single `asSlice()` FFI lookup.
pub inline fn normalizePackedVec3(arr: *PackedVector3Array) void {
    normalizeVec3InPlace(arr.asSlice());
}

/// Computes element-wise dot products `dst[i] = a[i].dot(b[i])` using SoA SIMD.
/// Accumulates each lane in `Real` precision (`f32` in single builds, `f64` in double builds)
/// before widening to `f64`, keeping SIMD main lanes and scalar tail lanes bit-for-bit symmetric.
pub fn dotVec3(a: []const Vector3, b: []const Vector3, dst: []f64) void {
    const n = @min(@min(a.len, b.len), dst.len);
    var i: usize = 0;
    while (i + vec3_lanes <= n) : (i += vec3_lanes) {
        const ax, const ay, const az = loadSoa3(a.ptr + i);
        const bx, const by, const bz = loadSoa3(b.ptr + i);
        const d: [vec3_lanes]Real = @mulAdd(VecR, az, bz, @mulAdd(VecR, ay, by, ax * bx));
        inline for (0..vec3_lanes) |k| {
            dst[i + k] = d[k];
        }
    }
    while (i < n) : (i += 1) {
        const pa = a[i];
        const pb = b[i];
        dst[i] = @mulAdd(Real, pa.z, pb.z, @mulAdd(Real, pa.y, pb.y, pa.x * pb.x));
    }
}

const Vec12R = @Vector(12, Real);

inline fn loadVec12(ptr: [*]const Vector3) Vec12R {
    var buf: [12]Real = undefined;
    inline for (0..4) |k| {
        const p = ptr[k];
        buf[k * 3] = p.x;
        buf[k * 3 + 1] = p.y;
        buf[k * 3 + 2] = p.z;
    }
    return buf;
}

/// Computes the tight axis-aligned bounding box (`Aabb`) of a 3D point cloud using
/// unrolled contiguous SIMD min/max lanes (zero deinterleaving in the inner loop).
/// Returns `null` when `points` is empty.
pub fn computeAabb3d(points: []const Vector3) ?Aabb {
    if (points.len == 0) return null;
    const first = points[0];
    const seed: Vec12R = .{
        first.x, first.y, first.z,
        first.x, first.y, first.z,
        first.x, first.y, first.z,
        first.x, first.y, first.z,
    };
    var min0: Vec12R = seed;
    var min1: Vec12R = seed;
    var max0: Vec12R = seed;
    var max1: Vec12R = seed;

    var i: usize = 0;
    while (i + 8 <= points.len) : (i += 8) {
        const c0 = loadVec12(points.ptr + i);
        const c1 = loadVec12(points.ptr + i + 4);
        min0 = @min(min0, c0);
        max0 = @max(max0, c0);
        min1 = @min(min1, c1);
        max1 = @max(max1, c1);
    }
    const min_all: [12]Real = @min(min0, min1);
    const max_all: [12]Real = @max(max0, max1);

    var mn: Vector3 = .{
        .x = @min(@min(min_all[0], min_all[3]), @min(min_all[6], min_all[9])),
        .y = @min(@min(min_all[1], min_all[4]), @min(min_all[7], min_all[10])),
        .z = @min(@min(min_all[2], min_all[5]), @min(min_all[8], min_all[11])),
    };
    var mx: Vector3 = .{
        .x = @max(@max(max_all[0], max_all[3]), @max(max_all[6], max_all[9])),
        .y = @max(@max(max_all[1], max_all[4]), @max(max_all[7], max_all[10])),
        .z = @max(@max(max_all[2], max_all[5]), @max(max_all[8], max_all[11])),
    };
    while (i < points.len) : (i += 1) {
        const p = points[i];
        mn = mn.min(p);
        mx = mx.max(p);
    }
    return .{ .position = mn, .size = mx.sub(mn) };
}

/// Computes the tight `Aabb` of a `PackedVector3Array` with a single `asConstSlice()` FFI lookup.
pub inline fn computePackedAabb3d(arr: *const PackedVector3Array) ?Aabb {
    return computeAabb3d(arr.asConstSlice());
}

const Vec8f = @Vector(8, f32);

inline fn loadColor2(ptr: [*]const Color) Vec8f {
    const c0 = ptr[0];
    const c1 = ptr[1];
    return .{ c0.r, c0.g, c0.b, c0.a, c1.r, c1.g, c1.b, c1.a };
}

inline fn storeColor2(ptr: [*]Color, v: Vec8f) void {
    ptr[0] = .{ .r = v[0], .g = v[1], .b = v[2], .a = v[3] };
    ptr[1] = .{ .r = v[4], .g = v[5], .b = v[6], .a = v[7] };
}

/// Element-wise `dst[i] = a[i].lerp(b[i], weight)` over `Color` slices using 2x `@Vector(8, f32)` SIMD (4 colors/iter).
pub fn lerpColor(a: []const Color, b: []const Color, weight: f64, dst: []Color) void {
    const n = @min(@min(a.len, b.len), dst.len);
    const w: f32 = @floatCast(weight);
    const w8: Vec8f = @splat(w);
    const w4: Vec4f = @splat(w);
    var i: usize = 0;
    while (i + 4 <= n) : (i += 4) {
        const a0 = loadColor2(a.ptr + i);
        const b0 = loadColor2(b.ptr + i);
        const a1 = loadColor2(a.ptr + i + 2);
        const b1 = loadColor2(b.ptr + i + 2);
        storeColor2(dst.ptr + i, @mulAdd(Vec8f, b0 - a0, w8, a0));
        storeColor2(dst.ptr + i + 2, @mulAdd(Vec8f, b1 - a1, w8, a1));
    }
    while (i < n) : (i += 1) {
        const a0 = colorToVec4(a[i]);
        const b0 = colorToVec4(b[i]);
        dst[i] = vec4ToColor(@mulAdd(Vec4f, b0 - a0, w4, a0));
    }
}

/// Element-wise `dst[i] = a[i].lerp(b[i], weight)` over `PackedColorArray` buffers.
pub inline fn lerpPackedColors(a: *const PackedColorArray, b: *const PackedColorArray, weight: f64, dst: *PackedColorArray) void {
    lerpColor(a.asConstSlice(), b.asConstSlice(), weight, dst.asSlice());
}

/// Element-wise `dst[i] = a[i] * b[i]` over `Color` slices using 2x `@Vector(8, f32)` SIMD (4 colors/iter).
pub fn mulColor(a: []const Color, b: []const Color, dst: []Color) void {
    const n = @min(@min(a.len, b.len), dst.len);
    var i: usize = 0;
    while (i + 4 <= n) : (i += 4) {
        storeColor2(dst.ptr + i, loadColor2(a.ptr + i) * loadColor2(b.ptr + i));
        storeColor2(dst.ptr + i + 2, loadColor2(a.ptr + i + 2) * loadColor2(b.ptr + i + 2));
    }
    while (i < n) : (i += 1) {
        dst[i] = vec4ToColor(colorToVec4(a[i]) * colorToVec4(b[i]));
    }
}

/// Element-wise `dst[i] = a[i] + b[i]` over `Vector4` slices using 2x `@Vector(8, Real)` SIMD (4 vectors/iter).
pub fn addVec4(a: []const Vector4, b: []const Vector4, dst: []Vector4) void {
    const n = @min(@min(a.len, b.len), dst.len);
    var i: usize = 0;
    while (i + 4 <= n) : (i += 4) {
        storeVec4x2(dst.ptr + i, loadVec4x2(a.ptr + i) + loadVec4x2(b.ptr + i));
        storeVec4x2(dst.ptr + i + 2, loadVec4x2(a.ptr + i + 2) + loadVec4x2(b.ptr + i + 2));
    }
    while (i < n) : (i += 1) {
        dst[i] = simdToV4(v4ToSimd(a[i]) + v4ToSimd(b[i]));
    }
}

/// Element-wise `dst[i] = a[i].lerp(b[i], weight)` over `Vector4` slices using 2x `@Vector(8, Real)` SIMD (4 vectors/iter).
pub fn lerpVec4(a: []const Vector4, b: []const Vector4, weight: f64, dst: []Vector4) void {
    const n = @min(@min(a.len, b.len), dst.len);
    const w: Real = @floatCast(weight);
    const w8: Vec8R = @splat(w);
    const w4: Vec4R = @splat(w);
    var i: usize = 0;
    while (i + 4 <= n) : (i += 4) {
        const a0 = loadVec4x2(a.ptr + i);
        const b0 = loadVec4x2(b.ptr + i);
        const a1 = loadVec4x2(a.ptr + i + 2);
        const b1 = loadVec4x2(b.ptr + i + 2);
        storeVec4x2(dst.ptr + i, @mulAdd(Vec8R, b0 - a0, w8, a0));
        storeVec4x2(dst.ptr + i + 2, @mulAdd(Vec8R, b1 - a1, w8, a1));
    }
    while (i < n) : (i += 1) {
        const av = v4ToSimd(a[i]);
        const bv = v4ToSimd(b[i]);
        dst[i] = simdToV4(@mulAdd(Vec4R, bv - av, w4, av));
    }
}

/// Transforms `min(src.len, dst.len)` homogeneous 4D vectors by `proj` (`proj * v`) using 4x unrolled `@Vector(4, Real)` SIMD.
pub fn transformVec4Projection(proj: Projection, src: []const Vector4, dst: []Vector4) void {
    const n = @min(src.len, dst.len);
    const cx = v4ToSimd(proj.x);
    const cy = v4ToSimd(proj.y);
    const cz = v4ToSimd(proj.z);
    const cw = v4ToSimd(proj.w);
    var i: usize = 0;
    while (i + 4 <= n) : (i += 4) {
        inline for (0..4) |k| {
            const v = src[i + k];
            const vx: Vec4R = @splat(v.x);
            const vy: Vec4R = @splat(v.y);
            const vz: Vec4R = @splat(v.z);
            const vw: Vec4R = @splat(v.w);
            dst[i + k] = simdToV4(@mulAdd(Vec4R, cw, vw, @mulAdd(Vec4R, cz, vz, @mulAdd(Vec4R, cy, vy, cx * vx))));
        }
    }
    while (i < n) : (i += 1) {
        const v = src[i];
        const vx: Vec4R = @splat(v.x);
        const vy: Vec4R = @splat(v.y);
        const vz: Vec4R = @splat(v.z);
        const vw: Vec4R = @splat(v.w);
        dst[i] = simdToV4(@mulAdd(Vec4R, cw, vw, @mulAdd(Vec4R, cz, vz, @mulAdd(Vec4R, cy, vy, cx * vx))));
    }
}

/// Transforms `PackedVector4Array` elements in-place by `proj` with a single `asSlice()` FFI lookup.
pub inline fn transformPackedVec4Projection(proj: Projection, arr: *PackedVector4Array) void {
    const slice = arr.asSlice();
    transformVec4Projection(proj, slice, slice);
}

// ============================================================================
// 2D Batch SIMD (`Vector2`, `Transform2d`, `Rect2`, `PackedVector2Array`)
// ============================================================================

/// Transforms `min(src.len, dst.len)` 2D points by `xf` (`xf * p`) using SoA SIMD.
/// Safe when `src.ptr == dst.ptr` (in-place).
pub fn transformPoints2d(xf: Transform2d, src: []const Vector2, dst: []Vector2) void {
    const n = @min(src.len, dst.len);
    const xx: VecR = @splat(xf.x.x);
    const xy: VecR = @splat(xf.x.y);
    const yx: VecR = @splat(xf.y.x);
    const yy: VecR = @splat(xf.y.y);
    const ox: VecR = @splat(xf.origin.x);
    const oy: VecR = @splat(xf.origin.y);
    var i: usize = 0;
    while (i + vec2_lanes <= n) : (i += vec2_lanes) {
        const vx, const vy = loadSoa2(src.ptr + i);
        const rx = @mulAdd(VecR, yx, vy, @mulAdd(VecR, xx, vx, ox));
        const ry = @mulAdd(VecR, yy, vy, @mulAdd(VecR, xy, vx, oy));
        storeSoa2(dst.ptr + i, rx, ry);
    }
    while (i < n) : (i += 1) {
        dst[i] = xf.mulVector2(src[i]);
    }
}

/// Transforms 2D points in-place by `xf`.
pub inline fn transformPoints2dInPlace(xf: Transform2d, points: []Vector2) void {
    transformPoints2d(xf, points, points);
}

/// Transforms `PackedVector2Array` points in-place with a single `asSlice()` FFI lookup.
pub inline fn transformPackedPoints2d(xf: Transform2d, arr: *PackedVector2Array) void {
    transformPoints2dInPlace(xf, arr.asSlice());
}

/// Transforms `min(src.len, dst.len)` 2D direction vectors by `xf`'s linear basis (`xf.basisXform(v)`).
pub fn transformDirections2d(xf: Transform2d, src: []const Vector2, dst: []Vector2) void {
    const n = @min(src.len, dst.len);
    const xx: VecR = @splat(xf.x.x);
    const xy: VecR = @splat(xf.x.y);
    const yx: VecR = @splat(xf.y.x);
    const yy: VecR = @splat(xf.y.y);
    var i: usize = 0;
    while (i + vec2_lanes <= n) : (i += vec2_lanes) {
        const vx, const vy = loadSoa2(src.ptr + i);
        storeSoa2(dst.ptr + i, @mulAdd(VecR, yx, vy, xx * vx), @mulAdd(VecR, yy, vy, xy * vx));
    }
    while (i < n) : (i += 1) {
        dst[i] = xf.basisXform(src[i]);
    }
}

/// Transforms 2D direction vectors in-place by `xf`'s linear basis.
pub inline fn transformDirections2dInPlace(xf: Transform2d, dirs: []Vector2) void {
    transformDirections2d(xf, dirs, dirs);
}

/// Transforms `PackedVector2Array` direction vectors in-place with a single `asSlice()` FFI lookup.
pub inline fn transformPackedDirections2d(xf: Transform2d, arr: *PackedVector2Array) void {
    transformDirections2dInPlace(xf, arr.asSlice());
}

/// Element-wise `dst[i] = a[i] + b[i]` over 2D vector slices using SoA SIMD.
pub fn addVec2(a: []const Vector2, b: []const Vector2, dst: []Vector2) void {
    const n = @min(@min(a.len, b.len), dst.len);
    var i: usize = 0;
    while (i + vec2_lanes <= n) : (i += vec2_lanes) {
        const ax, const ay = loadSoa2(a.ptr + i);
        const bx, const by = loadSoa2(b.ptr + i);
        storeSoa2(dst.ptr + i, ax + bx, ay + by);
    }
    while (i < n) : (i += 1) {
        dst[i] = a[i].add(b[i]);
    }
}

/// Element-wise `dst[i] = a[i] - b[i]` over 2D vector slices using SoA SIMD.
pub fn subVec2(a: []const Vector2, b: []const Vector2, dst: []Vector2) void {
    const n = @min(@min(a.len, b.len), dst.len);
    var i: usize = 0;
    while (i + vec2_lanes <= n) : (i += vec2_lanes) {
        const ax, const ay = loadSoa2(a.ptr + i);
        const bx, const by = loadSoa2(b.ptr + i);
        storeSoa2(dst.ptr + i, ax - bx, ay - by);
    }
    while (i < n) : (i += 1) {
        dst[i] = a[i].sub(b[i]);
    }
}

/// Element-wise `dst[i] = src[i] * scalar` over 2D vector slices using SoA SIMD.
pub fn scaleVec2(src: []const Vector2, scalar: f64, dst: []Vector2) void {
    const n = @min(src.len, dst.len);
    const s: Real = @floatCast(scalar);
    const sv: VecR = @splat(s);
    var i: usize = 0;
    while (i + vec2_lanes <= n) : (i += vec2_lanes) {
        const vx, const vy = loadSoa2(src.ptr + i);
        storeSoa2(dst.ptr + i, vx * sv, vy * sv);
    }
    while (i < n) : (i += 1) {
        dst[i] = src[i].mulFloat(scalar);
    }
}

/// Element-wise fused `dst[i] = a[i] + b[i] * scalar` over 2D vector slices using SoA SIMD.
pub fn scaleAddVec2(a: []const Vector2, b: []const Vector2, scalar: f64, dst: []Vector2) void {
    const n = @min(@min(a.len, b.len), dst.len);
    const s: Real = @floatCast(scalar);
    const sv: VecR = @splat(s);
    var i: usize = 0;
    while (i + vec2_lanes <= n) : (i += vec2_lanes) {
        const ax, const ay = loadSoa2(a.ptr + i);
        const bx, const by = loadSoa2(b.ptr + i);
        storeSoa2(dst.ptr + i, @mulAdd(VecR, bx, sv, ax), @mulAdd(VecR, by, sv, ay));
    }
    while (i < n) : (i += 1) {
        dst[i] = a[i].add(b[i].mulFloat(scalar));
    }
}

/// Element-wise `dst[i] = a[i].lerp(b[i], weight)` over 2D vector slices using SoA SIMD.
pub fn lerpVec2(a: []const Vector2, b: []const Vector2, weight: f64, dst: []Vector2) void {
    const n = @min(@min(a.len, b.len), dst.len);
    const w: Real = @floatCast(weight);
    const wv: VecR = @splat(w);
    var i: usize = 0;
    while (i + vec2_lanes <= n) : (i += vec2_lanes) {
        const ax, const ay = loadSoa2(a.ptr + i);
        const bx, const by = loadSoa2(b.ptr + i);
        storeSoa2(dst.ptr + i, @mulAdd(VecR, bx - ax, wv, ax), @mulAdd(VecR, by - ay, wv, ay));
    }
    while (i < n) : (i += 1) {
        dst[i] = a[i].lerp(b[i], weight);
    }
}

/// Element-wise `dst[i] = src[i].normalized()` using branchless zero-safe SoA SIMD.
pub fn normalizeVec2(src: []const Vector2, dst: []Vector2) void {
    const n = @min(src.len, dst.len);
    const zero_v: VecR = @splat(0.0);
    const one_v: VecR = @splat(1.0);
    var i: usize = 0;
    while (i + vec2_lanes <= n) : (i += vec2_lanes) {
        const vx, const vy = loadSoa2(src.ptr + i);
        const l2 = @mulAdd(VecR, vy, vy, vx * vx);
        const is_zero = l2 == zero_v;
        const safe_l2 = @select(Real, is_zero, one_v, l2);
        const inv = @select(Real, is_zero, zero_v, one_v / @sqrt(safe_l2));
        storeSoa2(dst.ptr + i, vx * inv, vy * inv);
    }
    while (i < n) : (i += 1) {
        dst[i] = src[i].normalized();
    }
}

/// Normalizes 2D vectors in-place.
pub inline fn normalizeVec2InPlace(vecs: []Vector2) void {
    normalizeVec2(vecs, vecs);
}

/// Normalizes `PackedVector2Array` elements in-place with a single `asSlice()` FFI lookup.
pub inline fn normalizePackedVec2(arr: *PackedVector2Array) void {
    normalizeVec2InPlace(arr.asSlice());
}

/// Computes element-wise 2D dot products in `Real` precision before widening to `f64`
/// (matching SIMD main loop and scalar tail precision symmetrically).
pub fn dotVec2(a: []const Vector2, b: []const Vector2, dst: []f64) void {
    const n = @min(@min(a.len, b.len), dst.len);
    var i: usize = 0;
    while (i + vec2_lanes <= n) : (i += vec2_lanes) {
        const ax, const ay = loadSoa2(a.ptr + i);
        const bx, const by = loadSoa2(b.ptr + i);
        const d: [vec2_lanes]Real = @mulAdd(VecR, ay, by, ax * bx);
        inline for (0..vec2_lanes) |k| {
            dst[i + k] = d[k];
        }
    }
    while (i < n) : (i += 1) {
        const pa = a[i];
        const pb = b[i];
        dst[i] = @mulAdd(Real, pa.y, pb.y, pa.x * pb.x);
    }
}

inline fn loadVec2x4(ptr: [*]const Vector2) Vec8R {
    const p0 = ptr[0];
    const p1 = ptr[1];
    const p2 = ptr[2];
    const p3 = ptr[3];
    return .{ p0.x, p0.y, p1.x, p1.y, p2.x, p2.y, p3.x, p3.y };
}

/// Computes the tight 2D bounding rectangle (`Rect2`) of a 2D point cloud using
/// 2x unrolled contiguous `@Vector(8, Real)` SIMD min/max lanes (8 points/iter).
/// Returns `null` when `points` is empty.
pub fn computeRect2(points: []const Vector2) ?Rect2 {
    if (points.len == 0) return null;
    const first = points[0];
    const seed: Vec8R = .{ first.x, first.y, first.x, first.y, first.x, first.y, first.x, first.y };
    var min0: Vec8R = seed;
    var min1: Vec8R = seed;
    var max0: Vec8R = seed;
    var max1: Vec8R = seed;

    var i: usize = 0;
    while (i + 8 <= points.len) : (i += 8) {
        const c0 = loadVec2x4(points.ptr + i);
        const c1 = loadVec2x4(points.ptr + i + 4);
        min0 = @min(min0, c0);
        max0 = @max(max0, c0);
        min1 = @min(min1, c1);
        max1 = @max(max1, c1);
    }
    const min_all: [8]Real = @min(min0, min1);
    const max_all: [8]Real = @max(max0, max1);

    var mn: Vector2 = .{
        .x = @min(@min(min_all[0], min_all[2]), @min(min_all[4], min_all[6])),
        .y = @min(@min(min_all[1], min_all[3]), @min(min_all[5], min_all[7])),
    };
    var mx: Vector2 = .{
        .x = @max(@max(max_all[0], max_all[2]), @max(max_all[4], max_all[6])),
        .y = @max(@max(max_all[1], max_all[3]), @max(max_all[5], max_all[7])),
    };
    while (i < points.len) : (i += 1) {
        const p = points[i];
        mn = mn.min(p);
        mx = mx.max(p);
    }
    return .{ .position = mn, .size = mx.sub(mn) };
}

/// Computes the tight `Rect2` of a `PackedVector2Array` with a single `asConstSlice()` FFI lookup.
pub inline fn computePackedRect2(arr: *const PackedVector2Array) ?Rect2 {
    return computeRect2(arr.asConstSlice());
}

// ============================================================================
// Scalar `f32` / `PackedFloat32Array` Batch SIMD (16 floats/iter)
// ============================================================================

pub const MinMaxF32 = struct { min: f32, max: f32, };

/// Sums an `f32` slice using 2x `@Vector(8, f32)` SIMD accumulators (16 floats/iter), returning `f64`.
pub fn sumF32(src: []const f32) f64 {
    var acc0: Vec8f = @splat(0.0);
    var acc1: Vec8f = @splat(0.0);
    var i: usize = 0;
    while (i + 16 <= src.len) : (i += 16) {
        const v0: Vec8f = src[i..][0..8].*;
        const v1: Vec8f = src[i + 8 ..][0..8].*;
        acc0 += v0;
        acc1 += v1;
    }
    const lanes: [8]f32 = acc0 + acc1;
    var total: f64 = 0.0;
    inline for (0..8) |k| total += lanes[k];
    while (i < src.len) : (i += 1) total += src[i];
    return total;
}

/// Sums a `PackedFloat32Array` with a single `asConstSlice()` FFI lookup.
pub inline fn sumPackedF32(arr: *const PackedFloat32Array) f64 {
    return sumF32(arr.asConstSlice());
}

/// Computes simultaneous min and max over an `f32` slice using 2x `@Vector(8, f32)` SIMD (16 floats/iter).
/// Returns `null` when `src` is empty.
pub fn minMaxF32(src: []const f32) ?MinMaxF32 {
    if (src.len == 0) return null;
    const seed: Vec8f = @splat(src[0]);
    var mn0: Vec8f = seed;
    var mn1: Vec8f = seed;
    var mx0: Vec8f = seed;
    var mx1: Vec8f = seed;
    var i: usize = 0;
    while (i + 16 <= src.len) : (i += 16) {
        const v0: Vec8f = src[i..][0..8].*;
        const v1: Vec8f = src[i + 8 ..][0..8].*;
        mn0 = @min(mn0, v0);
        mx0 = @max(mx0, v0);
        mn1 = @min(mn1, v1);
        mx1 = @max(mx1, v1);
    }
    var mn: f32 = @reduce(.Min, @min(mn0, mn1));
    var mx: f32 = @reduce(.Max, @max(mx0, mx1));
    while (i < src.len) : (i += 1) {
        mn = @min(mn, src[i]);
        mx = @max(mx, src[i]);
    }
    return .{ .min = mn, .max = mx };
}

/// Computes simultaneous min and max of a `PackedFloat32Array` with a single `asConstSlice()` FFI lookup.
pub inline fn minMaxPackedF32(arr: *const PackedFloat32Array) ?MinMaxF32 {
    return minMaxF32(arr.asConstSlice());
}

/// Element-wise fused `dst[i] = a[i] + b[i] * scalar` over `f32` slices (16 floats/iter).
pub fn scaleAddF32(a: []const f32, b: []const f32, scalar: f32, dst: []f32) void {
    const n = @min(@min(a.len, b.len), dst.len);
    const sv: Vec8f = @splat(scalar);
    var i: usize = 0;
    while (i + 16 <= n) : (i += 16) {
        const a0: Vec8f = a[i..][0..8].*;
        const b0: Vec8f = b[i..][0..8].*;
        const a1: Vec8f = a[i + 8 ..][0..8].*;
        const b1: Vec8f = b[i + 8 ..][0..8].*;
        dst[i..][0..8].* = @mulAdd(Vec8f, b0, sv, a0);
        dst[i + 8 ..][0..8].* = @mulAdd(Vec8f, b1, sv, a1);
    }
    while (i < n) : (i += 1) {
        dst[i] = @mulAdd(f32, b[i], scalar, a[i]);
    }
}

/// Element-wise `dst[i] = a[i] + (b[i] - a[i]) * weight` over `f32` slices (16 floats/iter).
pub fn lerpF32(a: []const f32, b: []const f32, weight: f32, dst: []f32) void {
    const n = @min(@min(a.len, b.len), dst.len);
    const wv: Vec8f = @splat(weight);
    var i: usize = 0;
    while (i + 16 <= n) : (i += 16) {
        const a0: Vec8f = a[i..][0..8].*;
        const b0: Vec8f = b[i..][0..8].*;
        const a1: Vec8f = a[i + 8 ..][0..8].*;
        const b1: Vec8f = b[i + 8 ..][0..8].*;
        dst[i..][0..8].* = @mulAdd(Vec8f, b0 - a0, wv, a0);
        dst[i + 8 ..][0..8].* = @mulAdd(Vec8f, b1 - a1, wv, a1);
    }
    while (i < n) : (i += 1) {
        dst[i] = @mulAdd(f32, b[i] - a[i], weight, a[i]);
    }
}

/// Element-wise assert-free clamp (`v < lo ? lo : v > hi ? hi : v`) over `f32` slices (16 floats/iter),
/// preserving Godot `CLAMP` semantics for `lo > hi` and NaN passthrough.
pub fn clampF32(src: []const f32, lo: f32, hi: f32, dst: []f32) void {
    const n = @min(src.len, dst.len);
    const lov: Vec8f = @splat(lo);
    const hiv: Vec8f = @splat(hi);
    var i: usize = 0;
    while (i + 16 <= n) : (i += 16) {
        const v0: Vec8f = src[i..][0..8].*;
        const v1: Vec8f = src[i + 8 ..][0..8].*;
        dst[i..][0..8].* = @select(f32, v0 < lov, lov, @select(f32, v0 > hiv, hiv, v0));
        dst[i + 8 ..][0..8].* = @select(f32, v1 < lov, lov, @select(f32, v1 > hiv, hiv, v1));
    }
    while (i < n) : (i += 1) {
        const v = src[i];
        dst[i] = if (v < lo) lo else if (v > hi) hi else v;
    }
}

/// Clamps `PackedFloat32Array` elements in-place with a single `asSlice()` FFI lookup.
pub inline fn clampPackedF32(arr: *PackedFloat32Array, lo: f32, hi: f32) void {
    const s = arr.asSlice();
    clampF32(s, lo, hi, s);
}

// ============================================================================
// Batch 3D Spatial Culling & Quaternion SIMD (`Aabb`, `Plane`, `Quaternion`)
// ============================================================================

inline fn loadAabbSoa(ptr: [*]const Aabb) struct { VecR, VecR, VecR, VecR, VecR, VecR, } {
    var x0: [vec3_lanes]Real = undefined;
    var y0: [vec3_lanes]Real = undefined;
    var z0: [vec3_lanes]Real = undefined;
    var x1: [vec3_lanes]Real = undefined;
    var y1: [vec3_lanes]Real = undefined;
    var z1: [vec3_lanes]Real = undefined;
    inline for (0..vec3_lanes) |k| {
        const b = ptr[k];
        x0[k] = b.position.x;
        y0[k] = b.position.y;
        z0[k] = b.position.z;
        x1[k] = b.position.x + b.size.x;
        y1[k] = b.position.y + b.size.y;
        z1[k] = b.position.z + b.size.z;
    }
    return .{ x0, y0, z0, x1, y1, z1 };
}

/// Tests `boxes` against a query `Aabb` using SoA SIMD (8 boxes/iter in `single`, 4 in `double`),
/// writing matching indices into `out_indices` and returning the slice of hits.
/// Uses Godot `AABB::intersects` strict overlap semantics (touching borders do not intersect).
pub fn intersectAabbs3d(query: Aabb, boxes: []const Aabb, out_indices: []u32) []u32 {
    const qx0: VecR = @splat(query.position.x);
    const qy0: VecR = @splat(query.position.y);
    const qz0: VecR = @splat(query.position.z);
    const qx1: VecR = @splat(query.position.x + query.size.x);
    const qy1: VecR = @splat(query.position.y + query.size.y);
    const qz1: VecR = @splat(query.position.z + query.size.z);
    const MaskInt = if (vec3_lanes == 8) u8 else u4;

    var out_n: usize = 0;
    var i: usize = 0;
    while (i + vec3_lanes <= boxes.len and out_n < out_indices.len) : (i += vec3_lanes) {
        const bx0, const by0, const bz0, const bx1, const by1, const bz1 = loadAabbSoa(boxes.ptr + i);
        const hit = (bx0 < qx1) & (bx1 > qx0) & (by0 < qy1) & (by1 > qy0) & (bz0 < qz1) & (bz1 > qz0);
        var bits: MaskInt = @bitCast(hit);
        while (bits != 0 and out_n < out_indices.len) {
            const lane: usize = @ctz(bits);
            out_indices[out_n] = @intCast(i + lane);
            out_n += 1;
            bits &= bits - 1;
        }
    }
    while (i < boxes.len and out_n < out_indices.len) : (i += 1) {
        if (boxes[i].intersects(query)) {
            out_indices[out_n] = @intCast(i);
            out_n += 1;
        }
    }
    return out_indices[0..out_n];
}

/// Frustum-culls `boxes` against `planes` (each plane's outward normal points outside the frustum,
/// matching Godot's `Camera3D.getFrustum()` convention: a box is culled if completely on the
/// positive side `n · p_min > d` of any plane).
/// Processes `vec3_lanes` boxes per iteration in SoA SIMD and returns the slice of visible indices.
pub fn cullAabbsByPlanes(planes: []const Plane, boxes: []const Aabb, out_indices: []u32) []u32 {
    const MaskInt = if (vec3_lanes == 8) u8 else u4;
    const all_true: @Vector(vec3_lanes, bool) = @splat(true);
    var out_n: usize = 0;
    var i: usize = 0;
    while (i + vec3_lanes <= boxes.len and out_n < out_indices.len) : (i += vec3_lanes) {
        const bx0, const by0, const bz0, const bx1, const by1, const bz1 = loadAabbSoa(boxes.ptr + i);
        var visible = all_true;
        for (planes) |pl| {
            // Negative vertex (closest to inside): pick bx0 if nx >= 0 else bx1.
            const px = if (pl.normal.x >= 0) bx0 else bx1;
            const py = if (pl.normal.y >= 0) by0 else by1;
            const pz = if (pl.normal.z >= 0) bz0 else bz1;
            const nx: VecR = @splat(pl.normal.x);
            const ny: VecR = @splat(pl.normal.y);
            const nz: VecR = @splat(pl.normal.z);
            const pd: VecR = @splat(pl.d);
            const dist = @mulAdd(VecR, nz, pz, @mulAdd(VecR, ny, py, nx * px));
            visible = visible & (dist <= pd);
            if (@as(MaskInt, @bitCast(visible)) == 0) break;
        }
        var bits: MaskInt = @bitCast(visible);
        while (bits != 0 and out_n < out_indices.len) {
            const lane: usize = @ctz(bits);
            out_indices[out_n] = @intCast(i + lane);
            out_n += 1;
            bits &= bits - 1;
        }
    }
    while (i < boxes.len and out_n < out_indices.len) : (i += 1) {
        const b = boxes[i];
        const b1 = b.position.add(b.size);
        var vis = true;
        for (planes) |pl| {
            const px = if (pl.normal.x >= 0) b.position.x else b1.x;
            const py = if (pl.normal.y >= 0) b.position.y else b1.y;
            const pz = if (pl.normal.z >= 0) b.position.z else b1.z;
            if (pl.normal.x * px + pl.normal.y * py + pl.normal.z * pz > pl.d) {
                vis = false;
                break;
            }
        }
        if (vis) {
            out_indices[out_n] = @intCast(i);
            out_n += 1;
        }
    }
    return out_indices[0..out_n];
}

inline fn quatToVec4(q: Quaternion) Vec4R {
    return .{ q.x, q.y, q.z, q.w };
}

inline fn vec4ToQuat(v: Vec4R) Quaternion {
    return .{ .x = v[0], .y = v[1], .z = v[2], .w = v[3] };
}

inline fn loadQuatSoa(ptr: [*]const Quaternion) struct { VecR, VecR, VecR, VecR, } {
    var qx: [vec3_lanes]Real = undefined;
    var qy: [vec3_lanes]Real = undefined;
    var qz: [vec3_lanes]Real = undefined;
    var qw: [vec3_lanes]Real = undefined;
    inline for (0..vec3_lanes) |k| {
        const q = ptr[k];
        qx[k] = q.x;
        qy[k] = q.y;
        qz[k] = q.z;
        qw[k] = q.w;
    }
    return .{ qx, qy, qz, qw };
}

inline fn storeQuatSoa(ptr: [*]Quaternion, qx: VecR, qy: VecR, qz: VecR, qw: VecR) void {
    const ax: [vec3_lanes]Real = qx;
    const ay: [vec3_lanes]Real = qy;
    const az: [vec3_lanes]Real = qz;
    const aw: [vec3_lanes]Real = qw;
    inline for (0..vec3_lanes) |k| {
        ptr[k] = .{ .x = ax[k], .y = ay[k], .z = az[k], .w = aw[k] };
    }
}

/// Normalizes `min(src.len, dst.len)` quaternions using SoA SIMD (`vec3_lanes` per iter).
/// Safe when `src.ptr == dst.ptr` (in-place); zero-length quaternions map to identity `(0, 0, 0, 1)`.
pub fn normalizeQuat(src: []const Quaternion, dst: []Quaternion) void {
    const n = @min(src.len, dst.len);
    const zero_v: VecR = @splat(0.0);
    const one_v: VecR = @splat(1.0);
    var i: usize = 0;
    while (i + vec3_lanes <= n) : (i += vec3_lanes) {
        const qx, const qy, const qz, const qw = loadQuatSoa(src.ptr + i);
        const l2 = @mulAdd(VecR, qw, qw, @mulAdd(VecR, qz, qz, @mulAdd(VecR, qy, qy, qx * qx)));
        const is_zero = l2 == zero_v;
        const safe_l2 = @select(Real, is_zero, one_v, l2);
        const inv = @select(Real, is_zero, zero_v, one_v / @sqrt(safe_l2));
        storeQuatSoa(dst.ptr + i, qx * inv, qy * inv, qz * inv, @select(Real, is_zero, one_v, qw * inv));
    }
    while (i < n) : (i += 1) {
        const q = src[i];
        const l2 = q.x * q.x + q.y * q.y + q.z * q.z + q.w * q.w;
        if (l2 == 0) {
            dst[i] = .{ .x = 0, .y = 0, .z = 0, .w = 1 };
        } else {
            const inv: Real = 1.0 / @sqrt(l2);
            dst[i] = .{ .x = q.x * inv, .y = q.y * inv, .z = q.z * inv, .w = q.w * inv };
        }
    }
}

/// Normalizes quaternions in-place.
pub inline fn normalizeQuatInPlace(quats: []Quaternion) void {
    normalizeQuat(quats, quats);
}

/// Shortest-path batch normalized-lerp (`nlerp`) over quaternion slices using SoA SIMD
/// (`vec3_lanes` per iter): ideal for animation pose blending where exact `slerp` trig is unnecessary.
pub fn nlerpQuat(a: []const Quaternion, b: []const Quaternion, weight: f64, dst: []Quaternion) void {
    const n = @min(@min(a.len, b.len), dst.len);
    const w: Real = @floatCast(weight);
    const wv: VecR = @splat(w);
    const zero_v: VecR = @splat(0.0);
    const one_v: VecR = @splat(1.0);
    var i: usize = 0;
    while (i + vec3_lanes <= n) : (i += vec3_lanes) {
        const ax, const ay, const az, const aw = loadQuatSoa(a.ptr + i);
        const bx, const by, const bz, const bw = loadQuatSoa(b.ptr + i);
        const dot_v = @mulAdd(VecR, aw, bw, @mulAdd(VecR, az, bz, @mulAdd(VecR, ay, by, ax * bx)));
        const flip = dot_v < zero_v;
        const bxf = @select(Real, flip, -bx, bx);
        const byf = @select(Real, flip, -by, by);
        const bzf = @select(Real, flip, -bz, bz);
        const bwf = @select(Real, flip, -bw, bw);
        const rx = @mulAdd(VecR, bxf - ax, wv, ax);
        const ry = @mulAdd(VecR, byf - ay, wv, ay);
        const rz = @mulAdd(VecR, bzf - az, wv, az);
        const rw = @mulAdd(VecR, bwf - aw, wv, aw);
        const l2 = @mulAdd(VecR, rw, rw, @mulAdd(VecR, rz, rz, @mulAdd(VecR, ry, ry, rx * rx)));
        const is_zero = l2 == zero_v;
        const safe_l2 = @select(Real, is_zero, one_v, l2);
        const inv = @select(Real, is_zero, zero_v, one_v / @sqrt(safe_l2));
        storeQuatSoa(dst.ptr + i, rx * inv, ry * inv, rz * inv, @select(Real, is_zero, one_v, rw * inv));
    }
    while (i < n) : (i += 1) {
        const av = quatToVec4(a[i]);
        var bv = quatToVec4(b[i]);
        if (@reduce(.Add, av * bv) < 0) bv = -bv;
        const r = @mulAdd(Vec4R, bv - av, @as(Vec4R, @splat(w)), av);
        const l2 = @reduce(.Add, r * r);
        dst[i] = if (l2 == 0) .{ .x = 0, .y = 0, .z = 0, .w = 1 } else vec4ToQuat(r * @as(Vec4R, @splat(1.0 / @sqrt(l2))));
    }
}

test "gdzig.simd batch Vector3 transform, rotation, normalize, AABB, Color, and Projection parity across odd lengths" {
    const xf: Transform3d = .{
        .basis = .{
            .x = .{ .x = 0.8660254, .y = -0.25, .z = 0.4330127 },
            .y = .{ .x = 0.5, .y = 0.4330127, .z = -0.75 },
            .z = .{ .x = 0.0, .y = 0.8660254, .z = 0.5 },
        },
        .origin = .{ .x = 12.5, .y = -3.25, .z = 7.75 },
    };
    const q = (Quaternion{ .x = 0.15, .y = -0.35, .z = 0.25, .w = 0.89 }).normalized();
    const proj: Projection = .{
        .x = .{ .x = 1.4, .y = 0.05, .z = -0.02, .w = 0.0 },
        .y = .{ .x = -0.03, .y = 1.8, .z = 0.04, .w = 0.0 },
        .z = .{ .x = 0.02, .y = -0.01, .z = -1.01, .w = -1.0 },
        .w = .{ .x = 0.5, .y = -0.25, .z = -0.2, .w = 1.0 },
    };

    try std.testing.expectEqual(@as(?Aabb, null), computeAabb3d(&.{}));

    var src_buf: [65]Vector3 = undefined;
    var b_buf: [65]Vector3 = undefined;
    var dst_buf: [65]Vector3 = undefined;
    var inplace_buf: [65]Vector3 = undefined;
    var dot_buf: [65]f64 = undefined;
    var col_a: [65]Color = undefined;
    var col_b: [65]Color = undefined;
    var col_dst: [65]Color = undefined;
    var v4_src: [65]Vector4 = undefined;
    var v4_dst: [65]Vector4 = undefined;

    for (0..65) |i| {
        const fi: Real = @floatFromInt(i);
        src_buf[i] = if (i == 0)
            .{ .x = 0, .y = 0, .z = 0 }
        else
            .{ .x = @sin(fi * 0.37) * 10.0, .y = @cos(fi * 0.23) * 5.0 - 2.0, .z = @sin(fi * 0.51 + 1.0) * 8.0 };
        b_buf[i] = .{ .x = fi * 0.25 - 4.0, .y = 1.5 - fi * 0.1, .z = fi * 0.125 };
        col_a[i] = .{ .r = @as(f32, @floatFromInt(i % 10)) * 0.1, .g = 0.25, .b = 0.75, .a = 0.9 };
        col_b[i] = .{ .r = 0.9, .g = 0.6, .b = 0.1, .a = 0.4 };
        v4_src[i] = .{ .x = src_buf[i].x, .y = src_buf[i].y, .z = src_buf[i].z, .w = 1.0 };
    }

    for ([_]usize{ 1, 2, 3, 7, 8, 9, 15, 16, 17, 65 }) |len| {
        const s = src_buf[0..len];
        const b = b_buf[0..len];
        const d = dst_buf[0..len];

        // transformPoints3d (out-of-place & in-place aliasing)
        transformPoints3d(xf, s, d);
        @memcpy(inplace_buf[0..len], s);
        transformPoints3dInPlace(xf, inplace_buf[0..len]);
        for (0..len) |k| {
            const ref = xf.mulVector3(s[k]);
            try std.testing.expect(d[k].isEqualApprox(ref));
            try std.testing.expect(inplace_buf[k].isEqualApprox(ref));
        }

        // transformDirections3d
        transformDirections3d(xf.basis, s, d);
        for (0..len) |k| {
            try std.testing.expect(d[k].isEqualApprox(xf.basis.mulVector3(s[k])));
        }

        // rotateVectors3d
        rotateVectors3d(q, s, d);
        for (0..len) |k| {
            try std.testing.expect(d[k].isEqualApprox(q.mulVector3(s[k])));
        }

        // add/sub/scale/scaleAdd/lerp/dot
        addVec3(s, b, d);
        for (0..len) |k| try std.testing.expect(d[k].isEqualApprox(s[k].add(b[k])));
        subVec3(s, b, d);
        for (0..len) |k| try std.testing.expect(d[k].isEqualApprox(s[k].sub(b[k])));
        scaleVec3(s, 2.5, d);
        for (0..len) |k| try std.testing.expect(d[k].isEqualApprox(s[k].mulFloat(2.5)));
        scaleAddVec3(s, b, -0.75, d);
        for (0..len) |k| try std.testing.expect(d[k].isEqualApprox(s[k].add(b[k].mulFloat(-0.75))));
        lerpVec3(s, b, 0.35, d);
        for (0..len) |k| try std.testing.expect(d[k].isEqualApprox(s[k].lerp(b[k], 0.35)));
        dotVec3(s, b, dot_buf[0..len]);
        for (0..len) |k| try std.testing.expectApproxEqAbs(s[k].dot(b[k]), dot_buf[k], 1e-4);

        // normalizeVec3 (including zero vector at index 0)
        normalizeVec3(s, d);
        try std.testing.expect(d[0].eql(.{ .x = 0, .y = 0, .z = 0 }));
        for (1..len) |k| {
            try std.testing.expect(d[k].isEqualApprox(s[k].normalized()));
        }

        // computeAabb3d
        var mn = s[0];
        var mx = s[0];
        for (s[1..]) |p| {
            mn = mn.min(p);
            mx = mx.max(p);
        }
        const got_box = computeAabb3d(s).?;
        try std.testing.expect(got_box.position.isEqualApprox(mn));
        try std.testing.expect(got_box.size.isEqualApprox(mx.sub(mn)));

        // Color, Vector4 & Projection batches (including addVec4/lerpVec4 + in-place aliasing)
        lerpColor(col_a[0..len], col_b[0..len], 0.4, col_dst[0..len]);
        for (0..len) |k| try std.testing.expect(col_dst[k].isEqualApprox(col_a[k].lerp(col_b[k], 0.4)));
        mulColor(col_a[0..len], col_b[0..len], col_dst[0..len]);
        for (0..len) |k| try std.testing.expect(col_dst[k].isEqualApprox(col_a[k].mul(col_b[k])));

        var v4_b: [65]Vector4 = undefined;
        for (0..len) |k| v4_b[k] = .{ .x = b[k].x, .y = b[k].y, .z = b[k].z, .w = 0.5 };
        addVec4(v4_src[0..len], v4_b[0..len], v4_dst[0..len]);
        for (0..len) |k| try std.testing.expect(v4_dst[k].isEqualApprox(v4_src[k].add(v4_b[k])));
        lerpVec4(v4_src[0..len], v4_b[0..len], 0.35, v4_dst[0..len]);
        for (0..len) |k| try std.testing.expect(v4_dst[k].isEqualApprox(v4_src[k].lerp(v4_b[k], 0.35)));
        var v4_inplace: [65]Vector4 = undefined;
        @memcpy(v4_inplace[0..len], v4_src[0..len]);
        lerpVec4(v4_inplace[0..len], v4_b[0..len], 0.35, v4_inplace[0..len]);
        for (0..len) |k| try std.testing.expect(v4_inplace[k].isEqualApprox(v4_dst[k]));

        transformVec4Projection(proj, v4_src[0..len], v4_dst[0..len]);
        for (0..len) |k| {
            const p = v4_src[k];
            const ref = Vector4{
                .x = proj.x.x * p.x + proj.y.x * p.y + proj.z.x * p.z + proj.w.x * p.w,
                .y = proj.x.y * p.x + proj.y.y * p.y + proj.z.y * p.z + proj.w.y * p.w,
                .z = proj.x.z * p.x + proj.y.z * p.y + proj.z.z * p.z + proj.w.z * p.w,
                .w = proj.x.w * p.x + proj.y.w * p.y + proj.z.w * p.z + proj.w.w * p.w,
            };
            try std.testing.expect(v4_dst[k].isEqualApprox(ref));
        }
    }

    // Verify dotVec3 SIMD main-lane and scalar tail-lane produce bit-for-bit identical results.
    const sym_a: [9]Vector3 = @splat(.{ .x = 1.25e6, .y = -3.75e6, .z = 2.5e6 });
    const sym_b: [9]Vector3 = @splat(.{ .x = 4.125e6, .y = 1.875e6, .z = -0.625e6 });
    var sym_out: [9]f64 = undefined;
    dotVec3(&sym_a, &sym_b, &sym_out);
    for (1..9) |k| {
        try std.testing.expectEqual(sym_out[0], sym_out[k]);
    }
}

test "gdzig.simd batch Vector2, Transform2d, Rect2, and f32 SIMD parity across odd lengths" {
    const xf2: Transform2d = .{
        .x = .{ .x = 0.8660254, .y = 0.5 },
        .y = .{ .x = -0.5, .y = 0.8660254 },
        .origin = .{ .x = 14.25, .y = -6.5 },
    };
    try std.testing.expectEqual(@as(?Rect2, null), computeRect2(&.{}));
    try std.testing.expectEqual(@as(?MinMaxF32, null), minMaxF32(&.{}));

    var p2_a: [65]Vector2 = undefined;
    var p2_b: [65]Vector2 = undefined;
    var p2_dst: [65]Vector2 = undefined;
    var p2_in: [65]Vector2 = undefined;
    var d2_out: [65]f64 = undefined;
    var f_a: [65]f32 = undefined;
    var f_b: [65]f32 = undefined;
    var f_dst: [65]f32 = undefined;

    for (0..65) |i| {
        const fi: Real = @floatFromInt(i);
        p2_a[i] = if (i == 0) .{ .x = 0, .y = 0 } else .{ .x = @sin(fi * 0.41) * 9.0, .y = @cos(fi * 0.29) * 7.0 - 1.5 };
        p2_b[i] = .{ .x = fi * 0.2 - 3.0, .y = 2.0 - fi * 0.15 };
        f_a[i] = @as(f32, @floatFromInt(i)) * 0.25 - 5.0;
        f_b[i] = 3.5 - @as(f32, @floatFromInt(i % 7));
    }

    for ([_]usize{ 1, 3, 7, 8, 9, 15, 16, 17, 65 }) |len| {
        const a2 = p2_a[0..len];
        const b2 = p2_b[0..len];
        const dst2 = p2_dst[0..len];

        transformPoints2d(xf2, a2, dst2);
        @memcpy(p2_in[0..len], a2);
        transformPoints2dInPlace(xf2, p2_in[0..len]);
        for (0..len) |k| {
            const ref = xf2.mulVector2(a2[k]);
            try std.testing.expect(dst2[k].isEqualApprox(ref));
            try std.testing.expect(p2_in[k].isEqualApprox(ref));
        }

        transformDirections2d(xf2, a2, dst2);
        for (0..len) |k| try std.testing.expect(dst2[k].isEqualApprox(xf2.basisXform(a2[k])));

        addVec2(a2, b2, dst2);
        for (0..len) |k| try std.testing.expect(dst2[k].isEqualApprox(a2[k].add(b2[k])));
        subVec2(a2, b2, dst2);
        for (0..len) |k| try std.testing.expect(dst2[k].isEqualApprox(a2[k].sub(b2[k])));
        scaleVec2(a2, 2.25, dst2);
        for (0..len) |k| try std.testing.expect(dst2[k].isEqualApprox(a2[k].mulFloat(2.25)));
        scaleAddVec2(a2, b2, -0.5, dst2);
        for (0..len) |k| try std.testing.expect(dst2[k].isEqualApprox(a2[k].add(b2[k].mulFloat(-0.5))));
        lerpVec2(a2, b2, 0.3, dst2);
        for (0..len) |k| try std.testing.expect(dst2[k].isEqualApprox(a2[k].lerp(b2[k], 0.3)));
        dotVec2(a2, b2, d2_out[0..len]);
        for (0..len) |k| try std.testing.expectApproxEqAbs(a2[k].dot(b2[k]), d2_out[k], 1e-4);

        normalizeVec2(a2, dst2);
        try std.testing.expect(dst2[0].eql(.{ .x = 0, .y = 0 }));
        for (1..len) |k| try std.testing.expect(dst2[k].isEqualApprox(a2[k].normalized()));

        var mn2 = a2[0];
        var mx2 = a2[0];
        for (a2[1..]) |p| {
            mn2 = mn2.min(p);
            mx2 = mx2.max(p);
        }
        const rect = computeRect2(a2).?;
        try std.testing.expect(rect.position.isEqualApprox(mn2));
        try std.testing.expect(rect.size.isEqualApprox(mx2.sub(mn2)));

        // f32 batch SIMD parity
        var ref_sum: f64 = 0.0;
        var ref_mn: f32 = f_a[0];
        var ref_mx: f32 = f_a[0];
        for (f_a[0..len]) |v| {
            ref_sum += v;
            ref_mn = @min(ref_mn, v);
            ref_mx = @max(ref_mx, v);
        }
        try std.testing.expectApproxEqAbs(ref_sum, sumF32(f_a[0..len]), 1e-3);
        const mm = minMaxF32(f_a[0..len]).?;
        try std.testing.expectEqual(ref_mn, mm.min);
        try std.testing.expectEqual(ref_mx, mm.max);

        scaleAddF32(f_a[0..len], f_b[0..len], 1.5, f_dst[0..len]);
        for (0..len) |k| try std.testing.expectApproxEqAbs(f_a[k] + f_b[k] * 1.5, f_dst[k], 1e-5);
        lerpF32(f_a[0..len], f_b[0..len], 0.25, f_dst[0..len]);
        for (0..len) |k| try std.testing.expectApproxEqAbs(f_a[k] + (f_b[k] - f_a[k]) * 0.25, f_dst[k], 1e-5);
        clampF32(f_a[0..len], -2.0, 4.0, f_dst[0..len]);
        for (0..len) |k| {
            const ref_c: f32 = if (f_a[k] < -2.0) -2.0 else if (f_a[k] > 4.0) 4.0 else f_a[k];
            try std.testing.expectEqual(ref_c, f_dst[k]);
        }
    }
}

test "inline_math spatial, transform, quaternion, and color operations across single and double precision builds" {
    const Vector2i = builtin.Vector2i;
    const Vector3i = builtin.Vector3i;
    const Rect2i = builtin.Rect2i;

    // Aabb operations (zero-FFI compile & semantic check in single & double)
    const box_a: Aabb = .{ .position = .{ .x = 1, .y = 2, .z = 3 }, .size = .{ .x = 4, .y = 6, .z = 2 } };
    const box_b: Aabb = .{ .position = .{ .x = 2, .y = 3, .z = 3.5 }, .size = .{ .x = 1, .y = 2, .z = 1 } };
    try std.testing.expect(box_a.hasSurface());
    try std.testing.expect(!(Aabb{ .position = .{ .x = 0, .y = 0, .z = 0 }, .size = .{ .x = 0, .y = 0, .z = 0 } }).hasSurface());
    try std.testing.expect(box_a.intersects(box_b));
    try std.testing.expect(box_a.encloses(box_b));
    try std.testing.expect(!box_b.encloses(box_a));
    try std.testing.expect(box_a.intersection(box_b).isEqualApprox(box_b));
    try std.testing.expect(box_a.merge(box_b).isEqualApprox(box_a));
    const expanded = box_a.expand(.{ .x = -1, .y = 10, .z = 4 });
    try std.testing.expect(expanded.position.isEqualApprox(.{ .x = -1, .y = 2, .z = 3 }));
    try std.testing.expect(expanded.size.isEqualApprox(.{ .x = 6, .y = 8, .z = 2 }));
    try std.testing.expect(box_a.grow(0.5).size.isEqualApprox(.{ .x = 5, .y = 7, .z = 3 }));
    try std.testing.expect(box_a.getSupport(.{ .x = 1, .y = -1, .z = 1 }).isEqualApprox(.{ .x = 5, .y = 2, .z = 5 }));
    try std.testing.expect(box_a.getEndpoint(0).isEqualApprox(.{ .x = 1, .y = 2, .z = 3 }));
    try std.testing.expect(box_a.getEndpoint(7).isEqualApprox(.{ .x = 5, .y = 8, .z = 5 }));
    try std.testing.expect(box_a.getEndpoint(9).isEqualApprox(.{ .x = 0, .y = 0, .z = 0 }));
    try std.testing.expectEqual(@as(i64, 1), box_a.getLongestAxisIndex());
    try std.testing.expectEqual(@as(i64, 2), box_a.getShortestAxisIndex());

    // Transform3d ctors + Aabb/Vector3 inverse-transform operators
    const xf3 = Transform3d.initXAxisYAxisZAxisOrigin(
        .{ .x = 0, .y = 1, .z = 0 },
        .{ .x = -1, .y = 0, .z = 0 },
        .{ .x = 0, .y = 0, .z = 1 },
        .{ .x = 5, .y = -2, .z = 3 },
    );
    const proj3 = Projection.fromTransform3d(xf3);
    try std.testing.expect(Transform3d.fromProjection(proj3).isEqualApprox(xf3));
    const xf_box = xf3.mulAabb(box_a);
    try std.testing.expect(xf_box.mulTransform3d(xf3).isEqualApprox(box_a));
    const p3: Vector3 = .{ .x = 2, .y = 3, .z = 4 };
    try std.testing.expect(xf3.basis.mulVector3(p3).mulBasis(xf3.basis).isEqualApprox(p3));
    try std.testing.expect(xf3.mulVector3(p3).mulTransform3d(xf3).isEqualApprox(p3));
    const q = Quaternion.initAxisAngle(.{ .x = 0, .y = 1, .z = 0 }, 0.8);
    try std.testing.expect(q.mulVector3(p3).mulQuaternion(q).isEqualApprox(p3));
    try std.testing.expectApproxEqAbs(0.8, q.angleTo(.{ .x = 0, .y = 0, .z = 0, .w = 1 }), 1e-4);
    try std.testing.expect(q.slerp(q, 0.5).isEqualApprox(q));

    // Rect2 / Rect2i / Transform2d operations
    const r2a: Rect2 = .{ .position = .{ .x = 1, .y = 2 }, .size = .{ .x = 6, .y = 4 } };
    const r2b: Rect2 = .{ .position = .{ .x = 7, .y = 2 }, .size = .{ .x = 3, .y = 4 } };
    try std.testing.expect(!r2a.intersects(r2b, .{}));
    try std.testing.expect(r2a.intersects(r2b, .{ .include_borders = true }));
    try std.testing.expect(r2a.encloses(.{ .position = .{ .x = 2, .y = 3 }, .size = .{ .x = 2, .y = 1 } }));
    try std.testing.expect(r2a.growSide(2, 3.0).size.isEqualApprox(.{ .x = 9, .y = 4 }));
    try std.testing.expect(r2a.growIndividual(1, 2, 3, 4).size.isEqualApprox(.{ .x = 10, .y = 10 }));
    try std.testing.expect(r2a.getSupport(.{ .x = 1, .y = -1 }).isEqualApprox(.{ .x = 7, .y = 2 }));
    const xf2 = Transform2d.initRotationPosition(0.5, .{ .x = 3, .y = -2 }).rotated(0.25).rotatedLocal(-0.25);
    try std.testing.expectApproxEqAbs(0.5, xf2.getRotation(), 1e-4);
    try std.testing.expect(xf2.getScale().isEqualApprox(.{ .x = 1, .y = 1 }));
    const p2: Vector2 = .{ .x = 4, .y = -1 };
    try std.testing.expect(xf2.mulVector2(p2).mulTransform2d(xf2).isEqualApprox(p2));
    const xr2 = xf2.mulRect2(r2a);
    try std.testing.expect(xr2.mulTransform2d(xf2).encloses(r2a.grow(-1e-3)));

    const ri_a: Rect2i = .{ .position = .{ .x = 1, .y = 2 }, .size = .{ .x = 6, .y = 4 } };
    const ri_b: Rect2i = .{ .position = .{ .x = 2, .y = 3 }, .size = .{ .x = 2, .y = 2 } };
    try std.testing.expect(ri_a.intersects(ri_b));
    try std.testing.expect(ri_a.encloses(ri_b));
    try std.testing.expect(ri_a.intersection(ri_b).eql(ri_b));
    try std.testing.expect(ri_a.merge(ri_b).eql(ri_a));
    try std.testing.expect(ri_a.expand(.{ .x = 10, .y = 2 }).size.x == 9);
    try std.testing.expect(ri_a.grow(1).size.x == 8);
    try std.testing.expect(ri_a.growSide(0, 2).position.x == -1);
    try std.testing.expect(ri_a.growIndividual(1, 2, 3, 4).size.y == 10);

    // Vector2 / 2i / 3 / 3i / 4 tie-breaking minAxisIndex / maxAxisIndex, minf/maxf, bounce/reflect, fromAngle, inverse, sign
    try std.testing.expectEqual(@as(i64, 1), (Vector2{ .x = 1, .y = 1 }).minAxisIndex());
    try std.testing.expectEqual(@as(i64, 0), (Vector2{ .x = 1, .y = 1 }).maxAxisIndex());
    try std.testing.expectEqual(@as(i64, 1), (Vector2i{ .x = 1, .y = 1 }).minAxisIndex());
    try std.testing.expectEqual(@as(i64, 0), (Vector2i{ .x = 1, .y = 1 }).maxAxisIndex());
    try std.testing.expectEqual(@as(i64, 2), (Vector3{ .x = 1, .y = 1, .z = 1 }).minAxisIndex());
    try std.testing.expectEqual(@as(i64, 0), (Vector3{ .x = 1, .y = 1, .z = 1 }).maxAxisIndex());
    try std.testing.expectEqual(@as(i64, 2), (Vector3i{ .x = 1, .y = 1, .z = 1 }).minAxisIndex());
    try std.testing.expectEqual(@as(i64, 0), (Vector3i{ .x = 1, .y = 1, .z = 1 }).maxAxisIndex());
    try std.testing.expectEqual(@as(i64, 3), (Vector4{ .x = 1, .y = 1, .z = 1, .w = 1 }).minAxisIndex());
    try std.testing.expectEqual(@as(i64, 0), (Vector4{ .x = 1, .y = 1, .z = 1, .w = 1 }).maxAxisIndex());
    try std.testing.expectEqual(@as(i64, 2), (Vector4{ .x = 1, .y = 1, .z = 1, .w = 2 }).minAxisIndex());

    try std.testing.expect((Vector2{ .x = 3, .y = -2 }).minf(0.0).isEqualApprox(.{ .x = 0, .y = -2 }));
    try std.testing.expect((Vector2{ .x = 3, .y = -2 }).maxf(0.0).isEqualApprox(.{ .x = 3, .y = 0 }));
    try std.testing.expect((Vector2{ .x = 2, .y = 4 }).inverse().isEqualApprox(.{ .x = 0.5, .y = 0.25 }));
    try std.testing.expect(Vector2.fromAngle(0.0).isEqualApprox(.{ .x = 1, .y = 0 }));
    try std.testing.expect((Vector2{ .x = 1, .y = -1 }).bounce(.{ .x = 0, .y = 1 }).isEqualApprox(.{ .x = 1, .y = 1 }));
    try std.testing.expect((Vector2{ .x = 1, .y = -1 }).reflect(.{ .x = 1, .y = 0 }).isEqualApprox(.{ .x = 1, .y = 1 }));
    try std.testing.expectApproxEqAbs(1.0, (Vector2{ .x = 3, .y = 4 }).limitLength(.{}).length(), 1e-5);

    try std.testing.expect((Vector3{ .x = 3, .y = -2, .z = 1 }).minf(0.0).isEqualApprox(.{ .x = 0, .y = -2, .z = 0 }));
    try std.testing.expect((Vector3{ .x = 3, .y = -2, .z = 1 }).maxf(0.0).isEqualApprox(.{ .x = 3, .y = 0, .z = 1 }));
    try std.testing.expect((Vector3{ .x = 1, .y = -1, .z = 0 }).bounce(.{ .x = 0, .y = 1, .z = 0 }).isEqualApprox(.{ .x = 1, .y = 1, .z = 0 }));
    try std.testing.expect((Vector3{ .x = 1, .y = -1, .z = 0 }).reflect(.{ .x = 1, .y = 0, .z = 0 }).isEqualApprox(.{ .x = 1, .y = 1, .z = 0 }));
    try std.testing.expectApproxEqAbs(2.0, (Vector3{ .x = 3, .y = 4, .z = 0 }).limitLength(.{ .length = 2.0 }).length(), 1e-5);

    try std.testing.expect((Vector4{ .x = 3, .y = -2, .z = 0, .w = 5 }).minf(1.0).isEqualApprox(.{ .x = 1, .y = -2, .z = 0, .w = 1 }));
    try std.testing.expect((Vector4{ .x = 3, .y = -2, .z = 0, .w = 5 }).maxf(1.0).isEqualApprox(.{ .x = 3, .y = 1, .z = 1, .w = 5 }));
    try std.testing.expect((Vector4{ .x = -2, .y = 0, .z = 3, .w = -0.5 }).sign().isEqualApprox(.{ .x = -1, .y = 0, .z = 1, .w = -1 }));

    // Color.fromRgba8 bit-exact / 255.0f parity on tricky integer channels (3, 6, 7, 12)
    const c_exact = Color.fromRgba8(3, 6, 7, .{ .a8 = 12 });
    try std.testing.expectEqual(@as(f32, 3.0) / 255.0, c_exact.r);
    try std.testing.expectEqual(@as(f32, 6.0) / 255.0, c_exact.g);
    try std.testing.expectEqual(@as(f32, 7.0) / 255.0, c_exact.b);
    try std.testing.expectEqual(@as(f32, 12.0) / 255.0, c_exact.a);
}

test "inline_math rotations and planes, batch AABB culling, and quaternion SIMD parity across single and double builds" {
    // Basis / Quaternion / Transform3d operations
    const axis: Vector3 = .{ .x = 0, .y = 1, .z = 0 };
    const b_rot = Basis.initAxisAngle(axis, 0.7);
    try std.testing.expect(b_rot.isOrthonormal());
    try std.testing.expect(b_rot.getScale().isEqualApprox(.{ .x = 1, .y = 1, .z = 1 }));
    const b_scaled = b_rot.scaledLocal(.{ .x = 2, .y = 3, .z = 4 });
    try std.testing.expect(b_scaled.getScale().isEqualApprox(.{ .x = 2, .y = 3, .z = 4 }));
    try std.testing.expect(b_scaled.orthonormalized().isOrthonormal());
    const b_rot2 = b_rot.rotated(axis, 0.3);
    const q_from_b = Quaternion.fromBasis(b_rot2);
    const q_ref = Quaternion.initAxisAngle(axis, 1.0);
    try std.testing.expect(q_from_b.isEqualApprox(q_ref) or q_from_b.isEqualApprox(q_ref.negate()));
    try std.testing.expectApproxEqAbs(1.0, q_ref.getAngle(), 1e-4);
    try std.testing.expect(q_ref.getAxis().isEqualApprox(axis));
    try std.testing.expect(q_ref.slerpni(q_ref, 0.5).isEqualApprox(q_ref));
    // Exercise all 4 Shepperd branches in Basis.getRotationQuaternion()
    for ([_]struct { ax: Vector3, ang: f64, }{
        .{ .ax = .{ .x = 1, .y = 0, .z = 0 }, .ang = 3.0 },
        .{ .ax = .{ .x = 0, .y = 1, .z = 0 }, .ang = 3.0 },
        .{ .ax = .{ .x = 0, .y = 0, .z = 1 }, .ang = 3.0 },
        .{ .ax = (Vector3{ .x = 1, .y = 2, .z = 3 }).normalized(), .ang = 0.5 },
    }) |tc| {
        const bm = Basis.initAxisAngle(tc.ax, tc.ang);
        const qm = bm.getRotationQuaternion();
        const rebuilt = Basis.fromQuaternion(qm);
        try std.testing.expect(rebuilt.isEqualApprox(bm));
    }

    const xf = (Transform3d{ .basis = b_scaled, .origin = .{ .x = 3, .y = -2, .z = 5 } }).orthonormalized();
    try std.testing.expect(xf.basis.isOrthonormal());
    const xf_r = xf.rotated(axis, 0.25).rotatedLocal(axis, -0.25);
    try std.testing.expect(xf_r.basis.isOrthonormal());

    // Plane / Aabb / Vector3 / Vector2 / Color operations
    const pl = Plane.initPoint1Point2Point3(.{ .x = 0, .y = 2, .z = 0 }, .{ .x = 1, .y = 2, .z = 0 }, .{ .x = 0, .y = 2, .z = 1 });
    try std.testing.expect(pl.hasPoint(.{ .x = 5, .y = 2, .z = -3 }, .{}));
    try std.testing.expect(!pl.hasPoint(.{ .x = 0, .y = 4, .z = 0 }, .{}));
    const pl_xf = xf.mulPlane(pl);
    try std.testing.expect(pl_xf.mulTransform3d(xf).isEqualApprox(pl) or pl_xf.mulTransform3d(xf).negate().isEqualApprox(pl));

    const box: Aabb = .{ .position = .{ .x = 0, .y = 1, .z = 0 }, .size = .{ .x = 2, .y = 4, .z = 6 } };
    try std.testing.expect(box.intersectsPlane(pl));
    try std.testing.expect(box.getLongestAxis().eql(.{ .x = 0, .y = 0, .z = 1 }));
    try std.testing.expectApproxEqAbs(6.0, box.getLongestAxisSize(), 1e-5);
    try std.testing.expect(box.getShortestAxis().eql(.{ .x = 1, .y = 0, .z = 0 }));
    try std.testing.expectApproxEqAbs(2.0, box.getShortestAxisSize(), 1e-5);

    const v3a: Vector3 = .{ .x = 1, .y = 0, .z = 0 };
    const v3b: Vector3 = .{ .x = 0, .y = 0, .z = -1 };
    try std.testing.expect(v3a.rotated(axis, std.math.pi * 0.5).isEqualApprox(v3b));
    try std.testing.expectApproxEqAbs(std.math.pi * 0.5, v3a.angleTo(v3b), 1e-5);
    try std.testing.expectApproxEqAbs(std.math.pi * 0.5, v3a.signedAngleTo(v3b, axis), 1e-5);
    try std.testing.expect(v3a.outer(v3b).x.isEqualApprox(v3b));

    const v2a: Vector2 = .{ .x = 1, .y = 0 };
    const v2b: Vector2 = .{ .x = 0, .y = 1 };
    try std.testing.expectApproxEqAbs(std.math.pi * 0.5, v2a.angleTo(v2b), 1e-5);
    try std.testing.expectApproxEqAbs(std.math.pi * 0.25, (Vector2{ .x = 0, .y = 0 }).angleToPoint(.{ .x = 2, .y = 2 }), 1e-5);

    const srgb: Color = .{ .r = 0.02, .g = 0.5, .b = 0.85, .a = 0.7 };
    const lin = srgb.srgbToLinear();
    try std.testing.expect(lin.linearToSrgb().isEqualApprox(srgb));

    // Batch AABB overlap, frustum plane culling, and quaternion SIMD across odd lengths
    var boxes: [65]Aabb = undefined;
    var quats_a: [65]Quaternion = undefined;
    var quats_b: [65]Quaternion = undefined;
    var quats_dst: [65]Quaternion = undefined;
    for (0..65) |i| {
        const fi: Real = @floatFromInt(i);
        boxes[i] = .{
            .position = .{ .x = fi * 2.0 - 40.0, .y = -1.0, .z = @sin(fi * 0.3) * 20.0 },
            .size = .{ .x = 3.0, .y = 3.0, .z = 3.0 },
        };
        quats_a[i] = if (i == 0)
            .{ .x = 0, .y = 0, .z = 0, .w = 0 }
        else
            .{ .x = @sin(fi * 0.2), .y = @cos(fi * 0.3), .z = @sin(fi * 0.5), .w = 1.5 };
        quats_b[i] = (Quaternion{ .x = -0.2, .y = 0.4, .z = 0.1, .w = 0.85 }).normalized();
    }
    const query: Aabb = .{ .position = .{ .x = -12.0, .y = -5.0, .z = -10.0 }, .size = .{ .x = 24.0, .y = 10.0, .z = 20.0 } };
    const frustum = [_]Plane{
        .{ .normal = .{ .x = 1, .y = 0, .z = 0 }, .d = 12.0 },
        .{ .normal = .{ .x = -1, .y = 0, .z = 0 }, .d = 12.0 },
        .{ .normal = .{ .x = 0, .y = 0, .z = 1 }, .d = 10.0 },
        .{ .normal = .{ .x = 0, .y = 0, .z = -1 }, .d = 10.0 },
    };

    var hit_buf: [65]u32 = undefined;
    var vis_buf: [65]u32 = undefined;
    for ([_]usize{ 1, 3, 7, 8, 9, 17, 65 }) |len| {
        const hits = intersectAabbs3d(query, boxes[0..len], &hit_buf);
        var exp_hits: usize = 0;
        for (0..len) |k| {
            if (boxes[k].intersects(query)) {
                try std.testing.expectEqual(@as(u32, @intCast(k)), hits[exp_hits]);
                exp_hits += 1;
            }
        }
        try std.testing.expectEqual(exp_hits, hits.len);

        const vis = cullAabbsByPlanes(&frustum, boxes[0..len], &vis_buf);
        var exp_vis: usize = 0;
        for (0..len) |k| {
            const b = boxes[k];
            const b1 = b.position.add(b.size);
            var ok = true;
            for (frustum) |fp| {
                const px = if (fp.normal.x >= 0) b.position.x else b1.x;
                const py = if (fp.normal.y >= 0) b.position.y else b1.y;
                const pz = if (fp.normal.z >= 0) b.position.z else b1.z;
                if (fp.normal.x * px + fp.normal.y * py + fp.normal.z * pz > fp.d) {
                    ok = false;
                    break;
                }
            }
            if (ok) {
                try std.testing.expectEqual(@as(u32, @intCast(k)), vis[exp_vis]);
                exp_vis += 1;
            }
        }
        try std.testing.expectEqual(exp_vis, vis.len);

        normalizeQuat(quats_a[0..len], quats_dst[0..len]);
        try std.testing.expect(quats_dst[0].eql(.{ .x = 0, .y = 0, .z = 0, .w = 1 }));
        for (1..len) |k| try std.testing.expect(quats_dst[k].isEqualApprox(quats_a[k].normalized()));

        nlerpQuat(quats_dst[0..len], quats_b[0..len], 0.35, quats_dst[0..len]);
        for (0..len) |k| try std.testing.expect(quats_dst[k].isNormalized());
    }
}


const std = @import("std");

const builtin = @import("builtin.zig");
const Aabb = builtin.Aabb;
const Basis = builtin.Basis;
const Color = builtin.Color;
const PackedColorArray = builtin.PackedColorArray;
const PackedFloat32Array = builtin.PackedFloat32Array;
const PackedVector2Array = builtin.PackedVector2Array;
const PackedVector3Array = builtin.PackedVector3Array;
const PackedVector4Array = builtin.PackedVector4Array;
const Plane = builtin.Plane;
const Projection = builtin.Projection;
const Quaternion = builtin.Quaternion;
const Rect2 = builtin.Rect2;
const Transform2d = builtin.Transform2d;
const Transform3d = builtin.Transform3d;
const Vector2 = builtin.Vector2;
const Vector3 = builtin.Vector3;
const Vector4 = builtin.Vector4;
