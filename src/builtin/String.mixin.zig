pub const empty: String = std.mem.zeroes(String);

/// **Deprecated** in Godot 4.3. Use `fromUtf8_2` instead.
///
/// Creates a String from a UTF-8 encoded C string with the given length.
///
/// - **str**: A slice of UTF-8 encoded bytes.
///
/// **Since Godot 4.1**
pub inline fn assumeFromUtf8(str: []const u8) String {
    _ = str;
    @compileError("Deprecated in Godot 4.3. Use `fromUtf8` instead.");
    // var string: String = undefined;
    // raw.stringNewWithUtf8CharsAndLen(string.ptr(), @ptrCast(str.ptr), @intCast(str.len));
    // return string;
}

/// Creates a String from a UTF-8 encoded C string with the given length.
///
/// - **cstr**: A slice of UTF-8 encoded bytes.
///
/// On Godot 4.1-4.2, falls back to the (always valid-UTF-8-assuming) deprecated
/// constructor, which cannot report encoding errors.
pub inline fn fromUtf8(cstr: []const u8) !String {
    var result: String = undefined;
    if (raw.stringNewWithUtf8CharsAndLen2) |func| {
        const err = func(result.ptr(), @ptrCast(cstr.ptr), @intCast(cstr.len));
        if (err != 0) {
            return error.Full;
        }
    } else {
        raw.stringNewWithUtf8CharsAndLen(result.ptr(), @ptrCast(cstr.ptr), @intCast(cstr.len));
    }
    return result;
}

/// Creates a String from a UTF-8 encoded C string.
///
/// - **str**: A pointer to a UTF-8 encoded C string (null terminated).
///
/// **Since Godot 4.1**
pub inline fn fromNullTerminatedUtf8(str: [:0]const u8) String {
    var string: String = undefined;
    raw.stringNewWithUtf8Chars(string.ptr(), @ptrCast(str.ptr));
    return string;
}

/// Creates a String from a Latin-1 encoded C string with the given length.
///
/// - **cstr**: A slice of Latin-1 encoded bytes.
///
/// **Since Godot 4.1**
pub inline fn fromLatin1(cstr: []const u8) String {
    var result: String = undefined;
    raw.stringNewWithLatin1CharsAndLen(result.ptr(), @ptrCast(cstr.ptr), @intCast(cstr.len));
    return result;
}

/// Creates a String from a Latin-1 encoded C string.
///
/// - **cstr**: A pointer to a Latin-1 encoded C string (null terminated).
///
/// **Since Godot 4.1**
pub inline fn fromNullTerminatedLatin1(cstr: [:0]const u8) String {
    var result: String = undefined;
    raw.stringNewWithLatin1Chars(result.ptr(), @ptrCast(cstr.ptr));
    return result;
}

/// **Deprecated** in Godot 4.3. Use `fromUtf16_2` instead.
///
/// Creates a String from a UTF-16 encoded C string with the given length.
///
/// - **utf16**: A slice of UTF-16 encoded characters.
///
/// **Since Godot 4.1**
pub inline fn assumeFromUtf16(utf16: []const u16) String {
    _ = utf16;
    @compileError("Deprecated in Godot 4.3. Use `fromUtf16` instead.");
    // var result: String = undefined;
    // raw.stringNewWithUtf16CharsAndLen(result.ptr(), @ptrCast(utf16.ptr), @intCast(utf16.len));
    // return result;
}

/// Creates a String from a UTF-16 encoded C string with the given length.
///
/// - **utf16**: A slice of UTF-16 encoded characters.
/// - **default_little_endian**: If true, UTF-16 use little endian.
///
/// On Godot 4.1-4.2, falls back to the deprecated constructor (native byte order,
/// `default_little_endian` is ignored, and encoding errors cannot be reported).
pub inline fn fromUtf16(utf16: []const u16, default_little_endian: bool) !String {
    var result: String = undefined;
    if (raw.stringNewWithUtf16CharsAndLen2) |func| {
        const err = func(result.ptr(), @ptrCast(utf16.ptr), utf16.len, @intFromBool(default_little_endian));
        if (err != 0) {
            return error.Full;
        }
    } else {
        raw.stringNewWithUtf16CharsAndLen(result.ptr(), @ptrCast(utf16.ptr), @intCast(utf16.len));
    }
    return result;
}

/// Creates a String from a UTF-16 encoded C string.
///
/// - **utf16**: A pointer to a UTF-16 encoded C string (null terminated).
///
/// **Since Godot 4.1**
pub inline fn fromNullTerminatedUtf16(utf16: [:0]const u16) String {
    var result: String = undefined;
    raw.stringNewWithUtf16Chars(result.ptr(), @ptrCast(utf16.ptr));
    return result;
}

/// Creates a String from a UTF-32 encoded C string with the given length.
///
/// - **utf32**: A slice of UTF-32 encoded characters.
///
/// **Since Godot 4.1**
pub inline fn fromUtf32(utf32: []const u32) String {
    var result: String = undefined;
    raw.stringNewWithUtf32CharsAndLen(result.ptr(), @ptrCast(utf32.ptr), utf32.len);
    return result;
}

/// Creates a String from a UTF-32 encoded C string.
///
/// - **utf32**: A pointer to a UTF-32 encoded C string (null terminated).
///
/// **Since Godot 4.1**
pub inline fn fromNullTerminatedUtf32(utf32: [:0]const u32) String {
    var result: String = undefined;
    raw.stringNewWithUtf32Chars(result.ptr(), @ptrCast(utf32.ptr));
    return result;
}

/// Creates a String from a wide C string with the given length.
///
/// - **wcstr**: A slice of wide characters.
///
/// **Since Godot 4.1**
pub inline fn fromWideChars(wc: []const c_int) String {
    var result: String = undefined;
    raw.stringNewWithWideCharsAndLen(result.ptr(), @ptrCast(wc.ptr), @intCast(wc.len));
    return result;
}

/// Creates a String from a wide string.
///
/// - **wcstr**: A pointer to a wide C string (null terminated).
///
/// **Since Godot 4.1**
pub inline fn fromNullTerminatedWideChars(wc: [:0]const c_int) String {
    var result: String = undefined;
    raw.stringNewWithWideChars(result.ptr(), @ptrCast(wc.ptr));
    return result;
}

inline fn utf32Slice(self: *const String) []const u32 {
    const len_i = self.length();
    if (len_i <= 0) return &.{};
    const len: usize = @intCast(len_i);
    const ptr_: [*]const u32 = @ptrCast(raw.stringOperatorIndexConst(self.constPtr(), 0));
    return ptr_[0..len];
}

inline fn utf8EncodedLen(cp: u32) usize {
    if (cp < 0x80) return 1;
    if (cp < 0x800) return 2;
    if (cp <= 0xFFFF and (cp < 0xD800 or cp > 0xDFFF)) return 3;
    if (cp <= 0x10FFFF and (cp < 0xD800 or cp > 0xDFFF)) return 4;
    return 3; // U+FFFD replacement
}

/// Computes the exact UTF-8 byte length of a UTF-32 codepoint slice using
/// 16-wide / 8-wide SIMD fast paths for pure-ASCII and BMP (including CJK) blocks.
pub fn utf32Utf8Len(cps: []const u32) usize {
    const V16u32 = @Vector(16, u32);
    const V16u8 = @Vector(16, u8);
    const V8u32 = @Vector(8, u32);
    const V8u8 = @Vector(8, u8);
    const ascii16: V16u32 = @splat(0x80);
    const two16: V16u32 = @splat(0x800);
    const surr_base16: V16u32 = @splat(0xD800);
    const surr_span16: V16u32 = @splat(0x800);
    const ascii_lim: V8u32 = @splat(0x80);
    const two_lim: V8u32 = @splat(0x800);
    const surr_base8: V8u32 = @splat(0xD800);
    const surr_span8: V8u32 = @splat(0x800);

    var total: usize = 0;
    var i: usize = 0;
    while (i + 16 <= cps.len) : (i += 16) {
        const v16: V16u32 = cps[i..][0..16].*;
        const or16 = @reduce(.Or, v16);
        if (or16 < 0x80) {
            total += 16;
        } else if (or16 <= 0xFFFF and !@reduce(.Or, (v16 -% surr_base16) < surr_span16)) {
            const g1: V16u8 = @intFromBool(v16 >= ascii16);
            const g2: V16u8 = @intFromBool(v16 >= two16);
            total += 16 + @as(usize, @reduce(.Add, g1)) + @as(usize, @reduce(.Add, g2));
        } else {
            inline for (0..16) |k| total += utf8EncodedLen(cps[i + k]);
        }
    }
    while (i + 8 <= cps.len) : (i += 8) {
        const v: V8u32 = cps[i..][0..8].*;
        const or_all = @reduce(.Or, v);
        if (or_all < 0x80) {
            total += 8;
        } else if (or_all <= 0xFFFF and !@reduce(.Or, (v -% surr_base8) < surr_span8)) {
            const g1: V8u8 = @intFromBool(v >= ascii_lim);
            const g2: V8u8 = @intFromBool(v >= two_lim);
            total += 8 + @as(usize, @reduce(.Add, g1)) + @as(usize, @reduce(.Add, g2));
        } else {
            inline for (0..8) |k| total += utf8EncodedLen(cps[i + k]);
        }
    }
    while (i < cps.len) : (i += 1) {
        total += utf8EncodedLen(cps[i]);
    }
    return total;
}

/// Encodes a UTF-32 codepoint slice into `buffer` as Latin-1 (non-Latin-1 -> '?')
/// using branchless 16-wide / 8-wide SIMD vector narrowing.
pub fn encodeUtf32ToLatin1Buf(cps: []const u32, buffer: []u8) []u8 {
    const V16u32 = @Vector(16, u32);
    const V16u8 = @Vector(16, u8);
    const V8u32 = @Vector(8, u32);
    const V8u8 = @Vector(8, u8);
    const lim16: V16u32 = @splat(0xFF);
    const qmark16: V16u8 = @splat('?');
    const lim8: V8u32 = @splat(0xFF);
    const qmark8: V8u8 = @splat('?');

    const written = @min(cps.len, buffer.len);
    var i: usize = 0;
    while (i + 16 <= written) : (i += 16) {
        const v: V16u32 = cps[i..][0..16].*;
        const low: V16u8 = @truncate(v);
        buffer[i..][0..16].* = if (@reduce(.Or, v) <= 0xFF)
            low
        else
            @select(u8, v <= lim16, low, qmark16);
    }
    while (i + 8 <= written) : (i += 8) {
        const v: V8u32 = cps[i..][0..8].*;
        const low: V8u8 = @truncate(v);
        buffer[i..][0..8].* = if (@reduce(.Or, v) <= 0xFF)
            low
        else
            @select(u8, v <= lim8, low, qmark8);
    }
    while (i < written) : (i += 1) {
        const cp = cps[i];
        buffer[i] = if (cp <= 0xFF) @intCast(cp) else '?';
    }
    return buffer[0..written];
}

/// Vector-packs N validated 3-byte BMP codepoints (0x0800..0xFFFF excluding surrogates)
/// into 24-bit little-endian UTF-8 triplets in parallel using `@Vector(N, u32)`.
inline fn packBmp3Vec(comptime N: usize, v: @Vector(N, u32)) [N]u32 {
    const VU = @Vector(N, u32);
    const VS = @Vector(N, u5);
    const mask6: VU = @splat(0x3F);
    const b0 = @as(VU, @splat(0xE0)) | (v >> @as(VS, @splat(12)));
    const b1 = @as(VU, @splat(0x80)) | ((v >> @as(VS, @splat(6))) & mask6);
    const b2 = @as(VU, @splat(0x80)) | (v & mask6);
    return b0 | (b1 << @as(VS, @splat(8))) | (b2 << @as(VS, @splat(16)));
}

/// Packs 8 validated 3-byte BMP codepoints into 24 UTF-8 bytes via 3 aligned/unaligned u64 stores.
inline fn writeBmp3Octet(dst: *[24]u8, v8: @Vector(8, u32)) void {
    const p = packBmp3Vec(8, v8);
    const w0: u64 = @as(u64, p[0]) | (@as(u64, p[1]) << 24) | (@as(u64, p[2] & 0xFFFF) << 48);
    const w1: u64 = @as(u64, p[2] >> 16) | (@as(u64, p[3]) << 8) | (@as(u64, p[4]) << 32) | (@as(u64, p[5] & 0xFF) << 56);
    const w2: u64 = @as(u64, p[5] >> 8) | (@as(u64, p[6]) << 16) | (@as(u64, p[7]) << 40);
    std.mem.writeInt(u64, dst[0..8], w0, .little);
    std.mem.writeInt(u64, dst[8..16], w1, .little);
    std.mem.writeInt(u64, dst[16..24], w2, .little);
}

/// Packs 4 validated 3-byte BMP codepoints into 12 UTF-8 bytes via SIMD shift-pack + 2 wide stores.
inline fn writeBmp3Quad(dst: *[12]u8, v4: @Vector(4, u32)) void {
    const p = packBmp3Vec(4, v4);
    const lo8: u64 = @as(u64, p[0]) | (@as(u64, p[1]) << 24) | (@as(u64, p[2] & 0xFFFF) << 48);
    const hi4: u32 = (p[2] >> 16) | (p[3] << 8);
    std.mem.writeInt(u64, dst[0..8], lo8, .little);
    std.mem.writeInt(u32, dst[8..12], hi4, .little);
}

inline fn isBmp3Vec(comptime N: usize, v: @Vector(N, u32)) bool {
    const VU = @Vector(N, u32);
    // Unsigned wrap: [0x0800..0xFFFF] -> (v -% 0x800) <= 0xF7FF; not surrogate -> (v -% 0xD800) >= 0x800.
    const in_bmp3 = (v -% @as(VU, @splat(0x800))) <= @as(VU, @splat(0xFFFF - 0x800));
    const non_surr = (v -% @as(VU, @splat(0xD800))) >= @as(VU, @splat(0x800));
    return @reduce(.And, in_bmp3 & non_surr);
}

inline fn isBmp3Quad(v4: @Vector(4, u32)) bool {
    return isBmp3Vec(4, v4);
}

fn encodeUtf32ToUtf8Impl(comptime fail_on_trunc: bool, cps: []const u32, buffer: []u8) if (fail_on_trunc) ?[]u8 else []u8 {
    const V16u32 = @Vector(16, u32);
    const V16u8 = @Vector(16, u8);
    const V8u32 = @Vector(8, u32);
    const V8u8 = @Vector(8, u8);
    const V4u32 = @Vector(4, u32);
    const V4u8 = @Vector(4, u8);

    var i: usize = 0;
    var out_n: usize = 0;
    while (i < cps.len) {
        const cp = cps[i];
        if (cp < 0x80) {
            var advanced = false;
            while (i + 16 <= cps.len and out_n + 16 <= buffer.len) {
                const v16: V16u32 = cps[i..][0..16].*;
                if (@reduce(.Or, v16) >= 0x80) break;
                buffer[out_n..][0..16].* = @as(V16u8, @truncate(v16));
                i += 16;
                out_n += 16;
                advanced = true;
            }
            if (i + 8 <= cps.len and out_n + 8 <= buffer.len) {
                const v8: V8u32 = cps[i..][0..8].*;
                if (@reduce(.Or, v8) < 0x80) {
                    buffer[out_n..][0..8].* = @as(V8u8, @truncate(v8));
                    i += 8;
                    out_n += 8;
                    advanced = true;
                }
            }
            if (i + 4 <= cps.len and out_n + 4 <= buffer.len) {
                const v4: V4u32 = cps[i..][0..4].*;
                if (@reduce(.Or, v4) < 0x80) {
                    buffer[out_n..][0..4].* = @as(V4u8, @truncate(v4));
                    i += 4;
                    out_n += 4;
                    advanced = true;
                }
            }
            if (advanced) continue;
            if (out_n >= buffer.len) {
                if (comptime fail_on_trunc) return null else break;
            }
            buffer[out_n] = @intCast(cp);
            out_n += 1;
        } else if (cp < 0x800) {
            if (out_n + 2 > buffer.len) {
                if (comptime fail_on_trunc) return null else break;
            }
            buffer[out_n] = @intCast(0xC0 | (cp >> 6));
            buffer[out_n + 1] = @intCast(0x80 | (cp & 0x3F));
            out_n += 2;
        } else if (cp <= 0xFFFF and (cp < 0xD800 or cp > 0xDFFF)) {
            var advanced = false;
            while (i + 8 <= cps.len and out_n + 24 <= buffer.len) {
                const v8: V8u32 = cps[i..][0..8].*;
                if (!isBmp3Vec(8, v8)) break;
                writeBmp3Octet(buffer[out_n..][0..24], v8);
                i += 8;
                out_n += 24;
                advanced = true;
            }
            while (i + 4 <= cps.len and out_n + 12 <= buffer.len) {
                const v4: V4u32 = cps[i..][0..4].*;
                if (!isBmp3Vec(4, v4)) break;
                writeBmp3Quad(buffer[out_n..][0..12], v4);
                i += 4;
                out_n += 12;
                advanced = true;
            }
            if (advanced) continue;
            if (out_n + 3 > buffer.len) {
                if (comptime fail_on_trunc) return null else break;
            }
            buffer[out_n] = @intCast(0xE0 | (cp >> 12));
            buffer[out_n + 1] = @intCast(0x80 | ((cp >> 6) & 0x3F));
            buffer[out_n + 2] = @intCast(0x80 | (cp & 0x3F));
            out_n += 3;
        } else if (cp <= 0x10FFFF and (cp < 0xD800 or cp > 0xDFFF)) {
            if (out_n + 4 > buffer.len) {
                if (comptime fail_on_trunc) return null else break;
            }
            buffer[out_n] = @intCast(0xF0 | (cp >> 18));
            buffer[out_n + 1] = @intCast(0x80 | ((cp >> 12) & 0x3F));
            buffer[out_n + 2] = @intCast(0x80 | ((cp >> 6) & 0x3F));
            buffer[out_n + 3] = @intCast(0x80 | (cp & 0x3F));
            out_n += 4;
        } else {
            if (out_n + 3 > buffer.len) {
                if (comptime fail_on_trunc) return null else break;
            }
            buffer[out_n] = 0xEF;
            buffer[out_n + 1] = 0xBF;
            buffer[out_n + 2] = 0xBD;
            out_n += 3;
        }
        i += 1;
    }
    return buffer[0..out_n];
}

/// Encodes a UTF-32 codepoint slice into `buffer` as UTF-8, using 16-wide / 8-wide SIMD
/// vector narrowing for ASCII runs and wide-packed 4-way encoding for BMP/CJK runs.
/// Stops cleanly on a codepoint boundary when `buffer` is full.
pub fn encodeUtf32ToUtf8Buf(cps: []const u32, buffer: []u8) []u8 {
    return encodeUtf32ToUtf8Impl(false, cps, buffer);
}

/// Encodes a UTF-32 codepoint slice into `buffer` as UTF-8, returning `null`
/// instead of truncating if `buffer` is too small.
pub fn tryEncodeUtf32ToUtf8Buf(cps: []const u32, buffer: []u8) ?[]u8 {
    return encodeUtf32ToUtf8Impl(true, cps, buffer);
}

/// Converts this String to a Latin-1 encoded C string (without null terminator),
/// reading Godot's contiguous UTF-32 storage directly without engine heap allocations.
///
/// **Since Godot 4.1**
pub inline fn toLatin1Buf(self: *const String, buffer: []u8) []u8 {
    return encodeUtf32ToLatin1Buf(utf32Slice(self), buffer);
}

/// Returns the exact UTF-8 encoded byte length of this String (excluding any null terminator),
/// computed directly from Godot's contiguous UTF-32 storage with zero heap allocations.
///
/// **Since Godot 4.1**
pub inline fn utf8Len(self: *const String) usize {
    return utf32Utf8Len(utf32Slice(self));
}

/// Converts this String to a UTF-8 encoded byte slice in `buffer` (without null terminator),
/// encoding directly from Godot's UTF-32 storage without temporary engine `CharString` allocations.
/// Stops cleanly on a codepoint boundary if `buffer` is smaller than the encoded string.
///
/// **Since Godot 4.1**
pub inline fn toUtf8Buf(self: *const String, buffer: []u8) []u8 {
    return encodeUtf32ToUtf8Buf(utf32Slice(self), buffer);
}

/// Converts this String to UTF-8 in `buffer` with zero engine heap allocations, returning `null`
/// instead of truncating when `buffer` cannot hold the full UTF-8 byte length.
///
/// **Since Godot 4.1**
pub inline fn tryToUtf8Buf(self: *const String, buffer: []u8) ?[]u8 {
    return tryEncodeUtf32ToUtf8Buf(utf32Slice(self), buffer);
}

/// Allocates an exact-size UTF-8 copy of this String. Caller owns the returned slice.
/// Uses a single-pass stack-buffered path for strings up to 256 codepoints to eliminate
/// the separate length-measurement pass.
///
/// **Since Godot 4.1**
pub fn toUtf8Alloc(self: *const String, allocator: std.mem.Allocator) std.mem.Allocator.Error![]u8 {
    const cps = utf32Slice(self);
    if (cps.len <= 256) {
        var stack_buf: [1024]u8 = undefined;
        const written = encodeUtf32ToUtf8Buf(cps, &stack_buf);
        return allocator.dupe(u8, written);
    }
    const total = utf32Utf8Len(cps);
    const out = try allocator.alloc(u8, total);
    const written = encodeUtf32ToUtf8Buf(cps, out);
    std.debug.assert(written.len == total);
    return out;
}

/// Converts this String to a UTF-16 encoded slice in `buffer` (without null terminator).
///
/// **Since Godot 4.1**
pub inline fn toUtf16Buf(self: *const String, buffer: []u16) []u16 {
    if (buffer.len == 0) return buffer[0..0];
    const n = raw.stringToUtf16Chars(self.constPtr(), @ptrCast(buffer.ptr), @intCast(buffer.len));
    const written: usize = if (n > 0) @min(@as(usize, @intCast(n)), buffer.len) else 0;
    return buffer[0..written];
}

/// Converts this String to a UTF-32 encoded slice in `buffer` (without null terminator).
///
/// **Since Godot 4.1**
pub inline fn toUtf32Buf(self: *const String, buffer: []u32) []u32 {
    const cps = utf32Slice(self);
    const written = @min(cps.len, buffer.len);
    if (written > 0) @memcpy(buffer[0..written], cps[0..written]);
    return buffer[0..written];
}

/// Converts this String to a wide-char slice in `buffer` (without null terminator).
///
/// **Since Godot 4.1**
pub inline fn toWideChars(self: *const String, buffer: []c_int) []c_int {
    if (buffer.len == 0) return buffer[0..0];
    const n = raw.stringToWideChars(self.constPtr(), @ptrCast(buffer.ptr), @intCast(buffer.len));
    const written: usize = if (n > 0) @min(@as(usize, @intCast(n)), buffer.len) else 0;
    return buffer[0..written];
}

/// Appends a UTF-32 character to this String.
///
/// - **ch**: The character to append.
///
/// **Since Godot 4.1**
pub inline fn appendChar(self: *String, ch: u32) void {
    raw.stringOperatorPlusEqChar(self.ptr(), ch);
}

/// Appends another String to this String.
///
/// - **other**: A pointer to the other String to append.
///
/// **Since Godot 4.1**
pub inline fn appendString(self: *String, other: *const String) void {
    raw.stringOperatorPlusEqString(self.ptr(), other.constPtr());
}

/// Appends a Latin-1 encoded C string to this String.
///
/// - **cstr**: A Latin-1 encoded C string (null terminated).
///
/// **Since Godot 4.1**
pub inline fn appendNullTerminatedLatin1(self: *String, cstr: [*:0]const u8) void {
    raw.stringOperatorPlusEqCstr(self.ptr(), cstr);
}

/// Appends a UTF-32 encoded C string to this String.
///
/// - **c32str**: A pointer to a UTF-32 encoded C string (null terminated).
///
/// **Since Godot 4.1**
pub inline fn appendNullTerminatedUtf32(self: *String, c32str: [*:0]const u32) void {
    raw.stringOperatorPlusEqC32Str(self.ptr(), c32str);
}

/// Appends a wide C string to this String.
///
/// - **wcstr**: A pointer to a wide C string (null terminated).
///
/// **Since Godot 4.1**
pub inline fn appendNullTerminatedWide(self: *String, wcstr: [*:0]const c_int) void {
    raw.stringOperatorPlusEqWcstr(self.ptr(), wcstr);
}

/// Resizes the underlying string data to the given number of characters.
///
/// Space needs to be allocated for the null terminating character ('\0') which
/// also must be added manually, in order for all string functions to work correctly.
///
/// Warning: This is an error-prone operation - only use it if there's no other
/// efficient way to accomplish your goal.
///
/// - **new_size**: The new length for the String.
///
/// **Since Godot 4.2**
pub inline fn resize(self: *String, new_size: usize) void {
    raw.stringResize(self.ptr(), @intCast(new_size));
}

/// Gets a pointer to the UTF-32 character at the given index from this String.
///
/// - **index_**: The index.
///
/// **Since Godot 4.1**
pub inline fn index(self: *String, index_: usize) *u32 {
    return @ptrCast(raw.stringOperatorIndex(self.ptr(), @intCast(index_)));
}

/// Gets a const pointer to the UTF-32 character at the given index from this String.
///
/// - **index_**: The index.
///
/// **Since Godot 4.1**
pub inline fn indexConst(self: *const String, index_: usize) *const u32 {
    return @ptrCast(raw.stringOperatorIndexConst(self.constPtr(), @intCast(index_)));
}

/// Returns a Variant that borrows this String.
///
/// No allocation and no ownership transfer: the Variant stores a copy of the
/// string handle, so the String must outlive the returned Variant and calling
/// `Variant.deinit` on the result is illegal behavior. Call `.clone()` on the
/// result to get an owned Variant instead.
pub fn asVariant(self: *const String) Variant {
    return Variant.wrap(String, self);
}

inline fn foldAsciiLower(cp: u32) u32 {
    return if (cp >= 'A' and cp <= 'Z') cp + ('a' - 'A') else cp;
}

/// Counts UTF-8 codepoints while validating strict UTF-8 encoding.
/// Returns `null` if `utf8` contains any invalid byte sequence or surrogate.
fn utf8CodepointCountStrict(utf8: []const u8) ?usize {
    const V16 = @Vector(16, u8);
    var i: usize = 0;
    var cp_count: usize = 0;
    while (i + 16 <= utf8.len) {
        const b16: V16 = utf8[i..][0..16].*;
        if (@reduce(.Or, b16) >= 0x80) break;
        i += 16;
        cp_count += 16;
    }
    while (i < utf8.len) {
        const b0 = utf8[i];
        if (b0 < 0x80) {
            i += 1;
            cp_count += 1;
            continue;
        }
        const seq_len = std.unicode.utf8ByteSequenceLength(b0) catch return null;
        if (i + seq_len > utf8.len) return null;
        _ = std.unicode.utf8Decode(utf8[i .. i + seq_len]) catch return null;
        i += seq_len;
        cp_count += 1;
    }
    return cp_count;
}

/// Compares a UTF-32 codepoint slice directly against a UTF-8 byte slice with
/// zero heap allocation and a 16-wide / 8-wide SIMD ASCII fast path.
/// Invalid UTF-8 sequences and lone surrogates always return `false`.
pub fn utf32EqlUtf8(cps: []const u32, utf8: []const u8) bool {
    if (utf8.len < cps.len or utf8.len > cps.len * 4) return false;

    const V16u32 = @Vector(16, u32);
    const V16u8 = @Vector(16, u8);
    const V8u32 = @Vector(8, u32);
    const V8u8 = @Vector(8, u8);

    var ci: usize = 0;
    var bi: usize = 0;
    while (ci < cps.len) {
        while (ci + 16 <= cps.len and bi + 16 <= utf8.len) {
            const v16: V16u32 = cps[ci..][0..16].*;
            const b16: V16u8 = utf8[bi..][0..16].*;
            if (@reduce(.Or, v16) >= 0x80 or @reduce(.Or, b16) >= 0x80) break;
            if (!@reduce(.And, @as(V16u8, @truncate(v16)) == b16)) return false;
            ci += 16;
            bi += 16;
        }
        if (ci + 8 <= cps.len and bi + 8 <= utf8.len) {
            const v8: V8u32 = cps[ci..][0..8].*;
            const b8: V8u8 = utf8[bi..][0..8].*;
            if (@reduce(.Or, v8) < 0x80 and @reduce(.Or, b8) < 0x80) {
                if (!@reduce(.And, @as(V8u8, @truncate(v8)) == b8)) return false;
                ci += 8;
                bi += 8;
                continue;
            }
        }
        if (bi >= utf8.len) return false;
        const cp = cps[ci];
        const b0 = utf8[bi];
        if (b0 < 0x80) {
            if (cp != b0) return false;
            ci += 1;
            bi += 1;
            continue;
        }
        const seq_len = std.unicode.utf8ByteSequenceLength(b0) catch return false;
        if (bi + seq_len > utf8.len) return false;
        const decoded = std.unicode.utf8Decode(utf8[bi .. bi + seq_len]) catch return false;
        if (cp != @as(u32, decoded)) return false;
        ci += 1;
        bi += seq_len;
    }
    return bi == utf8.len;
}

/// Lexicographically orders a UTF-32 codepoint slice against a UTF-8 byte slice
/// by Unicode scalar value without allocation. Invalid UTF-8 bytes are ordered
/// as U+FFFD replacement characters.
pub fn utf32OrderUtf8(cps: []const u32, utf8: []const u8) std.math.Order {
    var ci: usize = 0;
    var bi: usize = 0;
    while (ci < cps.len and bi < utf8.len) {
        const lhs = cps[ci];
        const b0 = utf8[bi];
        var rhs: u32 = undefined;
        var adv: usize = 1;
        if (b0 < 0x80) {
            rhs = b0;
        } else if (std.unicode.utf8ByteSequenceLength(b0)) |seq_len| {
            if (bi + seq_len <= utf8.len) {
                if (std.unicode.utf8Decode(utf8[bi .. bi + seq_len])) |decoded| {
                    rhs = decoded;
                    adv = seq_len;
                } else |_| {
                    rhs = 0xFFFD;
                }
            } else {
                rhs = 0xFFFD;
            }
        } else |_| {
            rhs = 0xFFFD;
        }
        if (lhs != rhs) return std.math.order(lhs, rhs);
        ci += 1;
        bi += adv;
    }
    return std.math.order(cps.len - ci, utf8.len - bi);
}

/// Returns true if `cps` starts with the exact UTF-8 byte sequence `prefix_utf8`.
pub fn utf32StartsWithUtf8(cps: []const u32, prefix_utf8: []const u8) bool {
    if (prefix_utf8.len == 0) return true;
    if (cps.len * 4 < prefix_utf8.len) return false;

    const V16u32 = @Vector(16, u32);
    const V16u8 = @Vector(16, u8);

    var ci: usize = 0;
    var bi: usize = 0;
    while (bi < prefix_utf8.len) {
        while (ci + 16 <= cps.len and bi + 16 <= prefix_utf8.len) {
            const v16: V16u32 = cps[ci..][0..16].*;
            const b16: V16u8 = prefix_utf8[bi..][0..16].*;
            if (@reduce(.Or, v16) >= 0x80 or @reduce(.Or, b16) >= 0x80) break;
            if (!@reduce(.And, @as(V16u8, @truncate(v16)) == b16)) return false;
            ci += 16;
            bi += 16;
        }
        if (bi >= prefix_utf8.len) break;
        if (ci >= cps.len) return false;
        const cp = cps[ci];
        const b0 = prefix_utf8[bi];
        if (b0 < 0x80) {
            if (cp != b0) return false;
            ci += 1;
            bi += 1;
            continue;
        }
        const seq_len = std.unicode.utf8ByteSequenceLength(b0) catch return false;
        if (bi + seq_len > prefix_utf8.len) return false;
        const decoded = std.unicode.utf8Decode(prefix_utf8[bi .. bi + seq_len]) catch return false;
        if (cp != @as(u32, decoded)) return false;
        ci += 1;
        bi += seq_len;
    }
    return true;
}

/// Returns true if `cps` ends with the exact UTF-8 byte sequence `suffix_utf8`.
pub fn utf32EndsWithUtf8(cps: []const u32, suffix_utf8: []const u8) bool {
    if (suffix_utf8.len == 0) return true;
    if (cps.len * 4 < suffix_utf8.len) return false;
    const suffix_len = utf8CodepointCountStrict(suffix_utf8) orelse return false;
    if (suffix_len > cps.len) return false;
    return utf32EqlUtf8(cps[cps.len - suffix_len ..], suffix_utf8);
}

/// Compares `cps` against `utf8` with ASCII case folding (`A-Z` == `a-z`).
/// Non-ASCII codepoints are compared exactly; invalid UTF-8 returns `false`.
pub fn utf32EqlAsciiIgnoreCase(cps: []const u32, utf8: []const u8) bool {
    if (utf8.len < cps.len or utf8.len > cps.len * 4) return false;
    var ci: usize = 0;
    var bi: usize = 0;
    while (ci < cps.len) {
        if (bi >= utf8.len) return false;
        const cp = cps[ci];
        const b0 = utf8[bi];
        if (b0 < 0x80) {
            if (foldAsciiLower(cp) != foldAsciiLower(b0)) return false;
            ci += 1;
            bi += 1;
            continue;
        }
        const seq_len = std.unicode.utf8ByteSequenceLength(b0) catch return false;
        if (bi + seq_len > utf8.len) return false;
        const decoded = std.unicode.utf8Decode(utf8[bi .. bi + seq_len]) catch return false;
        if (cp != @as(u32, decoded)) return false;
        ci += 1;
        bi += seq_len;
    }
    return bi == utf8.len;
}

/// Compares this `String` directly against a UTF-8 slice without allocating a
/// temporary Godot `String`.
///
/// **Since Godot 4.1**
pub inline fn eqlUtf8(self: *const String, utf8: []const u8) bool {
    return utf32EqlUtf8(utf32Slice(self), utf8);
}

/// Lexicographically orders this `String` against a UTF-8 slice by Unicode
/// codepoint without allocating.
///
/// **Since Godot 4.1**
pub inline fn orderUtf8(self: *const String, utf8: []const u8) std.math.Order {
    return utf32OrderUtf8(utf32Slice(self), utf8);
}

/// Returns true if this `String` starts with the UTF-8 prefix `prefix_utf8`,
/// without allocating a temporary Godot `String`.
///
/// **Since Godot 4.1**
pub inline fn startsWithUtf8(self: *const String, prefix_utf8: []const u8) bool {
    return utf32StartsWithUtf8(utf32Slice(self), prefix_utf8);
}

/// Returns true if this `String` ends with the UTF-8 suffix `suffix_utf8`,
/// without allocating a temporary Godot `String`.
///
/// **Since Godot 4.1**
pub inline fn endsWithUtf8(self: *const String, suffix_utf8: []const u8) bool {
    return utf32EndsWithUtf8(utf32Slice(self), suffix_utf8);
}

/// Compares this `String` against `utf8` ignoring ASCII letter case (`A-Z`/`a-z`)
/// without allocating a temporary Godot `String`.
///
/// **Since Godot 4.1**
pub inline fn eqlAsciiIgnoreCase(self: *const String, utf8: []const u8) bool {
    return utf32EqlAsciiIgnoreCase(utf32Slice(self), utf8);
}

test "asVariant borrows without allocation" {
    const string: String = .empty;
    const variant = string.asVariant();
    try std.testing.expectEqual(Variant.Tag.string, variant.tag);
    try std.testing.expectEqual(string, variant.data.string);
}

test "UTF-32 and UTF-8 direct comparison, ordering, prefix/suffix, and allocation-free ASCII case-insensitive paths" {
    const empty_cps = [_]u32{};
    try std.testing.expect(utf32EqlUtf8(&empty_cps, ""));
    try std.testing.expect(!utf32EqlUtf8(&empty_cps, "a"));
    try std.testing.expect(utf32StartsWithUtf8(&empty_cps, ""));
    try std.testing.expect(utf32EndsWithUtf8(&empty_cps, ""));
    try std.testing.expect(!utf32StartsWithUtf8(&empty_cps, "a"));
    try std.testing.expectEqual(std.math.Order.eq, utf32OrderUtf8(&empty_cps, ""));
    try std.testing.expectEqual(std.math.Order.lt, utf32OrderUtf8(&empty_cps, "a"));

    // Long pure ASCII (covers the 16-wide + 8-wide SIMD paths)
    const long_ascii = [_]u32{
        'r', 'e', 's', ':', '/', '/', 'a', 's', 's', 'e', 't', 's', '/', 'c', 'h', 'a',
        'n', 'g', 'a', 'n', '/', 'r', 'o', 'o', 'f', '.', 'g', 'l', 'b',
    };
    try std.testing.expect(utf32EqlUtf8(&long_ascii, "res://assets/changan/roof.glb"));
    try std.testing.expect(!utf32EqlUtf8(&long_ascii, "res://assets/changan/roof.glB"));
    try std.testing.expect(utf32EqlAsciiIgnoreCase(&long_ascii, "RES://Assets/ChangAn/ROOF.GLB"));
    try std.testing.expect(utf32StartsWithUtf8(&long_ascii, "res://assets/changan/"));
    try std.testing.expect(!utf32StartsWithUtf8(&long_ascii, "res://assets/changan/x"));
    try std.testing.expect(utf32EndsWithUtf8(&long_ascii, ".glb"));
    try std.testing.expect(!utf32EndsWithUtf8(&long_ascii, ".tres"));
    try std.testing.expectEqual(std.math.Order.eq, utf32OrderUtf8(&long_ascii, "res://assets/changan/roof.glb"));
    try std.testing.expectEqual(std.math.Order.lt, utf32OrderUtf8(&long_ascii, "res://assets/changan/roof.glc"));
    try std.testing.expectEqual(std.math.Order.gt, utf32OrderUtf8(&long_ascii, "res://assets/changan/roof.gl"));

    // Mixed ASCII + 2-byte Latin + 3-byte CJK + 4-byte emoji
    const mixed = [_]u32{ 'C', 'h', 'a', 'n', 'g', 'A', 'n', '-', 0x00E9, '-', 0x957F, 0x5B89, '-', 0x1F3EE };
    const mixed_utf8 = "ChangAn-\u{00E9}-\u{957F}\u{5B89}-\u{1F3EE}";
    try std.testing.expect(utf32EqlUtf8(&mixed, mixed_utf8));
    try std.testing.expect(utf32EqlAsciiIgnoreCase(&mixed, "changan-\u{00E9}-\u{957F}\u{5B89}-\u{1F3EE}"));
    try std.testing.expect(utf32StartsWithUtf8(&mixed, "ChangAn-\u{00E9}-\u{957F}"));
    try std.testing.expect(utf32EndsWithUtf8(&mixed, "\u{957F}\u{5B89}-\u{1F3EE}"));
    try std.testing.expect(!utf32EndsWithUtf8(&mixed, "\u{5B89}\u{957F}-\u{1F3EE}"));
    try std.testing.expectEqual(std.math.Order.eq, utf32OrderUtf8(&mixed, mixed_utf8));

    // Invalid UTF-8 and lone surrogates are not treated as equal
    const invalid_utf8 = [_]u8{ 0xE9, 0x95 }; // truncated 3-byte sequence
    try std.testing.expect(!utf32EqlUtf8(&mixed, &invalid_utf8));
    try std.testing.expect(!utf32StartsWithUtf8(&mixed, &invalid_utf8));
    try std.testing.expect(!utf32EndsWithUtf8(&mixed, &invalid_utf8));
    const lone_surr = [_]u32{0xD800};
    try std.testing.expect(!utf32EqlUtf8(&lone_surr, &[_]u8{ 0xED, 0xA0, 0x80 }));
}

test "SIMD UTF-32 to UTF-8 and Latin-1 helpers preserve exact boundary, surrogate, and CJK semantics" {
    const ascii_cps = [_]u32{ 'r', 'e', 's', ':', '/', '/', 'a', 's', 's', 'e', 't', 's', '/', 'o', 'k', '!', '9' };
    var buf: [64]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 17), utf32Utf8Len(&ascii_cps));
    try std.testing.expectEqualStrings("res://assets/ok!9", encodeUtf32ToUtf8Buf(&ascii_cps, &buf));
    try std.testing.expectEqualStrings("res://assets/ok!9", tryEncodeUtf32ToUtf8Buf(&ascii_cps, &buf).?);
    try std.testing.expect(tryEncodeUtf32ToUtf8Buf(&ascii_cps, buf[0..16]) == null);
    try std.testing.expectEqualStrings("res://assets/ok!", encodeUtf32ToUtf8Buf(&ascii_cps, buf[0..16]));
    try std.testing.expectEqualStrings("res://assets/ok!9", encodeUtf32ToLatin1Buf(&ascii_cps, &buf));

    // Mixed ASCII + 2-byte Latin + 3-byte CJK + 4-byte emoji + invalid surrogate + out-of-range
    const mixed = [_]u32{ 'A', 'B', 'C', 'D', 'E', 'F', 'G', 'H', 0x00E9, 0x6E05, 0x6CB3, 0x1F600, 0xD800, 0x110000, 'Z' };
    const want = "ABCDEFGH\u{00E9}\u{6E05}\u{6CB3}\u{1F600}\u{FFFD}\u{FFFD}Z";
    try std.testing.expectEqual(want.len, utf32Utf8Len(&mixed));
    try std.testing.expectEqualStrings(want, encodeUtf32ToUtf8Buf(&mixed, &buf));
    try std.testing.expectEqualStrings(want, tryEncodeUtf32ToUtf8Buf(&mixed, &buf).?);
    // Truncate cleanly before 4-byte emoji (8 + 2 + 3 + 3 = 16 bytes; 18 bytes cannot fit 4-byte emoji)
    try std.testing.expectEqualStrings("ABCDEFGH\u{00E9}\u{6E05}\u{6CB3}", encodeUtf32ToUtf8Buf(&mixed, buf[0..18]));
    try std.testing.expect(tryEncodeUtf32ToUtf8Buf(&mixed, buf[0..18]) == null);
    // Latin-1 replaces > 0xFF with '?'
    const lat = encodeUtf32ToLatin1Buf(&mixed, &buf);
    try std.testing.expectEqual(@as(usize, mixed.len), lat.len);
    try std.testing.expectEqual(@as(u8, 0xE9), lat[8]);
    try std.testing.expectEqual(@as(u8, '?'), lat[9]);
    try std.testing.expectEqual(@as(u8, 'Z'), lat[14]);

    // 4-way BMP3/CJK quad fast path + surrogate/boundary rejection inside quad
    const cjk_run = [_]u32{ 0x6E05, 0x6CB3, 0x5E9C, 0x5E02, 0x0800, 0xD7FF, 0xE000, 0xFFFF, 0x6E05, 0xD800, 0x6CB3, 0x5E9C };
    const cjk_want = "\u{6E05}\u{6CB3}\u{5E9C}\u{5E02}\u{0800}\u{D7FF}\u{E000}\u{FFFF}\u{6E05}\u{FFFD}\u{6CB3}\u{5E9C}";
    try std.testing.expect(isBmp3Quad(.{ 0x0800, 0xD7FF, 0xE000, 0xFFFF }));
    try std.testing.expect(!isBmp3Quad(.{ 0x07FF, 0x6E05, 0x6CB3, 0x5E9C }));
    try std.testing.expect(!isBmp3Quad(.{ 0x6E05, 0xD800, 0x6CB3, 0x5E9C }));
    try std.testing.expect(!isBmp3Quad(.{ 0x6E05, 0xDFFF, 0x6CB3, 0x5E9C }));
    try std.testing.expect(!isBmp3Quad(.{ 0x6E05, 0x10000, 0x6CB3, 0x5E9C }));
    try std.testing.expectEqual(cjk_want.len, utf32Utf8Len(&cjk_run));
    try std.testing.expectEqualStrings(cjk_want, encodeUtf32ToUtf8Buf(&cjk_run, &buf));
    try std.testing.expectEqualStrings(cjk_want, tryEncodeUtf32ToUtf8Buf(&cjk_run, &buf).?);
}

// @mixin stop

const Self = gdzig.builtin.String;

const std = @import("std");

const c = @import("gdextension");

const gdzig = @import("gdzig");
const raw = &gdzig.raw;
const String = gdzig.builtin.String;
