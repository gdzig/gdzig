//! Runtime cross-extension dependency verification for GDExtension modules.
//!
//! Allows an extension to declare required peer extensions (expected ClassDB
//! classes, Engine singletons, class methods, and semantic version ranges) and
//! verify availability at initialization with structured missing-dependency
//! diagnostics instead of crashing on late lookups.

/// Semantic version triple (`major.minor.patch`).
pub const SemVer = struct {
    major: u32,
    minor: u32 = 0,
    patch: u32 = 0,

    pub const ParseError = error{InvalidVersion};

    pub fn compare(self: SemVer, other: SemVer) std.math.Order {
        if (self.major != other.major) return std.math.order(self.major, other.major);
        if (self.minor != other.minor) return std.math.order(self.minor, other.minor);
        return std.math.order(self.patch, other.patch);
    }

    pub fn gte(self: SemVer, other: SemVer) bool {
        return self.compare(other) != .lt;
    }

    pub fn lt(self: SemVer, other: SemVer) bool {
        return self.compare(other) == .lt;
    }

    /// Parses `"MAJOR.MINOR"` or `"MAJOR.MINOR.PATCH"` (optional leading `'v'`).
    pub fn parse(text: []const u8) ParseError!SemVer {
        const trimmed = if (text.len > 0 and (text[0] == 'v' or text[0] == 'V')) text[1..] else text;
        if (trimmed.len == 0) return error.InvalidVersion;

        var parts: [3]u32 = .{ 0, 0, 0 };
        var count: usize = 0;
        var it = std.mem.splitScalar(u8, trimmed, '.');
        while (it.next()) |seg| {
            if (count >= 3 or seg.len == 0) return error.InvalidVersion;
            for (seg) |ch| {
                if (ch < '0' or ch > '9') return error.InvalidVersion;
            }
            parts[count] = std.fmt.parseInt(u32, seg, 10) catch return error.InvalidVersion;
            count += 1;
        }
        if (count < 2) return error.InvalidVersion;
        return .{ .major = parts[0], .minor = parts[1], .patch = parts[2] };
    }
};

/// Required method on a peer extension class.
pub const MethodRequirement = struct {
    class_name: [:0]const u8,
    method_name: [:0]const u8,
};

/// Contract describing one peer GDExtension dependency.
pub const Requirement = struct {
    /// Human-readable peer extension identifier used in diagnostics.
    extension_name: [:0]const u8,
    /// ClassDB class names that must already be registered.
    required_classes: []const [:0]const u8 = &.{},
    /// Engine singletons that must already be registered.
    required_singletons: []const [:0]const u8 = &.{},
    /// ClassDB `(class, method)` pairs that must exist.
    required_methods: []const MethodRequirement = &.{},
    /// Optional singleton name queried for semantic version (`get_version` or custom method).
    version_singleton: ?[:0]const u8 = null,
    /// Inclusive lower version bound.
    min_version: ?SemVer = null,
    /// Exclusive upper version bound.
    max_version_exclusive: ?SemVer = null,
};

/// Category of unmet dependency finding.
pub const MissingKind = enum {
    missing_class,
    missing_singleton,
    missing_method,
    missing_version,
    version_too_old,
    version_too_new,
};

/// One unmet cross-extension requirement.
pub const MissingItem = struct {
    kind: MissingKind,
    extension_name: [:0]const u8,
    symbol: [:0]const u8,
    secondary: [:0]const u8 = "",
    actual_version: ?SemVer = null,
};

/// Fixed-capacity dependency check report.
pub fn CheckReport(comptime max_items: usize) type {
    return struct {
        const Self = @This();

        items: [max_items]MissingItem = undefined,
        len: usize = 0,
        total_missing: usize = 0,
        overflowed: bool = false,

        pub fn push(self: *Self, item: MissingItem) void {
            self.total_missing += 1;
            if (self.len < max_items) {
                self.items[self.len] = item;
                self.len += 1;
            } else {
                self.overflowed = true;
            }
        }

        pub fn slice(self: *const Self) []const MissingItem {
            return self.items[0..self.len];
        }

        pub fn isSatisfied(self: *const Self) bool {
            return self.total_missing == 0;
        }

        pub fn hasKind(self: *const Self, kind: MissingKind) bool {
            for (self.slice()) |item| {
                if (item.kind == kind) return true;
            }
            return false;
        }
    };
}

/// Checks `requirements` against any backend implementing:
/// - `classExists(self, [:0]const u8) bool`
/// - `hasSingleton(self, [:0]const u8) bool`
/// - `classHasMethod(self, [:0]const u8, [:0]const u8) bool`
/// - `queryVersion(self, [:0]const u8) ?SemVer`
pub fn checkWithBackend(
    comptime max_items: usize,
    requirements: []const Requirement,
    backend: anytype,
) CheckReport(max_items) {
    var report: CheckReport(max_items) = .{};

    for (requirements) |req| {
        for (req.required_classes) |cls_name| {
            if (!backend.classExists(cls_name)) {
                report.push(.{
                    .kind = .missing_class,
                    .extension_name = req.extension_name,
                    .symbol = cls_name,
                });
            }
        }

        for (req.required_singletons) |singleton_name| {
            if (!backend.hasSingleton(singleton_name)) {
                report.push(.{
                    .kind = .missing_singleton,
                    .extension_name = req.extension_name,
                    .symbol = singleton_name,
                });
            }
        }

        for (req.required_methods) |mreq| {
            if (!backend.classHasMethod(mreq.class_name, mreq.method_name)) {
                report.push(.{
                    .kind = .missing_method,
                    .extension_name = req.extension_name,
                    .symbol = mreq.class_name,
                    .secondary = mreq.method_name,
                });
            }
        }

        if (req.min_version != null or req.max_version_exclusive != null) {
            const target_name = req.version_singleton orelse req.extension_name;
            if (backend.queryVersion(target_name)) |actual| {
                if (req.min_version) |min_v| {
                    if (actual.lt(min_v)) {
                        report.push(.{
                            .kind = .version_too_old,
                            .extension_name = req.extension_name,
                            .symbol = target_name,
                            .actual_version = actual,
                        });
                    }
                }
                if (req.max_version_exclusive) |max_v| {
                    if (actual.gte(max_v)) {
                        report.push(.{
                            .kind = .version_too_new,
                            .extension_name = req.extension_name,
                            .symbol = target_name,
                            .actual_version = actual,
                        });
                    }
                }
            } else {
                report.push(.{
                    .kind = .missing_version,
                    .extension_name = req.extension_name,
                    .symbol = target_name,
                });
            }
        }
    }

    return report;
}

/// Godot runtime adapter querying `ClassDb` and `Engine` singletons.
pub fn GodotBackend(comptime Gdzig: type) type {
    return struct {
        version_method: [:0]const u8 = "get_version",

        pub fn classExists(_: @This(), name: [:0]const u8) bool {
            var sn = Gdzig.builtin.StringName.fromLatin1(name, false);
            defer sn.deinit();
            return Gdzig.class.ClassDb.classExists(sn);
        }

        pub fn hasSingleton(_: @This(), name: [:0]const u8) bool {
            var sn = Gdzig.builtin.StringName.fromLatin1(name, false);
            defer sn.deinit();
            return Gdzig.class.Engine.hasSingleton(sn);
        }

        pub fn classHasMethod(_: @This(), class_name: [:0]const u8, method_name: [:0]const u8) bool {
            var cls_sn = Gdzig.builtin.StringName.fromLatin1(class_name, false);
            defer cls_sn.deinit();
            if (!Gdzig.class.ClassDb.classExists(cls_sn)) return false;
            var method_sn = Gdzig.builtin.StringName.fromLatin1(method_name, false);
            defer method_sn.deinit();
            return Gdzig.class.ClassDb.classHasMethod(cls_sn, method_sn, .{});
        }

        pub fn queryVersion(self: @This(), singleton_name: [:0]const u8) ?SemVer {
            var s_sn = Gdzig.builtin.StringName.fromLatin1(singleton_name, false);
            defer s_sn.deinit();
            if (!Gdzig.class.Engine.hasSingleton(s_sn)) return null;
            const obj = Gdzig.class.Engine.getSingleton(s_sn) orelse return null;
            var m_sn = Gdzig.builtin.StringName.fromLatin1(self.version_method, false);
            defer m_sn.deinit();
            if (!obj.hasMethod(m_sn)) return null;
            const res = obj.call(m_sn, .{});
            defer res.deinit();
            var s = res.as(Gdzig.builtin.String) orelse return null;
            defer s.deinit();
            var buf: [64]u8 = undefined;
            const text = s.tryToUtf8Buf(&buf) orelse return null;
            return SemVer.parse(text) catch null;
        }
    };
}

//
// Unit Tests
//

test "cross-extension dependency checks cover classes, singletons, methods, semantic version ranges, and overflow fidelity" {
    try std.testing.expectEqual(SemVer{ .major = 1, .minor = 4, .patch = 2 }, try SemVer.parse("v1.4.2"));
    try std.testing.expectEqual(SemVer{ .major = 2, .minor = 0, .patch = 0 }, try SemVer.parse("2.0"));
    try std.testing.expectError(error.InvalidVersion, SemVer.parse(""));
    try std.testing.expectError(error.InvalidVersion, SemVer.parse("1"));
    try std.testing.expectError(error.InvalidVersion, SemVer.parse("1.2.beta"));

    const MockBackend = struct {
        classes: []const []const u8 = &.{},
        singletons: []const []const u8 = &.{},
        methods: []const MethodRequirement = &.{},
        ver_name: []const u8 = "",
        ver_val: ?SemVer = null,

        pub fn classExists(self: @This(), name: [:0]const u8) bool {
            for (self.classes) |c| if (std.mem.eql(u8, c, name)) return true;
            return false;
        }
        pub fn hasSingleton(self: @This(), name: [:0]const u8) bool {
            for (self.singletons) |s| if (std.mem.eql(u8, s, name)) return true;
            return false;
        }
        pub fn classHasMethod(self: @This(), cls: [:0]const u8, method: [:0]const u8) bool {
            for (self.methods) |m| {
                if (std.mem.eql(u8, m.class_name, cls) and std.mem.eql(u8, m.method_name, method)) return true;
            }
            return false;
        }
        pub fn queryVersion(self: @This(), name: [:0]const u8) ?SemVer {
            if (std.mem.eql(u8, self.ver_name, name)) return self.ver_val;
            return null;
        }
    };

    const reqs = [_]Requirement{
        .{
            .extension_name = "audio_core",
            .required_classes = &.{"AudioBusHost"},
            .required_singletons = &.{"AudioCore"},
            .required_methods = &.{.{ .class_name = "AudioBusHost", .method_name = "play_cue" }},
            .version_singleton = "AudioCore",
            .min_version = .{ .major = 1, .minor = 2, .patch = 0 },
            .max_version_exclusive = .{ .major = 2, .minor = 0, .patch = 0 },
        },
    };

    const ok_backend: MockBackend = .{
        .classes = &.{"AudioBusHost"},
        .singletons = &.{"AudioCore"},
        .methods = &.{.{ .class_name = "AudioBusHost", .method_name = "play_cue" }},
        .ver_name = "AudioCore",
        .ver_val = .{ .major = 1, .minor = 5, .patch = 0 },
    };
    const ok_rep = checkWithBackend(8, &reqs, ok_backend);
    try std.testing.expect(ok_rep.isSatisfied());

    // Missing class/singleton/method/version
    const empty_rep = checkWithBackend(8, &reqs, MockBackend{});
    try std.testing.expect(!empty_rep.isSatisfied());
    try std.testing.expectEqual(@as(usize, 4), empty_rep.total_missing);
    try std.testing.expect(empty_rep.hasKind(.missing_class));
    try std.testing.expect(empty_rep.hasKind(.missing_singleton));
    try std.testing.expect(empty_rep.hasKind(.missing_method));
    try std.testing.expect(empty_rep.hasKind(.missing_version));

    // Version too old and too new
    var old_backend = ok_backend;
    old_backend.ver_val = .{ .major = 1, .minor = 1, .patch = 9 };
    const old_rep = checkWithBackend(8, &reqs, old_backend);
    try std.testing.expect(old_rep.hasKind(.version_too_old));

    var new_backend = ok_backend;
    new_backend.ver_val = .{ .major = 2, .minor = 0, .patch = 0 };
    const new_rep = checkWithBackend(8, &reqs, new_backend);
    try std.testing.expect(new_rep.hasKind(.version_too_new));

    // Overflow still keeps an exact total_missing count
    const tiny_rep = checkWithBackend(1, &reqs, MockBackend{});
    try std.testing.expect(tiny_rep.overflowed);
    try std.testing.expectEqual(@as(usize, 4), tiny_rep.total_missing);
    try std.testing.expect(!tiny_rep.isSatisfied());
}


const std = @import("std");
