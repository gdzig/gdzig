//! Test coordinator that bridges the Zig build system and Godot processes.
//!
//! This executable:
//! 1. Speaks the std.zig.Server protocol with the build system (via stdin/stdout)
//! 2. Spawns Godot processes for each test folder
//! 3. Communicates with test harnesses via JSON IPC over stdin/stdout pipes
//!
//! The coordinator maintains a mapping from global test indices to (folder, local_index) pairs.

/// Mapping from global test index to folder and local index
const TestMapping = struct {
    folder_index: u32,
    local_index: u32,
};

/// State for the test runner
const Runner = struct {
    allocator: Allocator,
    io: Io,
    server: ZigServer,
    test_mappings: std.ArrayList(TestMapping),
    string_bytes: std.ArrayList(u8),
    test_name_indices: std.ArrayList(u32),
    environ_map: *std.process.Environ.Map,

    fn init(allocator: Allocator, io: Io, environ_map: *std.process.Environ.Map, in: *Io.Reader, out: *Io.Writer) !Runner {
        const server: ZigServer = if (comptime @hasDecl(std.zig.Server, "init"))
            try ZigServer.init(.{
                .in = in,
                .out = out,
                .zig_version = builtin.zig_version_string,
            })
        else blk: {
            var s: ZigServer = .{ .in = in, .out = out };
            try s.serveStringMessage(.zig_version, builtin.zig_version_string);
            break :blk s;
        };

        return .{
            .allocator = allocator,
            .io = io,
            .server = server,
            .test_mappings = .empty,
            .string_bytes = .empty,
            .test_name_indices = .empty,
            .environ_map = environ_map,
        };
    }

    fn deinit(self: *Runner) void {
        self.test_mappings.deinit(self.allocator);
        self.string_bytes.deinit(self.allocator);
        self.test_name_indices.deinit(self.allocator);
    }

    fn run(self: *Runner) !void {
        while (true) {
            const header = self.server.receiveMessage() catch |err| {
                if (err == error.EndOfStream) break;
                return err;
            };

            switch (header.tag) {
                .exit => break,
                .query_test_metadata => try self.handleQueryTestMetadata(),
                .run_test => {
                    const index = try self.server.receiveBody_u32();
                    try self.handleRunTest(index);
                },
                else => {
                    _ = try self.server.in.discard(Io.Limit.limited(header.bytes_len));
                },
            }
        }
    }

    fn handleQueryTestMetadata(self: *Runner) !void {
        // Clear previous state
        self.test_mappings.clearRetainingCapacity();
        self.string_bytes.clearRetainingCapacity();
        self.test_name_indices.clearRetainingCapacity();

        // Collect metadata from each test folder
        for (options.test_folders, 0..) |folder, folder_idx| {
            try self.collectFolderMetadata(folder, @intCast(folder_idx));
        }

        // Build expected_panic_msgs (all zeros - we don't use panic expectations)
        const expected_panic_msgs = try self.allocator.alloc(u32, self.test_name_indices.items.len);
        defer self.allocator.free(expected_panic_msgs);
        @memset(expected_panic_msgs, 0);

        // Send metadata to build system
        try self.server.serveTestMetadata(.{
            .names = self.test_name_indices.items,
            .expected_panic_msgs = expected_panic_msgs,
            .string_bytes = self.string_bytes.items,
        });
    }

    fn collectFolderMetadata(self: *Runner, folder: []const u8, folder_idx: u32) !void {
        const folder_name = std.fs.path.basename(folder);

        var godot_output: std.ArrayList(u8) = .empty;
        defer godot_output.deinit(self.allocator);

        const response = try self.request(folder, .query_metadata, &godot_output);
        if (response) |resp| {
            defer {
                var r = resp;
                protocol.freeResponse(self.allocator, &r);
            }

            switch (resp) {
                .metadata => |tests| {
                    for (tests, 0..) |name, i| {
                        // Record the string index before adding the prefixed name
                        const string_idx: u32 = @intCast(self.string_bytes.items.len);
                        try self.test_name_indices.append(self.allocator, string_idx);

                        // Add prefixed name: "folder.test name\0"
                        try self.string_bytes.appendSlice(self.allocator, folder_name);
                        try self.string_bytes.append(self.allocator, '.');
                        try self.string_bytes.appendSlice(self.allocator, name);
                        try self.string_bytes.append(self.allocator, 0);

                        // Record mapping
                        try self.test_mappings.append(self.allocator, .{
                            .folder_index = folder_idx,
                            .local_index = @intCast(i),
                        });
                    }
                },
                .result => return error.UnexpectedResponse,
            }
        } else {
            if (godot_output.items.len > 0) {
                std.debug.print("Godot output:\n{s}\n", .{godot_output.items});
            }
            return error.NoResponse;
        }
    }

    fn handleRunTest(self: *Runner, global_index: u32) !void {
        if (global_index >= self.test_mappings.items.len) {
            try self.server.serveStringMessage(.test_started, &.{});
            try self.server.serveTestResults(.{
                .index = global_index,
                .flags = .{ .status = .fail, .fuzz = false, .log_err_count = 0, .leak_count = 0 },
            });
            return;
        }

        const mapping = self.test_mappings.items[global_index];
        const folder = options.test_folders[mapping.folder_index];

        // Tell the build server we're starting the test.
        try self.server.serveStringMessage(.test_started, &.{});

        // Read response, collecting Godot output
        var godot_output: std.ArrayList(u8) = .empty;
        defer godot_output.deinit(self.allocator);

        // A test skipped by the engine harness is neither failed nor passed.
        // In particular, resource_refcount tests intentionally skip below 4.7.
        // Missing responses still leave the outcome as a failure.
        var outcome: protocol.TestOutcome = .fail;
        const response = try self.request(folder, .{ .run_test = mapping.local_index }, &godot_output);
        if (response) |resp| {
            defer {
                var r = resp;
                protocol.freeResponse(self.allocator, &r);
            }

            switch (resp) {
                .result => |result| {
                    outcome = result.outcome;
                },
                .metadata => {},
            }
        }

        // If test failed, print Godot's output to stderr
        if (outcome == .fail and godot_output.items.len > 0) {
            var buf: [4096]u8 = undefined;
            var stderr_writer = File.stderr().writerStreaming(self.io, &buf);
            stderr_writer.interface.writeAll(godot_output.items) catch {};
            stderr_writer.interface.flush() catch {};
        }

        // Send result to build system
        try self.server.serveTestResults(.{
            .index = global_index,
            .flags = .{
                .status = switch (outcome) {
                    .pass => .pass,
                    .fail => .fail,
                    .skip => .skip,
                },
                .fuzz = false,
                .log_err_count = 0,
                .leak_count = 0,
            },
        });
    }

    /// Each process handles one request. The test side runs lines in order, writes the result back, and then handles exit,
    /// so both commands can be sent at once and then read until the child process closes the pipe.
    fn request(self: *Runner, folder: []const u8, cmd: protocol.Command, godot_output: *std.ArrayList(u8)) !?protocol.Response {
        var child = try self.spawnGodot(folder);
        defer child.kill(self.io);

        const stdin = child.stdin orelse return error.NoStdin;
        var buf: [4096]u8 = undefined;
        var writer = stdin.writerStreaming(self.io, &buf);
        try protocol.writeCommand(&writer.interface, cmd);
        try protocol.writeCommand(&writer.interface, .exit);
        try writer.interface.flush();

        // On Windows, Godot waits for the reader when it flushes stderr. If only stdout is read,
        // one engine diagnostic can make both sides wait for each other. Read concurrently, and parse the protocol only from stdout.
        var buffer: File.MultiReader.Buffer(2) = undefined;
        var output: File.MultiReader = undefined;
        output.init(self.allocator, self.io, buffer.toStreams(), &.{ child.stdout.?, child.stderr.? });
        defer output.deinit();
        try output.fillRemaining(.none);
        try output.checkAnyError();
        _ = try child.wait(self.io);

        try godot_output.appendSlice(self.allocator, output.reader(1).buffered());
        var lines = std.mem.splitScalar(u8, output.reader(0).buffered(), '\n');
        while (lines.next()) |line| {
            if (protocol.isIpcMessage(line)) {
                if (try protocol.parseResponse(self.allocator, line)) |resp| {
                    return resp;
                }
            } else {
                // Collect non-IPC output
                try godot_output.appendSlice(self.allocator, line);
                try godot_output.append(self.allocator, '\n');
            }
        }
        return null;
    }

    fn spawnGodot(self: *Runner, folder: []const u8) !std.process.Child {
        // Copy existing environment and add test mode flag
        var env_map = try self.environ_map.clone(self.allocator);
        defer env_map.deinit();

        try env_map.put("GDZIG_TEST_MODE", "1");

        const args = [_][]const u8{ options.godot_exe, "--headless", "--audio-driver", "Dummy", "--path", folder, "--quit-after", "60" };
        return std.process.spawn(self.io, .{
            .argv = if (options.editor) &(args ++ .{"--editor"}) else &args,
            .environ_map = &env_map,
            .stdin = .pipe,
            .stdout = .pipe,
            .stderr = .pipe,
        });
    }
};

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    const io = init.io;

    var stdin_buf: [4096]u8 = undefined;
    var stdout_buf: [4096]u8 = undefined;

    var stdin_reader = File.stdin().readerStreaming(io, &stdin_buf);
    var stdout_writer = File.stdout().writerStreaming(io, &stdout_buf);

    var runner = try Runner.init(allocator, io, init.environ_map, &stdin_reader.interface, &stdout_writer.interface);
    defer runner.deinit();

    try runner.run();
}

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const File = Io.File;
const ZigServer = std.zig.Server;
const builtin = @import("builtin");

const options = @import("runner_options");

const protocol = @import("protocol.zig");
