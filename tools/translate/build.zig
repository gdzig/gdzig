/// Regenerate the vendor file or verify it without changing the source tree.
pub fn build(b: *std.Build) void {
    // The formatter is part of the pinned generator, not the consumer build.
    if (comptime !std.mem.eql(u8, builtin.zig_version_string, "0.17.1")) {
        @compileError("Interface regeneration requires Zig 0.17.1");
    }

    const header = b.path("../../vendor/gdextension_interface.h");
    const output = "../../vendor/gdextension_interface.zig";
    const translation = Translator.init(b.dependency("translate_c", .{}), .{
        .c_source_file = header,
        .target = b.resolveTargetQuery(.{ .cpu_arch = .x86_64, .os_tag = .freestanding }),
        .optimize = .debug,
        .link_libc = false,
        .default_init = true,
    });
    const tool = b.addExecutable(.{
        .name = "regenerate",
        .root_module = b.createModule(.{
            .root_source_file = b.path("regenerate.zig"),
            .target = b.graph.host,
        }),
    });

    for ([_]enum { check, regenerate }{ .check, .regenerate }) |mode| {
        const run = b.addRunArtifact(tool);
        run.addFileArg(translation.output_file);
        run.addFileArg(header);
        const generated = run.addOutputFileArg("gdextension_interface.zig");
        const compile = b.addObject(.{
            .name = "interface",
            .root_module = b.createModule(.{ .root_source_file = generated, .target = b.graph.host }),
        });

        switch (mode) {
            .check => {
                run.addFileArg(b.path(output));
                b.step("check", "Check the vendored interface without writing it").dependOn(&compile.step);
            },

            .regenerate => {
                const update = b.addUpdateSourceFiles();
                update.step.dependOn(&compile.step);
                update.addCopyFileToSource(generated, output);
                b.step("regenerate", "Update the vendored interface").dependOn(&update.step);
            },
        }
    }
}

const std = @import("std");

const builtin = @import("builtin");

const Translator = @import("translate_c").Translator;
