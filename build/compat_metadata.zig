/// The vendored API snapshot that the bindings are generated from.
const api_path = "vendor/extension_api.json";

const Generated = struct {
    run: *Build.Step.Run,
    candidate: Build.LazyPath,
    reports: []const Build.LazyPath,
};

const Generator = struct {
    b: *Build,
    extractor: *Build.Step.Compile,
    merger: *Build.Step.Compile,
    /// Version of the vendored API snapshot.
    current_version: []const u8,
    /// Vendored header for the current snapshot.
    current_header: Build.LazyPath,
    extracted: std.StringHashMapUnmanaged(Build.LazyPath) = .empty,

    const Paths = struct {
        api: Build.LazyPath,
        header: Build.LazyPath,
    };

    /// Choose the vendored files or the resolved historical release files.
    fn sourcePaths(self: *Generator, comptime owner: type, version: []const u8) ?Paths {
        if (std.mem.eql(u8, version, self.current_version)) {
            return .{
                .api = self.b.path(api_path),
                .header = self.current_header,
            };
        }
        const godot_versions = compat.lazyImport(self.b, owner, "godot_versions") orelse return null;
        const headers = godot_versions.headers(self.b, self.b.graph.host, .{ .version = version });
        return .{
            .api = headers.path(self.b, "extension_api.json"),
            .header = headers.path(self.b, "gdextension_interface.h"),
        };
    }

    fn extract(self: *Generator, comptime owner: type, version: []const u8) ?Build.LazyPath {
        if (self.extracted.get(version)) |path| return path;
        const paths = self.sourcePaths(owner, version) orelse return null;
        const b = self.b;
        const run = b.addRunArtifact(self.extractor);
        run.addPrefixedFileArg("--api=", paths.api);
        run.addPrefixedFileArg("--gdextension-interface=", paths.header);
        run.addArg(b.fmt("--version={s}", .{version}));
        const result = run.addPrefixedOutputFileArg("--output=", "records.zon");
        self.extracted.put(b.allocator, version, result) catch @panic("OOM");
        return result;
    }

    fn generate(
        self: *Generator,
        comptime owner: type,
        versions: []const []const u8,
        expect: ?Build.LazyPath,
    ) ?Generated {
        const b = self.b;
        const current = self.extract(owner, self.current_version) orelse return null;
        var previous: ?Build.LazyPath = null;
        var last: ?*Build.Step.Run = null;
        var reports: std.ArrayList(Build.LazyPath) = .empty;
        for (versions, 0..) |version, index| {
            const old = self.extract(owner, version) orelse return null;
            const run = b.addRunArtifact(self.merger);
            if (previous) |path| {
                run.addArg("--mode=append");
                run.addPrefixedFileArg("--input=", path);
            } else {
                run.addArg("--mode=overwrite");
            }
            run.addPrefixedFileArg("--current=", current);
            run.addPrefixedFileArg("--old=", old);
            previous = run.addPrefixedOutputFileArg("--output=", "compatibility.zon");
            const report = run.addPrefixedOutputFileArg("--report=", b.fmt("{s}.json", .{version}));
            reports.append(b.allocator, report) catch @panic("OOM");
            if (expect) |path| {
                if (index + 1 == versions.len) {
                    run.addPrefixedFileArg("--expect=", path);
                    run.has_side_effects = true;
                }
            }
            last = run;
        }
        return .{
            .run = last.?,
            .candidate = previous.?,
            .reports = reports.toOwnedSlice(b.allocator) catch @panic("OOM"),
        };
    }
};

pub const Options = struct {
    /// Requested stable compatibility minimum, or null for the cached snapshot.
    minimum: ?Version,
    /// Version of the vendored API snapshot, from `snapshotVersion`.
    snapshot: Version,
    /// Vendored header for the current snapshot.
    header: Build.LazyPath,
};

pub const Selection = struct {
    manifest: Build.LazyPath,
};

/// Read the version of the vendored API snapshot from its header.
/// The compatibility cache can't provide it: during an update it still names the old release.
pub fn snapshotVersion(b: *Build) Version {
    // Zig caches the configured build, so a new snapshot must invalidate it.
    b.dependOnFileContents(b.path(api_path));
    return readSnapshotVersion(b) catch |err|
        std.debug.panic("cannot read the Godot version from " ++ api_path ++ ": {t}", .{err});
}

fn readSnapshotVersion(b: *Build) !Version {
    const io = b.graph.io;
    var file = try compat.root(b).root_dir.handle.openFile(io, api_path, .{});
    defer file.close(io);

    // Godot writes the header object first, so the 12 MB file needs no full parse.
    var buffer: [1024]u8 = undefined;
    const start = buffer[0..try file.readPositionalAll(io, &buffer, 0)];
    return .{
        .major = try headerNumber(start, "version_major"),
        .minor = try headerNumber(start, "version_minor"),
        .patch = try headerNumber(start, "version_patch"),
    };
}

fn headerNumber(json: []const u8, comptime key: []const u8) !u32 {
    const prefix = "\"" ++ key ++ "\":";
    const begin = (std.mem.indexOf(u8, json, prefix) orelse return error.MissingVersion) + prefix.len;
    const end = std.mem.indexOfScalarPos(u8, json, begin, ',') orelse return error.MissingVersion;
    return std.fmt.parseInt(u32, std.mem.trim(u8, json[begin..end], " "), 10);
}

/// Register the metadata tooling and maintenance steps, then select the manifest.
/// Returns null when an on-demand minimum needs the optional `godot_versions`
/// resolver package, which downloads the target release and dumps its headers.
pub fn setup(b: *Build, comptime owner: type, options: Options) ?Selection {
    const casez = b.dependency("casez", .{});
    const common_mod = common.build(b, .{
        .target = b.graph.host,
        .optimize = .debug,
        .casez = casez.module("casez"),
    });
    const compat_mod = b.createModule(.{
        .root_source_file = b.path("pkg/compat/compat.zig"),
        .target = b.graph.host,
        .optimize = .debug,
        .imports = &.{.{ .name = "common", .module = common_mod }},
    });
    const extract_mod = toolModule(b, "pkg/tools/compat_extract/main.zig", common_mod, compat_mod);
    const merge_mod = toolModule(b, "pkg/tools/compat_metadata/main.zig", common_mod, compat_mod);
    const audit_mod = toolModule(b, "pkg/tools/compat_audit/main.zig", common_mod, compat_mod);
    const test_step = b.step("test-compat-metadata", "Run optional extraction and merge host tests");
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = compat_mod })).step);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = extract_mod })).step);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = merge_mod })).step);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = audit_mod })).step);
    var generator: Generator = .{
        .b = b,
        .current_version = b.fmt("{d}.{d}.{d}", .{
            options.snapshot.major,
            options.snapshot.minor,
            options.snapshot.patch,
        }),
        .current_header = options.header,
        .extractor = b.addExecutable(.{ .name = "gdzig-compat-extract", .root_module = extract_mod }),
        .merger = b.addExecutable(.{ .name = "gdzig-compat-metadata", .root_module = merge_mod }),
    };

    // Maintenance steps stay registered even when selection needs a lazy dependency.
    addMaintenance(b, owner, &generator);

    // The audit reads external headers at runtime, so its argument is a raw path.
    const audit = b.addExecutable(.{ .name = "gdzig-compat-audit", .root_module = audit_mod });
    const audit_run = b.addRunArtifact(audit);
    audit_run.addPrefixedFileArg("--manifest=", b.path("pkg/bindgen/generated/compatibility.zon"));
    audit_run.addPrefixedFileArg("--current-header=", options.header);
    if (b.option([]const u8, "engine-header", "Engine gdextension_interface.h to audit")) |path| {
        audit_run.addArg(b.fmt("--engine-header={s}", .{path}));
    }
    const audit_step = b.step("compat-audit", "Audit an engine header against the compatibility evidence");
    audit_step.dependOn(&audit_run.step);

    const cached_path = b.path("pkg/bindgen/generated/compatibility.zon");
    const minimum = options.minimum orelse return .{ .manifest = cached_path };
    if (minimum.gt(options.snapshot)) {
        std.debug.panic("Godot minimum {d}.{d}.{d} is newer than snapshot {s}", .{
            minimum.major,
            minimum.minor,
            minimum.patch,
            generator.current_version,
        });
    }
    inline for (cached.targets) |target| {
        const measured_result: error{InvalidVersion}!Version = .parseStrict(target.source.version);
        const measured = measured_result catch {
            @panic("invalid target version in vendored compatibility cache");
        };
        if (minimum.eql(measured)) {
            return .{ .manifest = cached_path };
        }
    }

    // Only this uncached branch can request the optional godot_versions resolver.
    _ = compat.lazyImport(b, owner, "godot_versions") orelse return null;
    const version = b.fmt("{d}.{d}.{d}", .{ minimum.major, minimum.minor, minimum.patch });
    const current_records = generator.extract(owner, generator.current_version) orelse return null;
    const old_records = generator.extract(owner, version) orelse return null;

    // Preserve every cached target and merge exactly one requested release.
    const run = b.addRunArtifact(generator.merger);
    run.addArg("--mode=append");
    run.addPrefixedFileArg("--input=", cached_path);
    run.addPrefixedFileArg("--current=", current_records);
    run.addPrefixedFileArg("--old=", old_records);
    const candidate = run.addPrefixedOutputFileArg("--output=", "compatibility.zon");
    const report = run.addPrefixedOutputFileArg("--report=", b.fmt("{s}.json", .{version}));
    b.getInstallStep().dependOn(&b.addInstallFile(
        report,
        b.fmt("compat/reports/{s}.json", .{version}),
    ).step);
    return .{ .manifest = candidate };
}

/// Register preview, update and check maintenance steps for the requested releases.
fn addMaintenance(b: *Build, comptime owner: type, generator: *Generator) void {
    const old = b.option([]const u8, "old", "Exact releases: all (cached and vendored), a comma list, or all,<extra>");
    const preview = b.step("compat-metadata", "Install cache and per-release reports to zig-out/compat");
    const update = b.step("update-compat-metadata", "Regenerate the full vendored compatibility cache");
    const check = b.step("check-compat-metadata", "Compare full regeneration with the vendored cache");
    const request = old orelse {
        const failure = b.addFail("Metadata maintenance requires -Dold=all or an explicit release list.");
        for ([_]*Build.Step{ preview, update, check }) |step| step.dependOn(&failure.step);
        return;
    };
    const versions = requestedVersions(b, request, generator.current_version) catch {
        const failure = b.addFail("old requires exact stable numeric releases or all");
        for ([_]*Build.Step{ preview, update, check }) |step| step.dependOn(&failure.step);
        return;
    };
    const generated = generator.generate(owner, versions, null) orelse return;
    preview.dependOn(&b.addInstallFile(generated.candidate, "compat/compatibility.zon").step);
    for (generated.reports, versions) |report, version| {
        preview.dependOn(&b.addInstallFile(report, b.fmt("compat/reports/{s}.json", .{version})).step);
    }
    if (containsCachedTargets(versions)) {
        const copy = b.addUpdateSourceFiles();
        copy.addCopyFileToSource(generated.candidate, "pkg/bindgen/generated/compatibility.zon");
        update.dependOn(&copy.step);
        const verification = generator.generate(
            owner,
            versions,
            b.path("pkg/bindgen/generated/compatibility.zon"),
        ) orelse return;
        check.dependOn(&verification.run.step);
    } else {
        const failure = b.addFail(
            "Full maintenance must retain every cached target. " ++
                "Use -Dold=all or -Dold=all,<additional release>.",
        );
        update.dependOn(&failure.step);
        check.dependOn(&failure.step);
    }
}

fn toolModule(
    b: *Build,
    path: []const u8,
    common_mod: *Build.Module,
    compat_mod: *Build.Module,
) *Build.Module {
    return b.createModule(.{
        .root_source_file = b.path(path),
        .target = b.graph.host,
        .optimize = .debug,
        .imports = &.{
            .{ .name = "common", .module = common_mod },
            .{ .name = "compat", .module = compat_mod },
        },
    });
}

fn requestedVersions(b: *Build, request: []const u8, current: []const u8) ![]const []const u8 {
    var versions: std.ArrayList([]const u8) = .empty;
    var pieces = std.mem.splitScalar(u8, request, ',');
    while (pieces.next()) |piece| {
        if (std.mem.eql(u8, piece, "all")) {
            inline for (cached.targets) |target| try appendUnique(b, &versions, target.source.version);
            try appendUnique(b, &versions, current);
        } else {
            const version: Version = try .parseStrict(piece);
            const canonical = b.fmt("{d}.{d}.{d}", .{ version.major, version.minor, version.patch });
            if (!std.mem.eql(u8, canonical, piece)) return error.InvalidExactVersion;
            try appendUnique(b, &versions, canonical);
        }
    }
    return versions.toOwnedSlice(b.allocator);
}

fn appendUnique(b: *Build, versions: *std.ArrayList([]const u8), version: []const u8) !void {
    for (versions.items) |previous| {
        if (std.mem.eql(u8, previous, version)) return;
    }
    try versions.append(b.allocator, version);
}

fn containsCachedTargets(versions: []const []const u8) bool {
    inline for (cached.targets) |target| {
        var found = false;
        for (versions) |version| {
            if (std.mem.eql(u8, version, target.source.version)) found = true;
        }
        if (!found) return false;
    }
    return true;
}

const std = @import("std");
const Build = std.Build;

const common = @import("common.zig");

const compat = @import("compat.zig");

const cached = @import("../pkg/bindgen/generated/compatibility.zon");

const Version = @import("../pkg/common/version.zig").Version;
