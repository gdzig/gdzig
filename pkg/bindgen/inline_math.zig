//! Pure-Zig inline codegen bodies for Godot POD math builtins (`Vector2/2i/3/3i/4/4i`,
//! `Color`, `Quaternion`, `Basis`, `Transform2d`, `Transform3d`, `Rect2/2i`, `Aabb`, `Plane`,
//! `Projection`), `StringName` equality, POD `copy` constructors, and `gdzig.math.*` scalar utilities.
//!
//! Eliminates cross-DLL FFI pointer calls (`variantGetPtrOperatorEvaluator`,
//! `variantGetPtrBuiltinMethod`, `variantGetPtrConstructor`, `variantGetPtrUtilityFunction`)
//! and lazy non-atomic `var *_ptr` caches while matching Godot 4.8 C++ semantics verbatim
//! across both `single` (`f32`) and `double` (`f64`) precision builds.

/// Returns a pure-Zig inline body for POD `copy` and value-conversion constructors,
/// or `null` to fall back to `can_init_directly` / FFI.
pub fn constructorBody(builtin_name: []const u8, ctor_name: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, ctor_name, "copy")) {
        inline for (.{
            "Vector2", "Vector2i",    "Vector3",     "Vector3i",
            "Vector4", "Vector4i",    "Color",       "Quaternion",
            "Rect2",   "Rect2i",      "Plane",       "Aabb",
            "Basis",   "Transform2d", "Transform3d", "Projection",
            "Rid",
        }) |pod| {
            if (std.mem.eql(u8, builtin_name, pod)) return "return p_from;";
        }
        return null;
    }
    if (std.mem.eql(u8, builtin_name, "Vector2") and std.mem.eql(u8, ctor_name, "fromVector2i")) {
        return "return .{ .x = @floatFromInt(p_from.x), .y = @floatFromInt(p_from.y) };";
    }
    if (std.mem.eql(u8, builtin_name, "Vector3") and std.mem.eql(u8, ctor_name, "fromVector3i")) {
        return "return .{ .x = @floatFromInt(p_from.x), .y = @floatFromInt(p_from.y), .z = @floatFromInt(p_from.z) };";
    }
    if (std.mem.eql(u8, builtin_name, "Vector4") and std.mem.eql(u8, ctor_name, "fromVector4i")) {
        return "return .{ .x = @floatFromInt(p_from.x), .y = @floatFromInt(p_from.y), .z = @floatFromInt(p_from.z), .w = @floatFromInt(p_from.w) };";
    }
    if (std.mem.eql(u8, builtin_name, "Vector2i") and std.mem.eql(u8, ctor_name, "fromVector2")) {
        return "return .{ .x = @intFromFloat(p_from.x), .y = @intFromFloat(p_from.y) };";
    }
    if (std.mem.eql(u8, builtin_name, "Vector3i") and std.mem.eql(u8, ctor_name, "fromVector3")) {
        return "return .{ .x = @intFromFloat(p_from.x), .y = @intFromFloat(p_from.y), .z = @intFromFloat(p_from.z) };";
    }
    if (std.mem.eql(u8, builtin_name, "Vector4i") and std.mem.eql(u8, ctor_name, "fromVector4")) {
        return "return .{ .x = @intFromFloat(p_from.x), .y = @intFromFloat(p_from.y), .z = @intFromFloat(p_from.z), .w = @intFromFloat(p_from.w) };";
    }
    if (std.mem.eql(u8, builtin_name, "Rect2")) {
        if (std.mem.eql(u8, ctor_name, "fromRect2i")) {
            return "return .{ .position = Vector2.fromVector2i(p_from.position), .size = Vector2.fromVector2i(p_from.size) };";
        }
    }
    if (std.mem.eql(u8, builtin_name, "Rect2i")) {
        if (std.mem.eql(u8, ctor_name, "fromRect2")) {
            return "return .{ .position = Vector2i.fromVector2(p_from.position), .size = Vector2i.fromVector2(p_from.size) };";
        }
    }
    if (std.mem.eql(u8, builtin_name, "Color")) {
        if (std.mem.eql(u8, ctor_name, "initRGB")) {
            return "return .{ .r = @floatCast(p_r), .g = @floatCast(p_g), .b = @floatCast(p_b), .a = 1.0 };";
        }
        if (std.mem.eql(u8, ctor_name, "fromColorAlpha")) {
            return "return .{ .r = p_from.r, .g = p_from.g, .b = p_from.b, .a = @floatCast(p_alpha) };";
        }
    }
    if (std.mem.eql(u8, builtin_name, "Plane")) {
        if (std.mem.eql(u8, ctor_name, "initNormal")) {
            return "return .{ .normal = p_normal, .d = 0 };";
        }
        if (std.mem.eql(u8, ctor_name, "initNormalPoint")) {
            return "const R = @TypeOf(p_normal.x);\nreturn .{ .normal = p_normal, .d = @as(R, @floatCast(p_normal.dot(p_point))) };";
        }
        if (std.mem.eql(u8, ctor_name, "initABCD")) {
            return "const R = @TypeOf(Vector3.zero.x);\nreturn .{ .normal = .{ .x = @as(R, @floatCast(p_a)), .y = @as(R, @floatCast(p_b)), .z = @as(R, @floatCast(p_c)) }, .d = @as(R, @floatCast(p_d)) };";
        }
        if (std.mem.eql(u8, ctor_name, "initPoint1Point2Point3")) {
            return
            \\const n = p_point1.sub(p_point3).cross(p_point1.sub(p_point2)).normalized();
            \\return .{ .normal = n, .d = @floatCast(n.dot(p_point1)) };
            ;
        }
    }
    if (std.mem.eql(u8, builtin_name, "Basis") and std.mem.eql(u8, ctor_name, "initAxisAngle")) {
        return
        \\const R = @TypeOf(p_axis.x);
        \\const ax2 = p_axis.x * p_axis.x;
        \\const ay2 = p_axis.y * p_axis.y;
        \\const az2 = p_axis.z * p_axis.z;
        \\const co: R = @floatCast(@cos(p_angle));
        \\const si: R = @floatCast(@sin(p_angle));
        \\const t: R = 1.0 - co;
        \\const xyt = p_axis.x * p_axis.y * t;
        \\const zs = p_axis.z * si;
        \\const xzt = p_axis.x * p_axis.z * t;
        \\const ys = p_axis.y * si;
        \\const yzt = p_axis.y * p_axis.z * t;
        \\const xs = p_axis.x * si;
        \\return .{
        \\    .x = .{ .x = ax2 + co * (1.0 - ax2), .y = xyt - zs, .z = xzt + ys },
        \\    .y = .{ .x = xyt + zs, .y = ay2 + co * (1.0 - ay2), .z = yzt - xs },
        \\    .z = .{ .x = xzt - ys, .y = yzt + xs, .z = az2 + co * (1.0 - az2) },
        \\};
        ;
    }
    if (std.mem.eql(u8, builtin_name, "Basis") and std.mem.eql(u8, ctor_name, "fromQuaternion")) {
        return
        \\const R = @TypeOf(p_from.x);
        \\const d: R = p_from.x * p_from.x + p_from.y * p_from.y + p_from.z * p_from.z + p_from.w * p_from.w;
        \\const s: R = 2.0 / d;
        \\const xs = p_from.x * s;
        \\const ys = p_from.y * s;
        \\const zs = p_from.z * s;
        \\const wx = p_from.w * xs;
        \\const wy = p_from.w * ys;
        \\const wz = p_from.w * zs;
        \\const xx = p_from.x * xs;
        \\const xy = p_from.x * ys;
        \\const xz = p_from.x * zs;
        \\const yy = p_from.y * ys;
        \\const yz = p_from.y * zs;
        \\const zz = p_from.z * zs;
        \\return .{
        \\    .x = .{ .x = 1.0 - (yy + zz), .y = xy - wz, .z = xz + wy },
        \\    .y = .{ .x = xy + wz, .y = 1.0 - (xx + zz), .z = yz - wx },
        \\    .z = .{ .x = xz - wy, .y = yz + wx, .z = 1.0 - (xx + yy) },
        \\};
        ;
    }
    if (std.mem.eql(u8, builtin_name, "Projection") and std.mem.eql(u8, ctor_name, "fromTransform3d")) {
        return
        \\return .{
        \\    .x = .{ .x = p_from.basis.x.x, .y = p_from.basis.y.x, .z = p_from.basis.z.x, .w = 0 },
        \\    .y = .{ .x = p_from.basis.x.y, .y = p_from.basis.y.y, .z = p_from.basis.z.y, .w = 0 },
        \\    .z = .{ .x = p_from.basis.x.z, .y = p_from.basis.y.z, .z = p_from.basis.z.z, .w = 0 },
        \\    .w = .{ .x = p_from.origin.x, .y = p_from.origin.y, .z = p_from.origin.z, .w = 1 },
        \\};
        ;
    }
    if (std.mem.eql(u8, builtin_name, "Transform3d")) {
        if (std.mem.eql(u8, ctor_name, "initXAxisYAxisZAxisOrigin")) {
            return
            \\return .{
            \\    .basis = .{
            \\        .x = .{ .x = p_x_axis.x, .y = p_y_axis.x, .z = p_z_axis.x },
            \\        .y = .{ .x = p_x_axis.y, .y = p_y_axis.y, .z = p_z_axis.y },
            \\        .z = .{ .x = p_x_axis.z, .y = p_y_axis.z, .z = p_z_axis.z },
            \\    },
            \\    .origin = p_origin,
            \\};
            ;
        }
        if (std.mem.eql(u8, ctor_name, "fromProjection")) {
            return
            \\return .{
            \\    .basis = .{
            \\        .x = .{ .x = p_from.x.x, .y = p_from.y.x, .z = p_from.z.x },
            \\        .y = .{ .x = p_from.x.y, .y = p_from.y.y, .z = p_from.z.y },
            \\        .z = .{ .x = p_from.x.z, .y = p_from.y.z, .z = p_from.z.z },
            \\    },
            \\    .origin = .{ .x = p_from.w.x, .y = p_from.w.y, .z = p_from.w.z },
            \\};
            ;
        }
    }
    if (std.mem.eql(u8, builtin_name, "Transform2d") and std.mem.eql(u8, ctor_name, "initRotationPosition")) {
        return
        \\const R = @TypeOf(p_position.x);
        \\const cr: R = @floatCast(@cos(p_rotation));
        \\const sr: R = @floatCast(@sin(p_rotation));
        \\return .{ .x = .{ .x = cr, .y = sr }, .y = .{ .x = -sr, .y = cr }, .origin = p_position };
        ;
    }
    if (std.mem.eql(u8, builtin_name, "Quaternion")) {
        if (std.mem.eql(u8, ctor_name, "initAxisAngle")) {
            return
            \\const R = @TypeOf(p_axis.x);
            \\const d = p_axis.length();
            \\if (d == 0.0) return .{ .x = 0, .y = 0, .z = 0, .w = 0 };
            \\const s: R = @floatCast(@sin(p_angle * 0.5) / d);
            \\return .{ .x = p_axis.x * s, .y = p_axis.y * s, .z = p_axis.z * s, .w = @floatCast(@cos(p_angle * 0.5)) };
            ;
        }
        if (std.mem.eql(u8, ctor_name, "fromBasis")) {
            return "return p_from.getRotationQuaternion();";
        }
    }
    return null;
}

/// Returns a pure-Zig inline body for a builtin operator if supported, or `null` to fall back to FFI.
pub fn operatorBody(builtin_name: []const u8, operator: *const Context.Function) ?[]const u8 {
    const op = operator.operator_name orelse return null;
    const rhs_type: ?*const Context.Type = if (operator.parameters.getPtr("rhs")) |r| &r.type else null;
    const rhs_name: ?[]const u8 = if (rhs_type) |rt| switch (rt.*) {
        .basic => |n| n,
        .float => "f64",
        .int => "i64",
        .string_name => "StringName",
        else => null,
    } else null;

    if (std.mem.eql(u8, builtin_name, "StringName")) {
        if (rhs_name != null and std.mem.eql(u8, rhs_name.?, "StringName")) {
            if (std.mem.eql(u8, op, "equal")) return "return self.rawBits() == rhs.rawBits();";
            if (std.mem.eql(u8, op, "not_equal")) return "return self.rawBits() != rhs.rawBits();";
        }
        return null;
    }

    if (std.mem.eql(u8, builtin_name, "Vector2")) return vec2Op(op, rhs_name);
    if (std.mem.eql(u8, builtin_name, "Vector3")) return vec3Op(op, rhs_name);
    if (std.mem.eql(u8, builtin_name, "Vector4")) return vec4Op(op, rhs_name);
    if (std.mem.eql(u8, builtin_name, "Vector2i")) return vec2iOp(op, rhs_name);
    if (std.mem.eql(u8, builtin_name, "Vector3i")) return vec3iOp(op, rhs_name);
    if (std.mem.eql(u8, builtin_name, "Vector4i")) return vec4iOp(op, rhs_name);
    if (std.mem.eql(u8, builtin_name, "Color")) return colorOp(op, rhs_name);
    if (std.mem.eql(u8, builtin_name, "Quaternion")) return quatOp(op, rhs_name);
    if (std.mem.eql(u8, builtin_name, "Basis")) return basisOp(op, rhs_name);
    if (std.mem.eql(u8, builtin_name, "Transform3d")) return transform3dOp(op, rhs_name);
    if (std.mem.eql(u8, builtin_name, "Transform2d")) return transform2dOp(op, rhs_name);
    if (std.mem.eql(u8, builtin_name, "Rect2")) return rect2Op(op, rhs_name);
    if (std.mem.eql(u8, builtin_name, "Rect2i")) return rect2iOp(op, rhs_name);
    if (std.mem.eql(u8, builtin_name, "Aabb")) return aabbOp(op, rhs_name);
    if (std.mem.eql(u8, builtin_name, "Plane")) return planeOp(op, rhs_name);
    if (std.mem.eql(u8, builtin_name, "Projection")) return projectionOp(op, rhs_name);
    return null;
}

/// Returns a pure-Zig inline body for a builtin method if supported, or `null` to fall back to FFI.
pub fn methodBody(builtin_name: []const u8, method: *const Context.Function) ?[]const u8 {
    if (method.is_vararg) return null;
    const name = method.name;
    var has_default = false;
    for (method.parameters.values()) |param| {
        if (param.default != null) {
            has_default = true;
            break;
        }
    }
    if (has_default) return optionalArgMethodBody(builtin_name, name);
    if (std.mem.eql(u8, builtin_name, "Vector2")) return vec2Method(name);
    if (std.mem.eql(u8, builtin_name, "Vector3")) return vec3Method(name);
    if (std.mem.eql(u8, builtin_name, "Vector4")) return vec4Method(name);
    if (std.mem.eql(u8, builtin_name, "Vector2i")) return vec2iMethod(name);
    if (std.mem.eql(u8, builtin_name, "Vector3i")) return vec3iMethod(name);
    if (std.mem.eql(u8, builtin_name, "Vector4i")) return vec4iMethod(name);
    if (std.mem.eql(u8, builtin_name, "Color")) return colorMethod(name);
    if (std.mem.eql(u8, builtin_name, "Quaternion")) return quatMethod(name);
    if (std.mem.eql(u8, builtin_name, "Basis")) return basisMethod(name);
    if (std.mem.eql(u8, builtin_name, "Transform3d")) return transform3dMethod(name);
    if (std.mem.eql(u8, builtin_name, "Transform2d")) return transform2dMethod(name);
    if (std.mem.eql(u8, builtin_name, "Rect2")) return rect2Method(name);
    if (std.mem.eql(u8, builtin_name, "Rect2i")) return rect2iMethod(name);
    if (std.mem.eql(u8, builtin_name, "Aabb")) return aabbMethod(name);
    if (std.mem.eql(u8, builtin_name, "Plane")) return planeMethod(name);
    if (std.mem.eql(u8, builtin_name, "Projection")) return projectionMethod(name);
    return null;
}

fn optionalArgMethodBody(builtin_name: []const u8, name: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, builtin_name, "Rect2") and std.mem.eql(u8, name, "intersects")) {
        return
        \\if (opt.include_borders) {
        \\    if (self.position.x > p_b.position.x + p_b.size.x) return false;
        \\    if (self.position.x + self.size.x < p_b.position.x) return false;
        \\    if (self.position.y > p_b.position.y + p_b.size.y) return false;
        \\    if (self.position.y + self.size.y < p_b.position.y) return false;
        \\} else {
        \\    if (self.position.x >= p_b.position.x + p_b.size.x) return false;
        \\    if (self.position.x + self.size.x <= p_b.position.x) return false;
        \\    if (self.position.y >= p_b.position.y + p_b.size.y) return false;
        \\    if (self.position.y + self.size.y <= p_b.position.y) return false;
        \\}
        \\return true;
        ;
    }
    if (std.mem.eql(u8, builtin_name, "Color")) {
        if (std.mem.eql(u8, name, "clamp")) return
        \\const V = @Vector(4, f32);
        \\const v: V = .{ self.r, self.g, self.b, self.a };
        \\const lo: V = .{ opt.min.r, opt.min.g, opt.min.b, opt.min.a };
        \\const hi: V = .{ opt.max.r, opt.max.g, opt.max.b, opt.max.a };
        \\const r = @select(f32, v < lo, lo, @select(f32, v > hi, hi, v));
        \\return .{ .r = r[0], .g = r[1], .b = r[2], .a = r[3] };
        ;
        if (std.mem.eql(u8, name, "fromRgba8")) return
        \\const V = @Vector(4, f32);
        \\const rgba = V{
        \\    @floatFromInt(p_r8),
        \\    @floatFromInt(p_g8),
        \\    @floatFromInt(p_b8),
        \\    @floatFromInt(opt.a8),
        \\} / @as(V, @splat(255.0));
        \\return .{ .r = rgba[0], .g = rgba[1], .b = rgba[2], .a = rgba[3] };
        ;
    }
    if (std.mem.eql(u8, builtin_name, "Vector2") and std.mem.eql(u8, name, "limitLength")) {
        return
        \\const l = self.length();
        \\var v = self.*;
        \\if (l > 0.0 and opt.length < l) {
        \\    v = v.divFloat(l).mulFloat(opt.length);
        \\}
        \\return v;
        ;
    }
    if (std.mem.eql(u8, builtin_name, "Vector3") and std.mem.eql(u8, name, "limitLength")) {
        return
        \\const l = self.length();
        \\var v = self.*;
        \\if (l > 0.0 and opt.length < l) {
        \\    v = v.divFloat(l).mulFloat(opt.length);
        \\}
        \\return v;
        ;
    }
    if (std.mem.eql(u8, builtin_name, "Plane") and std.mem.eql(u8, name, "hasPoint")) {
        return "return @abs(self.normal.dot(p_point) - @as(f64, self.d)) <= opt.tolerance;";
    }
    return null;
}

/// Returns a pure-Zig inline body for a `gdzig.math` scalar utility function if supported.
pub fn mathUtilityBody(function: *const Context.Function) ?[]const u8 {
    if (function.is_vararg) return null;
    const name = function.name;
    if (std.mem.eql(u8, name, "sin")) return "const x: f64 = if (@TypeOf(p_angle_rad) == f64) p_angle_rad else @floatCast(p_angle_rad);\nreturn @as(T, @floatCast(@sin(x)));";
    if (std.mem.eql(u8, name, "cos")) return "const x: f64 = if (@TypeOf(p_angle_rad) == f64) p_angle_rad else @floatCast(p_angle_rad);\nreturn @as(T, @floatCast(@cos(x)));";
    if (std.mem.eql(u8, name, "tan")) return "const x: f64 = if (@TypeOf(p_angle_rad) == f64) p_angle_rad else @floatCast(p_angle_rad);\nreturn @as(T, @floatCast(@tan(x)));";
    if (std.mem.eql(u8, name, "sinh")) return "const x: f64 = if (@TypeOf(p_x) == f64) p_x else @floatCast(p_x);\nreturn @as(T, @floatCast(std.math.sinh(x)));";
    if (std.mem.eql(u8, name, "cosh")) return "const x: f64 = if (@TypeOf(p_x) == f64) p_x else @floatCast(p_x);\nreturn @as(T, @floatCast(std.math.cosh(x)));";
    if (std.mem.eql(u8, name, "tanh")) return "const x: f64 = if (@TypeOf(p_x) == f64) p_x else @floatCast(p_x);\nreturn @as(T, @floatCast(std.math.tanh(x)));";
    if (std.mem.eql(u8, name, "asin")) return "const x: f64 = if (@TypeOf(p_x) == f64) p_x else @floatCast(p_x);\nreturn @as(T, @floatCast(std.math.asin(x)));";
    if (std.mem.eql(u8, name, "acos")) return "const x: f64 = if (@TypeOf(p_x) == f64) p_x else @floatCast(p_x);\nreturn @as(T, @floatCast(std.math.acos(x)));";
    if (std.mem.eql(u8, name, "atan")) return "const x: f64 = if (@TypeOf(p_x) == f64) p_x else @floatCast(p_x);\nreturn @as(T, @floatCast(std.math.atan(x)));";
    if (std.mem.eql(u8, name, "atan2")) return "const y: f64 = if (@TypeOf(p_y) == f64) p_y else @floatCast(p_y);\nconst x: f64 = if (@TypeOf(p_x) == f64) p_x else @floatCast(p_x);\nreturn @as(T, @floatCast(std.math.atan2(y, x)));";
    if (std.mem.eql(u8, name, "asinh")) return "const x: f64 = if (@TypeOf(p_x) == f64) p_x else @floatCast(p_x);\nreturn @as(T, @floatCast(std.math.asinh(x)));";
    if (std.mem.eql(u8, name, "acosh")) return "const x: f64 = if (@TypeOf(p_x) == f64) p_x else @floatCast(p_x);\nreturn @as(T, @floatCast(std.math.acosh(x)));";
    if (std.mem.eql(u8, name, "atanh")) return "const x: f64 = if (@TypeOf(p_x) == f64) p_x else @floatCast(p_x);\nreturn @as(T, @floatCast(std.math.atanh(x)));";
    if (std.mem.eql(u8, name, "sqrt")) return "const x: f64 = if (@TypeOf(p_x) == f64) p_x else @floatCast(p_x);\nreturn @as(T, @floatCast(@sqrt(x)));";
    if (std.mem.eql(u8, name, "pow")) return "const b: f64 = if (@TypeOf(p_base) == f64) p_base else @floatCast(p_base);\nconst e: f64 = if (@TypeOf(p_exp) == f64) p_exp else @floatCast(p_exp);\nreturn @as(T, @floatCast(std.math.pow(f64, b, e)));";
    if (std.mem.eql(u8, name, "log")) return "const x: f64 = if (@TypeOf(p_x) == f64) p_x else @floatCast(p_x);\nreturn @as(T, @floatCast(@log(x)));";
    if (std.mem.eql(u8, name, "exp")) return "const x: f64 = if (@TypeOf(p_x) == f64) p_x else @floatCast(p_x);\nreturn @as(T, @floatCast(@exp(x)));";
    if (std.mem.eql(u8, name, "fmod")) return "const x: f64 = if (@TypeOf(p_x) == f64) p_x else @floatCast(p_x);\nconst y: f64 = if (@TypeOf(p_y) == f64) p_y else @floatCast(p_y);\nreturn @as(T, @floatCast(@rem(x, y)));";
    if (std.mem.eql(u8, name, "fposmod")) return
    \\const x: f64 = if (@TypeOf(p_x) == f64) p_x else @floatCast(p_x);
    \\const y: f64 = if (@TypeOf(p_y) == f64) p_y else @floatCast(p_y);
    \\var v = @rem(x, y);
    \\if ((v < 0.0 and y > 0.0) or (v > 0.0 and y < 0.0)) v += y;
    \\v += 0.0;
    \\return @as(T, @floatCast(v));
    ;
    if (std.mem.eql(u8, name, "posmod")) return
    \\const x: i64 = if (@TypeOf(p_x) == i64) p_x else @intCast(p_x);
    \\const y: i64 = if (@TypeOf(p_y) == i64) p_y else @intCast(p_y);
    \\if (y == 0) return @as(T, 0);
    \\if (x == std.math.minInt(i64) and y == -1) return @as(T, 0);
    \\var v = @rem(x, y);
    \\if ((v < 0 and y > 0) or (v > 0 and y < 0)) v += y;
    \\return @as(T, @intCast(v));
    ;
    if (std.mem.eql(u8, name, "floorf")) return "const x: f64 = if (@TypeOf(p_x) == f64) p_x else @floatCast(p_x);\nreturn @as(T, @floatCast(@floor(x)));";
    if (std.mem.eql(u8, name, "floori")) return "const x: f64 = if (@TypeOf(p_x) == f64) p_x else @floatCast(p_x);\nreturn @as(T, @intCast(@as(i64, @intFromFloat(@floor(x)))));";
    if (std.mem.eql(u8, name, "ceilf")) return "const x: f64 = if (@TypeOf(p_x) == f64) p_x else @floatCast(p_x);\nreturn @as(T, @floatCast(@ceil(x)));";
    if (std.mem.eql(u8, name, "ceili")) return "const x: f64 = if (@TypeOf(p_x) == f64) p_x else @floatCast(p_x);\nreturn @as(T, @intCast(@as(i64, @intFromFloat(@ceil(x)))));";
    if (std.mem.eql(u8, name, "roundf")) return "const x: f64 = if (@TypeOf(p_x) == f64) p_x else @floatCast(p_x);\nreturn @as(T, @floatCast(@round(x)));";
    if (std.mem.eql(u8, name, "roundi")) return "const x: f64 = if (@TypeOf(p_x) == f64) p_x else @floatCast(p_x);\nreturn @as(T, @intCast(@as(i64, @intFromFloat(@round(x)))));";
    if (std.mem.eql(u8, name, "absf")) return "const x: f64 = if (@TypeOf(p_x) == f64) p_x else @floatCast(p_x);\nreturn @as(T, @floatCast(@abs(x)));";
    if (std.mem.eql(u8, name, "absi")) return "const x: i64 = if (@TypeOf(p_x) == i64) p_x else @intCast(p_x);\nconst res: i64 = if (x < 0) -%x else x;\nreturn @as(T, @intCast(res));";
    if (std.mem.eql(u8, name, "signf")) return "const x: f64 = if (@TypeOf(p_x) == f64) p_x else @floatCast(p_x);\nconst res: f64 = if (x == 0.0) 0.0 else if (x < 0.0) -1.0 else if (x > 0.0) 1.0 else x;\nreturn @as(T, @floatCast(res));";
    if (std.mem.eql(u8, name, "signi")) return "const x: i64 = if (@TypeOf(p_x) == i64) p_x else @intCast(p_x);\nconst res: i64 = if (x == 0) 0 else if (x < 0) -1 else 1;\nreturn @as(T, @intCast(res));";
    if (std.mem.eql(u8, name, "minf")) return "const a: f64 = if (@TypeOf(p_a) == f64) p_a else @floatCast(p_a);\nconst b: f64 = if (@TypeOf(p_b) == f64) p_b else @floatCast(p_b);\nreturn @as(T, @floatCast(if (a < b) a else b));";
    if (std.mem.eql(u8, name, "mini")) return "const a: i64 = if (@TypeOf(p_a) == i64) p_a else @intCast(p_a);\nconst b: i64 = if (@TypeOf(p_b) == i64) p_b else @intCast(p_b);\nreturn @as(T, @intCast(if (a < b) a else b));";
    if (std.mem.eql(u8, name, "maxf")) return "const a: f64 = if (@TypeOf(p_a) == f64) p_a else @floatCast(p_a);\nconst b: f64 = if (@TypeOf(p_b) == f64) p_b else @floatCast(p_b);\nreturn @as(T, @floatCast(if (a > b) a else b));";
    if (std.mem.eql(u8, name, "maxi")) return "const a: i64 = if (@TypeOf(p_a) == i64) p_a else @intCast(p_a);\nconst b: i64 = if (@TypeOf(p_b) == i64) p_b else @intCast(p_b);\nreturn @as(T, @intCast(if (a > b) a else b));";
    if (std.mem.eql(u8, name, "clampf")) return
    \\const v: f64 = if (@TypeOf(p_value) == f64) p_value else @floatCast(p_value);
    \\const lo: f64 = if (@TypeOf(p_min) == f64) p_min else @floatCast(p_min);
    \\const hi: f64 = if (@TypeOf(p_max) == f64) p_max else @floatCast(p_max);
    \\return @as(T, @floatCast(if (v < lo) lo else if (v > hi) hi else v));
    ;
    if (std.mem.eql(u8, name, "clampi")) return
    \\const v: i64 = if (@TypeOf(p_value) == i64) p_value else @intCast(p_value);
    \\const lo: i64 = if (@TypeOf(p_min) == i64) p_min else @intCast(p_min);
    \\const hi: i64 = if (@TypeOf(p_max) == i64) p_max else @intCast(p_max);
    \\return @as(T, @intCast(if (v < lo) lo else if (v > hi) hi else v));
    ;
    if (std.mem.eql(u8, name, "lerpf")) return
    \\const a: f64 = if (@TypeOf(p_from) == f64) p_from else @floatCast(p_from);
    \\const b: f64 = if (@TypeOf(p_to) == f64) p_to else @floatCast(p_to);
    \\const w: f64 = if (@TypeOf(p_weight) == f64) p_weight else @floatCast(p_weight);
    \\return @as(T, @floatCast(a + (b - a) * w));
    ;
    if (std.mem.eql(u8, name, "angleDifference")) return
    \\const a: f64 = if (@TypeOf(p_from) == f64) p_from else @floatCast(p_from);
    \\const b: f64 = if (@TypeOf(p_to) == f64) p_to else @floatCast(p_to);
    \\const diff = @rem(b - a, std.math.tau);
    \\return @as(T, @floatCast(@rem(2.0 * diff, std.math.tau) - diff));
    ;
    if (std.mem.eql(u8, name, "lerpAngle")) return
    \\const a: f64 = if (@TypeOf(p_from) == f64) p_from else @floatCast(p_from);
    \\const b: f64 = if (@TypeOf(p_to) == f64) p_to else @floatCast(p_to);
    \\const w: f64 = if (@TypeOf(p_weight) == f64) p_weight else @floatCast(p_weight);
    \\const diff = @rem(b - a, std.math.tau);
    \\const shortest = @rem(2.0 * diff, std.math.tau) - diff;
    \\return @as(T, @floatCast(a + shortest * w));
    ;
    if (std.mem.eql(u8, name, "inverseLerp")) return
    \\const a: f64 = if (@TypeOf(p_from) == f64) p_from else @floatCast(p_from);
    \\const b: f64 = if (@TypeOf(p_to) == f64) p_to else @floatCast(p_to);
    \\const w: f64 = if (@TypeOf(p_weight) == f64) p_weight else @floatCast(p_weight);
    \\return @as(T, @floatCast((w - a) / (b - a)));
    ;
    if (std.mem.eql(u8, name, "remap")) return
    \\const v: f64 = if (@TypeOf(p_value) == f64) p_value else @floatCast(p_value);
    \\const in_start: f64 = if (@TypeOf(p_istart) == f64) p_istart else @floatCast(p_istart);
    \\const in_stop: f64 = if (@TypeOf(p_istop) == f64) p_istop else @floatCast(p_istop);
    \\const out_start: f64 = if (@TypeOf(p_ostart) == f64) p_ostart else @floatCast(p_ostart);
    \\const out_stop: f64 = if (@TypeOf(p_ostop) == f64) p_ostop else @floatCast(p_ostop);
    \\return @as(T, @floatCast(out_start + (out_stop - out_start) * ((v - in_start) / (in_stop - in_start))));
    ;
    if (std.mem.eql(u8, name, "smoothstep")) return
    \\const from: f64 = if (@TypeOf(p_from) == f64) p_from else @floatCast(p_from);
    \\const to: f64 = if (@TypeOf(p_to) == f64) p_to else @floatCast(p_to);
    \\const x: f64 = if (@TypeOf(p_x) == f64) p_x else @floatCast(p_x);
    \\if (from == to) return @as(T, @floatCast(if (x < from) @as(f64, 0.0) else @as(f64, 1.0)));
    \\const raw_s = (x - from) / (to - from);
    \\const s = if (raw_s < 0.0) @as(f64, 0.0) else if (raw_s > 1.0) @as(f64, 1.0) else raw_s;
    \\return @as(T, @floatCast(s * s * (3.0 - 2.0 * s)));
    ;
    if (std.mem.eql(u8, name, "moveToward")) return
    \\const a: f64 = if (@TypeOf(p_from) == f64) p_from else @floatCast(p_from);
    \\const b: f64 = if (@TypeOf(p_to) == f64) p_to else @floatCast(p_to);
    \\const d: f64 = if (@TypeOf(p_delta) == f64) p_delta else @floatCast(p_delta);
    \\const step: f64 = if (b > a) d else if (b < a) -d else 0.0;
    \\return @as(T, @floatCast(if (@abs(b - a) <= d) b else a + step));
    ;
    if (std.mem.eql(u8, name, "rotateToward")) return
    \\const a: f64 = if (@TypeOf(p_from) == f64) p_from else @floatCast(p_from);
    \\const b: f64 = if (@TypeOf(p_to) == f64) p_to else @floatCast(p_to);
    \\const d: f64 = if (@TypeOf(p_delta) == f64) p_delta else @floatCast(p_delta);
    \\const diff = @rem(b - a, std.math.tau);
    \\const shortest = @rem(2.0 * diff, std.math.tau) - diff;
    \\const abs_diff = @abs(shortest);
    \\const lo = abs_diff - std.math.pi;
    \\const clamped = if (d < lo) lo else if (d > abs_diff) abs_diff else d;
    \\const res = a + clamped * (if (shortest >= 0.0) @as(f64, 1.0) else @as(f64, -1.0));
    \\return @as(T, @floatCast(res));
    ;
    if (std.mem.eql(u8, name, "degToRad")) return
    \\const d: f64 = if (@TypeOf(p_deg) == f64) p_deg else @floatCast(p_deg);
    \\return @as(T, @floatCast(d * (std.math.pi / 180.0)));
    ;
    if (std.mem.eql(u8, name, "radToDeg")) return
    \\const r: f64 = if (@TypeOf(p_rad) == f64) p_rad else @floatCast(p_rad);
    \\return @as(T, @floatCast(r * (180.0 / std.math.pi)));
    ;
    if (std.mem.eql(u8, name, "linearToDb")) return
    \\const lin: f64 = if (@TypeOf(p_lin) == f64) p_lin else @floatCast(p_lin);
    \\return @as(T, @floatCast(@log(lin) * 8.6858896380650365530225783783321));
    ;
    if (std.mem.eql(u8, name, "dbToLinear")) return
    \\const db: f64 = if (@TypeOf(p_db) == f64) p_db else @floatCast(p_db);
    \\return @as(T, @floatCast(@exp(db * 0.11512925464970228420089957273422)));
    ;
    if (std.mem.eql(u8, name, "wrapf")) return
    \\const v: f64 = if (@TypeOf(p_value) == f64) p_value else @floatCast(p_value);
    \\const lo: f64 = if (@TypeOf(p_min) == f64) p_min else @floatCast(p_min);
    \\const hi: f64 = if (@TypeOf(p_max) == f64) p_max else @floatCast(p_max);
    \\const range = hi - lo;
    \\if (@abs(range) < 1e-5) return @as(T, @floatCast(lo));
    \\const res = v - (range * @floor((v - lo) / range));
    \\const tol = @max(@as(f64, 1e-5), 1e-5 * @abs(res));
    \\return @as(T, @floatCast(if (res == hi or @abs(res - hi) < tol) lo else res));
    ;
    if (std.mem.eql(u8, name, "wrapi")) return
    \\const v: i64 = if (@TypeOf(p_value) == i64) p_value else @intCast(p_value);
    \\const lo: i64 = if (@TypeOf(p_min) == i64) p_min else @intCast(p_min);
    \\const hi: i64 = if (@TypeOf(p_max) == i64) p_max else @intCast(p_max);
    \\const range = hi -% lo;
    \\if (range == 0) return @as(T, @intCast(lo));
    \\const d = v -% lo;
    \\if (d == std.math.minInt(i64) and range == -1) return @as(T, @intCast(lo));
    \\var rem = @rem(d, range);
    \\if ((rem < 0 and range > 0) or (rem > 0 and range < 0)) rem += range;
    \\return @as(T, @intCast(lo +% rem));
    ;
    if (std.mem.eql(u8, name, "pingpong")) return
    \\const v: f64 = if (@TypeOf(p_value) == f64) p_value else @floatCast(p_value);
    \\const l: f64 = if (@TypeOf(p_length) == f64) p_length else @floatCast(p_length);
    \\if (l == 0.0) return @as(T, @floatCast(@as(f64, 0.0)));
    \\const span = l * 2.0;
    \\var m = @rem(v - l, span);
    \\if ((m < 0.0 and span > 0.0) or (m > 0.0 and span < 0.0)) m += span;
    \\return @as(T, @floatCast(@abs(m - l)));
    ;
    if (std.mem.eql(u8, name, "nearestPo2")) return
    \\const v: i64 = if (@TypeOf(p_value) == i64) p_value else @intCast(p_value);
    \\if (v <= 0) return @as(T, 0);
    \\const u: u32 = @truncate(@as(u64, @bitCast(v)));
    \\const shifted: u32 = u -% 1;
    \\const lead = @clz(shifted);
    \\const res: u32 = if (lead == 0) 0 else (@as(u32, 1) << @intCast(32 - lead));
    \\return @as(T, @intCast(res));
    ;
    if (std.mem.eql(u8, name, "isNan")) return "return std.math.isNan(p_x);";
    if (std.mem.eql(u8, name, "isInf")) return "return std.math.isInf(p_x);";
    if (std.mem.eql(u8, name, "isFinite")) return "return std.math.isFinite(p_x);";
    if (std.mem.eql(u8, name, "isZeroApprox")) return "return @abs(p_x) < 1e-5;";
    if (std.mem.eql(u8, name, "isEqualApprox")) return
    \\if (p_a == p_b) return true;
    \\const tol = @max(@as(f64, 1e-5), 1e-5 * @abs(p_a));
    \\return @abs(p_a - p_b) < tol;
    ;
    if (std.mem.eql(u8, name, "bezierInterpolate")) return
    \\const p0: f64 = if (@TypeOf(p_start) == f64) p_start else @floatCast(p_start);
    \\const p1: f64 = if (@TypeOf(p_control_1) == f64) p_control_1 else @floatCast(p_control_1);
    \\const p2: f64 = if (@TypeOf(p_control_2) == f64) p_control_2 else @floatCast(p_control_2);
    \\const p3: f64 = if (@TypeOf(p_end) == f64) p_end else @floatCast(p_end);
    \\const t: f64 = if (@TypeOf(p_t) == f64) p_t else @floatCast(p_t);
    \\const omp = 1.0 - t;
    \\const omp2 = omp * omp;
    \\const t2 = t * t;
    \\return @as(T, @floatCast(omp2 * omp * p0 + 3.0 * omp2 * t * p1 + 3.0 * omp * t2 * p2 + t2 * t * p3));
    ;
    if (std.mem.eql(u8, name, "bezierDerivative")) return
    \\const p0: f64 = if (@TypeOf(p_start) == f64) p_start else @floatCast(p_start);
    \\const p1: f64 = if (@TypeOf(p_control_1) == f64) p_control_1 else @floatCast(p_control_1);
    \\const p2: f64 = if (@TypeOf(p_control_2) == f64) p_control_2 else @floatCast(p_control_2);
    \\const p3: f64 = if (@TypeOf(p_end) == f64) p_end else @floatCast(p_end);
    \\const t: f64 = if (@TypeOf(p_t) == f64) p_t else @floatCast(p_t);
    \\const omp = 1.0 - t;
    \\return @as(T, @floatCast(3.0 * omp * omp * (p1 - p0) + 6.0 * omp * t * (p2 - p1) + 3.0 * t * t * (p3 - p2)));
    ;
    return null;
}

/// Writes a multi-line body indented to the current CodeWriter level.
pub fn writeBody(w: *CodeWriter, body: []const u8) !void {
    var it = std.mem.splitScalar(u8, body, '\n');
    while (it.next()) |line| {
        try w.writeLine(line);
    }
}

// ============================================================================
// Builtin Operator Bodies
// ============================================================================

fn vec2Op(op: []const u8, rhs: ?[]const u8) ?[]const u8 {
    if (rhs == null) {
        if (std.mem.eql(u8, op, "negate")) return "return .{ .x = -self.x, .y = -self.y };";
        return null;
    }
    const r = rhs.?;
    if (std.mem.eql(u8, r, "Vector2")) {
        if (std.mem.eql(u8, op, "add")) return "return .{ .x = self.x + rhs.x, .y = self.y + rhs.y };";
        if (std.mem.eql(u8, op, "subtract")) return "return .{ .x = self.x - rhs.x, .y = self.y - rhs.y };";
        if (std.mem.eql(u8, op, "multiply")) return "return .{ .x = self.x * rhs.x, .y = self.y * rhs.y };";
        if (std.mem.eql(u8, op, "divide")) return "return .{ .x = self.x / rhs.x, .y = self.y / rhs.y };";
        if (std.mem.eql(u8, op, "equal")) return "return self.x == rhs.x and self.y == rhs.y;";
        if (std.mem.eql(u8, op, "not_equal")) return "return self.x != rhs.x or self.y != rhs.y;";
        if (std.mem.eql(u8, op, "less")) return "return self.x < rhs.x or (self.x == rhs.x and self.y < rhs.y);";
        if (std.mem.eql(u8, op, "less_equal")) return "return self.x < rhs.x or (self.x == rhs.x and self.y <= rhs.y);";
        if (std.mem.eql(u8, op, "greater")) return "return self.x > rhs.x or (self.x == rhs.x and self.y > rhs.y);";
        if (std.mem.eql(u8, op, "greater_equal")) return "return self.x > rhs.x or (self.x == rhs.x and self.y >= rhs.y);";
    } else if (std.mem.eql(u8, r, "f64")) {
        if (std.mem.eql(u8, op, "multiply")) return "const R = @TypeOf(self.x);\nconst s: R = @floatCast(rhs);\nreturn .{ .x = self.x * s, .y = self.y * s };";
        if (std.mem.eql(u8, op, "divide")) return "const R = @TypeOf(self.x);\nconst s: R = @floatCast(rhs);\nreturn .{ .x = self.x / s, .y = self.y / s };";
    } else if (std.mem.eql(u8, r, "i64")) {
        if (std.mem.eql(u8, op, "multiply")) return "const R = @TypeOf(self.x);\nconst s: R = @floatFromInt(rhs);\nreturn .{ .x = self.x * s, .y = self.y * s };";
        if (std.mem.eql(u8, op, "divide")) return "const R = @TypeOf(self.x);\nconst s: R = @floatFromInt(rhs);\nreturn .{ .x = self.x / s, .y = self.y / s };";
    } else if (std.mem.eql(u8, r, "Transform2D")) {
        if (std.mem.eql(u8, op, "multiply")) return "return rhs.basisXformInv(self.sub(rhs.origin));";
    }
    return null;
}

fn vec3Op(op: []const u8, rhs: ?[]const u8) ?[]const u8 {
    if (rhs == null) {
        if (std.mem.eql(u8, op, "negate")) return "return .{ .x = -self.x, .y = -self.y, .z = -self.z };";
        return null;
    }
    const r = rhs.?;
    if (std.mem.eql(u8, r, "Vector3")) {
        if (std.mem.eql(u8, op, "add")) return "return .{ .x = self.x + rhs.x, .y = self.y + rhs.y, .z = self.z + rhs.z };";
        if (std.mem.eql(u8, op, "subtract")) return "return .{ .x = self.x - rhs.x, .y = self.y - rhs.y, .z = self.z - rhs.z };";
        if (std.mem.eql(u8, op, "multiply")) return "return .{ .x = self.x * rhs.x, .y = self.y * rhs.y, .z = self.z * rhs.z };";
        if (std.mem.eql(u8, op, "divide")) return "return .{ .x = self.x / rhs.x, .y = self.y / rhs.y, .z = self.z / rhs.z };";
        if (std.mem.eql(u8, op, "equal")) return "return self.x == rhs.x and self.y == rhs.y and self.z == rhs.z;";
        if (std.mem.eql(u8, op, "not_equal")) return "return self.x != rhs.x or self.y != rhs.y or self.z != rhs.z;";
        if (std.mem.eql(u8, op, "less")) return "return self.x < rhs.x or (self.x == rhs.x and (self.y < rhs.y or (self.y == rhs.y and self.z < rhs.z)));";
        if (std.mem.eql(u8, op, "less_equal")) return "return self.x < rhs.x or (self.x == rhs.x and (self.y < rhs.y or (self.y == rhs.y and self.z <= rhs.z)));";
        if (std.mem.eql(u8, op, "greater")) return "return self.x > rhs.x or (self.x == rhs.x and (self.y > rhs.y or (self.y == rhs.y and self.z > rhs.z)));";
        if (std.mem.eql(u8, op, "greater_equal")) return "return self.x > rhs.x or (self.x == rhs.x and (self.y > rhs.y or (self.y == rhs.y and self.z >= rhs.z)));";
    } else if (std.mem.eql(u8, r, "f64")) {
        if (std.mem.eql(u8, op, "multiply")) return "const R = @TypeOf(self.x);\nconst s: R = @floatCast(rhs);\nreturn .{ .x = self.x * s, .y = self.y * s, .z = self.z * s };";
        if (std.mem.eql(u8, op, "divide")) return "const R = @TypeOf(self.x);\nconst s: R = @floatCast(rhs);\nreturn .{ .x = self.x / s, .y = self.y / s, .z = self.z / s };";
    } else if (std.mem.eql(u8, r, "i64")) {
        if (std.mem.eql(u8, op, "multiply")) return "const R = @TypeOf(self.x);\nconst s: R = @floatFromInt(rhs);\nreturn .{ .x = self.x * s, .y = self.y * s, .z = self.z * s };";
        if (std.mem.eql(u8, op, "divide")) return "const R = @TypeOf(self.x);\nconst s: R = @floatFromInt(rhs);\nreturn .{ .x = self.x / s, .y = self.y / s, .z = self.z / s };";
    } else if (std.mem.eql(u8, r, "Quaternion")) {
        if (std.mem.eql(u8, op, "multiply")) return "return rhs.inverse().mulVector3(self.*);";
    } else if (std.mem.eql(u8, r, "Basis")) {
        if (std.mem.eql(u8, op, "multiply")) return
        \\return .{
        \\    .x = rhs.x.x * self.x + rhs.y.x * self.y + rhs.z.x * self.z,
        \\    .y = rhs.x.y * self.x + rhs.y.y * self.y + rhs.z.y * self.z,
        \\    .z = rhs.x.z * self.x + rhs.y.z * self.y + rhs.z.z * self.z,
        \\};
        ;
    } else if (std.mem.eql(u8, r, "Transform3D")) {
        if (std.mem.eql(u8, op, "multiply")) return "const v = self.sub(rhs.origin);\nreturn v.mulBasis(rhs.basis);";
    }
    return null;
}

fn vec4Op(op: []const u8, rhs: ?[]const u8) ?[]const u8 {
    if (rhs == null) {
        if (std.mem.eql(u8, op, "negate")) return "const V = @Vector(4, @TypeOf(self.x));\nconst r = -V{ self.x, self.y, self.z, self.w };\nreturn .{ .x = r[0], .y = r[1], .z = r[2], .w = r[3] };";
        return null;
    }
    const r = rhs.?;
    if (std.mem.eql(u8, r, "Vector4")) {
        if (std.mem.eql(u8, op, "add")) return "const V = @Vector(4, @TypeOf(self.x));\nconst res = V{ self.x, self.y, self.z, self.w } + V{ rhs.x, rhs.y, rhs.z, rhs.w };\nreturn .{ .x = res[0], .y = res[1], .z = res[2], .w = res[3] };";
        if (std.mem.eql(u8, op, "subtract")) return "const V = @Vector(4, @TypeOf(self.x));\nconst res = V{ self.x, self.y, self.z, self.w } - V{ rhs.x, rhs.y, rhs.z, rhs.w };\nreturn .{ .x = res[0], .y = res[1], .z = res[2], .w = res[3] };";
        if (std.mem.eql(u8, op, "multiply")) return "const V = @Vector(4, @TypeOf(self.x));\nconst res = V{ self.x, self.y, self.z, self.w } * V{ rhs.x, rhs.y, rhs.z, rhs.w };\nreturn .{ .x = res[0], .y = res[1], .z = res[2], .w = res[3] };";
        if (std.mem.eql(u8, op, "divide")) return "const V = @Vector(4, @TypeOf(self.x));\nconst res = V{ self.x, self.y, self.z, self.w } / V{ rhs.x, rhs.y, rhs.z, rhs.w };\nreturn .{ .x = res[0], .y = res[1], .z = res[2], .w = res[3] };";
        if (std.mem.eql(u8, op, "equal")) return "const V = @Vector(4, @TypeOf(self.x));\nreturn @reduce(.And, V{ self.x, self.y, self.z, self.w } == V{ rhs.x, rhs.y, rhs.z, rhs.w });";
        if (std.mem.eql(u8, op, "not_equal")) return "const V = @Vector(4, @TypeOf(self.x));\nreturn @reduce(.Or, V{ self.x, self.y, self.z, self.w } != V{ rhs.x, rhs.y, rhs.z, rhs.w });";
        if (std.mem.eql(u8, op, "less")) return "return self.x < rhs.x or (self.x == rhs.x and (self.y < rhs.y or (self.y == rhs.y and (self.z < rhs.z or (self.z == rhs.z and self.w < rhs.w)))));";
        if (std.mem.eql(u8, op, "less_equal")) return "return self.x < rhs.x or (self.x == rhs.x and (self.y < rhs.y or (self.y == rhs.y and (self.z < rhs.z or (self.z == rhs.z and self.w <= rhs.w)))));";
        if (std.mem.eql(u8, op, "greater")) return "return self.x > rhs.x or (self.x == rhs.x and (self.y > rhs.y or (self.y == rhs.y and (self.z > rhs.z or (self.z == rhs.z and self.w > rhs.w)))));";
        if (std.mem.eql(u8, op, "greater_equal")) return "return self.x > rhs.x or (self.x == rhs.x and (self.y > rhs.y or (self.y == rhs.y and (self.z > rhs.z or (self.z == rhs.z and self.w >= rhs.w)))));";
    } else if (std.mem.eql(u8, r, "f64")) {
        if (std.mem.eql(u8, op, "multiply")) return "const R = @TypeOf(self.x);\nconst V = @Vector(4, R);\nconst s: R = @floatCast(rhs);\nconst res = V{ self.x, self.y, self.z, self.w } * @as(V, @splat(s));\nreturn .{ .x = res[0], .y = res[1], .z = res[2], .w = res[3] };";
        if (std.mem.eql(u8, op, "divide")) return "const R = @TypeOf(self.x);\nconst V = @Vector(4, R);\nconst s: R = @floatCast(rhs);\nconst res = V{ self.x, self.y, self.z, self.w } / @as(V, @splat(s));\nreturn .{ .x = res[0], .y = res[1], .z = res[2], .w = res[3] };";
    } else if (std.mem.eql(u8, r, "i64")) {
        if (std.mem.eql(u8, op, "multiply")) return "const R = @TypeOf(self.x);\nconst V = @Vector(4, R);\nconst s: R = @floatFromInt(rhs);\nconst res = V{ self.x, self.y, self.z, self.w } * @as(V, @splat(s));\nreturn .{ .x = res[0], .y = res[1], .z = res[2], .w = res[3] };";
        if (std.mem.eql(u8, op, "divide")) return "const R = @TypeOf(self.x);\nconst V = @Vector(4, R);\nconst s: R = @floatFromInt(rhs);\nconst res = V{ self.x, self.y, self.z, self.w } / @as(V, @splat(s));\nreturn .{ .x = res[0], .y = res[1], .z = res[2], .w = res[3] };";
    }
    return null;
}

fn vec2iOp(op: []const u8, rhs: ?[]const u8) ?[]const u8 {
    if (rhs == null) {
        if (std.mem.eql(u8, op, "negate")) return "return .{ .x = -%self.x, .y = -%self.y };";
        return null;
    }
    const r = rhs.?;
    if (std.mem.eql(u8, r, "Vector2i")) {
        if (std.mem.eql(u8, op, "add")) return "return .{ .x = self.x +% rhs.x, .y = self.y +% rhs.y };";
        if (std.mem.eql(u8, op, "subtract")) return "return .{ .x = self.x -% rhs.x, .y = self.y -% rhs.y };";
        if (std.mem.eql(u8, op, "multiply")) return "return .{ .x = self.x *% rhs.x, .y = self.y *% rhs.y };";
        if (std.mem.eql(u8, op, "equal")) return "return self.x == rhs.x and self.y == rhs.y;";
        if (std.mem.eql(u8, op, "not_equal")) return "return self.x != rhs.x or self.y != rhs.y;";
        if (std.mem.eql(u8, op, "less")) return "return self.x < rhs.x or (self.x == rhs.x and self.y < rhs.y);";
        if (std.mem.eql(u8, op, "less_equal")) return "return self.x < rhs.x or (self.x == rhs.x and self.y <= rhs.y);";
        if (std.mem.eql(u8, op, "greater")) return "return self.x > rhs.x or (self.x == rhs.x and self.y > rhs.y);";
        if (std.mem.eql(u8, op, "greater_equal")) return "return self.x > rhs.x or (self.x == rhs.x and self.y >= rhs.y);";
    } else if (std.mem.eql(u8, r, "i64")) {
        if (std.mem.eql(u8, op, "multiply")) return "const s: i32 = @truncate(rhs);\nreturn .{ .x = self.x *% s, .y = self.y *% s };";
    }
    return null;
}

fn vec3iOp(op: []const u8, rhs: ?[]const u8) ?[]const u8 {
    if (rhs == null) {
        if (std.mem.eql(u8, op, "negate")) return "return .{ .x = -%self.x, .y = -%self.y, .z = -%self.z };";
        return null;
    }
    const r = rhs.?;
    if (std.mem.eql(u8, r, "Vector3i")) {
        if (std.mem.eql(u8, op, "add")) return "return .{ .x = self.x +% rhs.x, .y = self.y +% rhs.y, .z = self.z +% rhs.z };";
        if (std.mem.eql(u8, op, "subtract")) return "return .{ .x = self.x -% rhs.x, .y = self.y -% rhs.y, .z = self.z -% rhs.z };";
        if (std.mem.eql(u8, op, "multiply")) return "return .{ .x = self.x *% rhs.x, .y = self.y *% rhs.y, .z = self.z *% rhs.z };";
        if (std.mem.eql(u8, op, "equal")) return "return self.x == rhs.x and self.y == rhs.y and self.z == rhs.z;";
        if (std.mem.eql(u8, op, "not_equal")) return "return self.x != rhs.x or self.y != rhs.y or self.z != rhs.z;";
        if (std.mem.eql(u8, op, "less")) return "return self.x < rhs.x or (self.x == rhs.x and (self.y < rhs.y or (self.y == rhs.y and self.z < rhs.z)));";
        if (std.mem.eql(u8, op, "less_equal")) return "return self.x < rhs.x or (self.x == rhs.x and (self.y < rhs.y or (self.y == rhs.y and self.z <= rhs.z)));";
        if (std.mem.eql(u8, op, "greater")) return "return self.x > rhs.x or (self.x == rhs.x and (self.y > rhs.y or (self.y == rhs.y and self.z > rhs.z)));";
        if (std.mem.eql(u8, op, "greater_equal")) return "return self.x > rhs.x or (self.x == rhs.x and (self.y > rhs.y or (self.y == rhs.y and self.z >= rhs.z)));";
    } else if (std.mem.eql(u8, r, "i64")) {
        if (std.mem.eql(u8, op, "multiply")) return "const s: i32 = @truncate(rhs);\nreturn .{ .x = self.x *% s, .y = self.y *% s, .z = self.z *% s };";
    }
    return null;
}

fn vec4iOp(op: []const u8, rhs: ?[]const u8) ?[]const u8 {
    if (rhs == null) {
        if (std.mem.eql(u8, op, "negate")) return "const V = @Vector(4, i32);\nconst res = -%V{ self.x, self.y, self.z, self.w };\nreturn .{ .x = res[0], .y = res[1], .z = res[2], .w = res[3] };";
        return null;
    }
    const r = rhs.?;
    if (std.mem.eql(u8, r, "Vector4i")) {
        if (std.mem.eql(u8, op, "add")) return "const V = @Vector(4, i32);\nconst res = V{ self.x, self.y, self.z, self.w } +% V{ rhs.x, rhs.y, rhs.z, rhs.w };\nreturn .{ .x = res[0], .y = res[1], .z = res[2], .w = res[3] };";
        if (std.mem.eql(u8, op, "subtract")) return "const V = @Vector(4, i32);\nconst res = V{ self.x, self.y, self.z, self.w } -% V{ rhs.x, rhs.y, rhs.z, rhs.w };\nreturn .{ .x = res[0], .y = res[1], .z = res[2], .w = res[3] };";
        if (std.mem.eql(u8, op, "multiply")) return "const V = @Vector(4, i32);\nconst res = V{ self.x, self.y, self.z, self.w } *% V{ rhs.x, rhs.y, rhs.z, rhs.w };\nreturn .{ .x = res[0], .y = res[1], .z = res[2], .w = res[3] };";
        if (std.mem.eql(u8, op, "equal")) return "const V = @Vector(4, i32);\nreturn @reduce(.And, V{ self.x, self.y, self.z, self.w } == V{ rhs.x, rhs.y, rhs.z, rhs.w });";
        if (std.mem.eql(u8, op, "not_equal")) return "const V = @Vector(4, i32);\nreturn @reduce(.Or, V{ self.x, self.y, self.z, self.w } != V{ rhs.x, rhs.y, rhs.z, rhs.w });";
        if (std.mem.eql(u8, op, "less")) return "return self.x < rhs.x or (self.x == rhs.x and (self.y < rhs.y or (self.y == rhs.y and (self.z < rhs.z or (self.z == rhs.z and self.w < rhs.w)))));";
        if (std.mem.eql(u8, op, "less_equal")) return "return self.x < rhs.x or (self.x == rhs.x and (self.y < rhs.y or (self.y == rhs.y and (self.z < rhs.z or (self.z == rhs.z and self.w <= rhs.w)))));";
        if (std.mem.eql(u8, op, "greater")) return "return self.x > rhs.x or (self.x == rhs.x and (self.y > rhs.y or (self.y == rhs.y and (self.z > rhs.z or (self.z == rhs.z and self.w > rhs.w)))));";
        if (std.mem.eql(u8, op, "greater_equal")) return "return self.x > rhs.x or (self.x == rhs.x and (self.y > rhs.y or (self.y == rhs.y and (self.z > rhs.z or (self.z == rhs.z and self.w >= rhs.w)))));";
    } else if (std.mem.eql(u8, r, "i64")) {
        if (std.mem.eql(u8, op, "multiply")) return "const V = @Vector(4, i32);\nconst s: i32 = @truncate(rhs);\nconst res = V{ self.x, self.y, self.z, self.w } *% @as(V, @splat(s));\nreturn .{ .x = res[0], .y = res[1], .z = res[2], .w = res[3] };";
    }
    return null;
}

fn colorOp(op: []const u8, rhs: ?[]const u8) ?[]const u8 {
    if (rhs == null) {
        if (std.mem.eql(u8, op, "negate")) return "const V = @Vector(4, f32);\nconst res = @as(V, @splat(1.0)) - V{ self.r, self.g, self.b, self.a };\nreturn .{ .r = res[0], .g = res[1], .b = res[2], .a = res[3] };";
        return null;
    }
    const r = rhs.?;
    if (std.mem.eql(u8, r, "Color")) {
        if (std.mem.eql(u8, op, "add")) return "const V = @Vector(4, f32);\nconst res = V{ self.r, self.g, self.b, self.a } + V{ rhs.r, rhs.g, rhs.b, rhs.a };\nreturn .{ .r = res[0], .g = res[1], .b = res[2], .a = res[3] };";
        if (std.mem.eql(u8, op, "subtract")) return "const V = @Vector(4, f32);\nconst res = V{ self.r, self.g, self.b, self.a } - V{ rhs.r, rhs.g, rhs.b, rhs.a };\nreturn .{ .r = res[0], .g = res[1], .b = res[2], .a = res[3] };";
        if (std.mem.eql(u8, op, "multiply")) return "const V = @Vector(4, f32);\nconst res = V{ self.r, self.g, self.b, self.a } * V{ rhs.r, rhs.g, rhs.b, rhs.a };\nreturn .{ .r = res[0], .g = res[1], .b = res[2], .a = res[3] };";
        if (std.mem.eql(u8, op, "divide")) return "const V = @Vector(4, f32);\nconst res = V{ self.r, self.g, self.b, self.a } / V{ rhs.r, rhs.g, rhs.b, rhs.a };\nreturn .{ .r = res[0], .g = res[1], .b = res[2], .a = res[3] };";
        if (std.mem.eql(u8, op, "equal")) return "const V = @Vector(4, f32);\nreturn @reduce(.And, V{ self.r, self.g, self.b, self.a } == V{ rhs.r, rhs.g, rhs.b, rhs.a });";
        if (std.mem.eql(u8, op, "not_equal")) return "const V = @Vector(4, f32);\nreturn @reduce(.Or, V{ self.r, self.g, self.b, self.a } != V{ rhs.r, rhs.g, rhs.b, rhs.a });";
    } else if (std.mem.eql(u8, r, "f64")) {
        if (std.mem.eql(u8, op, "multiply")) return "const V = @Vector(4, f32);\nconst s: f32 = @floatCast(rhs);\nconst res = V{ self.r, self.g, self.b, self.a } * @as(V, @splat(s));\nreturn .{ .r = res[0], .g = res[1], .b = res[2], .a = res[3] };";
        if (std.mem.eql(u8, op, "divide")) return "const V = @Vector(4, f32);\nconst s: f32 = @floatCast(rhs);\nconst res = V{ self.r, self.g, self.b, self.a } / @as(V, @splat(s));\nreturn .{ .r = res[0], .g = res[1], .b = res[2], .a = res[3] };";
    } else if (std.mem.eql(u8, r, "i64")) {
        if (std.mem.eql(u8, op, "multiply")) return "const V = @Vector(4, f32);\nconst s: f32 = @floatFromInt(rhs);\nconst res = V{ self.r, self.g, self.b, self.a } * @as(V, @splat(s));\nreturn .{ .r = res[0], .g = res[1], .b = res[2], .a = res[3] };";
        if (std.mem.eql(u8, op, "divide")) return "const V = @Vector(4, f32);\nconst s: f32 = @floatFromInt(rhs);\nconst res = V{ self.r, self.g, self.b, self.a } / @as(V, @splat(s));\nreturn .{ .r = res[0], .g = res[1], .b = res[2], .a = res[3] };";
    }
    return null;
}

fn quatOp(op: []const u8, rhs: ?[]const u8) ?[]const u8 {
    if (rhs == null) {
        if (std.mem.eql(u8, op, "negate")) return "const V = @Vector(4, @TypeOf(self.x));\nconst res = -V{ self.x, self.y, self.z, self.w };\nreturn .{ .x = res[0], .y = res[1], .z = res[2], .w = res[3] };";
        return null;
    }
    const r = rhs.?;
    if (std.mem.eql(u8, r, "Quaternion")) {
        if (std.mem.eql(u8, op, "add")) return "const V = @Vector(4, @TypeOf(self.x));\nconst res = V{ self.x, self.y, self.z, self.w } + V{ rhs.x, rhs.y, rhs.z, rhs.w };\nreturn .{ .x = res[0], .y = res[1], .z = res[2], .w = res[3] };";
        if (std.mem.eql(u8, op, "subtract")) return "const V = @Vector(4, @TypeOf(self.x));\nconst res = V{ self.x, self.y, self.z, self.w } - V{ rhs.x, rhs.y, rhs.z, rhs.w };\nreturn .{ .x = res[0], .y = res[1], .z = res[2], .w = res[3] };";
        if (std.mem.eql(u8, op, "multiply")) return
        \\const R = @TypeOf(self.x);
        \\const V = @Vector(4, R);
        \\const t0 = V{ self.w, self.w, self.w, self.w } * V{ rhs.x, rhs.y, rhs.z, rhs.w };
        \\const t1 = V{ self.x, self.y, self.z, -self.x } * V{ rhs.w, rhs.w, rhs.w, rhs.x };
        \\const t2 = V{ self.y, self.z, self.x, -self.y } * V{ rhs.z, rhs.x, rhs.y, rhs.y };
        \\const t3 = V{ self.z, self.x, self.y, self.z } * V{ rhs.y, rhs.z, rhs.x, rhs.z };
        \\const res = (t0 + t1) + (t2 - t3);
        \\return .{ .x = res[0], .y = res[1], .z = res[2], .w = res[3] };
        ;
        if (std.mem.eql(u8, op, "equal")) return "const V = @Vector(4, @TypeOf(self.x));\nreturn @reduce(.And, V{ self.x, self.y, self.z, self.w } == V{ rhs.x, rhs.y, rhs.z, rhs.w });";
        if (std.mem.eql(u8, op, "not_equal")) return "const V = @Vector(4, @TypeOf(self.x));\nreturn @reduce(.Or, V{ self.x, self.y, self.z, self.w } != V{ rhs.x, rhs.y, rhs.z, rhs.w });";
    } else if (std.mem.eql(u8, r, "Vector3")) {
        if (std.mem.eql(u8, op, "multiply")) return
        \\const uvx = self.y * rhs.z - self.z * rhs.y;
        \\const uvy = self.z * rhs.x - self.x * rhs.z;
        \\const uvz = self.x * rhs.y - self.y * rhs.x;
        \\const uuvx = self.y * uvz - self.z * uvy;
        \\const uuvy = self.z * uvx - self.x * uvz;
        \\const uuvz = self.x * uvy - self.y * uvx;
        \\return .{
        \\    .x = rhs.x + (uvx * self.w + uuvx) * 2.0,
        \\    .y = rhs.y + (uvy * self.w + uuvy) * 2.0,
        \\    .z = rhs.z + (uvz * self.w + uuvz) * 2.0,
        \\};
        ;
    } else if (std.mem.eql(u8, r, "f64")) {
        if (std.mem.eql(u8, op, "multiply")) return "const R = @TypeOf(self.x);\nconst V = @Vector(4, R);\nconst s: R = @floatCast(rhs);\nconst res = V{ self.x, self.y, self.z, self.w } * @as(V, @splat(s));\nreturn .{ .x = res[0], .y = res[1], .z = res[2], .w = res[3] };";
        if (std.mem.eql(u8, op, "divide")) return "const R = @TypeOf(self.x);\nconst V = @Vector(4, R);\nconst s: R = @floatCast(rhs);\nconst res = V{ self.x, self.y, self.z, self.w } / @as(V, @splat(s));\nreturn .{ .x = res[0], .y = res[1], .z = res[2], .w = res[3] };";
    } else if (std.mem.eql(u8, r, "i64")) {
        if (std.mem.eql(u8, op, "multiply")) return "const R = @TypeOf(self.x);\nconst V = @Vector(4, R);\nconst s: R = @floatFromInt(rhs);\nconst res = V{ self.x, self.y, self.z, self.w } * @as(V, @splat(s));\nreturn .{ .x = res[0], .y = res[1], .z = res[2], .w = res[3] };";
        if (std.mem.eql(u8, op, "divide")) return "const R = @TypeOf(self.x);\nconst V = @Vector(4, R);\nconst s: R = @floatFromInt(rhs);\nconst res = V{ self.x, self.y, self.z, self.w } / @as(V, @splat(s));\nreturn .{ .x = res[0], .y = res[1], .z = res[2], .w = res[3] };";
    }
    return null;
}

fn projectionOp(op: []const u8, rhs: ?[]const u8) ?[]const u8 {
    const r = rhs orelse return null;
    if (std.mem.eql(u8, r, "Vector4")) {
        if (std.mem.eql(u8, op, "multiply")) return
        \\const R = @TypeOf(self.x.x);
        \\const V = @Vector(4, R);
        \\const cx: V = .{ self.x.x, self.x.y, self.x.z, self.x.w };
        \\const cy: V = .{ self.y.x, self.y.y, self.y.z, self.y.w };
        \\const cz: V = .{ self.z.x, self.z.y, self.z.z, self.z.w };
        \\const cw: V = .{ self.w.x, self.w.y, self.w.z, self.w.w };
        \\const res = @mulAdd(V, cw, @as(V, @splat(rhs.w)), @mulAdd(V, cz, @as(V, @splat(rhs.z)), @mulAdd(V, cy, @as(V, @splat(rhs.y)), cx * @as(V, @splat(rhs.x)))));
        \\return .{ .x = res[0], .y = res[1], .z = res[2], .w = res[3] };
        ;
    } else if (std.mem.eql(u8, r, "Projection")) {
        if (std.mem.eql(u8, op, "multiply")) return
        \\return .{
        \\    .x = self.mulVector4(rhs.x),
        \\    .y = self.mulVector4(rhs.y),
        \\    .z = self.mulVector4(rhs.z),
        \\    .w = self.mulVector4(rhs.w),
        \\};
        ;
        if (std.mem.eql(u8, op, "equal")) return "return self.x.eql(rhs.x) and self.y.eql(rhs.y) and self.z.eql(rhs.z) and self.w.eql(rhs.w);";
        if (std.mem.eql(u8, op, "not_equal")) return "return self.x.notEql(rhs.x) or self.y.notEql(rhs.y) or self.z.notEql(rhs.z) or self.w.notEql(rhs.w);";
    }
    return null;
}

fn basisOp(op: []const u8, rhs: ?[]const u8) ?[]const u8 {
    const r = rhs orelse return null;
    if (std.mem.eql(u8, r, "Vector3")) {
        if (std.mem.eql(u8, op, "multiply")) return
        \\return .{
        \\    .x = self.x.x * rhs.x + self.x.y * rhs.y + self.x.z * rhs.z,
        \\    .y = self.y.x * rhs.x + self.y.y * rhs.y + self.y.z * rhs.z,
        \\    .z = self.z.x * rhs.x + self.z.y * rhs.y + self.z.z * rhs.z,
        \\};
        ;
    } else if (std.mem.eql(u8, r, "Basis")) {
        if (std.mem.eql(u8, op, "multiply")) return
        \\return .{
        \\    .x = .{
        \\        .x = self.x.x * rhs.x.x + self.x.y * rhs.y.x + self.x.z * rhs.z.x,
        \\        .y = self.x.x * rhs.x.y + self.x.y * rhs.y.y + self.x.z * rhs.z.y,
        \\        .z = self.x.x * rhs.x.z + self.x.y * rhs.y.z + self.x.z * rhs.z.z,
        \\    },
        \\    .y = .{
        \\        .x = self.y.x * rhs.x.x + self.y.y * rhs.y.x + self.y.z * rhs.z.x,
        \\        .y = self.y.x * rhs.x.y + self.y.y * rhs.y.y + self.y.z * rhs.z.y,
        \\        .z = self.y.x * rhs.x.z + self.y.y * rhs.y.z + self.y.z * rhs.z.z,
        \\    },
        \\    .z = .{
        \\        .x = self.z.x * rhs.x.x + self.z.y * rhs.y.x + self.z.z * rhs.z.x,
        \\        .y = self.z.x * rhs.x.y + self.z.y * rhs.y.y + self.z.z * rhs.z.y,
        \\        .z = self.z.x * rhs.x.z + self.z.y * rhs.y.z + self.z.z * rhs.z.z,
        \\    },
        \\};
        ;
        if (std.mem.eql(u8, op, "equal")) return "return self.x.eql(rhs.x) and self.y.eql(rhs.y) and self.z.eql(rhs.z);";
        if (std.mem.eql(u8, op, "not_equal")) return "return self.x.notEql(rhs.x) or self.y.notEql(rhs.y) or self.z.notEql(rhs.z);";
    } else if (std.mem.eql(u8, r, "f64")) {
        if (std.mem.eql(u8, op, "multiply")) return "return .{ .x = self.x.mulFloat(rhs), .y = self.y.mulFloat(rhs), .z = self.z.mulFloat(rhs) };";
        if (std.mem.eql(u8, op, "divide")) return "return .{ .x = self.x.divFloat(rhs), .y = self.y.divFloat(rhs), .z = self.z.divFloat(rhs) };";
    } else if (std.mem.eql(u8, r, "i64")) {
        if (std.mem.eql(u8, op, "multiply")) return "return .{ .x = self.x.mulInt(rhs), .y = self.y.mulInt(rhs), .z = self.z.mulInt(rhs) };";
        if (std.mem.eql(u8, op, "divide")) return "return .{ .x = self.x.divInt(rhs), .y = self.y.divInt(rhs), .z = self.z.divInt(rhs) };";
    }
    return null;
}

fn transform3dOp(op: []const u8, rhs: ?[]const u8) ?[]const u8 {
    const r = rhs orelse return null;
    if (std.mem.eql(u8, r, "Vector3")) {
        if (std.mem.eql(u8, op, "multiply")) return "return self.basis.mulVector3(rhs).add(self.origin);";
    } else if (std.mem.eql(u8, r, "AABB")) {
        if (std.mem.eql(u8, op, "multiply")) return
        \\const p0 = rhs.position;
        \\const p1 = rhs.position.add(rhs.size);
        \\const ex0 = self.basis.x.x * p0.x;
        \\const fx0 = self.basis.x.x * p1.x;
        \\const ex1 = self.basis.x.y * p0.y;
        \\const fx1 = self.basis.x.y * p1.y;
        \\const ex2 = self.basis.x.z * p0.z;
        \\const fx2 = self.basis.x.z * p1.z;
        \\const ey0 = self.basis.y.x * p0.x;
        \\const fy0 = self.basis.y.x * p1.x;
        \\const ey1 = self.basis.y.y * p0.y;
        \\const fy1 = self.basis.y.y * p1.y;
        \\const ey2 = self.basis.y.z * p0.z;
        \\const fy2 = self.basis.y.z * p1.z;
        \\const ez0 = self.basis.z.x * p0.x;
        \\const fz0 = self.basis.z.x * p1.x;
        \\const ez1 = self.basis.z.y * p0.y;
        \\const fz1 = self.basis.z.y * p1.y;
        \\const ez2 = self.basis.z.z * p0.z;
        \\const fz2 = self.basis.z.z * p1.z;
        \\const mn: Vector3 = .{
        \\    .x = self.origin.x + @min(ex0, fx0) + @min(ex1, fx1) + @min(ex2, fx2),
        \\    .y = self.origin.y + @min(ey0, fy0) + @min(ey1, fy1) + @min(ey2, fy2),
        \\    .z = self.origin.z + @min(ez0, fz0) + @min(ez1, fz1) + @min(ez2, fz2),
        \\};
        \\const mx: Vector3 = .{
        \\    .x = self.origin.x + @max(ex0, fx0) + @max(ex1, fx1) + @max(ex2, fx2),
        \\    .y = self.origin.y + @max(ey0, fy0) + @max(ey1, fy1) + @max(ey2, fy2),
        \\    .z = self.origin.z + @max(ez0, fz0) + @max(ez1, fz1) + @max(ez2, fz2),
        \\};
        \\return .{ .position = mn, .size = mx.sub(mn) };
        ;
    } else if (std.mem.eql(u8, r, "Plane")) {
        if (std.mem.eql(u8, op, "multiply")) return
        \\const point = self.mulVector3(rhs.normal.mulFloat(rhs.d));
        \\const normal = self.basis.inverse().transposed().mulVector3(rhs.normal).normalized();
        \\return .{ .normal = normal, .d = @floatCast(normal.dot(point)) };
        ;
    } else if (std.mem.eql(u8, r, "Transform3D")) {
        if (std.mem.eql(u8, op, "multiply")) return
        \\return .{
        \\    .basis = self.basis.mul(rhs.basis),
        \\    .origin = self.basis.mulVector3(rhs.origin).add(self.origin),
        \\};
        ;
        if (std.mem.eql(u8, op, "equal")) return "return self.basis.eql(rhs.basis) and self.origin.eql(rhs.origin);";
        if (std.mem.eql(u8, op, "not_equal")) return "return self.basis.notEql(rhs.basis) or self.origin.notEql(rhs.origin);";
    } else if (std.mem.eql(u8, r, "f64")) {
        if (std.mem.eql(u8, op, "multiply")) return "return .{ .basis = self.basis.mulFloat(rhs), .origin = self.origin.mulFloat(rhs) };";
        if (std.mem.eql(u8, op, "divide")) return "return .{ .basis = self.basis.divFloat(rhs), .origin = self.origin.divFloat(rhs) };";
    } else if (std.mem.eql(u8, r, "i64")) {
        if (std.mem.eql(u8, op, "multiply")) return "return .{ .basis = self.basis.mulInt(rhs), .origin = self.origin.mulInt(rhs) };";
        if (std.mem.eql(u8, op, "divide")) return "return .{ .basis = self.basis.divInt(rhs), .origin = self.origin.divInt(rhs) };";
    }
    return null;
}

fn transform2dOp(op: []const u8, rhs: ?[]const u8) ?[]const u8 {
    const r = rhs orelse return null;
    if (std.mem.eql(u8, r, "Vector2")) {
        if (std.mem.eql(u8, op, "multiply")) return
        \\return .{
        \\    .x = self.x.x * rhs.x + self.y.x * rhs.y + self.origin.x,
        \\    .y = self.x.y * rhs.x + self.y.y * rhs.y + self.origin.y,
        \\};
        ;
    } else if (std.mem.eql(u8, r, "Rect2")) {
        if (std.mem.eql(u8, op, "multiply")) return
        \\const x = self.x.mulFloat(rhs.size.x);
        \\const y = self.y.mulFloat(rhs.size.y);
        \\const pos = self.mulVector2(rhs.position);
        \\var new_rect: Rect2 = .{ .position = pos, .size = .{ .x = 0, .y = 0 } };
        \\new_rect = new_rect.expand(pos.add(x));
        \\new_rect = new_rect.expand(pos.add(y));
        \\new_rect = new_rect.expand(pos.add(x).add(y));
        \\return new_rect;
        ;
    } else if (std.mem.eql(u8, r, "Transform2D")) {
        if (std.mem.eql(u8, op, "multiply")) return
        \\return .{
        \\    .x = .{
        \\        .x = self.x.x * rhs.x.x + self.y.x * rhs.x.y,
        \\        .y = self.x.y * rhs.x.x + self.y.y * rhs.x.y,
        \\    },
        \\    .y = .{
        \\        .x = self.x.x * rhs.y.x + self.y.x * rhs.y.y,
        \\        .y = self.x.y * rhs.y.x + self.y.y * rhs.y.y,
        \\    },
        \\    .origin = .{
        \\        .x = self.x.x * rhs.origin.x + self.y.x * rhs.origin.y + self.origin.x,
        \\        .y = self.x.y * rhs.origin.x + self.y.y * rhs.origin.y + self.origin.y,
        \\    },
        \\};
        ;
        if (std.mem.eql(u8, op, "equal")) return "return self.x.eql(rhs.x) and self.y.eql(rhs.y) and self.origin.eql(rhs.origin);";
        if (std.mem.eql(u8, op, "not_equal")) return "return self.x.notEql(rhs.x) or self.y.notEql(rhs.y) or self.origin.notEql(rhs.origin);";
    } else if (std.mem.eql(u8, r, "f64")) {
        if (std.mem.eql(u8, op, "multiply")) return "return .{ .x = self.x.mulFloat(rhs), .y = self.y.mulFloat(rhs), .origin = self.origin.mulFloat(rhs) };";
        if (std.mem.eql(u8, op, "divide")) return "return .{ .x = self.x.divFloat(rhs), .y = self.y.divFloat(rhs), .origin = self.origin.divFloat(rhs) };";
    } else if (std.mem.eql(u8, r, "i64")) {
        if (std.mem.eql(u8, op, "multiply")) return "return .{ .x = self.x.mulInt(rhs), .y = self.y.mulInt(rhs), .origin = self.origin.mulInt(rhs) };";
        if (std.mem.eql(u8, op, "divide")) return "return .{ .x = self.x.divInt(rhs), .y = self.y.divInt(rhs), .origin = self.origin.divInt(rhs) };";
    }
    return null;
}

fn rect2Op(op: []const u8, rhs: ?[]const u8) ?[]const u8 {
    const r = rhs orelse return null;
    if (std.mem.eql(u8, r, "Rect2")) {
        if (std.mem.eql(u8, op, "equal")) return "return self.position.eql(rhs.position) and self.size.eql(rhs.size);";
        if (std.mem.eql(u8, op, "not_equal")) return "return self.position.notEql(rhs.position) or self.size.notEql(rhs.size);";
    } else if (std.mem.eql(u8, r, "Transform2D")) {
        if (std.mem.eql(u8, op, "multiply")) return "return rhs.inverse().mulRect2(self.*);";
    }
    return null;
}

fn rect2iOp(op: []const u8, rhs: ?[]const u8) ?[]const u8 {
    const r = rhs orelse return null;
    if (std.mem.eql(u8, r, "Rect2i")) {
        if (std.mem.eql(u8, op, "equal")) return "return self.position.eql(rhs.position) and self.size.eql(rhs.size);";
        if (std.mem.eql(u8, op, "not_equal")) return "return self.position.notEql(rhs.position) or self.size.notEql(rhs.size);";
    }
    return null;
}

fn aabbOp(op: []const u8, rhs: ?[]const u8) ?[]const u8 {
    const r = rhs orelse return null;
    if (std.mem.eql(u8, r, "AABB")) {
        if (std.mem.eql(u8, op, "equal")) return "return self.position.eql(rhs.position) and self.size.eql(rhs.size);";
        if (std.mem.eql(u8, op, "not_equal")) return "return self.position.notEql(rhs.position) or self.size.notEql(rhs.size);";
    } else if (std.mem.eql(u8, r, "Transform3D")) {
        if (std.mem.eql(u8, op, "multiply")) return "return rhs.inverse().mulAabb(self.*);";
    }
    return null;
}

fn planeOp(op: []const u8, rhs: ?[]const u8) ?[]const u8 {
    if (rhs == null) {
        if (std.mem.eql(u8, op, "negate")) return "return .{ .normal = self.normal.negate(), .d = -self.d };";
        return null;
    }
    const r = rhs.?;
    if (std.mem.eql(u8, r, "Plane")) {
        if (std.mem.eql(u8, op, "equal")) return "return self.normal.eql(rhs.normal) and self.d == rhs.d;";
        if (std.mem.eql(u8, op, "not_equal")) return "return self.normal.notEql(rhs.normal) or self.d != rhs.d;";
    } else if (std.mem.eql(u8, r, "Transform3D")) {
        if (std.mem.eql(u8, op, "multiply")) return
        \\const p0 = self.normal.mulFloat(self.d);
        \\const p1 = p0.add(self.normal);
        \\const inv_p0 = p0.mulTransform3d(rhs);
        \\const inv_p1 = p1.mulTransform3d(rhs);
        \\const normal = inv_p1.sub(inv_p0).normalized();
        \\return .{ .normal = normal, .d = @floatCast(normal.dot(inv_p0)) };
        ;
    }
    return null;
}

// ============================================================================
// Builtin Method Bodies
// ============================================================================

fn vec2Method(name: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, name, "lengthSquared")) return "return @as(f64, self.x) * @as(f64, self.x) + @as(f64, self.y) * @as(f64, self.y);";
    if (std.mem.eql(u8, name, "length")) return "return @sqrt(@as(f64, self.x) * @as(f64, self.x) + @as(f64, self.y) * @as(f64, self.y));";
    if (std.mem.eql(u8, name, "distanceSquaredTo")) return "const dx = @as(f64, self.x) - @as(f64, p_to.x);\nconst dy = @as(f64, self.y) - @as(f64, p_to.y);\nreturn dx * dx + dy * dy;";
    if (std.mem.eql(u8, name, "distanceTo")) return "const dx = @as(f64, self.x) - @as(f64, p_to.x);\nconst dy = @as(f64, self.y) - @as(f64, p_to.y);\nreturn @sqrt(dx * dx + dy * dy);";
    if (std.mem.eql(u8, name, "dot")) return "return @as(f64, self.x) * @as(f64, p_with.x) + @as(f64, self.y) * @as(f64, p_with.y);";
    if (std.mem.eql(u8, name, "cross")) return "return @as(f64, self.x) * @as(f64, p_with.y) - @as(f64, self.y) * @as(f64, p_with.x);";
    if (std.mem.eql(u8, name, "normalized")) return
    \\const l2 = self.x * self.x + self.y * self.y;
    \\if (l2 == 0) return .{ .x = 0, .y = 0 };
    \\const inv = 1.0 / @sqrt(l2);
    \\return .{ .x = self.x * inv, .y = self.y * inv };
    ;
    if (std.mem.eql(u8, name, "isNormalized")) return "return @abs(self.lengthSquared() - 1.0) < 0.001;";
    if (std.mem.eql(u8, name, "directionTo")) return "return p_to.sub(self.*).normalized();";
    if (std.mem.eql(u8, name, "lerp")) return "const R = @TypeOf(self.x);\nconst w: R = @floatCast(p_weight);\nreturn .{ .x = self.x + (p_to.x - self.x) * w, .y = self.y + (p_to.y - self.y) * w };";
    if (std.mem.eql(u8, name, "abs")) return "return .{ .x = @abs(self.x), .y = @abs(self.y) };";
    if (std.mem.eql(u8, name, "sign")) return "const R = @TypeOf(self.x);\nreturn .{ .x = if (self.x == 0) 0 else if (self.x < 0) @as(R, -1) else @as(R, 1), .y = if (self.y == 0) 0 else if (self.y < 0) @as(R, -1) else @as(R, 1) };";
    if (std.mem.eql(u8, name, "floor")) return "return .{ .x = @floor(self.x), .y = @floor(self.y) };";
    if (std.mem.eql(u8, name, "ceil")) return "return .{ .x = @ceil(self.x), .y = @ceil(self.y) };";
    if (std.mem.eql(u8, name, "round")) return "return .{ .x = @round(self.x), .y = @round(self.y) };";
    if (std.mem.eql(u8, name, "min")) return "return .{ .x = @min(self.x, p_with.x), .y = @min(self.y, p_with.y) };";
    if (std.mem.eql(u8, name, "max")) return "return .{ .x = @max(self.x, p_with.x), .y = @max(self.y, p_with.y) };";
    if (std.mem.eql(u8, name, "minf")) return "const R = @TypeOf(self.x);\nconst v: R = @floatCast(p_with);\nreturn .{ .x = @min(self.x, v), .y = @min(self.y, v) };";
    if (std.mem.eql(u8, name, "maxf")) return "const R = @TypeOf(self.x);\nconst v: R = @floatCast(p_with);\nreturn .{ .x = @max(self.x, v), .y = @max(self.y, v) };";
    if (std.mem.eql(u8, name, "minAxisIndex")) return "return if (self.x < self.y) 0 else 1;";
    if (std.mem.eql(u8, name, "maxAxisIndex")) return "return if (self.x < self.y) 1 else 0;";
    if (std.mem.eql(u8, name, "inverse")) return "return .{ .x = 1.0 / self.x, .y = 1.0 / self.y };";
    if (std.mem.eql(u8, name, "fromAngle")) return "const R = @TypeOf(Vector2.zero.x);\nreturn .{ .x = @as(R, @floatCast(@cos(p_angle))), .y = @as(R, @floatCast(@sin(p_angle))) };";
    if (std.mem.eql(u8, name, "bounce")) return "return self.sub(p_n.mulFloat(2.0 * self.dot(p_n)));";
    if (std.mem.eql(u8, name, "reflect")) return "return p_line.mulFloat(2.0 * self.dot(p_line)).sub(self.*);";
    if (std.mem.eql(u8, name, "clamp")) return "return .{ .x = if (self.x < p_min.x) p_min.x else if (self.x > p_max.x) p_max.x else self.x, .y = if (self.y < p_min.y) p_min.y else if (self.y > p_max.y) p_max.y else self.y };";
    if (std.mem.eql(u8, name, "clampf")) return "const R = @TypeOf(self.x);\nconst lo: R = @floatCast(p_min);\nconst hi: R = @floatCast(p_max);\nreturn .{ .x = if (self.x < lo) lo else if (self.x > hi) hi else self.x, .y = if (self.y < lo) lo else if (self.y > hi) hi else self.y };";
    if (std.mem.eql(u8, name, "orthogonal")) return "return .{ .x = self.y, .y = -self.x };";
    if (std.mem.eql(u8, name, "angle")) return "return std.math.atan2(@as(f64, self.y), @as(f64, self.x));";
    if (std.mem.eql(u8, name, "angleTo")) return "return std.math.atan2(self.cross(p_to), self.dot(p_to));";
    if (std.mem.eql(u8, name, "angleToPoint")) return "return p_to.sub(self.*).angle();";
    if (std.mem.eql(u8, name, "aspect")) return "return @as(f64, self.x) / @as(f64, self.y);";
    if (std.mem.eql(u8, name, "rotated")) return "const R = @TypeOf(self.x);\nconst s: R = @floatCast(@sin(p_angle));\nconst co: R = @floatCast(@cos(p_angle));\nreturn .{ .x = self.x * co - self.y * s, .y = self.x * s + self.y * co };";
    if (std.mem.eql(u8, name, "project")) return "return p_b.mulFloat(self.dot(p_b) / p_b.lengthSquared());";
    if (std.mem.eql(u8, name, "slide")) return "return self.sub(p_n.mulFloat(self.dot(p_n)));";
    if (std.mem.eql(u8, name, "moveToward")) return
    \\const vd = p_to.sub(self.*);
    \\const len = vd.length();
    \\if (len <= p_delta or len < 1e-5) return p_to;
    \\return self.add(vd.divFloat(len).mulFloat(p_delta));
    ;
    if (std.mem.eql(u8, name, "isZeroApprox")) return "return @abs(self.x) < 1e-5 and @abs(self.y) < 1e-5;";
    if (std.mem.eql(u8, name, "isEqualApprox")) return
    \\const R = @TypeOf(self.x);
    \\const eps: R = 1e-5;
    \\return (self.x == p_to.x or @abs(self.x - p_to.x) < @max(eps, eps * @abs(self.x))) and
    \\    (self.y == p_to.y or @abs(self.y - p_to.y) < @max(eps, eps * @abs(self.y)));
    ;
    if (std.mem.eql(u8, name, "isFinite")) return "return std.math.isFinite(self.x) and std.math.isFinite(self.y);";
    return null;
}

fn vec3Method(name: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, name, "lengthSquared")) return "return @as(f64, self.x) * @as(f64, self.x) + @as(f64, self.y) * @as(f64, self.y) + @as(f64, self.z) * @as(f64, self.z);";
    if (std.mem.eql(u8, name, "length")) return "return @sqrt(@as(f64, self.x) * @as(f64, self.x) + @as(f64, self.y) * @as(f64, self.y) + @as(f64, self.z) * @as(f64, self.z));";
    if (std.mem.eql(u8, name, "distanceSquaredTo")) return "const dx = @as(f64, self.x) - @as(f64, p_to.x);\nconst dy = @as(f64, self.y) - @as(f64, p_to.y);\nconst dz = @as(f64, self.z) - @as(f64, p_to.z);\nreturn dx * dx + dy * dy + dz * dz;";
    if (std.mem.eql(u8, name, "distanceTo")) return "const dx = @as(f64, self.x) - @as(f64, p_to.x);\nconst dy = @as(f64, self.y) - @as(f64, p_to.y);\nconst dz = @as(f64, self.z) - @as(f64, p_to.z);\nreturn @sqrt(dx * dx + dy * dy + dz * dz);";
    if (std.mem.eql(u8, name, "dot")) return "return @as(f64, self.x) * @as(f64, p_with.x) + @as(f64, self.y) * @as(f64, p_with.y) + @as(f64, self.z) * @as(f64, p_with.z);";
    if (std.mem.eql(u8, name, "cross")) return
    \\return .{
    \\    .x = self.y * p_with.z - self.z * p_with.y,
    \\    .y = self.z * p_with.x - self.x * p_with.z,
    \\    .z = self.x * p_with.y - self.y * p_with.x,
    \\};
    ;
    if (std.mem.eql(u8, name, "normalized")) return
    \\const l2 = self.x * self.x + self.y * self.y + self.z * self.z;
    \\if (l2 == 0) return .{ .x = 0, .y = 0, .z = 0 };
    \\const inv = 1.0 / @sqrt(l2);
    \\return .{ .x = self.x * inv, .y = self.y * inv, .z = self.z * inv };
    ;
    if (std.mem.eql(u8, name, "isNormalized")) return "return @abs(self.lengthSquared() - 1.0) < 0.001;";
    if (std.mem.eql(u8, name, "directionTo")) return "return p_to.sub(self.*).normalized();";
    if (std.mem.eql(u8, name, "lerp")) return "const R = @TypeOf(self.x);\nconst w: R = @floatCast(p_weight);\nreturn .{ .x = self.x + (p_to.x - self.x) * w, .y = self.y + (p_to.y - self.y) * w, .z = self.z + (p_to.z - self.z) * w };";
    if (std.mem.eql(u8, name, "abs")) return "return .{ .x = @abs(self.x), .y = @abs(self.y), .z = @abs(self.z) };";
    if (std.mem.eql(u8, name, "sign")) return "const R = @TypeOf(self.x);\nreturn .{ .x = if (self.x == 0) 0 else if (self.x < 0) @as(R, -1) else @as(R, 1), .y = if (self.y == 0) 0 else if (self.y < 0) @as(R, -1) else @as(R, 1), .z = if (self.z == 0) 0 else if (self.z < 0) @as(R, -1) else @as(R, 1) };";
    if (std.mem.eql(u8, name, "floor")) return "return .{ .x = @floor(self.x), .y = @floor(self.y), .z = @floor(self.z) };";
    if (std.mem.eql(u8, name, "ceil")) return "return .{ .x = @ceil(self.x), .y = @ceil(self.y), .z = @ceil(self.z) };";
    if (std.mem.eql(u8, name, "round")) return "return .{ .x = @round(self.x), .y = @round(self.y), .z = @round(self.z) };";
    if (std.mem.eql(u8, name, "min")) return "return .{ .x = @min(self.x, p_with.x), .y = @min(self.y, p_with.y), .z = @min(self.z, p_with.z) };";
    if (std.mem.eql(u8, name, "max")) return "return .{ .x = @max(self.x, p_with.x), .y = @max(self.y, p_with.y), .z = @max(self.z, p_with.z) };";
    if (std.mem.eql(u8, name, "minf")) return "const R = @TypeOf(self.x);\nconst v: R = @floatCast(p_with);\nreturn .{ .x = @min(self.x, v), .y = @min(self.y, v), .z = @min(self.z, v) };";
    if (std.mem.eql(u8, name, "maxf")) return "const R = @TypeOf(self.x);\nconst v: R = @floatCast(p_with);\nreturn .{ .x = @max(self.x, v), .y = @max(self.y, v), .z = @max(self.z, v) };";
    if (std.mem.eql(u8, name, "minAxisIndex")) return "return if (self.x < self.y) (if (self.x < self.z) @as(i64, 0) else 2) else (if (self.y < self.z) @as(i64, 1) else 2);";
    if (std.mem.eql(u8, name, "maxAxisIndex")) return "return if (self.x < self.y) (if (self.y < self.z) @as(i64, 2) else 1) else (if (self.x < self.z) @as(i64, 2) else 0);";
    if (std.mem.eql(u8, name, "bounce")) return "return self.sub(p_n.mulFloat(2.0 * self.dot(p_n)));";
    if (std.mem.eql(u8, name, "reflect")) return "return p_n.mulFloat(2.0 * self.dot(p_n)).sub(self.*);";
    if (std.mem.eql(u8, name, "rotated")) return "return Basis.initAxisAngle(p_axis, p_angle).mulVector3(self.*);";
    if (std.mem.eql(u8, name, "angleTo")) return "return std.math.atan2(self.cross(p_to).length(), self.dot(p_to));";
    if (std.mem.eql(u8, name, "signedAngleTo")) return
    \\const cr = self.cross(p_to);
    \\const ang = std.math.atan2(cr.length(), self.dot(p_to));
    \\return if (cr.dot(p_axis) < 0.0) -ang else ang;
    ;
    if (std.mem.eql(u8, name, "outer")) return
    \\return .{
    \\    .x = .{ .x = self.x * p_with.x, .y = self.x * p_with.y, .z = self.x * p_with.z },
    \\    .y = .{ .x = self.y * p_with.x, .y = self.y * p_with.y, .z = self.y * p_with.z },
    \\    .z = .{ .x = self.z * p_with.x, .y = self.z * p_with.y, .z = self.z * p_with.z },
    \\};
    ;
    if (std.mem.eql(u8, name, "clamp")) return "return .{ .x = if (self.x < p_min.x) p_min.x else if (self.x > p_max.x) p_max.x else self.x, .y = if (self.y < p_min.y) p_min.y else if (self.y > p_max.y) p_max.y else self.y, .z = if (self.z < p_min.z) p_min.z else if (self.z > p_max.z) p_max.z else self.z };";
    if (std.mem.eql(u8, name, "clampf")) return "const R = @TypeOf(self.x);\nconst lo: R = @floatCast(p_min);\nconst hi: R = @floatCast(p_max);\nreturn .{ .x = if (self.x < lo) lo else if (self.x > hi) hi else self.x, .y = if (self.y < lo) lo else if (self.y > hi) hi else self.y, .z = if (self.z < lo) lo else if (self.z > hi) hi else self.z };";
    if (std.mem.eql(u8, name, "inverse")) return "return .{ .x = 1.0 / self.x, .y = 1.0 / self.y, .z = 1.0 / self.z };";
    if (std.mem.eql(u8, name, "project")) return "return p_b.mulFloat(self.dot(p_b) / p_b.lengthSquared());";
    if (std.mem.eql(u8, name, "slide")) return "return self.sub(p_n.mulFloat(self.dot(p_n)));";
    if (std.mem.eql(u8, name, "moveToward")) return
    \\const vd = p_to.sub(self.*);
    \\const len = vd.length();
    \\if (len <= p_delta or len < 1e-5) return p_to;
    \\return self.add(vd.divFloat(len).mulFloat(p_delta));
    ;
    if (std.mem.eql(u8, name, "isZeroApprox")) return "return @abs(self.x) < 1e-5 and @abs(self.y) < 1e-5 and @abs(self.z) < 1e-5;";
    if (std.mem.eql(u8, name, "isEqualApprox")) return
    \\const R = @TypeOf(self.x);
    \\const eps: R = 1e-5;
    \\return (self.x == p_to.x or @abs(self.x - p_to.x) < @max(eps, eps * @abs(self.x))) and
    \\    (self.y == p_to.y or @abs(self.y - p_to.y) < @max(eps, eps * @abs(self.y))) and
    \\    (self.z == p_to.z or @abs(self.z - p_to.z) < @max(eps, eps * @abs(self.z)));
    ;
    if (std.mem.eql(u8, name, "isFinite")) return "return std.math.isFinite(self.x) and std.math.isFinite(self.y) and std.math.isFinite(self.z);";
    return null;
}

fn vec4Method(name: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, name, "lengthSquared")) return "const a = @Vector(4, f64){ self.x, self.y, self.z, self.w };\nreturn @reduce(.Add, a * a);";
    if (std.mem.eql(u8, name, "length")) return "return @sqrt(self.lengthSquared());";
    if (std.mem.eql(u8, name, "distanceSquaredTo")) return "const d = @Vector(4, f64){ self.x, self.y, self.z, self.w } - @Vector(4, f64){ p_to.x, p_to.y, p_to.z, p_to.w };\nreturn @reduce(.Add, d * d);";
    if (std.mem.eql(u8, name, "distanceTo")) return "return @sqrt(self.distanceSquaredTo(p_to));";
    if (std.mem.eql(u8, name, "dot")) return "const a = @Vector(4, f64){ self.x, self.y, self.z, self.w };\nconst b = @Vector(4, f64){ p_with.x, p_with.y, p_with.z, p_with.w };\nreturn @reduce(.Add, a * b);";
    if (std.mem.eql(u8, name, "normalized")) return
    \\const R = @TypeOf(self.x);
    \\const V = @Vector(4, R);
    \\const a: V = .{ self.x, self.y, self.z, self.w };
    \\const l2: R = @reduce(.Add, a * a);
    \\if (l2 == 0) return .{ .x = 0, .y = 0, .z = 0, .w = 0 };
    \\const r = a * @as(V, @splat(1.0 / @sqrt(l2)));
    \\return .{ .x = r[0], .y = r[1], .z = r[2], .w = r[3] };
    ;
    if (std.mem.eql(u8, name, "isNormalized")) return "return @abs(self.lengthSquared() - 1.0) < 0.001;";
    if (std.mem.eql(u8, name, "directionTo")) return "return p_to.sub(self.*).normalized();";
    if (std.mem.eql(u8, name, "lerp")) return
    \\const R = @TypeOf(self.x);
    \\const V = @Vector(4, R);
    \\const a: V = .{ self.x, self.y, self.z, self.w };
    \\const b: V = .{ p_to.x, p_to.y, p_to.z, p_to.w };
    \\const w: R = @floatCast(p_weight);
    \\const r = @mulAdd(V, b - a, @as(V, @splat(w)), a);
    \\return .{ .x = r[0], .y = r[1], .z = r[2], .w = r[3] };
    ;
    if (std.mem.eql(u8, name, "abs")) return "const V = @Vector(4, @TypeOf(self.x));\nconst r = @abs(V{ self.x, self.y, self.z, self.w });\nreturn .{ .x = r[0], .y = r[1], .z = r[2], .w = r[3] };";
    if (std.mem.eql(u8, name, "floor")) return "const V = @Vector(4, @TypeOf(self.x));\nconst r = @floor(V{ self.x, self.y, self.z, self.w });\nreturn .{ .x = r[0], .y = r[1], .z = r[2], .w = r[3] };";
    if (std.mem.eql(u8, name, "ceil")) return "const V = @Vector(4, @TypeOf(self.x));\nconst r = @ceil(V{ self.x, self.y, self.z, self.w });\nreturn .{ .x = r[0], .y = r[1], .z = r[2], .w = r[3] };";
    if (std.mem.eql(u8, name, "round")) return "const V = @Vector(4, @TypeOf(self.x));\nconst r = @round(V{ self.x, self.y, self.z, self.w });\nreturn .{ .x = r[0], .y = r[1], .z = r[2], .w = r[3] };";
    if (std.mem.eql(u8, name, "min")) return "const V = @Vector(4, @TypeOf(self.x));\nconst r = @min(V{ self.x, self.y, self.z, self.w }, V{ p_with.x, p_with.y, p_with.z, p_with.w });\nreturn .{ .x = r[0], .y = r[1], .z = r[2], .w = r[3] };";
    if (std.mem.eql(u8, name, "max")) return "const V = @Vector(4, @TypeOf(self.x));\nconst r = @max(V{ self.x, self.y, self.z, self.w }, V{ p_with.x, p_with.y, p_with.z, p_with.w });\nreturn .{ .x = r[0], .y = r[1], .z = r[2], .w = r[3] };";
    if (std.mem.eql(u8, name, "minf")) return "const R = @TypeOf(self.x);\nconst V = @Vector(4, R);\nconst s: R = @floatCast(p_with);\nconst r = @min(V{ self.x, self.y, self.z, self.w }, @as(V, @splat(s)));\nreturn .{ .x = r[0], .y = r[1], .z = r[2], .w = r[3] };";
    if (std.mem.eql(u8, name, "maxf")) return "const R = @TypeOf(self.x);\nconst V = @Vector(4, R);\nconst s: R = @floatCast(p_with);\nconst r = @max(V{ self.x, self.y, self.z, self.w }, @as(V, @splat(s)));\nreturn .{ .x = r[0], .y = r[1], .z = r[2], .w = r[3] };";
    if (std.mem.eql(u8, name, "sign")) return "const R = @TypeOf(self.x);\nconst V = @Vector(4, R);\nconst v: V = .{ self.x, self.y, self.z, self.w };\nconst z: V = @splat(0.0);\nconst r = @select(R, v == z, z, @select(R, v < z, @as(V, @splat(-1.0)), @select(R, v > z, @as(V, @splat(1.0)), v)));\nreturn .{ .x = r[0], .y = r[1], .z = r[2], .w = r[3] };";
    if (std.mem.eql(u8, name, "minAxisIndex")) return "var idx: i64 = 0;\nvar m = self.x;\nif (self.y <= m) { m = self.y; idx = 1; }\nif (self.z <= m) { m = self.z; idx = 2; }\nif (self.w <= m) { idx = 3; }\nreturn idx;";
    if (std.mem.eql(u8, name, "maxAxisIndex")) return "var idx: i64 = 0;\nvar m = self.x;\nif (self.y > m) { m = self.y; idx = 1; }\nif (self.z > m) { m = self.z; idx = 2; }\nif (self.w > m) { idx = 3; }\nreturn idx;";
    if (std.mem.eql(u8, name, "clamp")) return
    \\const R = @TypeOf(self.x);
    \\const V = @Vector(4, R);
    \\const v: V = .{ self.x, self.y, self.z, self.w };
    \\const lo: V = .{ p_min.x, p_min.y, p_min.z, p_min.w };
    \\const hi: V = .{ p_max.x, p_max.y, p_max.z, p_max.w };
    \\const r = @select(R, v < lo, lo, @select(R, v > hi, hi, v));
    \\return .{ .x = r[0], .y = r[1], .z = r[2], .w = r[3] };
    ;
    if (std.mem.eql(u8, name, "clampf")) return
    \\const R = @TypeOf(self.x);
    \\const V = @Vector(4, R);
    \\const v: V = .{ self.x, self.y, self.z, self.w };
    \\const lo_s: R = @floatCast(p_min);
    \\const hi_s: R = @floatCast(p_max);
    \\const lo: V = @splat(lo_s);
    \\const hi: V = @splat(hi_s);
    \\const r = @select(R, v < lo, lo, @select(R, v > hi, hi, v));
    \\return .{ .x = r[0], .y = r[1], .z = r[2], .w = r[3] };
    ;
    if (std.mem.eql(u8, name, "inverse")) return "const R = @TypeOf(self.x);\nconst V = @Vector(4, R);\nconst r = @as(V, @splat(1.0)) / V{ self.x, self.y, self.z, self.w };\nreturn .{ .x = r[0], .y = r[1], .z = r[2], .w = r[3] };";
    if (std.mem.eql(u8, name, "isZeroApprox")) return "const R = @TypeOf(self.x);\nconst V = @Vector(4, R);\nreturn @reduce(.And, @abs(V{ self.x, self.y, self.z, self.w }) < @as(V, @splat(1e-5)));";
    if (std.mem.eql(u8, name, "isEqualApprox")) return
    \\const R = @TypeOf(self.x);
    \\const V = @Vector(4, R);
    \\const a: V = .{ self.x, self.y, self.z, self.w };
    \\const b: V = .{ p_to.x, p_to.y, p_to.z, p_to.w };
    \\const eps: V = @splat(1e-5);
    \\const tol = @max(eps, eps * @abs(a));
    \\const eq = a == b;
    \\return @reduce(.And, @select(bool, eq, eq, @abs(a - b) < tol));
    ;
    if (std.mem.eql(u8, name, "isFinite")) return "return std.math.isFinite(self.x) and std.math.isFinite(self.y) and std.math.isFinite(self.z) and std.math.isFinite(self.w);";
    return null;
}

fn vec2iMethod(name: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, name, "lengthSquared")) return "const x: i64 = self.x;\nconst y: i64 = self.y;\nreturn x * x + y * y;";
    if (std.mem.eql(u8, name, "length")) return "return @sqrt(@as(f64, @floatFromInt(self.lengthSquared())));";
    if (std.mem.eql(u8, name, "distanceSquaredTo")) return "const dx: i64 = @as(i64, self.x) - @as(i64, p_to.x);\nconst dy: i64 = @as(i64, self.y) - @as(i64, p_to.y);\nreturn dx * dx + dy * dy;";
    if (std.mem.eql(u8, name, "distanceTo")) return "return @sqrt(@as(f64, @floatFromInt(self.distanceSquaredTo(p_to))));";
    if (std.mem.eql(u8, name, "abs")) return "return .{ .x = if (self.x < 0) -%self.x else self.x, .y = if (self.y < 0) -%self.y else self.y };";
    if (std.mem.eql(u8, name, "sign")) return "return .{ .x = if (self.x == 0) 0 else if (self.x < 0) -1 else 1, .y = if (self.y == 0) 0 else if (self.y < 0) -1 else 1 };";
    if (std.mem.eql(u8, name, "min")) return "return .{ .x = @min(self.x, p_with.x), .y = @min(self.y, p_with.y) };";
    if (std.mem.eql(u8, name, "max")) return "return .{ .x = @max(self.x, p_with.x), .y = @max(self.y, p_with.y) };";
    if (std.mem.eql(u8, name, "minAxisIndex")) return "return if (self.x < self.y) 0 else 1;";
    if (std.mem.eql(u8, name, "maxAxisIndex")) return "return if (self.x < self.y) 1 else 0;";
    if (std.mem.eql(u8, name, "clamp")) return "return .{ .x = if (self.x < p_min.x) p_min.x else if (self.x > p_max.x) p_max.x else self.x, .y = if (self.y < p_min.y) p_min.y else if (self.y > p_max.y) p_max.y else self.y };";
    return null;
}

fn vec3iMethod(name: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, name, "lengthSquared")) return "const x: i64 = self.x;\nconst y: i64 = self.y;\nconst z: i64 = self.z;\nreturn x * x + y * y + z * z;";
    if (std.mem.eql(u8, name, "length")) return "return @sqrt(@as(f64, @floatFromInt(self.lengthSquared())));";
    if (std.mem.eql(u8, name, "distanceSquaredTo")) return "const dx: i64 = @as(i64, self.x) - @as(i64, p_to.x);\nconst dy: i64 = @as(i64, self.y) - @as(i64, p_to.y);\nconst dz: i64 = @as(i64, self.z) - @as(i64, p_to.z);\nreturn dx * dx + dy * dy + dz * dz;";
    if (std.mem.eql(u8, name, "distanceTo")) return "return @sqrt(@as(f64, @floatFromInt(self.distanceSquaredTo(p_to))));";
    if (std.mem.eql(u8, name, "abs")) return "return .{ .x = if (self.x < 0) -%self.x else self.x, .y = if (self.y < 0) -%self.y else self.y, .z = if (self.z < 0) -%self.z else self.z };";
    if (std.mem.eql(u8, name, "sign")) return "return .{ .x = if (self.x == 0) 0 else if (self.x < 0) -1 else 1, .y = if (self.y == 0) 0 else if (self.y < 0) -1 else 1, .z = if (self.z == 0) 0 else if (self.z < 0) -1 else 1 };";
    if (std.mem.eql(u8, name, "min")) return "return .{ .x = @min(self.x, p_with.x), .y = @min(self.y, p_with.y), .z = @min(self.z, p_with.z) };";
    if (std.mem.eql(u8, name, "max")) return "return .{ .x = @max(self.x, p_with.x), .y = @max(self.y, p_with.y), .z = @max(self.z, p_with.z) };";
    if (std.mem.eql(u8, name, "minAxisIndex")) return "return if (self.x < self.y) (if (self.x < self.z) @as(i64, 0) else 2) else (if (self.y < self.z) @as(i64, 1) else 2);";
    if (std.mem.eql(u8, name, "maxAxisIndex")) return "return if (self.x < self.y) (if (self.y < self.z) @as(i64, 2) else 1) else (if (self.x < self.z) @as(i64, 2) else 0);";
    if (std.mem.eql(u8, name, "clamp")) return "return .{ .x = if (self.x < p_min.x) p_min.x else if (self.x > p_max.x) p_max.x else self.x, .y = if (self.y < p_min.y) p_min.y else if (self.y > p_max.y) p_max.y else self.y, .z = if (self.z < p_min.z) p_min.z else if (self.z > p_max.z) p_max.z else self.z };";
    return null;
}

fn vec4iMethod(name: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, name, "lengthSquared")) return "const v = @Vector(4, i64){ self.x, self.y, self.z, self.w };\nreturn @reduce(.Add, v * v);";
    if (std.mem.eql(u8, name, "length")) return "return @sqrt(@as(f64, @floatFromInt(self.lengthSquared())));";
    if (std.mem.eql(u8, name, "distanceSquaredTo")) return "const d = @Vector(4, i64){ self.x, self.y, self.z, self.w } - @Vector(4, i64){ p_to.x, p_to.y, p_to.z, p_to.w };\nreturn @reduce(.Add, d * d);";
    if (std.mem.eql(u8, name, "distanceTo")) return "return @sqrt(@as(f64, @floatFromInt(self.distanceSquaredTo(p_to))));";
    if (std.mem.eql(u8, name, "abs")) return "const V = @Vector(4, i32);\nconst v: V = .{ self.x, self.y, self.z, self.w };\nconst r = @select(i32, v < @as(V, @splat(0)), -%v, v);\nreturn .{ .x = r[0], .y = r[1], .z = r[2], .w = r[3] };";
    if (std.mem.eql(u8, name, "sign")) return "const V = @Vector(4, i32);\nconst v: V = .{ self.x, self.y, self.z, self.w };\nconst z: V = @splat(0);\nconst r = @select(i32, v == z, z, @select(i32, v < z, @as(V, @splat(-1)), @as(V, @splat(1))));\nreturn .{ .x = r[0], .y = r[1], .z = r[2], .w = r[3] };";
    if (std.mem.eql(u8, name, "min")) return "const V = @Vector(4, i32);\nconst r = @min(V{ self.x, self.y, self.z, self.w }, V{ p_with.x, p_with.y, p_with.z, p_with.w });\nreturn .{ .x = r[0], .y = r[1], .z = r[2], .w = r[3] };";
    if (std.mem.eql(u8, name, "max")) return "const V = @Vector(4, i32);\nconst r = @max(V{ self.x, self.y, self.z, self.w }, V{ p_with.x, p_with.y, p_with.z, p_with.w });\nreturn .{ .x = r[0], .y = r[1], .z = r[2], .w = r[3] };";
    if (std.mem.eql(u8, name, "clamp")) return
    \\const V = @Vector(4, i32);
    \\const v: V = .{ self.x, self.y, self.z, self.w };
    \\const lo: V = .{ p_min.x, p_min.y, p_min.z, p_min.w };
    \\const hi: V = .{ p_max.x, p_max.y, p_max.z, p_max.w };
    \\const r = @select(i32, v < lo, lo, @select(i32, v > hi, hi, v));
    \\return .{ .x = r[0], .y = r[1], .z = r[2], .w = r[3] };
    ;
    return null;
}

fn colorMethod(name: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, name, "inverted")) return "const V = @Vector(4, f32);\nconst r = @as(V, @splat(1.0)) - V{ self.r, self.g, self.b, 0.0 };\nreturn .{ .r = r[0], .g = r[1], .b = r[2], .a = self.a };";
    if (std.mem.eql(u8, name, "lerp")) return
    \\const V = @Vector(4, f32);
    \\const a: V = .{ self.r, self.g, self.b, self.a };
    \\const b: V = .{ p_to.r, p_to.g, p_to.b, p_to.a };
    \\const w: f32 = @floatCast(p_weight);
    \\const r = @mulAdd(V, b - a, @as(V, @splat(w)), a);
    \\return .{ .r = r[0], .g = r[1], .b = r[2], .a = r[3] };
    ;
    if (std.mem.eql(u8, name, "lightened")) return
    \\const V = @Vector(4, f32);
    \\const a: V = .{ self.r, self.g, self.b, self.a };
    \\const amt: f32 = @floatCast(p_amount);
    \\const r = @mulAdd(V, @as(V, @splat(1.0)) - a, V{ amt, amt, amt, 0.0 }, a);
    \\return .{ .r = r[0], .g = r[1], .b = r[2], .a = self.a };
    ;
    if (std.mem.eql(u8, name, "darkened")) return
    \\const V = @Vector(4, f32);
    \\const s: f32 = @floatCast(1.0 - p_amount);
    \\const r = V{ self.r, self.g, self.b, self.a } * V{ s, s, s, 1.0 };
    \\return .{ .r = r[0], .g = r[1], .b = r[2], .a = self.a };
    ;
    if (std.mem.eql(u8, name, "blend")) return
    \\const V = @Vector(4, f32);
    \\const sa: f32 = 1.0 - p_over.a;
    \\const out_a: f32 = self.a * sa + p_over.a;
    \\if (out_a == 0.0) return .{ .r = 0, .g = 0, .b = 0, .a = 0 };
    \\const a_v: V = .{ self.r, self.g, self.b, 0.0 };
    \\const o_v: V = .{ p_over.r, p_over.g, p_over.b, 0.0 };
    \\const rgb = @mulAdd(V, a_v, @as(V, @splat(self.a * sa)), o_v * @as(V, @splat(p_over.a))) / @as(V, @splat(out_a));
    \\return .{ .r = rgb[0], .g = rgb[1], .b = rgb[2], .a = out_a };
    ;
    if (std.mem.eql(u8, name, "getLuminance")) return "return 0.2126 * @as(f64, self.r) + 0.7152 * @as(f64, self.g) + 0.0722 * @as(f64, self.b);";
    if (std.mem.eql(u8, name, "srgbToLinear")) return
    \\return .{
    \\    .r = if (self.r < 0.04045) self.r * (1.0 / 12.92) else std.math.pow(f32, (self.r + 0.055) * (1.0 / 1.055), 2.4),
    \\    .g = if (self.g < 0.04045) self.g * (1.0 / 12.92) else std.math.pow(f32, (self.g + 0.055) * (1.0 / 1.055), 2.4),
    \\    .b = if (self.b < 0.04045) self.b * (1.0 / 12.92) else std.math.pow(f32, (self.b + 0.055) * (1.0 / 1.055), 2.4),
    \\    .a = self.a,
    \\};
    ;
    if (std.mem.eql(u8, name, "linearToSrgb")) return
    \\return .{
    \\    .r = if (self.r < 0.0031308) 12.92 * self.r else 1.055 * std.math.pow(f32, self.r, 1.0 / 2.4) - 0.055,
    \\    .g = if (self.g < 0.0031308) 12.92 * self.g else 1.055 * std.math.pow(f32, self.g, 1.0 / 2.4) - 0.055,
    \\    .b = if (self.b < 0.0031308) 12.92 * self.b else 1.055 * std.math.pow(f32, self.b, 1.0 / 2.4) - 0.055,
    \\    .a = self.a,
    \\};
    ;
    if (std.mem.eql(u8, name, "isEqualApprox")) return
    \\const V = @Vector(4, f32);
    \\const a: V = .{ self.r, self.g, self.b, self.a };
    \\const b: V = .{ p_to.r, p_to.g, p_to.b, p_to.a };
    \\const eps: V = @splat(1e-5);
    \\const tol = @max(eps, eps * @abs(a));
    \\const eq = a == b;
    \\return @reduce(.And, @select(bool, eq, eq, @abs(a - b) < tol));
    ;
    return null;
}

fn quatMethod(name: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, name, "lengthSquared")) return "const a = @Vector(4, f64){ self.x, self.y, self.z, self.w };\nreturn @reduce(.Add, a * a);";
    if (std.mem.eql(u8, name, "length")) return "return @sqrt(self.lengthSquared());";
    if (std.mem.eql(u8, name, "dot")) return "const a = @Vector(4, f64){ self.x, self.y, self.z, self.w };\nconst b = @Vector(4, f64){ p_with.x, p_with.y, p_with.z, p_with.w };\nreturn @reduce(.Add, a * b);";
    if (std.mem.eql(u8, name, "normalized")) return
    \\const R = @TypeOf(self.x);
    \\const V = @Vector(4, R);
    \\const a: V = .{ self.x, self.y, self.z, self.w };
    \\const inv: R = 1.0 / @sqrt(@reduce(.Add, a * a));
    \\const r = a * @as(V, @splat(inv));
    \\return .{ .x = r[0], .y = r[1], .z = r[2], .w = r[3] };
    ;
    if (std.mem.eql(u8, name, "isNormalized")) return "return @abs(self.lengthSquared() - 1.0) < 0.001;";
    if (std.mem.eql(u8, name, "inverse")) return "const R = @TypeOf(self.x);\nconst V = @Vector(4, R);\nconst r = V{ self.x, self.y, self.z, self.w } * V{ -1.0, -1.0, -1.0, 1.0 };\nreturn .{ .x = r[0], .y = r[1], .z = r[2], .w = r[3] };";
    if (std.mem.eql(u8, name, "angleTo")) return
    \\const d = self.dot(p_to);
    \\const v = d * d * 2.0 - 1.0;
    \\const clamped = if (v < -1.0) @as(f64, -1.0) else if (v > 1.0) @as(f64, 1.0) else v;
    \\return std.math.acos(clamped);
    ;
    if (std.mem.eql(u8, name, "slerp")) return
    \\const R = @TypeOf(self.x);
    \\const V = @Vector(4, R);
    \\const a: V = .{ self.x, self.y, self.z, self.w };
    \\var to1: V = .{ p_to.x, p_to.y, p_to.z, p_to.w };
    \\var cosom = self.dot(p_to);
    \\if (cosom < 0.0) {
    \\    cosom = -cosom;
    \\    to1 = -to1;
    \\}
    \\var scale0: R = undefined;
    \\var scale1: R = undefined;
    \\if ((1.0 - cosom) > 1e-5) {
    \\    const omega = std.math.acos(if (cosom > 1.0) @as(f64, 1.0) else cosom);
    \\    const sinom = @sin(omega);
    \\    scale0 = @floatCast(@sin((1.0 - p_weight) * omega) / sinom);
    \\    scale1 = @floatCast(@sin(p_weight * omega) / sinom);
    \\} else {
    \\    scale0 = @floatCast(1.0 - p_weight);
    \\    scale1 = @floatCast(p_weight);
    \\}
    \\const res = @mulAdd(V, to1, @as(V, @splat(scale1)), a * @as(V, @splat(scale0)));
    \\return .{ .x = res[0], .y = res[1], .z = res[2], .w = res[3] };
    ;
    if (std.mem.eql(u8, name, "slerpni")) return
    \\const R = @TypeOf(self.x);
    \\const V = @Vector(4, R);
    \\const a: V = .{ self.x, self.y, self.z, self.w };
    \\const b: V = .{ p_to.x, p_to.y, p_to.z, p_to.w };
    \\const dot_v = self.dot(p_to);
    \\if (@abs(dot_v) > 0.9999) return self.*;
    \\const theta = std.math.acos(if (dot_v < -1.0) @as(f64, -1.0) else if (dot_v > 1.0) @as(f64, 1.0) else dot_v);
    \\const sin_t = 1.0 / @sin(theta);
    \\const nf: R = @floatCast(@sin(p_weight * theta) * sin_t);
    \\const pf: R = @floatCast(@sin((1.0 - p_weight) * theta) * sin_t);
    \\const res = @mulAdd(V, b, @as(V, @splat(nf)), a * @as(V, @splat(pf)));
    \\return .{ .x = res[0], .y = res[1], .z = res[2], .w = res[3] };
    ;
    if (std.mem.eql(u8, name, "getAxis")) return
    \\if (@abs(self.w) > 1.0 - 1e-5) return .{ .x = self.x, .y = self.y, .z = self.z };
    \\const sq = 1.0 - @as(f64, self.w) * @as(f64, self.w);
    \\if (sq <= 0.0) return .{ .x = self.x, .y = self.y, .z = self.z };
    \\const R = @TypeOf(self.x);
    \\const inv: R = @floatCast(1.0 / @sqrt(sq));
    \\return .{ .x = self.x * inv, .y = self.y * inv, .z = self.z * inv };
    ;
    if (std.mem.eql(u8, name, "getAngle")) return
    \\const w: f64 = if (self.w < -1.0) -1.0 else if (self.w > 1.0) 1.0 else self.w;
    \\return 2.0 * std.math.acos(w);
    ;
    if (std.mem.eql(u8, name, "isFinite")) return "return std.math.isFinite(self.x) and std.math.isFinite(self.y) and std.math.isFinite(self.z) and std.math.isFinite(self.w);";
    if (std.mem.eql(u8, name, "isEqualApprox")) return
    \\const R = @TypeOf(self.x);
    \\const V = @Vector(4, R);
    \\const a: V = .{ self.x, self.y, self.z, self.w };
    \\const b: V = .{ p_to.x, p_to.y, p_to.z, p_to.w };
    \\const eps: V = @splat(1e-5);
    \\const tol = @max(eps, eps * @abs(a));
    \\const eq = a == b;
    \\return @reduce(.And, @select(bool, eq, eq, @abs(a - b) < tol));
    ;
    return null;
}

fn projectionMethod(name: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, name, "flippedY")) return "return .{ .x = self.x, .y = self.y.negate(), .z = self.z, .w = self.w };";
    if (std.mem.eql(u8, name, "isOrthogonal")) return "return self.w.w == 1.0;";
    if (std.mem.eql(u8, name, "jitterOffseted")) return "return .{ .x = self.x, .y = self.y, .z = self.z, .w = .{ .x = self.w.x + p_offset.x, .y = self.w.y + p_offset.y, .z = self.w.z, .w = self.w.w } };";
    if (std.mem.eql(u8, name, "determinant")) return
    \\const m00: f64 = self.x.x;
    \\const m01: f64 = self.x.y;
    \\const m02: f64 = self.x.z;
    \\const m03: f64 = self.x.w;
    \\const m10: f64 = self.y.x;
    \\const m11: f64 = self.y.y;
    \\const m12: f64 = self.y.z;
    \\const m13: f64 = self.y.w;
    \\const m20: f64 = self.z.x;
    \\const m21: f64 = self.z.y;
    \\const m22: f64 = self.z.z;
    \\const m23: f64 = self.z.w;
    \\const m30: f64 = self.w.x;
    \\const m31: f64 = self.w.y;
    \\const m32: f64 = self.w.z;
    \\const m33: f64 = self.w.w;
    \\return m03 * m12 * m21 * m30 - m02 * m13 * m21 * m30 - m03 * m11 * m22 * m30 + m01 * m13 * m22 * m30 +
    \\    m02 * m11 * m23 * m30 - m01 * m12 * m23 * m30 - m03 * m12 * m20 * m31 + m02 * m13 * m20 * m31 +
    \\    m03 * m10 * m22 * m31 - m00 * m13 * m22 * m31 - m02 * m10 * m23 * m31 + m00 * m12 * m23 * m31 +
    \\    m03 * m11 * m20 * m32 - m01 * m13 * m20 * m32 - m03 * m10 * m21 * m32 + m00 * m13 * m21 * m32 +
    \\    m01 * m10 * m23 * m32 - m00 * m11 * m23 * m32 - m02 * m11 * m20 * m33 + m01 * m12 * m20 * m33 +
    \\    m02 * m10 * m21 * m33 - m00 * m12 * m21 * m33 - m01 * m10 * m22 * m33 + m00 * m11 * m22 * m33;
    ;
    return null;
}

fn basisMethod(name: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, name, "transposed")) return
    \\return .{
    \\    .x = .{ .x = self.x.x, .y = self.y.x, .z = self.z.x },
    \\    .y = .{ .x = self.x.y, .y = self.y.y, .z = self.z.y },
    \\    .z = .{ .x = self.x.z, .y = self.y.z, .z = self.z.z },
    \\};
    ;
    if (std.mem.eql(u8, name, "tdotx")) return "return @as(f64, self.x.x) * @as(f64, p_with.x) + @as(f64, self.y.x) * @as(f64, p_with.y) + @as(f64, self.z.x) * @as(f64, p_with.z);";
    if (std.mem.eql(u8, name, "tdoty")) return "return @as(f64, self.x.y) * @as(f64, p_with.x) + @as(f64, self.y.y) * @as(f64, p_with.y) + @as(f64, self.z.y) * @as(f64, p_with.z);";
    if (std.mem.eql(u8, name, "tdotz")) return "return @as(f64, self.x.z) * @as(f64, p_with.x) + @as(f64, self.y.z) * @as(f64, p_with.y) + @as(f64, self.z.z) * @as(f64, p_with.z);";
    if (std.mem.eql(u8, name, "determinant")) return
    \\const xx: f64 = self.x.x;
    \\const xy: f64 = self.x.y;
    \\const xz: f64 = self.x.z;
    \\const yx: f64 = self.y.x;
    \\const yy: f64 = self.y.y;
    \\const yz: f64 = self.y.z;
    \\const zx: f64 = self.z.x;
    \\const zy: f64 = self.z.y;
    \\const zz: f64 = self.z.z;
    \\return xx * (yy * zz - zy * yz) - yx * (xy * zz - zy * xz) + zx * (xy * yz - yy * xz);
    ;
    if (std.mem.eql(u8, name, "fromScale")) return
    \\return .{
    \\    .x = .{ .x = p_scale.x, .y = 0, .z = 0 },
    \\    .y = .{ .x = 0, .y = p_scale.y, .z = 0 },
    \\    .z = .{ .x = 0, .y = 0, .z = p_scale.z },
    \\};
    ;
    if (std.mem.eql(u8, name, "scaled")) return
    \\return .{
    \\    .x = .{ .x = self.x.x * p_scale.x, .y = self.x.y * p_scale.x, .z = self.x.z * p_scale.x },
    \\    .y = .{ .x = self.y.x * p_scale.y, .y = self.y.y * p_scale.y, .z = self.y.z * p_scale.y },
    \\    .z = .{ .x = self.z.x * p_scale.z, .y = self.z.y * p_scale.z, .z = self.z.z * p_scale.z },
    \\};
    ;
    if (std.mem.eql(u8, name, "scaledLocal")) return
    \\return .{
    \\    .x = self.x.mul(p_scale),
    \\    .y = self.y.mul(p_scale),
    \\    .z = self.z.mul(p_scale),
    \\};
    ;
    if (std.mem.eql(u8, name, "inverse")) return
    \\const c00 = self.y.y * self.z.z - self.y.z * self.z.y;
    \\const c10 = self.y.z * self.z.x - self.y.x * self.z.z;
    \\const c20 = self.y.x * self.z.y - self.y.y * self.z.x;
    \\const det = self.x.x * c00 + self.x.y * c10 + self.x.z * c20;
    \\const s = 1.0 / det;
    \\return .{
    \\    .x = .{
    \\        .x = c00 * s,
    \\        .y = (self.x.z * self.z.y - self.x.y * self.z.z) * s,
    \\        .z = (self.x.y * self.y.z - self.x.z * self.y.y) * s,
    \\    },
    \\    .y = .{
    \\        .x = c10 * s,
    \\        .y = (self.x.x * self.z.z - self.x.z * self.z.x) * s,
    \\        .z = (self.x.z * self.y.x - self.x.x * self.y.z) * s,
    \\    },
    \\    .z = .{
    \\        .x = c20 * s,
    \\        .y = (self.x.y * self.z.x - self.x.x * self.z.y) * s,
    \\        .z = (self.x.x * self.y.y - self.x.y * self.y.x) * s,
    \\    },
    \\};
    ;
    if (std.mem.eql(u8, name, "isFinite")) return "return self.x.isFinite() and self.y.isFinite() and self.z.isFinite();";
    if (std.mem.eql(u8, name, "isEqualApprox")) return "return self.x.isEqualApprox(p_b.x) and self.y.isEqualApprox(p_b.y) and self.z.isEqualApprox(p_b.z);";
    if (std.mem.eql(u8, name, "orthonormalized")) return
    \\const cx: Vector3 = .{ .x = self.x.x, .y = self.y.x, .z = self.z.x };
    \\const cy: Vector3 = .{ .x = self.x.y, .y = self.y.y, .z = self.z.y };
    \\const cz: Vector3 = .{ .x = self.x.z, .y = self.y.z, .z = self.z.z };
    \\const nx = cx.normalized();
    \\const ny = cy.sub(nx.mulFloat(nx.dot(cy))).normalized();
    \\const nz = cz.sub(nx.mulFloat(nx.dot(cz))).sub(ny.mulFloat(ny.dot(cz))).normalized();
    \\return .{
    \\    .x = .{ .x = nx.x, .y = ny.x, .z = nz.x },
    \\    .y = .{ .x = nx.y, .y = ny.y, .z = nz.y },
    \\    .z = .{ .x = nx.z, .y = ny.z, .z = nz.z },
    \\};
    ;
    if (std.mem.eql(u8, name, "rotated")) return "return Basis.initAxisAngle(p_axis, p_angle).mul(self.*);";
    if (std.mem.eql(u8, name, "getScale")) return
    \\const R = @TypeOf(self.x.x);
    \\const det_sign: f64 = if (self.determinant() < 0.0) -1.0 else 1.0;
    \\const sx = @sqrt(@as(f64, self.x.x) * self.x.x + @as(f64, self.y.x) * self.y.x + @as(f64, self.z.x) * self.z.x);
    \\const sy = @sqrt(@as(f64, self.x.y) * self.x.y + @as(f64, self.y.y) * self.y.y + @as(f64, self.z.y) * self.z.y);
    \\const sz = @sqrt(@as(f64, self.x.z) * self.x.z + @as(f64, self.y.z) * self.y.z + @as(f64, self.z.z) * self.z.z);
    \\return .{ .x = @as(R, @floatCast(det_sign * sx)), .y = @as(R, @floatCast(det_sign * sy)), .z = @as(R, @floatCast(det_sign * sz)) };
    ;
    if (std.mem.eql(u8, name, "isOrthonormal")) return
    \\return @abs(self.x.lengthSquared() - 1.0) < 1e-5 and
    \\    @abs(self.y.lengthSquared() - 1.0) < 1e-5 and
    \\    @abs(self.z.lengthSquared() - 1.0) < 1e-5 and
    \\    @abs(self.x.dot(self.y)) < 1e-5 and
    \\    @abs(self.x.dot(self.z)) < 1e-5 and
    \\    @abs(self.y.dot(self.z)) < 1e-5;
    ;
    if (std.mem.eql(u8, name, "getRotationQuaternion")) return
    \\const R = @TypeOf(self.x.x);
    \\var m = self.orthonormalized();
    \\if (m.determinant() < 0.0) {
    \\    m = .{ .x = m.x.negate(), .y = m.y.negate(), .z = m.z.negate() };
    \\}
    \\const trace: f64 = @as(f64, m.x.x) + @as(f64, m.y.y) + @as(f64, m.z.z);
    \\if (trace > 0.0) {
    \\    const s = @sqrt(trace + 1.0);
    \\    const inv = 0.5 / s;
    \\    return .{
    \\        .x = @as(R, @floatCast((@as(f64, m.z.y) - m.y.z) * inv)),
    \\        .y = @as(R, @floatCast((@as(f64, m.x.z) - m.z.x) * inv)),
    \\        .z = @as(R, @floatCast((@as(f64, m.y.x) - m.x.y) * inv)),
    \\        .w = @as(R, @floatCast(s * 0.5)),
    \\    };
    \\}
    \\if (m.x.x >= m.y.y and m.x.x >= m.z.z) {
    \\    const s = @sqrt(1.0 + @as(f64, m.x.x) - m.y.y - m.z.z);
    \\    const inv = 0.5 / s;
    \\    return .{
    \\        .x = @as(R, @floatCast(0.5 * s)),
    \\        .y = @as(R, @floatCast((@as(f64, m.x.y) + m.y.x) * inv)),
    \\        .z = @as(R, @floatCast((@as(f64, m.x.z) + m.z.x) * inv)),
    \\        .w = @as(R, @floatCast((@as(f64, m.z.y) - m.y.z) * inv)),
    \\    };
    \\}
    \\if (m.y.y >= m.z.z) {
    \\    const s = @sqrt(1.0 + @as(f64, m.y.y) - m.x.x - m.z.z);
    \\    const inv = 0.5 / s;
    \\    return .{
    \\        .x = @as(R, @floatCast((@as(f64, m.x.y) + m.y.x) * inv)),
    \\        .y = @as(R, @floatCast(0.5 * s)),
    \\        .z = @as(R, @floatCast((@as(f64, m.y.z) + m.z.y) * inv)),
    \\        .w = @as(R, @floatCast((@as(f64, m.x.z) - m.z.x) * inv)),
    \\    };
    \\}
    \\const s = @sqrt(1.0 + @as(f64, m.z.z) - m.x.x - m.y.y);
    \\const inv = 0.5 / s;
    \\return .{
    \\    .x = @as(R, @floatCast((@as(f64, m.x.z) + m.z.x) * inv)),
    \\    .y = @as(R, @floatCast((@as(f64, m.y.z) + m.z.y) * inv)),
    \\    .z = @as(R, @floatCast(0.5 * s)),
    \\    .w = @as(R, @floatCast((@as(f64, m.y.x) - m.x.y) * inv)),
    \\};
    ;
    return null;
}

fn transform3dMethod(name: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, name, "translated")) return "return .{ .basis = self.basis, .origin = self.origin.add(p_offset) };";
    if (std.mem.eql(u8, name, "translatedLocal")) return "return .{ .basis = self.basis, .origin = self.origin.add(self.basis.mulVector3(p_offset)) };";
    if (std.mem.eql(u8, name, "scaled")) return "return .{ .basis = self.basis.scaled(p_scale), .origin = self.origin.mul(p_scale) };";
    if (std.mem.eql(u8, name, "scaledLocal")) return "return .{ .basis = self.basis.scaledLocal(p_scale), .origin = self.origin };";
    if (std.mem.eql(u8, name, "inverse")) return
    \\const b = self.basis.transposed();
    \\return .{ .basis = b, .origin = b.mulVector3(self.origin.negate()) };
    ;
    if (std.mem.eql(u8, name, "affineInverse")) return
    \\const b = self.basis.inverse();
    \\return .{ .basis = b, .origin = b.mulVector3(self.origin.negate()) };
    ;
    if (std.mem.eql(u8, name, "isFinite")) return "return self.basis.isFinite() and self.origin.isFinite();";
    if (std.mem.eql(u8, name, "isEqualApprox")) return "return self.basis.isEqualApprox(p_xform.basis) and self.origin.isEqualApprox(p_xform.origin);";
    if (std.mem.eql(u8, name, "orthonormalized")) return "return .{ .basis = self.basis.orthonormalized(), .origin = self.origin };";
    if (std.mem.eql(u8, name, "rotated")) return "const rot = Basis.initAxisAngle(p_axis, p_angle);\nreturn .{ .basis = rot.mul(self.basis), .origin = rot.mulVector3(self.origin) };";
    if (std.mem.eql(u8, name, "rotatedLocal")) return "return .{ .basis = self.basis.mul(Basis.initAxisAngle(p_axis, p_angle)), .origin = self.origin };";
    return null;
}

fn rect2Method(name: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, name, "getCenter")) return "return .{ .x = self.position.x + self.size.x * 0.5, .y = self.position.y + self.size.y * 0.5 };";
    if (std.mem.eql(u8, name, "getArea")) return "return @as(f64, self.size.x) * @as(f64, self.size.y);";
    if (std.mem.eql(u8, name, "hasArea")) return "return self.size.x > 0 and self.size.y > 0;";
    if (std.mem.eql(u8, name, "hasPoint")) return "return p_point.x >= self.position.x and p_point.y >= self.position.y and p_point.x < self.position.x + self.size.x and p_point.y < self.position.y + self.size.y;";
    if (std.mem.eql(u8, name, "encloses")) return "return p_b.position.x >= self.position.x and p_b.position.y >= self.position.y and p_b.position.x + p_b.size.x <= self.position.x + self.size.x and p_b.position.y + p_b.size.y <= self.position.y + self.size.y;";
    if (std.mem.eql(u8, name, "intersection")) return
    \\const x0 = @max(self.position.x, p_b.position.x);
    \\const y0 = @max(self.position.y, p_b.position.y);
    \\const x1 = @min(self.position.x + self.size.x, p_b.position.x + p_b.size.x);
    \\const y1 = @min(self.position.y + self.size.y, p_b.position.y + p_b.size.y);
    \\if (x1 <= x0 or y1 <= y0) return .{ .position = .{ .x = 0, .y = 0 }, .size = .{ .x = 0, .y = 0 } };
    \\return .{ .position = .{ .x = x0, .y = y0 }, .size = .{ .x = x1 - x0, .y = y1 - y0 } };
    ;
    if (std.mem.eql(u8, name, "merge")) return
    \\const x0 = @min(self.position.x, p_b.position.x);
    \\const y0 = @min(self.position.y, p_b.position.y);
    \\const x1 = @max(self.position.x + self.size.x, p_b.position.x + p_b.size.x);
    \\const y1 = @max(self.position.y + self.size.y, p_b.position.y + p_b.size.y);
    \\return .{ .position = .{ .x = x0, .y = y0 }, .size = .{ .x = x1 - x0, .y = y1 - y0 } };
    ;
    if (std.mem.eql(u8, name, "expand")) return
    \\var x0 = self.position.x;
    \\var y0 = self.position.y;
    \\var x1 = x0 + self.size.x;
    \\var y1 = y0 + self.size.y;
    \\if (p_to.x < x0) x0 = p_to.x;
    \\if (p_to.y < y0) y0 = p_to.y;
    \\if (p_to.x > x1) x1 = p_to.x;
    \\if (p_to.y > y1) y1 = p_to.y;
    \\return .{ .position = .{ .x = x0, .y = y0 }, .size = .{ .x = x1 - x0, .y = y1 - y0 } };
    ;
    if (std.mem.eql(u8, name, "grow")) return "const R = @TypeOf(self.position.x);\nconst d: R = @floatCast(p_amount);\nconst d2 = d * 2.0;\nreturn .{ .position = .{ .x = self.position.x - d, .y = self.position.y - d }, .size = .{ .x = self.size.x + d2, .y = self.size.y + d2 } };";
    if (std.mem.eql(u8, name, "growSide")) return "return self.growIndividual(if (p_side == 0) p_amount else 0.0, if (p_side == 1) p_amount else 0.0, if (p_side == 2) p_amount else 0.0, if (p_side == 3) p_amount else 0.0);";
    if (std.mem.eql(u8, name, "growIndividual")) return "const R = @TypeOf(self.position.x);\nconst l: R = @floatCast(p_left);\nconst t: R = @floatCast(p_top);\nconst r: R = @floatCast(p_right);\nconst b: R = @floatCast(p_bottom);\nreturn .{ .position = .{ .x = self.position.x - l, .y = self.position.y - t }, .size = .{ .x = self.size.x + l + r, .y = self.size.y + t + b } };";
    if (std.mem.eql(u8, name, "getSupport")) return "return .{ .x = if (p_direction.x > 0) self.position.x + self.size.x else self.position.x, .y = if (p_direction.y > 0) self.position.y + self.size.y else self.position.y };";
    if (std.mem.eql(u8, name, "abs")) return "return .{ .position = .{ .x = self.position.x + @min(self.size.x, 0), .y = self.position.y + @min(self.size.y, 0) }, .size = self.size.abs() };";
    if (std.mem.eql(u8, name, "isFinite")) return "return self.position.isFinite() and self.size.isFinite();";
    if (std.mem.eql(u8, name, "isEqualApprox")) return "return self.position.isEqualApprox(p_rect.position) and self.size.isEqualApprox(p_rect.size);";
    return null;
}

fn aabbMethod(name: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, name, "getCenter")) return "return .{ .x = self.position.x + self.size.x * 0.5, .y = self.position.y + self.size.y * 0.5, .z = self.position.z + self.size.z * 0.5 };";
    if (std.mem.eql(u8, name, "getVolume")) return "return @as(f64, self.size.x) * @as(f64, self.size.y) * @as(f64, self.size.z);";
    if (std.mem.eql(u8, name, "hasVolume")) return "return self.size.x > 0 and self.size.y > 0 and self.size.z > 0;";
    if (std.mem.eql(u8, name, "hasSurface")) return "return self.size.x > 0 or self.size.y > 0 or self.size.z > 0;";
    if (std.mem.eql(u8, name, "hasPoint")) return "return p_point.x >= self.position.x and p_point.y >= self.position.y and p_point.z >= self.position.z and p_point.x <= self.position.x + self.size.x and p_point.y <= self.position.y + self.size.y and p_point.z <= self.position.z + self.size.z;";
    if (std.mem.eql(u8, name, "intersects")) return
    \\if (self.position.x >= p_with.position.x + p_with.size.x) return false;
    \\if (self.position.x + self.size.x <= p_with.position.x) return false;
    \\if (self.position.y >= p_with.position.y + p_with.size.y) return false;
    \\if (self.position.y + self.size.y <= p_with.position.y) return false;
    \\if (self.position.z >= p_with.position.z + p_with.size.z) return false;
    \\if (self.position.z + self.size.z <= p_with.position.z) return false;
    \\return true;
    ;
    if (std.mem.eql(u8, name, "encloses")) return
    \\return self.position.x <= p_with.position.x and self.position.x + self.size.x >= p_with.position.x + p_with.size.x and
    \\    self.position.y <= p_with.position.y and self.position.y + self.size.y >= p_with.position.y + p_with.size.y and
    \\    self.position.z <= p_with.position.z and self.position.z + self.size.z >= p_with.position.z + p_with.size.z;
    ;
    if (std.mem.eql(u8, name, "intersection")) return
    \\const s0 = self.position;
    \\const s1 = self.position.add(self.size);
    \\const d0 = p_with.position;
    \\const d1 = p_with.position.add(p_with.size);
    \\if (s0.x > d1.x or s1.x < d0.x or s0.y > d1.y or s1.y < d0.y or s0.z > d1.z or s1.z < d0.z) {
    \\    return .{ .position = .{ .x = 0, .y = 0, .z = 0 }, .size = .{ .x = 0, .y = 0, .z = 0 } };
    \\}
    \\const mn: Vector3 = .{ .x = @max(s0.x, d0.x), .y = @max(s0.y, d0.y), .z = @max(s0.z, d0.z) };
    \\const mx: Vector3 = .{ .x = @min(s1.x, d1.x), .y = @min(s1.y, d1.y), .z = @min(s1.z, d1.z) };
    \\return .{ .position = mn, .size = mx.sub(mn) };
    ;
    if (std.mem.eql(u8, name, "merge")) return
    \\const mn = self.position.min(p_with.position);
    \\const mx = self.position.add(self.size).max(p_with.position.add(p_with.size));
    \\return .{ .position = mn, .size = mx.sub(mn) };
    ;
    if (std.mem.eql(u8, name, "expand")) return
    \\const mn = self.position.min(p_to_point);
    \\const mx = self.position.add(self.size).max(p_to_point);
    \\return .{ .position = mn, .size = mx.sub(mn) };
    ;
    if (std.mem.eql(u8, name, "grow")) return "const R = @TypeOf(self.position.x);\nconst d: R = @floatCast(p_by);\nconst d2 = d * 2.0;\nreturn .{ .position = .{ .x = self.position.x - d, .y = self.position.y - d, .z = self.position.z - d }, .size = .{ .x = self.size.x + d2, .y = self.size.y + d2, .z = self.size.z + d2 } };";
    if (std.mem.eql(u8, name, "getSupport")) return
    \\const he = self.size.mulFloat(0.5);
    \\const ofs = self.position.add(he);
    \\return .{
    \\    .x = ofs.x + (if (p_direction.x > 0) he.x else -he.x),
    \\    .y = ofs.y + (if (p_direction.y > 0) he.y else -he.y),
    \\    .z = ofs.z + (if (p_direction.z > 0) he.z else -he.z),
    \\};
    ;
    if (std.mem.eql(u8, name, "getEndpoint")) return
    \\if (p_idx < 0 or p_idx > 7) return .{ .x = 0, .y = 0, .z = 0 };
    \\return .{
    \\    .x = if ((p_idx & 4) != 0) self.position.x + self.size.x else self.position.x,
    \\    .y = if ((p_idx & 2) != 0) self.position.y + self.size.y else self.position.y,
    \\    .z = if ((p_idx & 1) != 0) self.position.z + self.size.z else self.position.z,
    \\};
    ;
    if (std.mem.eql(u8, name, "getLongestAxisIndex")) return "var idx: i64 = 0;\nvar m = self.size.x;\nif (self.size.y > m) { m = self.size.y; idx = 1; }\nif (self.size.z > m) { idx = 2; }\nreturn idx;";
    if (std.mem.eql(u8, name, "getShortestAxisIndex")) return "var idx: i64 = 0;\nvar m = self.size.x;\nif (self.size.y < m) { m = self.size.y; idx = 1; }\nif (self.size.z < m) { idx = 2; }\nreturn idx;";
    if (std.mem.eql(u8, name, "getLongestAxis")) return
    \\if (self.size.x >= self.size.y and self.size.x >= self.size.z) return .{ .x = 1, .y = 0, .z = 0 };
    \\if (self.size.y >= self.size.z) return .{ .x = 0, .y = 1, .z = 0 };
    \\return .{ .x = 0, .y = 0, .z = 1 };
    ;
    if (std.mem.eql(u8, name, "getLongestAxisSize")) return "return @max(@as(f64, self.size.x), @max(@as(f64, self.size.y), @as(f64, self.size.z)));";
    if (std.mem.eql(u8, name, "getShortestAxis")) return
    \\if (self.size.x <= self.size.y and self.size.x <= self.size.z) return .{ .x = 1, .y = 0, .z = 0 };
    \\if (self.size.y <= self.size.z) return .{ .x = 0, .y = 1, .z = 0 };
    \\return .{ .x = 0, .y = 0, .z = 1 };
    ;
    if (std.mem.eql(u8, name, "getShortestAxisSize")) return "return @min(@as(f64, self.size.x), @min(@as(f64, self.size.y), @as(f64, self.size.z)));";
    if (std.mem.eql(u8, name, "intersectsPlane")) return
    \\const he = self.size.mulFloat(0.5);
    \\const ctr = self.position.add(he);
    \\const ahe = he.abs();
    \\const dist = p_plane.distanceTo(ctr);
    \\const rad = @abs(@as(f64, p_plane.normal.x)) * @as(f64, ahe.x) + @abs(@as(f64, p_plane.normal.y)) * @as(f64, ahe.y) + @abs(@as(f64, p_plane.normal.z)) * @as(f64, ahe.z);
    \\return (dist + rad > 0.0) and (dist - rad <= 0.0);
    ;
    if (std.mem.eql(u8, name, "abs")) return "return .{ .position = .{ .x = self.position.x + @min(self.size.x, 0), .y = self.position.y + @min(self.size.y, 0), .z = self.position.z + @min(self.size.z, 0) }, .size = self.size.abs() };";
    if (std.mem.eql(u8, name, "isFinite")) return "return self.position.isFinite() and self.size.isFinite();";
    if (std.mem.eql(u8, name, "isEqualApprox")) return "return self.position.isEqualApprox(p_aabb.position) and self.size.isEqualApprox(p_aabb.size);";
    return null;
}

fn transform2dMethod(name: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, name, "getOrigin")) return "return self.origin;";
    if (std.mem.eql(u8, name, "getRotation")) return "return std.math.atan2(@as(f64, self.x.y), @as(f64, self.x.x));";
    if (std.mem.eql(u8, name, "getScale")) return "const R = @TypeOf(self.x.x);\nconst det_sign: f64 = if (self.determinant() < 0.0) -1.0 else 1.0;\nreturn .{ .x = @as(R, @floatCast(self.x.length())), .y = @as(R, @floatCast(det_sign * self.y.length())) };";
    if (std.mem.eql(u8, name, "rotated")) return "return Transform2d.initRotationPosition(p_angle, .{ .x = 0, .y = 0 }).mul(self.*);";
    if (std.mem.eql(u8, name, "rotatedLocal")) return "return self.mul(Transform2d.initRotationPosition(p_angle, .{ .x = 0, .y = 0 }));";
    if (std.mem.eql(u8, name, "determinant")) return "return @as(f64, self.x.x) * @as(f64, self.y.y) - @as(f64, self.x.y) * @as(f64, self.y.x);";
    if (std.mem.eql(u8, name, "basisXform")) return "return .{ .x = self.x.x * p_v.x + self.y.x * p_v.y, .y = self.x.y * p_v.x + self.y.y * p_v.y };";
    if (std.mem.eql(u8, name, "basisXformInv")) return "return .{ .x = self.x.x * p_v.x + self.x.y * p_v.y, .y = self.y.x * p_v.x + self.y.y * p_v.y };";
    if (std.mem.eql(u8, name, "translated")) return "return .{ .x = self.x, .y = self.y, .origin = self.origin.add(p_offset) };";
    if (std.mem.eql(u8, name, "translatedLocal")) return "return .{ .x = self.x, .y = self.y, .origin = self.origin.add(self.basisXform(p_offset)) };";
    if (std.mem.eql(u8, name, "scaled")) return "return .{ .x = .{ .x = self.x.x * p_scale.x, .y = self.x.y * p_scale.y }, .y = .{ .x = self.y.x * p_scale.x, .y = self.y.y * p_scale.y }, .origin = self.origin.mul(p_scale) };";
    if (std.mem.eql(u8, name, "scaledLocal")) return "return .{ .x = self.x.mulFloat(p_scale.x), .y = self.y.mulFloat(p_scale.y), .origin = self.origin };";
    if (std.mem.eql(u8, name, "inverse")) return
    \\const nx: Vector2 = .{ .x = self.x.x, .y = self.y.x };
    \\const ny: Vector2 = .{ .x = self.x.y, .y = self.y.y };
    \\return .{
    \\    .x = nx,
    \\    .y = ny,
    \\    .origin = .{
    \\        .x = -(nx.x * self.origin.x + ny.x * self.origin.y),
    \\        .y = -(nx.y * self.origin.x + ny.y * self.origin.y),
    \\    },
    \\};
    ;
    if (std.mem.eql(u8, name, "affineInverse")) return
    \\const det = self.x.x * self.y.y - self.x.y * self.y.x;
    \\const idet = 1.0 / det;
    \\const nx: Vector2 = .{ .x = self.y.y * idet, .y = -self.x.y * idet };
    \\const ny: Vector2 = .{ .x = -self.y.x * idet, .y = self.x.x * idet };
    \\return .{
    \\    .x = nx,
    \\    .y = ny,
    \\    .origin = .{
    \\        .x = -(nx.x * self.origin.x + ny.x * self.origin.y),
    \\        .y = -(nx.y * self.origin.x + ny.y * self.origin.y),
    \\    },
    \\};
    ;
    if (std.mem.eql(u8, name, "isFinite")) return "return self.x.isFinite() and self.y.isFinite() and self.origin.isFinite();";
    if (std.mem.eql(u8, name, "isEqualApprox")) return "return self.x.isEqualApprox(p_xform.x) and self.y.isEqualApprox(p_xform.y) and self.origin.isEqualApprox(p_xform.origin);";
    return null;
}

fn rect2iMethod(name: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, name, "getCenter")) return "return .{ .x = self.position.x +% @divTrunc(self.size.x, 2), .y = self.position.y +% @divTrunc(self.size.y, 2) };";
    if (std.mem.eql(u8, name, "getArea")) return "return @as(i64, self.size.x) * @as(i64, self.size.y);";
    if (std.mem.eql(u8, name, "hasArea")) return "return self.size.x > 0 and self.size.y > 0;";
    if (std.mem.eql(u8, name, "hasPoint")) return "return p_point.x >= self.position.x and p_point.y >= self.position.y and p_point.x < self.position.x +% self.size.x and p_point.y < self.position.y +% self.size.y;";
    if (std.mem.eql(u8, name, "intersects")) return
    \\if (self.position.x >= p_b.position.x +% p_b.size.x) return false;
    \\if (self.position.x +% self.size.x <= p_b.position.x) return false;
    \\if (self.position.y >= p_b.position.y +% p_b.size.y) return false;
    \\if (self.position.y +% self.size.y <= p_b.position.y) return false;
    \\return true;
    ;
    if (std.mem.eql(u8, name, "encloses")) return "return p_b.position.x >= self.position.x and p_b.position.y >= self.position.y and p_b.position.x +% p_b.size.x <= self.position.x +% self.size.x and p_b.position.y +% p_b.size.y <= self.position.y +% self.size.y;";
    if (std.mem.eql(u8, name, "intersection")) return
    \\const x0 = @max(self.position.x, p_b.position.x);
    \\const y0 = @max(self.position.y, p_b.position.y);
    \\const x1 = @min(self.position.x +% self.size.x, p_b.position.x +% p_b.size.x);
    \\const y1 = @min(self.position.y +% self.size.y, p_b.position.y +% p_b.size.y);
    \\if (x1 <= x0 or y1 <= y0) return .{ .position = .{ .x = 0, .y = 0 }, .size = .{ .x = 0, .y = 0 } };
    \\return .{ .position = .{ .x = x0, .y = y0 }, .size = .{ .x = x1 -% x0, .y = y1 -% y0 } };
    ;
    if (std.mem.eql(u8, name, "merge")) return
    \\const x0 = @min(self.position.x, p_b.position.x);
    \\const y0 = @min(self.position.y, p_b.position.y);
    \\const x1 = @max(self.position.x +% self.size.x, p_b.position.x +% p_b.size.x);
    \\const y1 = @max(self.position.y +% self.size.y, p_b.position.y +% p_b.size.y);
    \\return .{ .position = .{ .x = x0, .y = y0 }, .size = .{ .x = x1 -% x0, .y = y1 -% y0 } };
    ;
    if (std.mem.eql(u8, name, "expand")) return
    \\var x0 = self.position.x;
    \\var y0 = self.position.y;
    \\var x1 = x0 +% self.size.x;
    \\var y1 = y0 +% self.size.y;
    \\if (p_to.x < x0) x0 = p_to.x;
    \\if (p_to.y < y0) y0 = p_to.y;
    \\if (p_to.x > x1) x1 = p_to.x;
    \\if (p_to.y > y1) y1 = p_to.y;
    \\return .{ .position = .{ .x = x0, .y = y0 }, .size = .{ .x = x1 -% x0, .y = y1 -% y0 } };
    ;
    if (std.mem.eql(u8, name, "grow")) return "const d: i32 = @truncate(p_amount);\nconst d2 = d *% 2;\nreturn .{ .position = .{ .x = self.position.x -% d, .y = self.position.y -% d }, .size = .{ .x = self.size.x +% d2, .y = self.size.y +% d2 } };";
    if (std.mem.eql(u8, name, "growSide")) return "return self.growIndividual(if (p_side == 0) p_amount else 0, if (p_side == 1) p_amount else 0, if (p_side == 2) p_amount else 0, if (p_side == 3) p_amount else 0);";
    if (std.mem.eql(u8, name, "growIndividual")) return "const l: i32 = @truncate(p_left);\nconst t: i32 = @truncate(p_top);\nconst r: i32 = @truncate(p_right);\nconst b: i32 = @truncate(p_bottom);\nreturn .{ .position = .{ .x = self.position.x -% l, .y = self.position.y -% t }, .size = .{ .x = self.size.x +% l +% r, .y = self.size.y +% t +% b } };";
    if (std.mem.eql(u8, name, "abs")) return "return .{ .position = .{ .x = self.position.x +% @min(self.size.x, 0), .y = self.position.y +% @min(self.size.y, 0) }, .size = self.size.abs() };";
    return null;
}

fn planeMethod(name: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, name, "normalized")) return
    \\const l = self.normal.length();
    \\if (l == 0.0) return .{ .normal = .{ .x = 0, .y = 0, .z = 0 }, .d = 0 };
    \\const R = @TypeOf(self.d);
    \\const inv: R = @floatCast(1.0 / l);
    \\return .{ .normal = .{ .x = self.normal.x * inv, .y = self.normal.y * inv, .z = self.normal.z * inv }, .d = self.d * inv };
    ;
    if (std.mem.eql(u8, name, "getCenter")) return "return .{ .x = self.normal.x * self.d, .y = self.normal.y * self.d, .z = self.normal.z * self.d };";
    if (std.mem.eql(u8, name, "distanceTo")) return "return self.normal.dot(p_point) - @as(f64, self.d);";
    if (std.mem.eql(u8, name, "isPointOver")) return "return self.normal.dot(p_point) > @as(f64, self.d);";
    if (std.mem.eql(u8, name, "project")) return "return p_point.sub(self.normal.mulFloat(self.distanceTo(p_point)));";
    if (std.mem.eql(u8, name, "isFinite")) return "return self.normal.isFinite() and std.math.isFinite(self.d);";
    if (std.mem.eql(u8, name, "isEqualApprox")) return
    \\const R = @TypeOf(self.d);
    \\const eps: R = 1e-5;
    \\return self.normal.isEqualApprox(p_to_plane.normal) and
    \\    (self.d == p_to_plane.d or @abs(self.d - p_to_plane.d) < @max(eps, eps * @abs(self.d)));
    ;
    return null;
}

test "inline_math covers POD copy, conversion ctors, core math operators/methods, and scalar math utilities" {
    try std.testing.expect(constructorBody("Vector3", "copy") != null);
    try std.testing.expect(constructorBody("Transform3d", "copy") != null);
    try std.testing.expect(constructorBody("Basis", "fromQuaternion") != null);
    try std.testing.expect(constructorBody("Vector3", "fromVector3i") != null);
    try std.testing.expect(constructorBody("Color", "initRGB") != null);
    try std.testing.expect(constructorBody("String", "copy") == null);
    try std.testing.expect(constructorBody("Array", "copy") == null);
    try std.testing.expect(vec3Op("add", "Vector3") != null);
    try std.testing.expect(vec3Method("cross") != null);
    try std.testing.expect(basisOp("multiply", "Basis") != null);
    try std.testing.expect(transform3dMethod("affineInverse") != null);
    try std.testing.expect(transform2dMethod("affineInverse") != null);
    try std.testing.expect(planeMethod("project") != null);
    try std.testing.expect(rect2iMethod("getCenter") != null);
    try std.testing.expect(colorMethod("lerp") != null);
    try std.testing.expect(quatOp("multiply", "Vector3") != null);
    try std.testing.expect(constructorBody("Projection", "fromTransform3d") != null);
    try std.testing.expect(projectionOp("multiply", "Vector4") != null);
    try std.testing.expect(projectionOp("multiply", "Projection") != null);
    try std.testing.expect(projectionMethod("determinant") != null);
    try std.testing.expect(aabbMethod("intersects") != null);
    try std.testing.expect(aabbMethod("merge") != null);
    try std.testing.expect(transform3dOp("multiply", "AABB") != null);
    try std.testing.expect(rect2Method("merge") != null);
    try std.testing.expect(optionalArgMethodBody("Rect2", "intersects") != null);
    try std.testing.expect(optionalArgMethodBody("Color", "clamp") != null);
    try std.testing.expect(colorMethod("blend") != null);
    try std.testing.expect(quatMethod("slerp") != null);
    try std.testing.expect(constructorBody("Quaternion", "initAxisAngle") != null);
    try std.testing.expect(constructorBody("Transform2d", "initRotationPosition") != null);
    try std.testing.expect(constructorBody("Transform3d", "fromProjection") != null);
    try std.testing.expect(constructorBody("Basis", "initAxisAngle") != null);
    try std.testing.expect(constructorBody("Quaternion", "fromBasis") != null);
    try std.testing.expect(constructorBody("Plane", "initPoint1Point2Point3") != null);
    try std.testing.expect(basisMethod("getRotationQuaternion") != null);
    try std.testing.expect(aabbMethod("intersectsPlane") != null);
    try std.testing.expect(optionalArgMethodBody("Plane", "hasPoint") != null);
    try std.testing.expect(colorMethod("srgbToLinear") != null);
}


const std = @import("std");

const CodeWriter = @import("CodeWriter.zig");

const Context = @import("Context.zig");
