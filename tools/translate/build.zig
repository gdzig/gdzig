/// Run only from regenerate.py's isolated maintenance project.
pub fn build(b: *std.Build) void {
    const translation = Translator.init(b.dependency("translate_c", .{}), .{
        .c_source_file = b.path("gdextension_interface.h"),
        .target = b.resolveTargetQuery(.{ .cpu_arch = .x86_64, .os_tag = .freestanding }),
        .optimize = .debug,
        .link_libc = false,
        .default_init = true,
    });
    b.getInstallStep().dependOn(&b.addInstallFile(translation.output_file, "interface.zig").step);
}

const std = @import("std");

const Translator = @import("translate_c").Translator;
