/// Returns a mutable slice of the internal Image buffer.
///
/// **Since Godot 4.3**
pub inline fn slice(self: *Self) []u8 {
    const len = @as(usize, @intCast(self.getDataSize()));
    const p = @as([*]u8, @ptrCast(raw.imagePtr(self.ptr())));
    return p[0..len];
}

/// Returns a const slice of the internal Image buffer.
///
/// **Since Godot 4.3**
pub inline fn constSlice(self: *const Self) []const u8 {
    const len = @as(usize, @intCast(self.getDataSize()));
    const p = @as([*]const u8, @ptrCast(raw.imagePtr(@constCast(self.constPtr()))));
    return p[0..len];
}

// Godot 4.8 replaced the ASTC format argument with a compression profile. The
// generated dispatcher calls these adapters on every older release it measured.
fn compress_4_6(self: *Self, p_mode: Self.CompressMode, opt: CompressOptions) Error {
    return self.compress_4_6_legacy(p_mode, opt.source, astcFormat(opt.profile));
}

fn compressFromChannels_4_6(
    self: *Self,
    p_mode: Self.CompressMode,
    p_channels: Self.UsedChannels,
    opt: CompressFromChannelsOptions,
) Error {
    return self.compressFromChannels_4_6_legacy(p_mode, p_channels, astcFormat(opt.profile));
}

/// Older releases have only 4x4 and 8x8 blocks, and default to 4x4. Use the smaller
/// 8x8 output only when asked for maximum compression, so quality never drops unasked.
fn astcFormat(profile: Self.CompressProfile) Self.AstcFormat {
    return switch (profile) {
        .compress_profile_max_compression => .astc_format_8x8,
        else => .astc_format_4x4,
    };
}

// @mixin stop

const Self = gdzig.class.Image;
const CompressOptions = Self.CompressOptions;
const CompressFromChannelsOptions = Self.CompressFromChannelsOptions;
const Error = gdzig.global.Error;

const gdzig = @import("gdzig");
const raw = &gdzig.raw;
