//! Pre-registration ClassDB validation engine for GDZig.
//!
//! Validates a class registration batch (classes, inheritance order, init levels,
//! methods, properties, signals, and constants) BEFORE submitting calls into
//! Godot's `ClassDB`, catching structural mistakes early with actionable error
//! reports instead of silent engine registration failures.
//!
//! Standalone (depends only on `std`) so it can be verified directly via
//! `zig test` and embedded into `Registry.enter` / CI checks.

/// Severity of a pre-registration validation finding.
pub const Severity = enum {
    err,
    warn,
};

/// Specific category of pre-registration ClassDB issue.
pub const IssueKind = enum {
    empty_class_name,
    invalid_class_name,
    duplicate_class_name,
    empty_base_name,
    invalid_base_name,
    self_inheritance,
    parent_registered_after_child,
    parent_later_init_level,
    invalid_virtual_runtime_combo,
    empty_member_name,
    invalid_member_name,
    duplicate_method_name,
    duplicate_property_name,
    duplicate_signal_name,
    duplicate_constant_name,
    property_without_accessors,
    property_missing_getter_method,
    property_missing_setter_method,
};

/// One structured validation finding.
pub const Issue = struct {
    severity: Severity,
    kind: IssueKind,
    class_name: []const u8,
    member_name: []const u8 = "",
};

/// Descriptor of a property queued on a class for pre-registration checks.
pub const PropertyDesc = struct {
    name: []const u8,
    getter_name: ?[]const u8 = null,
    setter_name: ?[]const u8 = null,
};

/// Descriptor of one class queued in a `Registry` before committing to ClassDB.
pub const ClassDesc = struct {
    name: []const u8,
    base_name: []const u8,
    /// Numeric `InitializationLevel` (`0=core, 1=servers, 2=scene, 3=editor`).
    init_level: i32 = 2,
    is_virtual: bool = false,
    is_abstract: bool = false,
    is_runtime: bool = false,
    methods: []const []const u8 = &.{},
    properties: []const PropertyDesc = &.{},
    signals: []const []const u8 = &.{},
    constants: []const []const u8 = &.{},
};

/// Fixed-capacity validation report (zero heap allocation).
pub fn Report(comptime max_issues: usize) type {
    return struct {
        const Self = @This();

        issues: [max_issues]Issue = undefined,
        len: usize = 0,
        total_errors: usize = 0,
        overflowed: bool = false,

        pub fn push(self: *Self, issue: Issue) void {
            if (issue.severity == .err) self.total_errors += 1;
            if (self.len < max_issues) {
                self.issues[self.len] = issue;
                self.len += 1;
            } else {
                self.overflowed = true;
            }
        }

        pub fn slice(self: *const Self) []const Issue {
            return self.issues[0..self.len];
        }

        pub fn errorCount(self: *const Self) usize {
            return self.total_errors;
        }

        pub fn isValid(self: *const Self) bool {
            return self.errorCount() == 0;
        }

        pub fn hasKind(self: *const Self, kind: IssueKind) bool {
            for (self.slice()) |item| {
                if (item.kind == kind) return true;
            }
            return false;
        }
    };
}

/// Returns true if `name` is a valid Godot ClassDB identifier:
/// non-empty ASCII `[A-Za-z_][A-Za-z0-9_]*`.
pub fn isValidIdentifier(name: []const u8) bool {
    if (name.len == 0) return false;
    const first = name[0];
    if (!((first >= 'a' and first <= 'z') or (first >= 'A' and first <= 'Z') or first == '_')) {
        return false;
    }
    for (name[1..]) |ch| {
        const ok = (ch >= 'a' and ch <= 'z') or (ch >= 'A' and ch <= 'Z') or (ch >= '0' and ch <= '9') or ch == '_';
        if (!ok) return false;
    }
    return true;
}

/// Returns true if `name` is a valid Godot property path (`foo` or `group/sub_prop`).
pub fn isValidPropertyName(name: []const u8) bool {
    if (name.len == 0) return false;
    var it = std.mem.splitScalar(u8, name, '/');
    while (it.next()) |seg| {
        if (!isValidIdentifier(seg)) return false;
    }
    return true;
}

/// Validates a full set of extension classes before ClassDB registration.
pub fn validateBatch(comptime max_issues: usize, classes: []const ClassDesc) Report(max_issues) {
    var report: Report(max_issues) = .{};

    for (classes, 0..) |cls, idx| {
        // 1) Class name & base name syntax
        if (cls.name.len == 0) {
            report.push(.{ .severity = .err, .kind = .empty_class_name, .class_name = cls.name });
        } else if (!isValidIdentifier(cls.name)) {
            report.push(.{ .severity = .err, .kind = .invalid_class_name, .class_name = cls.name });
        }

        if (cls.base_name.len == 0) {
            report.push(.{ .severity = .err, .kind = .empty_base_name, .class_name = cls.name });
        } else if (!isValidIdentifier(cls.base_name)) {
            report.push(.{ .severity = .err, .kind = .invalid_base_name, .class_name = cls.name, .member_name = cls.base_name });
        } else if (std.mem.eql(u8, cls.name, cls.base_name)) {
            report.push(.{ .severity = .err, .kind = .self_inheritance, .class_name = cls.name });
        }

        if (cls.is_virtual and cls.is_runtime) {
            report.push(.{ .severity = .err, .kind = .invalid_virtual_runtime_combo, .class_name = cls.name });
        }

        // 2) Duplicate class names & parent/child ordering among custom classes
        var seen_dup_class = false;
        for (classes, 0..) |other, other_idx| {
            if (!seen_dup_class and other_idx < idx and cls.name.len > 0 and std.mem.eql(u8, cls.name, other.name)) {
                report.push(.{ .severity = .err, .kind = .duplicate_class_name, .class_name = cls.name });
                seen_dup_class = true;
            }
            if (other_idx != idx and cls.base_name.len > 0 and std.mem.eql(u8, cls.base_name, other.name)) {
                if (other.init_level > cls.init_level) {
                    report.push(.{
                        .severity = .err,
                        .kind = .parent_later_init_level,
                        .class_name = cls.name,
                        .member_name = other.name,
                    });
                } else if (other.init_level == cls.init_level and other_idx > idx) {
                    report.push(.{
                        .severity = .err,
                        .kind = .parent_registered_after_child,
                        .class_name = cls.name,
                        .member_name = other.name,
                    });
                }
            }
        }

        // 3) Methods: identifier validity & uniqueness
        for (cls.methods, 0..) |m, mi| {
            if (m.len == 0) {
                report.push(.{ .severity = .err, .kind = .empty_member_name, .class_name = cls.name });
                continue;
            }
            if (!isValidIdentifier(m)) {
                report.push(.{ .severity = .err, .kind = .invalid_member_name, .class_name = cls.name, .member_name = m });
            }
            for (cls.methods[0..mi]) |prev| {
                if (std.mem.eql(u8, prev, m)) {
                    report.push(.{ .severity = .err, .kind = .duplicate_method_name, .class_name = cls.name, .member_name = m });
                    break;
                }
            }
        }

        // 4) Signals: identifier validity & uniqueness
        for (cls.signals, 0..) |s, si| {
            if (s.len == 0) {
                report.push(.{ .severity = .err, .kind = .empty_member_name, .class_name = cls.name });
                continue;
            }
            if (!isValidIdentifier(s)) {
                report.push(.{ .severity = .err, .kind = .invalid_member_name, .class_name = cls.name, .member_name = s });
            }
            for (cls.signals[0..si]) |prev| {
                if (std.mem.eql(u8, prev, s)) {
                    report.push(.{ .severity = .err, .kind = .duplicate_signal_name, .class_name = cls.name, .member_name = s });
                    break;
                }
            }
        }

        // 5) Constants: identifier validity & uniqueness
        for (cls.constants, 0..) |k, ki| {
            if (k.len == 0) {
                report.push(.{ .severity = .err, .kind = .empty_member_name, .class_name = cls.name });
                continue;
            }
            if (!isValidIdentifier(k)) {
                report.push(.{ .severity = .err, .kind = .invalid_member_name, .class_name = cls.name, .member_name = k });
            }
            for (cls.constants[0..ki]) |prev| {
                if (std.mem.eql(u8, prev, k)) {
                    report.push(.{ .severity = .err, .kind = .duplicate_constant_name, .class_name = cls.name, .member_name = k });
                    break;
                }
            }
        }

        // 6) Properties: path validity, uniqueness, and bound getter/setter existence
        for (cls.properties, 0..) |p, pi| {
            if (p.name.len == 0) {
                report.push(.{ .severity = .err, .kind = .empty_member_name, .class_name = cls.name });
                continue;
            }
            if (!isValidPropertyName(p.name)) {
                report.push(.{ .severity = .err, .kind = .invalid_member_name, .class_name = cls.name, .member_name = p.name });
            }
            for (cls.properties[0..pi]) |prev| {
                if (std.mem.eql(u8, prev.name, p.name)) {
                    report.push(.{ .severity = .err, .kind = .duplicate_property_name, .class_name = cls.name, .member_name = p.name });
                    break;
                }
            }
            if (p.getter_name == null and p.setter_name == null) {
                report.push(.{ .severity = .err, .kind = .property_without_accessors, .class_name = cls.name, .member_name = p.name });
            }
            if (p.getter_name) |g| {
                if (!containsName(cls.methods, g)) {
                    report.push(.{ .severity = .err, .kind = .property_missing_getter_method, .class_name = cls.name, .member_name = g });
                }
            }
            if (p.setter_name) |s| {
                if (!containsName(cls.methods, s)) {
                    report.push(.{ .severity = .err, .kind = .property_missing_setter_method, .class_name = cls.name, .member_name = s });
                }
            }
        }
    }

    return report;
}

fn containsName(list: []const []const u8, target: []const u8) bool {
    for (list) |item| {
        if (std.mem.eql(u8, item, target)) return true;
    }
    return false;
}

//
// Unit Tests
//

test "pre-registration ClassDB validation accepts a valid class graph and precisely rejects naming, inheritance order, duplicate members, and missing accessors" {
    const valid = [_]ClassDesc{
        .{
            .name = "BaseActor",
            .base_name = "Node3D",
            .init_level = 2,
            .methods = &.{ "get_hp", "set_hp", "take_damage" },
            .properties = &.{.{ .name = "combat/hp", .getter_name = "get_hp", .setter_name = "set_hp" }},
            .signals = &.{"hp_changed"},
            .constants = &.{"MAX_HP"},
        },
        .{
            .name = "HeroActor",
            .base_name = "BaseActor",
            .init_level = 2,
            .methods = &.{"dash"},
        },
    };
    const ok_report = validateBatch(16, &valid);
    try std.testing.expect(ok_report.isValid());
    try std.testing.expectEqual(@as(usize, 0), ok_report.len);

    // Reject: a subclass registered before its parent, inverted initialization levels, a virtual+runtime conflict, and a duplicate class name
    const bad_hierarchy = [_]ClassDesc{
        .{ .name = "ChildFirst", .base_name = "ParentLater", .init_level = 2 },
        .{ .name = "ParentLater", .base_name = "Node", .init_level = 2 },
        .{ .name = "EarlyChild", .base_name = "EditorParent", .init_level = 2 },
        .{ .name = "EditorParent", .base_name = "Node", .init_level = 3 },
        .{ .name = "ConflictFlags", .base_name = "Node", .is_virtual = true, .is_runtime = true },
        .{ .name = "ParentLater", .base_name = "Node" },
    };
    const h_rep = validateBatch(32, &bad_hierarchy);
    try std.testing.expect(!h_rep.isValid());
    try std.testing.expect(h_rep.hasKind(.parent_registered_after_child));
    try std.testing.expect(h_rep.hasKind(.parent_later_init_level));
    try std.testing.expect(h_rep.hasKind(.invalid_virtual_runtime_combo));
    try std.testing.expect(h_rep.hasKind(.duplicate_class_name));

    // Reject: invalid identifiers, duplicate methods/signals/constants/properties, missing getters/setters, and properties without accessors
    const bad_members = [_]ClassDesc{
        .{
            .name = "9BadName",
            .base_name = "Bad Base",
            .methods = &.{ "dup_fn", "dup_fn", "bad fn" },
            .signals = &.{ "sig", "sig" },
            .constants = &.{ "K", "K" },
            .properties = &.{
                .{ .name = "speed", .getter_name = "missing_get", .setter_name = "missing_set" },
                .{ .name = "speed" },
                .{ .name = "bad//path", .getter_name = "dup_fn" },
            },
        },
        .{
            .name = "SelfLoop",
            .base_name = "SelfLoop",
        },
    };
    const m_rep = validateBatch(32, &bad_members);
    try std.testing.expect(!m_rep.isValid());
    try std.testing.expect(m_rep.hasKind(.invalid_class_name));
    try std.testing.expect(m_rep.hasKind(.invalid_base_name));
    try std.testing.expect(m_rep.hasKind(.self_inheritance));
    try std.testing.expect(m_rep.hasKind(.duplicate_method_name));
    try std.testing.expect(m_rep.hasKind(.invalid_member_name));
    try std.testing.expect(m_rep.hasKind(.duplicate_signal_name));
    try std.testing.expect(m_rep.hasKind(.duplicate_constant_name));
    try std.testing.expect(m_rep.hasKind(.duplicate_property_name));
    try std.testing.expect(m_rep.hasKind(.property_without_accessors));
    try std.testing.expect(m_rep.hasKind(.property_missing_getter_method));
    try std.testing.expect(m_rep.hasKind(.property_missing_setter_method));

    // If earlier Report entries are all warnings and the overflowed later entry is an error, still report !isValid() accurately
    var tiny_rep: Report(1) = .{};
    tiny_rep.push(.{ .severity = .warn, .kind = .empty_member_name, .class_name = "W" });
    tiny_rep.push(.{ .severity = .err, .kind = .empty_class_name, .class_name = "" });
    try std.testing.expect(tiny_rep.overflowed);
    try std.testing.expectEqual(@as(usize, 1), tiny_rep.errorCount());
    try std.testing.expect(!tiny_rep.isValid());
}


const std = @import("std");
