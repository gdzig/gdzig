pub fn build(b: *Build) !void {
    //
    // Options
    //

    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const precision = b.option([]const u8, "precision", "Floating point precision, either `float` or `double` [default: `float`]") orelse "float";
    const architecture = b.option([]const u8, "arch", "32") orelse "64";
    const binding_docs = b.option(bindgen.Documentation, "binding-docs", "Generated API docs: brief summary (default), full text, or none to omit engine descriptions") orelse .brief;
    const godot_path = b.option([]const u8, "godot-path", "Path to a Godot executable");
    const minimum_text = b.option([]const u8, "godot_compatibility_minimum", "Stable minimum Godot version: major.minor[.patch]; uncached releases download on demand");

    //
    // Steps
    //

    const check_step = b.step("check", "Check the build without installing artifacts");
    const docs_step = b.step("docs", "Generate API documentation");
    const test_step = b.step("test", "Run unit tests");

    //
    // Dependencies
    //

    const casez = b.dependency("casez", .{});
    const oopz = b.dependency("oopz", .{});

    //
    // Godot
    //

    const interface_header = b.path("vendor/gdextension_interface.h");
    const extension_api = b.path("vendor/extension_api.json");

    const minimum: ?Version = if (minimum_text) |text|
        Version.parseStrict(text) catch std.debug.panic(
            "invalid stable Godot minimum '{s}': use major.minor[.patch]",
            .{text},
        )
    else
        null;
    const snapshot = compat_metadata.snapshotVersion(b);
    const selection = compat_metadata.setup(b, @This(), .{
        .minimum = minimum,
        .snapshot = snapshot,
        .header = interface_header,
    }) orelse return;

    const headers_write = b.addWriteFiles();
    _ = headers_write.addCopyFile(interface_header, "gdextension_interface.h");
    _ = headers_write.addCopyFile(extension_api, "extension_api.json");
    const headers = headers_write.getDirectory();

    // Godot executable for integration tests and examples.
    const godot_exe: Build.LazyPath = blk: {
        if (godot_path) |p| {
            break :blk .{ .cwd_relative = p };
        }
        if (b.findProgram(.{ .names = &.{"godot"} })) |p| {
            break :blk .{ .cwd_relative = p };
        }
        @panic("Godot executable not found. Install godot on PATH or pass -Dgodot-path=<path>");
    };

    b.addNamedLazyPath("godot", godot_exe);
    b.addNamedLazyPath("gdextension_interface.h", headers.path(b, "gdextension_interface.h"));
    b.addNamedLazyPath("extension_api.json", headers.path(b, "extension_api.json"));

    //
    // GDExtension
    //

    const gdextension_mod = gdextension.build(b, .{
        .target = target,
        .optimize = optimize,
    });

    //
    // Common
    //

    const common_mod = common.build(b, .{
        .target = target,
        .optimize = optimize,
        .casez = casez.module("casez"),
    });

    // The extractor always runs on the build host, so cross compilation does not pull the parser into the extension.
    const docs_module = b.createModule(.{
        .root_source_file = b.path("pkg/editor_docs.zig"),
        .target = b.graph.host,
        .optimize = .debug,
        .imports = &.{
            .{ .name = "casez", .module = casez.module("casez") },
            .{ .name = "common", .module = common.build(b, .{ .target = b.graph.host, .casez = casez.module("casez") }) },
        },
    });
    const docs_tool = b.addExecutable(.{ .name = "gdzig-editor-docs", .root_module = docs_module });
    b.addNamedLazyPath("editor_docs_tool", docs_tool.getEmittedBin());
    const docs_tests = b.addRunArtifact(b.addTest(.{ .root_module = docs_module }));
    test_step.dependOn(&docs_tests.step);
    b.step("test-editor-docs-xml", "Test editor XML documentation generation").dependOn(&docs_tests.step);

    //
    // Bindgen
    //

    const bindgen_exe = bindgen.build(b, .{
        .headers = headers,
        .target = b.graph.host,
        .optimize = .debug,
        .precision = precision,
        .architecture = architecture,
    });
    const tests_bindgen = b.addTest(.{ .root_module = bindgen_exe.root_module });
    const run_tests_bindgen = b.addRunArtifact(tests_bindgen);
    test_step.dependOn(&run_tests_bindgen.step);
    b.step("test-bindgen", "Run bindgen unit tests").dependOn(&run_tests_bindgen.step);
    test_step.dependOn(legacy_tests.add(b, bindgen_exe));

    const tests_protocol = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/testing/protocol.zig"),
            .target = b.graph.host,
            .optimize = optimize,
        }),
    });
    const run_tests_protocol = b.addRunArtifact(tests_protocol);
    test_step.dependOn(&run_tests_protocol.step);
    b.step("test-protocol", "Run integration-test IPC unit tests").dependOn(&run_tests_protocol.step);

    const tests_singleton = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/compat/singleton.zig"),
            .imports = &.{.{ .name = "oopz", .module = oopz.module("oopz") }},
            .target = b.graph.host,
            .optimize = optimize,
        }),
    });
    const run_tests_singleton = b.addRunArtifact(tests_singleton);
    test_step.dependOn(&run_tests_singleton.step);
    b.step("test-singleton", "Run singleton-owner lookup tests").dependOn(&run_tests_singleton.step);

    const tests_hot_reload_unit = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/extension/hot_reload.zig"),
            .target = b.graph.host,
            .optimize = optimize,
        }),
    });
    const run_tests_hot_reload_unit = b.addRunArtifact(tests_hot_reload_unit);
    test_step.dependOn(&run_tests_hot_reload_unit.step);
    b.step("test-hot-reload-unit", "Run hot reload standalone unit tests").dependOn(&run_tests_hot_reload_unit.step);

    // Pure declaration checks do not start the engine. Each negative case must produce the corresponding diagnostic; any other compilation failure does not count as a pass.
    const export_tests = b.step("test-exports-unit", "Check declarative exports and expected compilation errors");
    const schema = b.createModule(.{
        .root_source_file = b.path("src/extension/auto_register.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    });
    export_tests.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = schema })).step);
    for ([_]struct {
        name: []const u8,
        message: []const u8,
    }{
        .{ .name = "count", .message = "has more default arguments than the number of available parameters" },
        .{ .name = "narrow", .message = "default value for argument 1 is not valid for u8" },
        .{ .name = "callback", .message = "Only the current instance can be accepted" },
        .{ .name = "collision", .message = "collides with generated property accessor '_get_clear_button' on rejected.Bad" },
        .{ .name = "icon", .message = "Inspector button text or icon is empty, contains a separator, or is not valid UTF-8" },
    }) |bad| {
        const scenario = b.addOptions();
        scenario.addOption([]const u8, "name", bad.name);
        const rejected = b.addExecutable(.{
            .name = b.fmt("rejected-{s}", .{bad.name}),
            .root_module = b.createModule(.{
                .root_source_file = b.path("test/auto_register/rejected.zig"),
                .target = b.graph.host,
                .optimize = optimize,
                .imports = &.{
                    .{ .name = "schema", .module = schema },
                    .{ .name = "scenario", .module = scenario.createModule() },
                },
            }),
        });
        rejected.expect_errors = .{ .contains = bad.message };
        export_tests.dependOn(&rejected.step);
    }
    test_step.dependOn(export_tests);

    const tests_owned_unit = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/owned.zig"),
            .target = b.graph.host,
            .optimize = optimize,
        }),
    });
    const run_tests_owned_unit = b.addRunArtifact(tests_owned_unit);
    test_step.dependOn(&run_tests_owned_unit.step);
    b.step("test-owned-unit", "Run memory ownership standalone unit tests").dependOn(&run_tests_owned_unit.step);

    const tests_virtual_error_unit = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/extension/virtual_error.zig"),
            .target = b.graph.host,
            .optimize = optimize,
        }),
    });
    const run_tests_virtual_error_unit = b.addRunArtifact(tests_virtual_error_unit);
    test_step.dependOn(&run_tests_virtual_error_unit.step);
    b.step("test-virtual-error-unit", "Run virtual error standalone unit tests").dependOn(&run_tests_virtual_error_unit.step);

    const bindings = bindgen.run(b, bindgen_exe, .{
        .documentation = binding_docs,
        .headers = headers,
        .compatibility = selection.manifest,
        .precision = precision,
        .architecture = architecture,
        .godot_compatibility_minimum = minimum,
    });

    //
    // Library
    //

    const gdzig_files = b.addWriteFiles();
    const gdzig_combined = gdzig_files.addCopyDirectory(b.path("src"), "gdzig", .{
        .exclude_extensions = &.{".mixin.zig"},
    });
    _ = gdzig_files.addCopyDirectory(bindings, "gdzig", .{});

    const gdzig_options = b.addOptions();
    gdzig_options.addOption([]const u8, "architecture", architecture);
    gdzig_options.addOption([]const u8, "precision", precision);
    gdzig_options.addOption(?[3]u32, "godot_compatibility_minimum", if (minimum) |floor|
        .{ floor.major, floor.minor, floor.patch }
    else
        null);

    const gdzig_mod = b.addModule("gdzig", .{
        .root_source_file = gdzig_combined.path(b, "gdzig.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "build_options", .module = gdzig_options.createModule() },
            .{ .name = "casez", .module = casez.module("casez") },
            .{ .name = "gdextension", .module = gdextension_mod },
            .{ .name = "common", .module = common_mod },
            .{ .name = "oopz", .module = oopz.module("oopz") },
        },
    });
    gdzig_mod.addImport("gdzig", gdzig_mod);

    const gdzig_lib = b.addLibrary(.{
        .name = "gdzig",
        .root_module = gdzig_mod,
        .linkage = .static,
        .use_llvm = true,
    });

    //
    // Tests
    //
    var tests_gdzig_run: ?*Build.Step.Run = null;
    var tests_common_run: ?*Build.Step.Run = null;

    if (!target.result.cpu.arch.isWasm()) { // Do not add test for web targets.
        const tests_gdzig = b.addTest(.{ .root_module = gdzig_mod });
        const tests_common = b.addTest(.{ .root_module = common_mod });
        tests_gdzig_run = b.addRunArtifact(tests_gdzig);
        tests_common_run = b.addRunArtifact(tests_common);
        b.step("test-gdzig", "Run gdzig module unit tests").dependOn(&tests_gdzig_run.?.step);
        b.step("test-common", "Run common module unit tests").dependOn(&tests_common_run.?.step);

        // The standalone async scheduler unit tests use manual ticks and do not need the Godot main loop.
        // A separate module lets fixed slots, handle generations, and combined waits be checked quickly outside the extension.
        const tests_async_unit = b.addTest(.{
            .root_module = b.createModule(.{
                .root_source_file = b.path("src/extension/async.zig"),
                .target = target,
                .optimize = optimize,
                .imports = &.{.{ .name = "gdzig", .module = gdzig_mod }},
            }),
        });
        const run_tests_async_unit = b.addRunArtifact(tests_async_unit);
        test_step.dependOn(&run_tests_async_unit.step);
        b.step("test-async-unit", "Run standalone unit tests for the async coroutine engine").dependOn(&run_tests_async_unit.step);

        const bench_exe = b.addExecutable(.{
            .name = "gdzig-bench",
            .root_module = b.createModule(.{
                .root_source_file = b.path("bench/main.zig"),
                .target = target,
                .optimize = optimize,
                .imports = &.{.{ .name = "gdzig", .module = gdzig_mod }},
            }),
        });
        const run_bench = b.addRunArtifact(bench_exe);
        b.step("bench", "Run pure-Zig gdzig hot-path microbenchmarks").dependOn(&run_bench.step);

        // Drive the public scheduler directly without loading Godot, so two executable builds can be retested alternately on the same machine.
        const wait_bench = b.addExecutable(.{
            .name = "gdzig-bench-async-wait",
            .root_module = b.createModule(.{
                .root_source_file = b.path("bench/async_wait.zig"),
                .target = target,
                .optimize = optimize,
                .imports = &.{.{ .name = "gdzig", .module = gdzig_mod }},
            }),
        });
        const run_wait_bench = b.addRunArtifact(wait_bench);
        b.step("bench-async-wait", "Measure sparse, dense, and cross-clock waits in the coroutine scheduler").dependOn(&run_wait_bench.step);

        // Load real engine dictionaries from a standalone test project. Timing excludes Godot startup and extension loading.
        // The microbenchmark runs only when this target is requested explicitly. Regular tests do not write measurement data.
        const codec_options = b.addOptions();
        const codec_root = try compat.root(b).root_dir.handle.realPathFileAlloc(b.graph.io, ".", b.allocator);
        codec_options.addOption([]const u8, "output", b.fmt("{s}/zig-out/variant_codec.tsv", .{codec_root}));
        const codec_bench = api.addTestImpl(b, .{ .b = b, .dep = null }, .{
            .name = "variant_codec",
            .root_module = b.createModule(.{
                .root_source_file = b.path("bench/variant_codec.zig"),
                .target = target,
                .optimize = optimize,
                .imports = &.{.{ .name = "bench_options", .module = codec_options.createModule() }},
            }),
            .target = target,
            .optimize = optimize,
        });
        b.step("bench-variant-codec", "Benchmark tagged-union codec and write results to zig-out/variant_codec.tsv").dependOn(&codec_bench.step);

        // The compile benchmark only produces object files. It does not link or load the engine. Use --summary all to see
        // binding generation and consumer compile time plus peak memory. This target is independent of regular builds and tests.
        const compile_bench = b.addObject(.{
            .name = "gdzig-compile-bindings",
            .root_module = b.createModule(.{
                .root_source_file = b.path("bench/compile_bindings.zig"),
                .target = target,
                .optimize = optimize,
                .imports = &.{.{ .name = "gdzig", .module = gdzig_mod }},
            }),
        });
        _ = compile_bench.getEmittedBin();
        b.step("bench-compile-bindings", "Compile every engine class and node inheritance call without running the engine").dependOn(&compile_bench.step);

        compatibility_minimum_tests.add(b, gdzig_mod, target, optimize, godot_exe, minimum_text, snapshot);

        const entrypoint_options = b.addOptions();
        entrypoint_options.addOption([]const u8, "entry_symbol", "gdextension_entry");
        entrypoint_options.addOption(api.InitializationLevel, "minimum_initialization_level", .scene);
        entrypoint_options.addOption(api.TestStartup, "startup", .initialization);
        entrypoint_options.addOption([3]u32, "snapshot_version", .{ snapshot.major, snapshot.minor, snapshot.patch });
        const entrypoint_options_mod = entrypoint_options.createModule();

        const entrypoint_extension = b.createModule(.{
            .root_source_file = b.path("test/entrypoint_extension.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "gdzig", .module = gdzig_mod }},
        });
        const fake_engine = b.createModule(.{
            .root_source_file = b.path("src/testing/fake_engine.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "gdzig", .module = gdzig_mod },
                .{ .name = "options", .module = entrypoint_options_mod },
            },
        });
        const tests_extension_entrypoint = b.addTest(.{
            .root_module = b.createModule(.{
                .root_source_file = b.path("src/extension/entrypoint.zig"),
                .target = target,
                .optimize = optimize,
                .imports = &.{
                    .{ .name = "gdzig", .module = gdzig_mod },
                    .{ .name = "extension", .module = entrypoint_extension },
                    .{ .name = "options", .module = entrypoint_options_mod },
                    .{ .name = "fake_engine", .module = fake_engine },
                },
            }),
        });
        const tests_harness_entrypoint = b.addTest(.{
            .root_module = b.createModule(.{
                .root_source_file = b.path("src/testing/harness.zig"),
                .target = target,
                .optimize = optimize,
                .imports = &.{
                    .{ .name = "gdzig", .module = gdzig_mod },
                    .{ .name = "options", .module = entrypoint_options_mod },
                },
            }),
        });
        const run_tests_extension_entrypoint = b.addRunArtifact(tests_extension_entrypoint);
        const run_tests_harness_entrypoint = b.addRunArtifact(tests_harness_entrypoint);
        const test_entrypoints_step = b.step("test-entrypoints", "Run extension entrypoint unit tests");
        test_entrypoints_step.dependOn(&run_tests_extension_entrypoint.step);
        test_entrypoints_step.dependOn(&run_tests_harness_entrypoint.step);
        test_step.dependOn(&run_tests_extension_entrypoint.step);
        test_step.dependOn(&run_tests_harness_entrypoint.step);

        var tests_dir = try compat.root(b).root_dir.handle.openDir(b.graph.io, "test", .{ .iterate = true });
        defer tests_dir.close(b.graph.io);

        const zig_compat = b.createModule(.{ .root_source_file = b.path("src/compat.zig") });
        var iter = tests_dir.iterate();
        while (iter.next(b.graph.io) catch null) |entry| {
            if (entry.kind != .directory) continue;

            const test_mod = b.createModule(.{
                .root_source_file = b.path(b.fmt("test/{s}/root.zig", .{entry.name})),
                .target = target,
                .optimize = optimize,
                .imports = &.{
                    .{ .name = "gdzig", .module = gdzig_mod },
                    .{ .name = "zig_compat", .module = zig_compat },
                },
            });

            if (std.mem.eql(u8, entry.name, "compatibility_minimum") or std.mem.eql(u8, entry.name, "compat")) {
                const fixture_options = b.addOptions();
                fixture_options.addOption([]const u8, "compatibility_minimum", minimum_text orelse "none");
                test_mod.addImport("fixture_options", fixture_options.createModule());
            }

            if (std.mem.eql(u8, entry.name, "editor_docs")) {
                const xml = api.addEditorDocsImpl(b, .{ .b = b, .dep = null }, .{
                    .source = b.path("test/editor_docs/root.zig"),
                    .class_name = "DocumentedNode",
                    .inherits = "Node",
                });
                test_mod.addAnonymousImport("class.xml", .{ .root_source_file = xml });
                // The same test also runs during real editor initialization, covering the successful load path.
                const editor_run = api.addTestImpl(b, .{ .b = b, .dep = null }, .{
                    .name = "editor_docs_tools",
                    .initialization_level = .editor,
                    .root_module = test_mod,
                    .target = target,
                    .optimize = optimize,
                });
                test_step.dependOn(&editor_run.step);
                b.step("test-editor_docs_tools", "Load class documentation in a headless editor").dependOn(&editor_run.step);
            }

            const needs_deferred = std.mem.eql(u8, entry.name, "compat") or
                std.mem.eql(u8, entry.name, "auto_register") or
                std.mem.eql(u8, entry.name, "onready") or
                std.mem.eql(u8, entry.name, "hot_reload") or
                std.mem.eql(u8, entry.name, "async") or
                std.mem.eql(u8, entry.name, "object_ptrcall") or
                std.mem.eql(u8, entry.name, "virtual_errors");
            const run_test = api.addTestImpl(b, .{ .b = b, .dep = null }, .{
                .name = b.dupe(entry.name),
                // Cases that compile real GDScript, and scene callbacks, must wait until the script language and main loop are ready.
                .startup = if (needs_deferred) .deferred else .initialization,
                .root_module = test_mod,
                .target = target,
                .optimize = optimize,
            });
            test_step.dependOn(&run_test.step);
            b.step(b.fmt("test-{s}", .{entry.name}), b.fmt("Run {s} integration tests", .{entry.name})).dependOn(&run_test.step);
        }
    }

    //
    // Step dependencies
    //

    check_step.dependOn(&gdzig_lib.step);
    if (tests_gdzig_run) |r| test_step.dependOn(&r.step);
    if (tests_common_run) |r| test_step.dependOn(&r.step);

    //
    // Default step
    //

    const install_bindings = b.addInstallDirectory(.{
        .source_dir = bindings,
        .install_dir = .{ .custom = "../" },
        .install_subdir = "src",
    });
    install_bindings.step.dependOn(&gdzig_lib.step);
    b.getInstallStep().dependOn(&install_bindings.step);
    b.installArtifact(bindgen_exe);
    const install_docs = b.addInstallDirectory(.{
        .source_dir = gdzig_lib.getEmittedDocs(),
        .install_dir = .prefix,
        .install_subdir = "docs",
    });
    install_docs.step.dependOn(&gdzig_lib.step);
    docs_step.dependOn(&install_docs.step);
    b.getInstallStep().dependOn(&install_docs.step);
    b.installDirectory(.{
        .source_dir = headers,
        .install_dir = .prefix,
        .install_subdir = "vendor",
    });
}

const std = @import("std");
const Build = std.Build;
const Io = std.Io;
const Dir = Io.Dir;
const builtin = @import("builtin");

const api = @import("build/api.zig");
pub const addExtension = api.addExtension;
pub const addEditorDocs = api.addEditorDocs;
pub const EditorDocsOptions = api.EditorDocsOptions;
pub const addTest = api.addTest;
pub const Extension = api.Extension;
pub const ExtensionOptions = api.ExtensionOptions;
pub const TestOptions = api.TestOptions;
pub const InitializationLevel = api.InitializationLevel;

const bindgen = @import("build/bindgen.zig");

const common = @import("build/common.zig");

const compat = @import("build/compat.zig");

const compat_metadata = @import("build/compat_metadata.zig");

const compatibility_minimum_tests = @import("build/compatibility_minimum_tests.zig");

const gdextension = @import("build/gdextension.zig");

const legacy_tests = @import("build/legacy_tests.zig");

const Version = @import("pkg/common/version.zig").Version;
