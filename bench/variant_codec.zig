//! Run zig build bench-variant-codec -Doptimize=ReleaseFast -Dgodot-path=<engine path> from the gdzig directory.
//! The standalone test host uses --headless --audio-driver Dummy and writes results to zig-out/variant_codec.tsv.
//! Link the same benchmark file and build target against two library versions, and compare boxing, lookup, and reference release of real dictionaries.

const Value = union(enum) {
    idle,
    count: i64,
    name: gdzig.builtin.StringName,
    bytes: gdzig.builtin.PackedByteArray,
};
const Envelope = union(enum) { inner: Value, none, };
const Work = enum { encode_int, decode_int, decode_void, decode_name, decode_bytes, decode_nested, roundtrip_nested };

const Inputs = struct {
    count: Variant,
    idle: Variant,
    name: Variant,
    bytes: Variant,
    nested: Variant,
};

const iterations = 32768;
const marker = 43;

fn run(comptime work: Work, input: *const Inputs, io: std.Io) !u64 {
    var sum: u64 = 0;
    const start = std.Io.Timestamp.now(io, .awake);
    for (0..iterations) |i| {
        switch (work) {
            .encode_int => {
                const boxed = Variant.init(Value, .{ .count = @intCast(i) });
                std.mem.doNotOptimizeAway(&boxed);
                sum += @intFromBool(boxed.tag == .dictionary);
                boxed.deinit();
            },
            .decode_int => {
                const v = input.count.as(Value) orelse return error.NoCount;
                sum += @intCast(v.count);
            },
            .decode_void => {
                const v = input.idle.as(Value) orelse return error.NoIdle;
                sum += @intFromBool(v == .idle);
            },
            .decode_name => {
                const v = input.name.as(Value) orelse return error.NoName;
                sum += @intFromBool(v.name.rawBits() == gdzig.builtin.StringName.fromComptimeLatin1("merchant").rawBits());
                Variant.deinitUnion(v);
            },
            .decode_bytes => {
                const v = input.bytes.as(Value) orelse return error.NoBytes;
                sum += v.bytes.indexConst(0).*;
                Variant.deinitUnion(v);
            },
            .decode_nested => {
                const v = input.nested.as(Envelope) orelse return error.NoInner;
                sum += @intCast(v.inner.count);
            },
            .roundtrip_nested => {
                const boxed = Variant.init(Envelope, .{ .inner = .{ .count = @intCast(i) } });
                defer boxed.deinit();
                const v = boxed.as(Envelope) orelse return error.NoRoundTrip;
                sum += @intCast(v.inner.count);
            },
        }
    }
    const end = std.Io.Timestamp.now(io, .awake);
    // The tag and payload read back are checked, so skipping a real lookup or losing a nested value cannot be counted as a speedup.
    const expected: u64 = switch (work) {
        .encode_int, .decode_void, .decode_name => iterations,
        .decode_int, .decode_bytes, .decode_nested => marker * iterations,
        .roundtrip_nested => iterations * (iterations - 1) / 2,
    };
    if (sum != expected) return error.WrongPayload;
    return @intCast(end.nanoseconds - start.nanoseconds);
}

test "tagged union codec in a real engine" {
    const io = std.Io.Threaded.global_single_threaded.io();
    var bytes = gdzig.builtin.PackedByteArray.fromSlice(&.{ marker, 75, 13 });
    defer bytes.deinit();
    const input: Inputs = .{
        .count = Variant.init(Value, .{ .count = marker }),
        .idle = Variant.init(Value, .idle),
        .name = Variant.init(Value, .{ .name = .fromComptimeLatin1("merchant") }),
        .bytes = Variant.init(Value, .{ .bytes = bytes }),
        .nested = Variant.init(Envelope, .{ .inner = .{ .count = marker } }),
    };
    defer inline for (@typeInfo(Inputs).@"struct".field_names) |name| @field(input, name).deinit();

    // Warm up each workload once. Keep seven raw timings per group so the median and outliers can be reviewed.
    const report = try std.Io.Dir.createFileAbsolute(io, options.output, .{});
    defer report.close(io);
    try report.writeStreamingAll(io, "work\tmode\titerations\tmedian_ns_per_op\trun_ns_1\trun_ns_2\trun_ns_3\trun_ns_4\trun_ns_5\trun_ns_6\trun_ns_7\n");
    inline for (std.enums.values(Work)) |work| {
        _ = try run(work, &input, io);
        var ns: [7]u64 = undefined;
        for (&ns) |*sample| sample.* = try run(work, &input, io);
        var sorted = ns;
        std.mem.sort(u64, &sorted, {}, std.sort.asc(u64));
        const median = @as(f64, @floatFromInt(sorted[3])) / iterations;
        var buf: [256]u8 = undefined;
        const row = try std.fmt.bufPrint(&buf, "{s}\t{s}\t{d}\t{d:.2}\t{d}\t{d}\t{d}\t{d}\t{d}\t{d}\t{d}\n", .{
            @tagName(work), @tagName(builtin.mode), iterations, median, ns[0], ns[1], ns[2], ns[3], ns[4], ns[5], ns[6],
        });
        try report.writeStreamingAll(io, row);
    }
}


const std = @import("std");

const builtin = @import("builtin");

const options = @import("bench_options");

const gdzig = @import("gdzig");
const Variant = gdzig.builtin.Variant;
