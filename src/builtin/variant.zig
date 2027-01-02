const logger = std.log.scoped(.variant);

pub const ObjectId = enum(u64) { _ };

pub const Variant = extern struct {
    comptime {
        const expected = if (std.mem.eql(u8, precision, "double")) 40 else 24;
        const actual = @sizeOf(Variant);
        if (expected != actual) {
            const message = std.fmt.comptimePrint("Expected Variant to be {d} bytes, but it is {d}", .{ expected, actual });
            @compileError(message);
        }
    }

    pub const nil: Variant = .{ .tag = .nil, .data = .{ .nil = {} } };

    tag: Tag align(8),
    data: Data align(8),

    /// Copies the value in, returning an owned Variant. This must be coupled with a call to `deinit`.
    pub inline fn init(comptime T: type, value: T) Variant {
        if (comptime typed(T)) return init(@FieldType(T, "raw"), value.raw);
        const tag = comptime Tag.forType(T);
        if (@typeInfo(T) == .@"union") {
            // Encoding returns a new dictionary. Transfer its reference directly into the return slot, and destroy it together with the outer Variant.
            return .{ .tag = .dictionary, .data = .{ .dictionary = tagged_union.encode(value) } };
        }

        if (comptime tag.isInlinePod()) {
            return initInlinePod(T, tag, value);
        }

        if (tag == .object) {
            const Ptr = class.ClassPtrOf(T);
            const object_value: Ptr = if (comptime class.isNullableClassPtr(T))
                value orelse return .nil
            else
                value;
            // For RefCounted objects, manually construct the Variant and call reference()
            // to share ownership. We bypass variantFromType because it uses init_ref()
            // which only works correctly for first-time ownership transfer.
            if (comptime class.isRefCountedPtr(T)) {
                _ = RefCounted.upcast(object_value).reference();
            }
            const obj = Object.upcast(object_value);
            return .{
                .tag = .object,
                .data = .{
                    .object = .{
                        .id = @fromBackingInt(@intCast(obj.getInstanceId())),
                        .object = obj,
                    },
                },
            };
        }

        const variantFromType = getVariantFromTypeConstructor(tag);
        var result: Variant = undefined;
        switch (@typeInfo(T)) {
            .pointer => variantFromType(@ptrCast(&result), @ptrCast(@constCast(value))),
            else => {
                // The engine's variant-from-type constructors read at the Variant slot
                // width, so widen narrow scalars before handing over the pointer.
                var v: SlotType(T) = .widen(value);
                variantFromType(@ptrCast(&result), @ptrCast(&v));
            },
        }

        return result;
    }

    inline fn initInlinePod(comptime T: type, comptime tag: Tag, value: T) Variant {
        const ValT = if (@typeInfo(T) == .pointer) Child(T) else T;
        const v: ValT = if (@typeInfo(T) == .pointer) value.* else value;
        return .{
            .tag = tag,
            .data = switch (tag) {
                .nil => .{ .nil = {} },
                .bool => .{ .bool = v },
                .int => .{ .int = widenIntData(ValT, v) },
                .float => .{ .float = widenFloatData(ValT, v) },
                .vector2 => .{ .vector2 = v },
                .vector2i => .{ .vector2i = v },
                .rect2 => .{ .rect2 = v },
                .rect2i => .{ .rect2i = v },
                .vector3 => .{ .vector3 = v },
                .vector3i => .{ .vector3i = v },
                .vector4 => .{ .vector4 = v },
                .vector4i => .{ .vector4i = v },
                .plane => .{ .plane = v },
                .quaternion => .{ .quaternion = v },
                .color => .{ .color = v },
                .rid => .{ .rid = v },
                else => unreachable,
            },
        };
    }

    inline fn widenIntData(comptime T: type, v: T) i64 {
        if (T == comptime_int) return @intCast(v);
        const wide = SlotType(T).widen(v).raw;
        return if (@TypeOf(wide) == u64) @bitCast(wide) else @intCast(wide);
    }

    inline fn widenFloatData(comptime T: type, v: T) f64 {
        if (T == comptime_float) return @floatCast(v);
        return SlotType(T).widen(v).raw;
    }

    pub inline fn deinit(self: Variant) void {
        if (self.tag.isInlinePod()) return;
        raw.variantDestroy(@ptrCast(@constCast(&self)));
    }

    /// Borrow the original value without increasing the reference count. Arrays and dictionaries store the engine handle inline in the payload,
    /// while large math types store a pointer to the original value. The source must stay valid for the whole borrow.
    /// A borrowed value must not call deinit; clone it when independent ownership is needed.
    pub fn wrap(comptime T: type, value: *const T) Variant {
        if (comptime typed(T)) return wrap(@FieldType(T, "raw"), &value.raw);
        if (@typeInfo(T) == .@"union") @compileError("a union needs an allocated dictionary; use Variant.init");
        const tag = comptime Tag.forType(T);
        if (comptime class.isNullableClassPtr(T)) {
            if (value.* == null) return .nil;
        }
        return .{
            .tag = tag,
            .data = switch (tag) {
                // Inline types
                .nil => .{ .nil = {} },
                .bool => .{ .bool = value.* },
                // Narrow ints, enums, and packed flag structs are stored widened to
                // the full int64 slot (see slot.Type); Godot Variant ints are int64.
                .int => .{ .int = widenIntData(T, value.*) },
                .float => .{ .float = widenFloatData(T, value.*) },
                .vector2 => .{ .vector2 = value.* },
                .vector2i => .{ .vector2i = value.* },
                .vector3 => .{ .vector3 = value.* },
                .vector3i => .{ .vector3i = value.* },
                .vector4 => .{ .vector4 = value.* },
                .vector4i => .{ .vector4i = value.* },
                .rect2 => .{ .rect2 = value.* },
                .rect2i => .{ .rect2i = value.* },
                .plane => .{ .plane = value.* },
                .quaternion => .{ .quaternion = value.* },
                .color => .{ .color = value.* },
                .rid => .{ .rid = value.* },
                .callable => .{ .callable = value.* },
                .signal => .{ .signal = value.* },
                .string => .{ .string = value.* },
                .string_name => .{ .string_name = value.* },
                .node_path => .{ .node_path = value.* },
                .array => .{ .array = value.* },
                .dictionary => .{ .dictionary = value.* },

                // Pointer types
                .transform2d => .{ .transform2d = @constCast(value) },
                .transform3d => .{ .transform3d = @constCast(value) },
                .aabb => .{ .aabb = @constCast(value) },
                .basis => .{ .basis = @constCast(value) },
                .projection => .{ .projection = @constCast(value) },

                // Object
                .object => blk: {
                    const object_value = if (comptime class.isNullableClassPtr(T)) value.*.? else value.*;
                    const object = Object.upcast(object_value);
                    break :blk .{
                        .object = .{
                            .id = @fromBackingInt(@intCast(object.getInstanceId())),
                            .object = object,
                        },
                    };
                },

                // Packed arrays cannot be wrapped - they require heap-allocated PackedArrayRef
                .packed_byte_array,
                .packed_int32_array,
                .packed_int64_array,
                .packed_float32_array,
                .packed_float64_array,
                .packed_string_array,
                .packed_vector2_array,
                .packed_vector3_array,
                .packed_color_array,
                => @compileError("Packed arrays cannot be wrapped; use init() instead"),
                .packed_vector4_array => if (has_packed_vector4_array)
                    @compileError("Packed arrays cannot be wrapped; use init() instead")
                else
                    unreachable,
            },
        };
    }

    fn isCompatibleCast(self: Variant, tag: Tag) bool {
        return switch (tag) {
            .string, .string_name => self.tag == .string_name or self.tag == .string,
            else => self.tag == tag,
        };
    }

    pub inline fn as(self: Variant, comptime T: type) ?T {
        // Generics carry the element type only on the Zig side. Check engine metadata before retrieving, and copy the handle only on success.
        if (comptime property_hint.isTypedArray(T)) return if (self.tag == .array) T.fromArray(self.data.array) else null;
        if (comptime property_hint.isTypedDictionary(T)) return if (self.tag == .dictionary) T.fromDictionary(self.data.dictionary) else null;
        const tag = comptime Tag.forType(T);
        if (@typeInfo(T) == .@"union") {
            // Decoding reads the dictionary only for this call, and the returned branch takes the value according to its own ownership rules.
            if (self.tag != .dictionary) return null;
            return tagged_union.decode(T, self.data.dictionary);
        }

        if (comptime class.isNullableClassPtr(T)) {
            if (self.tag == .nil) return @as(T, null);
        }

        if (!self.isCompatibleCast(tag)) {
            return null;
        }

        // Scalars occupy a full 64-bit slot in Variant. Check the range for narrow parameters first
        // so that explicit overrides from scripts do not pass overflow to @intCast or silently produce infinity.
        if (comptime @typeInfo(T) == .int and @bitSizeOf(T) < 64) return std.math.cast(T, self.data.int);
        if (comptime T == f32) {
            if (std.math.isFinite(self.data.float) and @abs(self.data.float) > std.math.floatMax(f32)) return null;
        }
        if (comptime tag.isInlinePod()) {
            return readInlinePod(self, T, tag);
        }

        if (comptime @typeInfo(T) != .pointer and tag.isPtrPod()) {
            return switch (tag) {
                .transform2d => self.data.transform2d.*,
                .transform3d => self.data.transform3d.*,
                .aabb => self.data.aabb.*,
                .basis => self.data.basis.*,
                .projection => self.data.projection.*,
                else => unreachable,
            };
        }

        const variantToType = getVariantToTypeConstructor(tag);

        if (tag != .object) {
            // The engine's type-from-variant constructors write at the Variant slot
            // width, so read into a slot-width local and narrow, or the 8-byte write
            // would overwrite 4 bytes of stack past a narrow local.
            var wide: SlotType(T) = undefined;
            variantToType(@ptrCast(&wide), @ptrCast(@constCast(&self)));
            return wide.narrow();
        } else {
            var object: ?*Object = null;
            variantToType(@ptrCast(&object), @ptrCast(@constCast(&self)));
            if (object == null) {
                if (comptime class.isNullableClassPtr(T)) return @as(T, null);
                return null;
            }
            const Ptr = class.ClassPtrOf(T);
            if (comptime class.isOpaqueClassPtr(Ptr)) {
                const result: Ptr = @ptrCast(@alignCast(object));
                return @as(T, result);
            } else {
                const Base = class.BaseOf(Child(Ptr));
                const base: *Base = @ptrCast(object);
                const result = base.asInstance(Child(Ptr)) orelse return null;
                return @as(T, result);
            }
        }
    }

    inline fn readInlinePod(self: Variant, comptime T: type, comptime tag: Tag) T {
        return switch (tag) {
            .nil => {},
            .bool => self.data.bool,
            .int => blk: {
                const Raw = SlotType(T).Raw;
                const raw_val: Raw = if (Raw == u64) @bitCast(self.data.int) else @intCast(self.data.int);
                break :blk (SlotType(T){ .raw = raw_val }).narrow();
            },
            .float => (SlotType(T){ .raw = self.data.float }).narrow(),
            .vector2 => self.data.vector2,
            .vector2i => self.data.vector2i,
            .rect2 => self.data.rect2,
            .rect2i => self.data.rect2i,
            .vector3 => self.data.vector3,
            .vector3i => self.data.vector3i,
            .vector4 => self.data.vector4,
            .vector4i => self.data.vector4i,
            .plane => self.data.plane,
            .quaternion => self.data.quaternion,
            .color => self.data.color,
            .rid => self.data.rid,
            else => unreachable,
        };
    }

    /// Release builtins owned by a tagged union obtained from as, without releasing object pointers.
    pub fn deinitUnion(value: anytype) void {
        if (@typeInfo(@TypeOf(value)) != .@"union") @compileError("a tagged union is required");
        tagged_union.release(value);
    }

    pub fn ptr(self: *Variant) *anyopaque {
        return @ptrCast(self);
    }

    pub fn constPtr(self: *const Variant) *const anyopaque {
        return @ptrCast(self);
    }

    /// Creates a copy of this Variant.
    pub fn clone(self: Variant) Variant {
        if (self.tag.isInlinePod()) return self;
        var result: Variant = undefined;
        raw.variantNewCopy(@ptrCast(&result), @ptrCast(&self));
        return result;
    }

    /// Calls a method on this Variant.
    pub fn call(self: *Variant, method: StringName, args: []const *const Variant) CallError!Variant {
        var ret: Variant = undefined;
        var err: CallResult = undefined;
        raw.variantCall(@ptrCast(self), @ptrCast(&method), @ptrCast(args.ptr), @intCast(args.len), @ptrCast(&ret), @ptrCast(&err));
        try err.throw();
        return ret;
    }

    /// Calls a static method on a Variant type.
    pub fn callStatic(variant_tag: Tag, method: StringName, args: []const *const Variant) CallError!Variant {
        var ret: Variant = undefined;
        var err: CallResult = undefined;
        raw.variantCallStatic(@backingInt(variant_tag), @ptrCast(&method), @ptrCast(args.ptr), @intCast(args.len), @ptrCast(&ret), @ptrCast(&err));
        try err.throw();
        return ret;
    }

    /// Evaluates an operator on two Variants.
    inline fn evaluate(a: Variant, op: Operator, b: Variant) PropertyError!Variant {
        var result: Variant = undefined;
        var valid: u8 = 0;
        raw.variantEvaluate(@backingInt(op), @ptrCast(&a), @ptrCast(&b), @ptrCast(&result), &valid);
        if (valid == 0) return error.InvalidOperation;
        return result;
    }

    /// Returns true if this Variant equals another.
    /// Evaluates inline POD, `StringName`, and identical-ID `Object` comparisons
    /// directly in Zig without FFI calls, falling back to `variantEvaluate` for
    /// container/string types and distinct object IDs (preserving Godot's freed-object
    /// `nullptr == nullptr` semantics).
    pub inline fn eql(self: Variant, other: Variant) bool {
        if (self.tag.isInlinePod() and other.tag.isInlinePod()) {
            return eqlInlinePod(self, other);
        }
        if (self.tag == other.tag) {
            if (self.tag == .string_name) {
                return self.data.string_name.rawBits() == other.data.string_name.rawBits();
            }
            if (self.tag == .object and self.data.object.id == other.data.object.id) {
                return true;
            }
        }
        return eqlSlow(self, other);
    }

    noinline fn eqlSlow(self: Variant, other: Variant) bool {
        @branchHint(.cold);
        const result = evaluate(self, .equal, other) catch return false;
        defer result.deinit();
        return result.booleanize();
    }

    /// Returns true if this Variant does not equal another.
    pub inline fn notEql(self: Variant, other: Variant) bool {
        if (self.tag.isInlinePod() and other.tag.isInlinePod()) {
            return !eqlInlinePod(self, other);
        }
        if (self.tag == other.tag) {
            if (self.tag == .string_name) {
                return self.data.string_name.rawBits() != other.data.string_name.rawBits();
            }
            if (self.tag == .object and self.data.object.id == other.data.object.id) {
                return false;
            }
        }
        return notEqlSlow(self, other);
    }

    noinline fn notEqlSlow(self: Variant, other: Variant) bool {
        @branchHint(.cold);
        const result = evaluate(self, .not_equal, other) catch return false;
        defer result.deinit();
        return result.booleanize();
    }

    inline fn eqlInlinePod(self: Variant, other: Variant) bool {
        if (self.tag == other.tag) {
            return switch (self.tag) {
                .nil => true,
                .bool => self.data.bool == other.data.bool,
                .int => self.data.int == other.data.int,
                .float => self.data.float == other.data.float,
                .vector2 => self.data.vector2.x == other.data.vector2.x and self.data.vector2.y == other.data.vector2.y,
                .vector2i => self.data.vector2i.x == other.data.vector2i.x and self.data.vector2i.y == other.data.vector2i.y,
                .rect2 => self.data.rect2.position.x == other.data.rect2.position.x and
                    self.data.rect2.position.y == other.data.rect2.position.y and
                    self.data.rect2.size.x == other.data.rect2.size.x and
                    self.data.rect2.size.y == other.data.rect2.size.y,
                .rect2i => self.data.rect2i.position.x == other.data.rect2i.position.x and
                    self.data.rect2i.position.y == other.data.rect2i.position.y and
                    self.data.rect2i.size.x == other.data.rect2i.size.x and
                    self.data.rect2i.size.y == other.data.rect2i.size.y,
                .vector3 => self.data.vector3.x == other.data.vector3.x and
                    self.data.vector3.y == other.data.vector3.y and
                    self.data.vector3.z == other.data.vector3.z,
                .vector3i => self.data.vector3i.x == other.data.vector3i.x and
                    self.data.vector3i.y == other.data.vector3i.y and
                    self.data.vector3i.z == other.data.vector3i.z,
                .vector4 => self.data.vector4.x == other.data.vector4.x and
                    self.data.vector4.y == other.data.vector4.y and
                    self.data.vector4.z == other.data.vector4.z and
                    self.data.vector4.w == other.data.vector4.w,
                .vector4i => self.data.vector4i.x == other.data.vector4i.x and
                    self.data.vector4i.y == other.data.vector4i.y and
                    self.data.vector4i.z == other.data.vector4i.z and
                    self.data.vector4i.w == other.data.vector4i.w,
                .plane => self.data.plane.normal.x == other.data.plane.normal.x and
                    self.data.plane.normal.y == other.data.plane.normal.y and
                    self.data.plane.normal.z == other.data.plane.normal.z and
                    self.data.plane.d == other.data.plane.d,
                .quaternion => self.data.quaternion.x == other.data.quaternion.x and
                    self.data.quaternion.y == other.data.quaternion.y and
                    self.data.quaternion.z == other.data.quaternion.z and
                    self.data.quaternion.w == other.data.quaternion.w,
                .color => self.data.color.r == other.data.color.r and
                    self.data.color.g == other.data.color.g and
                    self.data.color.b == other.data.color.b and
                    self.data.color.a == other.data.color.a,
                .rid => std.mem.eql(u8, std.mem.asBytes(&self.data.rid), std.mem.asBytes(&other.data.rid)),
                else => unreachable,
            };
        }
        if (self.tag == .int and other.tag == .float) {
            return @as(f64, @floatFromInt(self.data.int)) == other.data.float;
        }
        if (self.tag == .float and other.tag == .int) {
            return self.data.float == @as(f64, @floatFromInt(other.data.int));
        }
        return false;
    }

    const OrderOp = enum { lt, le, gt, ge };

    inline fn cmpInlinePod(self: Variant, other: Variant, comptime op: OrderOp) ?bool {
        if (self.tag == other.tag) {
            return switch (self.tag) {
                .bool => cmpVal(@intFromBool(self.data.bool), @intFromBool(other.data.bool), op),
                .int => cmpVal(self.data.int, other.data.int, op),
                .float => cmpVal(self.data.float, other.data.float, op),
                .vector2 => cmpTuple2(self.data.vector2.x, self.data.vector2.y, other.data.vector2.x, other.data.vector2.y, op),
                .vector2i => cmpTuple2(self.data.vector2i.x, self.data.vector2i.y, other.data.vector2i.x, other.data.vector2i.y, op),
                .vector3 => cmpTuple3(self.data.vector3.x, self.data.vector3.y, self.data.vector3.z, other.data.vector3.x, other.data.vector3.y, other.data.vector3.z, op),
                .vector3i => cmpTuple3(self.data.vector3i.x, self.data.vector3i.y, self.data.vector3i.z, other.data.vector3i.x, other.data.vector3i.y, other.data.vector3i.z, op),
                .vector4 => cmpTuple4(self.data.vector4.x, self.data.vector4.y, self.data.vector4.z, self.data.vector4.w, other.data.vector4.x, other.data.vector4.y, other.data.vector4.z, other.data.vector4.w, op),
                .vector4i => cmpTuple4(self.data.vector4i.x, self.data.vector4i.y, self.data.vector4i.z, self.data.vector4i.w, other.data.vector4i.x, other.data.vector4i.y, other.data.vector4i.z, other.data.vector4i.w, op),
                else => null,
            };
        }
        if (self.tag == .int and other.tag == .float) {
            return cmpVal(@as(f64, @floatFromInt(self.data.int)), other.data.float, op);
        }
        if (self.tag == .float and other.tag == .int) {
            return cmpVal(self.data.float, @as(f64, @floatFromInt(other.data.int)), op);
        }
        return null;
    }

    inline fn cmpVal(a: anytype, b: @TypeOf(a), comptime op: OrderOp) bool {
        return switch (op) {
            .lt => a < b,
            .le => a <= b,
            .gt => a > b,
            .ge => a >= b,
        };
    }

    inline fn cmpTuple2(ax: anytype, ay: @TypeOf(ax), bx: @TypeOf(ax), by: @TypeOf(ax), comptime op: OrderOp) bool {
        return switch (op) {
            .lt => ax < bx or (ax == bx and ay < by),
            .le => ax < bx or (ax == bx and ay <= by),
            .gt => ax > bx or (ax == bx and ay > by),
            .ge => ax > bx or (ax == bx and ay >= by),
        };
    }

    inline fn cmpTuple3(ax: anytype, ay: @TypeOf(ax), az: @TypeOf(ax), bx: @TypeOf(ax), by: @TypeOf(ax), bz: @TypeOf(ax), comptime op: OrderOp) bool {
        return switch (op) {
            .lt => ax < bx or (ax == bx and (ay < by or (ay == by and az < bz))),
            .le => ax < bx or (ax == bx and (ay < by or (ay == by and az <= bz))),
            .gt => ax > bx or (ax == bx and (ay > by or (ay == by and az > bz))),
            .ge => ax > bx or (ax == bx and (ay > by or (ay == by and az >= bz))),
        };
    }

    inline fn cmpTuple4(ax: anytype, ay: @TypeOf(ax), az: @TypeOf(ax), aw: @TypeOf(ax), bx: @TypeOf(ax), by: @TypeOf(ax), bz: @TypeOf(ax), bw: @TypeOf(ax), comptime op: OrderOp) bool {
        return switch (op) {
            .lt => ax < bx or (ax == bx and (ay < by or (ay == by and (az < bz or (az == bz and aw < bw))))),
            .le => ax < bx or (ax == bx and (ay < by or (ay == by and (az < bz or (az == bz and aw <= bw))))),
            .gt => ax > bx or (ax == bx and (ay > by or (ay == by and (az > bz or (az == bz and aw > bw))))),
            .ge => ax > bx or (ax == bx and (ay > by or (ay == by and (az > bz or (az == bz and aw >= bw))))),
        };
    }

    noinline fn cmpSlow(self: Variant, op: Operator, other: Variant) bool {
        @branchHint(.cold);
        const result = evaluate(self, op, other) catch return false;
        defer result.deinit();
        return result.booleanize();
    }

    /// Returns true if this Variant is less than another.
    pub inline fn lessThan(self: Variant, other: Variant) bool {
        if (cmpInlinePod(self, other, .lt)) |res| return res;
        return cmpSlow(self, .less, other);
    }

    /// Returns true if this Variant is less than or equal to another.
    pub inline fn lessThanOrEql(self: Variant, other: Variant) bool {
        if (cmpInlinePod(self, other, .le)) |res| return res;
        return cmpSlow(self, .less_equal, other);
    }

    /// Returns true if this Variant is greater than another.
    pub inline fn greaterThan(self: Variant, other: Variant) bool {
        if (cmpInlinePod(self, other, .gt)) |res| return res;
        return cmpSlow(self, .greater, other);
    }

    /// Returns true if this Variant is greater than or equal to another.
    pub inline fn greaterThanOrEql(self: Variant, other: Variant) bool {
        if (cmpInlinePod(self, other, .ge)) |res| return res;
        return cmpSlow(self, .greater_equal, other);
    }

    /// Adds two Variants.
    pub inline fn add(self: Variant, other: Variant) PropertyError!Variant {
        if (self.tag == other.tag) {
            switch (self.tag) {
                .int => return .init(i64, self.data.int +% other.data.int),
                .float => return .init(f64, self.data.float + other.data.float),
                .vector2 => return .init(Vector2, .{ .x = self.data.vector2.x + other.data.vector2.x, .y = self.data.vector2.y + other.data.vector2.y }),
                .vector2i => return .init(Vector2i, .{ .x = self.data.vector2i.x +% other.data.vector2i.x, .y = self.data.vector2i.y +% other.data.vector2i.y }),
                .vector3 => return .init(Vector3, .{ .x = self.data.vector3.x + other.data.vector3.x, .y = self.data.vector3.y + other.data.vector3.y, .z = self.data.vector3.z + other.data.vector3.z }),
                .vector3i => return .init(Vector3i, .{ .x = self.data.vector3i.x +% other.data.vector3i.x, .y = self.data.vector3i.y +% other.data.vector3i.y, .z = self.data.vector3i.z +% other.data.vector3i.z }),
                .vector4 => return .init(Vector4, .{ .x = self.data.vector4.x + other.data.vector4.x, .y = self.data.vector4.y + other.data.vector4.y, .z = self.data.vector4.z + other.data.vector4.z, .w = self.data.vector4.w + other.data.vector4.w }),
                .vector4i => return .init(Vector4i, .{ .x = self.data.vector4i.x +% other.data.vector4i.x, .y = self.data.vector4i.y +% other.data.vector4i.y, .z = self.data.vector4i.z +% other.data.vector4i.z, .w = self.data.vector4i.w +% other.data.vector4i.w }),
                .color => return .init(Color, .{ .r = self.data.color.r + other.data.color.r, .g = self.data.color.g + other.data.color.g, .b = self.data.color.b + other.data.color.b, .a = self.data.color.a + other.data.color.a }),
                else => {},
            }
        } else if (self.tag == .int and other.tag == .float) {
            return .init(f64, @as(f64, @floatFromInt(self.data.int)) + other.data.float);
        } else if (self.tag == .float and other.tag == .int) {
            return .init(f64, self.data.float + @as(f64, @floatFromInt(other.data.int)));
        }
        return evaluate(self, .add, other);
    }

    /// Subtracts another Variant from this one.
    pub inline fn sub(self: Variant, other: Variant) PropertyError!Variant {
        if (self.tag == other.tag) {
            switch (self.tag) {
                .int => return .init(i64, self.data.int -% other.data.int),
                .float => return .init(f64, self.data.float - other.data.float),
                .vector2 => return .init(Vector2, .{ .x = self.data.vector2.x - other.data.vector2.x, .y = self.data.vector2.y - other.data.vector2.y }),
                .vector2i => return .init(Vector2i, .{ .x = self.data.vector2i.x -% other.data.vector2i.x, .y = self.data.vector2i.y -% other.data.vector2i.y }),
                .vector3 => return .init(Vector3, .{ .x = self.data.vector3.x - other.data.vector3.x, .y = self.data.vector3.y - other.data.vector3.y, .z = self.data.vector3.z - other.data.vector3.z }),
                .vector3i => return .init(Vector3i, .{ .x = self.data.vector3i.x -% other.data.vector3i.x, .y = self.data.vector3i.y -% other.data.vector3i.y, .z = self.data.vector3i.z -% other.data.vector3i.z }),
                .vector4 => return .init(Vector4, .{ .x = self.data.vector4.x - other.data.vector4.x, .y = self.data.vector4.y - other.data.vector4.y, .z = self.data.vector4.z - other.data.vector4.z, .w = self.data.vector4.w - other.data.vector4.w }),
                .vector4i => return .init(Vector4i, .{ .x = self.data.vector4i.x -% other.data.vector4i.x, .y = self.data.vector4i.y -% other.data.vector4i.y, .z = self.data.vector4i.z -% other.data.vector4i.z, .w = self.data.vector4i.w -% other.data.vector4i.w }),
                .color => return .init(Color, .{ .r = self.data.color.r - other.data.color.r, .g = self.data.color.g - other.data.color.g, .b = self.data.color.b - other.data.color.b, .a = self.data.color.a - other.data.color.a }),
                else => {},
            }
        } else if (self.tag == .int and other.tag == .float) {
            return .init(f64, @as(f64, @floatFromInt(self.data.int)) - other.data.float);
        } else if (self.tag == .float and other.tag == .int) {
            return .init(f64, self.data.float - @as(f64, @floatFromInt(other.data.int)));
        }
        return evaluate(self, .subtract, other);
    }

    /// Multiplies two Variants.
    pub inline fn mul(self: Variant, other: Variant) PropertyError!Variant {
        if (self.tag == other.tag) {
            switch (self.tag) {
                .int => return .init(i64, self.data.int *% other.data.int),
                .float => return .init(f64, self.data.float * other.data.float),
                .vector2 => return .init(Vector2, .{ .x = self.data.vector2.x * other.data.vector2.x, .y = self.data.vector2.y * other.data.vector2.y }),
                .vector2i => return .init(Vector2i, .{ .x = self.data.vector2i.x *% other.data.vector2i.x, .y = self.data.vector2i.y *% other.data.vector2i.y }),
                .vector3 => return .init(Vector3, .{ .x = self.data.vector3.x * other.data.vector3.x, .y = self.data.vector3.y * other.data.vector3.y, .z = self.data.vector3.z * other.data.vector3.z }),
                .vector3i => return .init(Vector3i, .{ .x = self.data.vector3i.x *% other.data.vector3i.x, .y = self.data.vector3i.y *% other.data.vector3i.y, .z = self.data.vector3i.z *% other.data.vector3i.z }),
                .vector4 => return .init(Vector4, .{ .x = self.data.vector4.x * other.data.vector4.x, .y = self.data.vector4.y * other.data.vector4.y, .z = self.data.vector4.z * other.data.vector4.z, .w = self.data.vector4.w * other.data.vector4.w }),
                .vector4i => return .init(Vector4i, .{ .x = self.data.vector4i.x *% other.data.vector4i.x, .y = self.data.vector4i.y *% other.data.vector4i.y, .z = self.data.vector4i.z *% other.data.vector4i.z, .w = self.data.vector4i.w *% other.data.vector4i.w }),
                .color => return .init(Color, .{ .r = self.data.color.r * other.data.color.r, .g = self.data.color.g * other.data.color.g, .b = self.data.color.b * other.data.color.b, .a = self.data.color.a * other.data.color.a }),
                else => {},
            }
        } else if (self.tag == .int and other.tag == .float) {
            return .init(f64, @as(f64, @floatFromInt(self.data.int)) * other.data.float);
        } else if (self.tag == .float and other.tag == .int) {
            return .init(f64, self.data.float * @as(f64, @floatFromInt(other.data.int)));
        }
        return evaluate(self, .multiply, other);
    }

    /// Divides this Variant by another.
    pub inline fn div(self: Variant, other: Variant) PropertyError!Variant {
        if (self.tag == .int and other.tag == .int) {
            if (other.data.int == 0) return error.InvalidOperation;
            if (self.data.int == std.math.minInt(i64) and other.data.int == -1) return .init(i64, std.math.minInt(i64));
            return .init(i64, @divTrunc(self.data.int, other.data.int));
        }
        if (self.tag == .float and other.tag == .float) {
            return .init(f64, self.data.float / other.data.float);
        }
        if (self.tag == .int and other.tag == .float) {
            return .init(f64, @as(f64, @floatFromInt(self.data.int)) / other.data.float);
        }
        if (self.tag == .float and other.tag == .int) {
            return .init(f64, self.data.float / @as(f64, @floatFromInt(other.data.int)));
        }
        return evaluate(self, .divide, other);
    }

    /// Returns the remainder of dividing this Variant by another.
    pub inline fn mod(self: Variant, other: Variant) PropertyError!Variant {
        if (self.tag == .int and other.tag == .int) {
            if (other.data.int == 0) return error.InvalidOperation;
            if (self.data.int == std.math.minInt(i64) and other.data.int == -1) return .init(i64, 0);
            return .init(i64, @rem(self.data.int, other.data.int));
        }
        return evaluate(self, .module, other);
    }

    /// Returns this Variant raised to the power of another.
    pub fn pow(self: Variant, other: Variant) PropertyError!Variant {
        return evaluate(self, .power, other);
    }

    /// Negates this Variant.
    pub inline fn neg(self: Variant) PropertyError!Variant {
        return switch (self.tag) {
            .int => .init(i64, -%self.data.int),
            .float => .init(f64, -self.data.float),
            .vector2 => .init(Vector2, .{ .x = -self.data.vector2.x, .y = -self.data.vector2.y }),
            .vector2i => .init(Vector2i, .{ .x = -%self.data.vector2i.x, .y = -%self.data.vector2i.y }),
            .vector3 => .init(Vector3, .{ .x = -self.data.vector3.x, .y = -self.data.vector3.y, .z = -self.data.vector3.z }),
            .vector3i => .init(Vector3i, .{ .x = -%self.data.vector3i.x, .y = -%self.data.vector3i.y, .z = -%self.data.vector3i.z }),
            .vector4 => .init(Vector4, .{ .x = -self.data.vector4.x, .y = -self.data.vector4.y, .z = -self.data.vector4.z, .w = -self.data.vector4.w }),
            .vector4i => .init(Vector4i, .{ .x = -%self.data.vector4i.x, .y = -%self.data.vector4i.y, .z = -%self.data.vector4i.z, .w = -%self.data.vector4i.w }),
            .color => .init(Color, .{ .r = 1.0 - self.data.color.r, .g = 1.0 - self.data.color.g, .b = 1.0 - self.data.color.b, .a = 1.0 - self.data.color.a }),
            else => evaluate(self, .negate, Variant.nil),
        };
    }

    /// Returns the positive of this Variant (usually a no-op).
    pub inline fn pos(self: Variant) PropertyError!Variant {
        return switch (self.tag) {
            .int, .float, .vector2, .vector2i, .vector3, .vector3i, .vector4, .vector4i, .color => self,
            else => evaluate(self, .positive, Variant.nil),
        };
    }

    /// Shifts this Variant left by the amount in another.
    pub inline fn shiftLeft(self: Variant, other: Variant) PropertyError!Variant {
        if (self.tag == .int and other.tag == .int and other.data.int >= 0 and other.data.int < 64) {
            const sh: u6 = @intCast(other.data.int);
            return .init(i64, @bitCast(@as(u64, @bitCast(self.data.int)) << sh));
        }
        return evaluate(self, .shift_left, other);
    }

    /// Shifts this Variant right by the amount in another.
    pub inline fn shiftRight(self: Variant, other: Variant) PropertyError!Variant {
        if (self.tag == .int and other.tag == .int and other.data.int >= 0 and other.data.int < 64) {
            const sh: u6 = @intCast(other.data.int);
            return .init(i64, self.data.int >> sh);
        }
        return evaluate(self, .shift_right, other);
    }

    /// Bitwise AND of two Variants.
    pub inline fn bitAnd(self: Variant, other: Variant) PropertyError!Variant {
        if (self.tag == .int and other.tag == .int) {
            return .init(i64, self.data.int & other.data.int);
        }
        return evaluate(self, .bit_and, other);
    }

    /// Bitwise OR of two Variants.
    pub inline fn bitOr(self: Variant, other: Variant) PropertyError!Variant {
        if (self.tag == .int and other.tag == .int) {
            return .init(i64, self.data.int | other.data.int);
        }
        return evaluate(self, .bit_or, other);
    }

    /// Bitwise XOR of two Variants.
    pub inline fn bitXor(self: Variant, other: Variant) PropertyError!Variant {
        if (self.tag == .int and other.tag == .int) {
            return .init(i64, self.data.int ^ other.data.int);
        }
        return evaluate(self, .bit_xor, other);
    }

    /// Bitwise negation of this Variant.
    pub inline fn bitNot(self: Variant) PropertyError!Variant {
        if (self.tag == .int) return .init(i64, ~self.data.int);
        return evaluate(self, .bit_negate, Variant.nil);
    }

    inline fn isScalarLogical(tag: Tag) bool {
        return tag == .bool or tag == .int or tag == .float;
    }

    /// Logical AND of two Variants.
    pub inline fn logicalAnd(self: Variant, other: Variant) PropertyError!Variant {
        if ((isScalarLogical(self.tag) and other.tag.isInlinePod()) or
            (self.tag == .nil and isScalarLogical(other.tag)))
        {
            return .init(bool, self.booleanize() and other.booleanize());
        }
        return evaluate(self, .@"and", other);
    }

    /// Logical OR of two Variants.
    pub inline fn logicalOr(self: Variant, other: Variant) PropertyError!Variant {
        if ((isScalarLogical(self.tag) or self.tag == .nil) and other.tag.isInlinePod()) {
            return .init(bool, self.booleanize() or other.booleanize());
        }
        return evaluate(self, .@"or", other);
    }

    /// Logical XOR of two Variants.
    pub inline fn logicalXor(self: Variant, other: Variant) PropertyError!Variant {
        if ((isScalarLogical(self.tag) and other.tag.isInlinePod()) or
            (self.tag == .nil and isScalarLogical(other.tag)))
        {
            return .init(bool, self.booleanize() != other.booleanize());
        }
        return evaluate(self, .xor, other);
    }

    /// Logical NOT of this Variant.
    pub inline fn logicalNot(self: Variant) PropertyError!Variant {
        if (self.tag.isInlinePod()) {
            return .init(bool, !self.booleanize());
        }
        return evaluate(self, .not, Variant.nil);
    }

    /// Returns true if this Variant is contained in another.
    pub fn in(self: Variant, other: Variant) bool {
        const result = evaluate(self, .in, other) catch return false;
        defer result.deinit();
        return result.booleanize();
    }

    /// Gets the value of a key from this Variant.
    pub fn get(self: Variant, key: Variant) PropertyError!Variant {
        var result: Variant = undefined;
        var valid: u8 = 0;
        raw.variantGet(@ptrCast(&self), @ptrCast(&key), @ptrCast(&result), &valid);
        if (valid == 0) return error.InvalidKey;
        return result;
    }

    /// Sets a key on this Variant to a value.
    pub fn set(self: *Variant, key: Variant, value: Variant) PropertyError!void {
        var valid: u8 = 0;
        raw.variantSet(@ptrCast(self), @ptrCast(&key), @ptrCast(&value), &valid);
        if (valid == 0) return error.InvalidKey;
    }

    /// Gets the value of a named property from this Variant.
    pub fn getNamed(self: Variant, key: StringName) ?Variant {
        var result: Variant = undefined;
        var valid: u8 = 0;
        raw.variantGetNamed(@ptrCast(&self), @ptrCast(&key), @ptrCast(&result), &valid);
        if (valid == 0) return null;
        return result;
    }

    /// Sets a named property on this Variant to a value.
    pub fn setNamed(self: *Variant, key: StringName, value: Variant) PropertyError!void {
        var valid: u8 = 0;
        raw.variantSetNamed(@ptrCast(self), @ptrCast(&key), @ptrCast(&value), &valid);
        if (valid == 0) return error.InvalidKey;
    }

    /// Gets the value of a keyed property from this Variant.
    pub fn getKeyed(self: Variant, key: Variant) ?Variant {
        var result: Variant = undefined;
        var valid: c.GDExtensionBool = 0;
        raw.variantGetKeyed(@ptrCast(&self), @ptrCast(&key), @ptrCast(&result), &valid);
        if (valid == 0) return null;
        return result;
    }

    /// Sets a keyed property on this Variant to a value.
    pub fn setKeyed(self: *Variant, key: Variant, value: Variant) PropertyError!void {
        var valid: u8 = 0;
        raw.variantSetKeyed(@ptrCast(self), @ptrCast(&key), @ptrCast(&value), &valid);
        if (valid == 0) return error.InvalidKey;
    }

    /// Gets the value at an index from this Variant.
    pub fn getIndexed(self: Variant, index: i64) PropertyError!Variant {
        var result: Variant = undefined;
        var valid: u8 = 0;
        var oob: u8 = 0;
        raw.variantGetIndexed(@ptrCast(&self), index, @ptrCast(&result), &valid, &oob);
        if (valid == 0) return error.InvalidOperation;
        if (oob != 0) return error.IndexOutOfBounds;
        return result;
    }

    /// Sets the value at an index on this Variant.
    pub fn setIndexed(self: *Variant, index: i64, value: Variant) PropertyError!void {
        var valid: u8 = 0;
        var oob: u8 = 0;
        raw.variantSetIndexed(@ptrCast(self), index, @ptrCast(&value), &valid, &oob);
        if (valid == 0) return error.InvalidOperation;
        if (oob != 0) return error.IndexOutOfBounds;
    }

    /// Checks if this Variant has the given method.
    pub fn hasMethod(self: Variant, method: StringName) bool {
        return raw.variantHasMethod(@ptrCast(&self), @ptrCast(&method)) != 0;
    }

    /// Checks if this Variant has a key.
    pub fn hasKey(self: Variant, key: Variant) PropertyError!bool {
        var valid: u8 = 0;
        const result = raw.variantHasKey(@ptrCast(&self), @ptrCast(&key), &valid);
        if (valid == 0) return error.InvalidOperation;
        return result != 0;
    }

    /// Gets the hash of this Variant.
    pub fn hash(self: Variant) i64 {
        return raw.variantHash(@ptrCast(&self));
    }

    /// Compares this Variant to another by hash.
    pub fn hashCompare(self: Variant, other: Variant) bool {
        return raw.variantHashCompare(@ptrCast(&self), @ptrCast(&other)) != 0;
    }

    /// Gets the recursive hash of this Variant.
    pub fn recursiveHash(self: Variant, recursion_count: i64) i64 {
        return raw.variantRecursiveHash(@ptrCast(&self), recursion_count);
    }

    /// Gets the object instance ID from this Variant (if it contains an Object).
    /// Reads the inline `ObjectId` directly matching Godot 4's `Variant::get_object_instance_id()`
    /// with zero FFI overhead and full compatibility across Godot 4.1+.
    pub inline fn getObjectInstanceId(self: Variant) ObjectId {
        if (self.tag != .object) return @fromBackingInt(@as(u64, 0));
        return self.data.object.id;
    }

    inline fn floatAbsBits(v: anytype) if (@TypeOf(v) == f32) u32 else u64 {
        const T = @TypeOf(v);
        if (T == f32) return @as(u32, @bitCast(v)) & 0x7FFF_FFFF;
        return @as(u64, @bitCast(v)) & 0x7FFF_FFFF_FFFF_FFFF;
    }

    /// Converts this Variant to a boolean.
    /// Evaluates inline POD tags directly (matching Godot 4 `Variant::booleanize`)
    /// with branchless bit-masking and zero FFI overhead, falling back to
    /// `raw.variantBooleanize` for containers/objects.
    pub inline fn booleanize(self: Variant) bool {
        return switch (self.tag) {
            .nil => false,
            .bool => self.data.bool,
            .int => self.data.int != 0,
            .float => floatAbsBits(self.data.float) != 0,
            .vector2 => (floatAbsBits(self.data.vector2.x) | floatAbsBits(self.data.vector2.y)) != 0,
            .vector2i => (self.data.vector2i.x | self.data.vector2i.y) != 0,
            .rect2 => (floatAbsBits(self.data.rect2.position.x) | floatAbsBits(self.data.rect2.position.y) |
                floatAbsBits(self.data.rect2.size.x) | floatAbsBits(self.data.rect2.size.y)) != 0,
            .rect2i => (self.data.rect2i.position.x | self.data.rect2i.position.y |
                self.data.rect2i.size.x | self.data.rect2i.size.y) != 0,
            .vector3 => (floatAbsBits(self.data.vector3.x) | floatAbsBits(self.data.vector3.y) | floatAbsBits(self.data.vector3.z)) != 0,
            .vector3i => (self.data.vector3i.x | self.data.vector3i.y | self.data.vector3i.z) != 0,
            .vector4 => (floatAbsBits(self.data.vector4.x) | floatAbsBits(self.data.vector4.y) |
                floatAbsBits(self.data.vector4.z) | floatAbsBits(self.data.vector4.w)) != 0,
            .vector4i => (self.data.vector4i.x | self.data.vector4i.y |
                self.data.vector4i.z | self.data.vector4i.w) != 0,
            .color => (floatAbsBits(self.data.color.r) | floatAbsBits(self.data.color.g) | floatAbsBits(self.data.color.b)) != 0 or
                self.data.color.a != 1.0,
            .rid => std.mem.readInt(u64, std.mem.asBytes(&self.data.rid)[0..8], .little) != 0,
            else => booleanizeSlow(self),
        };
    }

    noinline fn booleanizeSlow(self: Variant) bool {
        @branchHint(.cold);
        return raw.variantBooleanize(@ptrCast(&self)) != 0;
    }

    /// Duplicates this Variant.
    pub fn duplicate(self: Variant, deep: bool) Variant {
        var result: Variant = undefined;
        raw.variantDuplicate(@ptrCast(&self), @ptrCast(&result), @intFromBool(deep));
        return result;
    }

    /// Converts this Variant to a String.
    pub fn stringify(self: Variant) String {
        var result: String = undefined;
        raw.variantStringify(@ptrCast(&self), result.ptr());
        return result;
    }

    /// Initializes an iterator over this Variant.
    pub fn iterInit(self: Variant) PropertyError!Variant {
        var iter: Variant = undefined;
        var valid: u8 = 0;
        const has_next = raw.variantIterInit(@ptrCast(&self), @ptrCast(&iter), &valid);
        if (valid == 0) return error.InvalidOperation;
        // If has_next is false, return nil to indicate empty iteration
        if (has_next == 0) return Variant.nil;
        return iter;
    }

    /// Gets the next value for an iterator over this Variant.
    /// Returns true if there are more elements, false if iteration is complete.
    pub fn iterNext(self: Variant, iter: *Variant) PropertyError!bool {
        var valid: u8 = 0;
        const result = raw.variantIterNext(@ptrCast(&self), @ptrCast(iter), &valid);
        if (valid == 0) return error.InvalidOperation;
        return result != 0;
    }

    /// Gets the current value at the iterator position.
    pub fn iterGet(self: Variant, iter: *Variant) PropertyError!Variant {
        var result: Variant = undefined;
        var valid: u8 = 0;
        raw.variantIterGet(@ptrCast(&self), @ptrCast(iter), @ptrCast(&result), &valid);
        if (valid == 0) return error.InvalidOperation;
        return result;
    }

    pub const Tag = enum(u32) {
        nil = c.GDEXTENSION_VARIANT_TYPE_NIL,
        bool = c.GDEXTENSION_VARIANT_TYPE_BOOL,
        int = c.GDEXTENSION_VARIANT_TYPE_INT,
        float = c.GDEXTENSION_VARIANT_TYPE_FLOAT,
        string = c.GDEXTENSION_VARIANT_TYPE_STRING,
        vector2 = c.GDEXTENSION_VARIANT_TYPE_VECTOR2,
        vector2i = c.GDEXTENSION_VARIANT_TYPE_VECTOR2I,
        rect2 = c.GDEXTENSION_VARIANT_TYPE_RECT2,
        rect2i = c.GDEXTENSION_VARIANT_TYPE_RECT2I,
        vector3 = c.GDEXTENSION_VARIANT_TYPE_VECTOR3,
        vector3i = c.GDEXTENSION_VARIANT_TYPE_VECTOR3I,
        transform2d = c.GDEXTENSION_VARIANT_TYPE_TRANSFORM2D,
        vector4 = c.GDEXTENSION_VARIANT_TYPE_VECTOR4,
        vector4i = c.GDEXTENSION_VARIANT_TYPE_VECTOR4I,
        plane = c.GDEXTENSION_VARIANT_TYPE_PLANE,
        quaternion = c.GDEXTENSION_VARIANT_TYPE_QUATERNION,
        aabb = c.GDEXTENSION_VARIANT_TYPE_AABB,
        basis = c.GDEXTENSION_VARIANT_TYPE_BASIS,
        transform3d = c.GDEXTENSION_VARIANT_TYPE_TRANSFORM3D,
        projection = c.GDEXTENSION_VARIANT_TYPE_PROJECTION,
        color = c.GDEXTENSION_VARIANT_TYPE_COLOR,
        string_name = c.GDEXTENSION_VARIANT_TYPE_STRING_NAME,
        node_path = c.GDEXTENSION_VARIANT_TYPE_NODE_PATH,
        rid = c.GDEXTENSION_VARIANT_TYPE_RID,
        object = c.GDEXTENSION_VARIANT_TYPE_OBJECT,
        callable = c.GDEXTENSION_VARIANT_TYPE_CALLABLE,
        signal = c.GDEXTENSION_VARIANT_TYPE_SIGNAL,
        dictionary = c.GDEXTENSION_VARIANT_TYPE_DICTIONARY,
        array = c.GDEXTENSION_VARIANT_TYPE_ARRAY,
        packed_byte_array = c.GDEXTENSION_VARIANT_TYPE_PACKED_BYTE_ARRAY,
        packed_int32_array = c.GDEXTENSION_VARIANT_TYPE_PACKED_INT32_ARRAY,
        packed_int64_array = c.GDEXTENSION_VARIANT_TYPE_PACKED_INT64_ARRAY,
        packed_float32_array = c.GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT32_ARRAY,
        packed_float64_array = c.GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT64_ARRAY,
        packed_string_array = c.GDEXTENSION_VARIANT_TYPE_PACKED_STRING_ARRAY,
        packed_vector2_array = c.GDEXTENSION_VARIANT_TYPE_PACKED_VECTOR2_ARRAY,
        packed_vector3_array = c.GDEXTENSION_VARIANT_TYPE_PACKED_VECTOR3_ARRAY,
        packed_color_array = c.GDEXTENSION_VARIANT_TYPE_PACKED_COLOR_ARRAY,
        packed_vector4_array = if (@hasDecl(c, "GDEXTENSION_VARIANT_TYPE_PACKED_VECTOR4_ARRAY")) c.GDEXTENSION_VARIANT_TYPE_PACKED_VECTOR4_ARRAY else 39,
        // max = c.GDEXTENSION_VARIANT_TYPE_VARIANT_MAX,

        pub fn forValue(value: anytype) Tag {
            return forType(@TypeOf(value));
        }

        pub fn forType(comptime T: type) Tag {
            if (comptime typed(T)) return forType(@FieldType(T, "raw"));
            const tag: ?Tag = comptime switch (T) {
                Aabb => .aabb,
                Array => .array,
                Basis => .basis,
                bool => .bool,
                Callable => .callable,
                Color => .color,
                Dictionary => .dictionary,
                f32, f64 => .float,
                comptime_float => .float,
                i8, i16, i32, i64, u8, u16, u32, u64 => .int,
                comptime_int => .int,
                NodePath => .node_path,
                PackedByteArray => .packed_byte_array,
                PackedColorArray => .packed_color_array,
                PackedFloat32Array => .packed_float32_array,
                PackedFloat64Array => .packed_float64_array,
                PackedInt32Array => .packed_int32_array,
                PackedInt64Array => .packed_int64_array,
                PackedStringArray => .packed_string_array,
                PackedVector2Array => .packed_vector2_array,
                PackedVector3Array => .packed_vector3_array,
                Plane => .plane,
                Projection => .projection,
                Quaternion => .quaternion,
                Rect2 => .rect2,
                Rect2i => .rect2i,
                Rid => .rid,
                Signal => .signal,
                String => .string,
                StringName => .string_name,
                Transform2d => .transform2d,
                Transform3d => .transform3d,
                Vector2 => .vector2,
                Vector2i => .vector2i,
                Vector3 => .vector3,
                Vector3i => .vector3i,
                Vector4 => .vector4,
                Vector4i => .vector4i,
                void => .nil,
                inline else => blk: {
                    if (has_packed_vector4_array and T == PackedVector4Array) {
                        break :blk .packed_vector4_array;
                    }
                    break :blk switch (@typeInfo(T)) {
                        .@"enum" => .int,
                        .@"union" => |info| if (info.tag_type != null) .dictionary else null,
                        .@"struct" => |info| if (info.backing_integer != null) .int else null,
                        .pointer => |p| if (class.isClassPtr(T)) .object else forType(p.child),
                        .optional => |info| if (class.isClassPtr(info.child)) .object else null,
                        else => null,
                    };
                },
            };

            return tag orelse @compileError("Cannot construct a 'Variant' from type '" ++ @typeName(T) ++ "'");
        }

        /// Gets the name of this Variant type.
        pub fn getName(self: Tag) String {
            var result: String = undefined;
            raw.variantGetTypeName(@backingInt(self), result.ptr());
            return result;
        }

        /// Checks if this Variant type has the given member.
        pub fn hasMember(self: Tag, member: StringName) bool {
            return raw.variantHasMember(@backingInt(self), @ptrCast(&member)) != 0;
        }

        /// Gets the value of a constant from this Variant type.
        pub fn getConstant(self: Tag, constant_name: StringName) Variant {
            var result: Variant = undefined;
            raw.variantGetConstantValue(@backingInt(self), @ptrCast(&constant_name), @ptrCast(&result));
            return result;
        }

        /// Checks if Variants can be converted from one type to another.
        pub fn canConvert(from: Tag, to: Tag) bool {
            return raw.variantCanConvert(@backingInt(from), @backingInt(to)) != 0;
        }

        /// Checks if Variants can be converted from one type to another using stricter rules.
        pub fn canConvertStrict(from: Tag, to: Tag) bool {
            return raw.variantCanConvertStrict(@backingInt(from), @backingInt(to)) != 0;
        }

        const inline_pod_mask: u64 = blk: {
            var m: u64 = 0;
            for ([_]Tag{
                .nil,     .bool,       .int,     .float,
                .vector2, .vector2i,   .rect2,   .rect2i,
                .vector3, .vector3i,   .vector4, .vector4i,
                .plane,   .quaternion, .color,   .rid,
            }) |t| {
                m |= @as(u64, 1) << @intCast(@backingInt(t));
            }
            break :blk m;
        };

        /// Returns true if this Variant tag is stored inline with no heap pointer
        /// and no Godot destructor (matches Godot 4 `Variant::needs_deinit == false`).
        pub inline fn isInlinePod(self: Tag) bool {
            const idx = @backingInt(self);
            return idx < 64 and ((inline_pod_mask >> @intCast(idx)) & 1) != 0;
        }

        /// Returns true if this Variant tag stores a non-refcounted POD math struct
        /// behind an inline pointer in `Variant.Data` (Transform2d/3d, Aabb, Basis, Projection).
        pub inline fn isPtrPod(self: Tag) bool {
            return switch (self) {
                .transform2d, .transform3d, .aabb, .basis, .projection => true,
                else => false,
            };
        }

        /// Returns true if this variant type requires heap allocation when wrapped in a Variant.
        /// Packed arrays use a refcounted wrapper (PackedArrayRef) that cannot be stack-allocated
        /// safely, as Godot may copy the Variant and hold a reference to the wrapper.
        pub fn allocates(self: Tag) bool {
            return switch (self) {
                .packed_byte_array,
                .packed_int32_array,
                .packed_int64_array,
                .packed_float32_array,
                .packed_float64_array,
                .packed_string_array,
                .packed_vector2_array,
                .packed_vector3_array,
                .packed_color_array,
                => true,
                .packed_vector4_array => has_packed_vector4_array,
                else => false,
            };
        }

        /// Returns true if wrapping the given type in a Variant would require heap allocation.
        pub fn allocatesForType(comptime T: type) bool {
            return @typeInfo(T) == .@"union" or forType(T).allocates();
        }
    };

    /// Godot's PackedArrayRef - a heap-allocated wrapper with refcount + array.
    /// The Variant stores a pointer to this structure.
    pub fn PackedArrayRef(comptime T: type) type {
        return extern struct {
            refcount: u32,
            array: T,
        };
    }

    pub const Data = extern union {
        aabb: *Aabb,
        // Like String, the payload stores the container's private data handle directly. Wrapping the object address would add another level of indirection.
        array: Array,
        basis: *Basis,
        bool: bool,
        callable: Callable,
        color: Color,
        dictionary: Dictionary,
        float: f64,
        int: i64,
        nil: void,
        node_path: NodePath,
        object: extern struct {
            id: ObjectId,
            object: *Object,
        },
        packed_byte_array: *PackedArrayRef(PackedByteArray),
        packed_color_array: *PackedArrayRef(PackedColorArray),
        packed_float32_array: *PackedArrayRef(PackedFloat32Array),
        packed_float64_array: *PackedArrayRef(PackedFloat64Array),
        packed_int32_array: *PackedArrayRef(PackedInt32Array),
        packed_int64_array: *PackedArrayRef(PackedInt64Array),
        packed_string_array: *PackedArrayRef(PackedStringArray),
        packed_vector2_array: *PackedArrayRef(PackedVector2Array),
        packed_vector3_array: *PackedArrayRef(PackedVector3Array),
        packed_vector4_array: if (has_packed_vector4_array) *PackedArrayRef(PackedVector4Array) else void,
        plane: Plane,
        projection: *Projection,
        quaternion: Quaternion,
        rect2: Rect2,
        rect2i: Rect2i,
        rid: Rid,
        signal: Signal,
        string: String,
        string_name: StringName,
        transform2d: *Transform2d,
        transform3d: *Transform3d,
        vector2: Vector2,
        vector2i: Vector2i,
        vector3: Vector3,
        vector3i: Vector3i,
        vector4: Vector4,
        vector4i: Vector4i,
        // max = 38,
    };

    pub const Operator = enum(u32) {
        equal = c.GDEXTENSION_VARIANT_OP_EQUAL,
        not_equal = c.GDEXTENSION_VARIANT_OP_NOT_EQUAL,
        less = c.GDEXTENSION_VARIANT_OP_LESS,
        less_equal = c.GDEXTENSION_VARIANT_OP_LESS_EQUAL,
        greater = c.GDEXTENSION_VARIANT_OP_GREATER,
        greater_equal = c.GDEXTENSION_VARIANT_OP_GREATER_EQUAL,
        add = c.GDEXTENSION_VARIANT_OP_ADD,
        subtract = c.GDEXTENSION_VARIANT_OP_SUBTRACT,
        multiply = c.GDEXTENSION_VARIANT_OP_MULTIPLY,
        divide = c.GDEXTENSION_VARIANT_OP_DIVIDE,
        negate = c.GDEXTENSION_VARIANT_OP_NEGATE,
        positive = c.GDEXTENSION_VARIANT_OP_POSITIVE,
        module = c.GDEXTENSION_VARIANT_OP_MODULE,
        power = c.GDEXTENSION_VARIANT_OP_POWER,
        shift_left = c.GDEXTENSION_VARIANT_OP_SHIFT_LEFT,
        shift_right = c.GDEXTENSION_VARIANT_OP_SHIFT_RIGHT,
        bit_and = c.GDEXTENSION_VARIANT_OP_BIT_AND,
        bit_or = c.GDEXTENSION_VARIANT_OP_BIT_OR,
        bit_xor = c.GDEXTENSION_VARIANT_OP_BIT_XOR,
        bit_negate = c.GDEXTENSION_VARIANT_OP_BIT_NEGATE,
        @"and" = c.GDEXTENSION_VARIANT_OP_AND,
        @"or" = c.GDEXTENSION_VARIANT_OP_OR,
        xor = c.GDEXTENSION_VARIANT_OP_XOR,
        not = c.GDEXTENSION_VARIANT_OP_NOT,
        in = c.GDEXTENSION_VARIANT_OP_IN,
        // max = c.GDEXTENSION_VARIANT_OP_MAX,
    };
};

const max_variant_tags = 40;
const FromTypeFn = Child(c.GDExtensionVariantFromTypeConstructorFunc);
const ToTypeFn = Child(c.GDExtensionTypeFromVariantConstructorFunc);

var from_type_ctors: [max_variant_tags]std.atomic.Value(?FromTypeFn) = @splat(.init(null));
var to_type_ctors: [max_variant_tags]std.atomic.Value(?ToTypeFn) = @splat(.init(null));

inline fn getVariantFromTypeConstructor(comptime tag: Variant.Tag) FromTypeFn {
    const idx = comptime @backingInt(tag);
    if (from_type_ctors[idx].load(.acquire)) |func| return func;
    return resolveFromTypeCtor(idx);
}

noinline fn resolveFromTypeCtor(idx: u32) FromTypeFn {
    @branchHint(.cold);
    const resolved = raw.getVariantFromTypeConstructor(idx).?;
    from_type_ctors[idx].store(resolved, .release);
    return resolved;
}

inline fn getVariantToTypeConstructor(comptime tag: Variant.Tag) ToTypeFn {
    const idx = comptime @backingInt(tag);
    if (to_type_ctors[idx].load(.acquire)) |func| return func;
    return resolveToTypeCtor(idx);
}

noinline fn resolveToTypeCtor(idx: u32) ToTypeFn {
    @branchHint(.cold);
    const resolved = raw.getVariantToTypeConstructor(idx).?;
    to_type_ctors[idx].store(resolved, .release);
    return resolved;
}

const has_packed_vector4_array = @hasDecl(gdzig.builtin, "PackedVector4Array");
const PackedVector4Array = if (has_packed_vector4_array) gdzig.builtin.PackedVector4Array else void;

fn typed(comptime T: type) bool {
    return property_hint.isTypedArray(T) or property_hint.isTypedDictionary(T);
}

test "forType" {
    const pairs = .{
        .{ .aabb, Aabb },
        .{ .array, Array },
        .{ .basis, Basis },
        .{ .callable, Callable },
        .{ .color, Color },
        .{ .dictionary, Dictionary },
        .{ .node_path, NodePath },
        .{ .object, *Object },
        .{ .packed_byte_array, PackedByteArray },
        .{ .packed_color_array, PackedColorArray },
        .{ .packed_float32_array, PackedFloat32Array },
        .{ .packed_float64_array, PackedFloat64Array },
        .{ .packed_int32_array, PackedInt32Array },
        .{ .packed_int64_array, PackedInt64Array },
        .{ .packed_string_array, PackedStringArray },
        .{ .packed_vector2_array, PackedVector2Array },
        .{ .packed_vector3_array, PackedVector3Array },
        .{ .plane, Plane },
        .{ .projection, Projection },
        .{ .quaternion, Quaternion },
        .{ .rid, Rid },
        .{ .rect2, Rect2 },
        .{ .rect2i, Rect2i },
        .{ .signal, Signal },
        .{ .string, String },
        .{ .string_name, StringName },
        .{ .transform2d, Transform2d },
        .{ .transform3d, Transform3d },
        .{ .vector2, Vector2 },
        .{ .vector2i, Vector2i },
        .{ .vector3, Vector3 },
        .{ .vector3i, Vector3i },
        .{ .vector4, Vector4 },
        .{ .vector4i, Vector4i },

        .{ .nil, void },
        .{ .bool, bool },
        .{ .int, i64 },
        .{ .float, f64 },
        .{ .int, enum(noreturn) {} },
    };

    inline for (pairs) |pair| {
        const tag = pair[0];
        const T = pair[1];

        try testing.expectEqual(tag, Variant.Tag.forType(T));
        try testing.expectEqual(tag, Variant.Tag.forType(*T));
        try testing.expectEqual(tag, Variant.Tag.forType(*const T));
    }
}

test "forType comptime" {
    const pairs = .{
        .{ .int, comptime_int },
        .{ .float, comptime_float },
    };

    inline for (pairs) |pair| {
        const tag = pair[0];
        const T = pair[1];

        try testing.expectEqual(tag, Variant.Tag.forType(T));
    }
}

test "inline POD Variant init/as/deinit/clone and ptr/constPtr" {
    var vi = Variant.init(i64, -123456789);
    try testing.expectEqual(@intFromPtr(&vi), @intFromPtr(vi.ptr()));
    try testing.expectEqual(@intFromPtr(&vi), @intFromPtr(vi.constPtr()));
    try testing.expectEqual(@as(i64, -123456789), vi.as(i64).?);
    try testing.expectEqual(@as(i64, -123456789), vi.clone().as(i64).?);
    vi.deinit();

    const vf = Variant.init(f64, 3.141592653589793);
    try testing.expectEqual(@as(f64, 3.141592653589793), vf.as(f64).?);
    try testing.expectEqual(@as(f64, 3.141592653589793), Variant.wrap(f64, &@as(f64, 3.141592653589793)).as(f64).?);
    vf.deinit();

    const vb = Variant.init(bool, true);
    try testing.expect(vb.as(bool).?);
    vb.deinit();

    const vv = Variant.init(Vector3, .{ .x = 1.25, .y = -2.5, .z = 3.75 });
    try testing.expectEqual(Vector3{ .x = 1.25, .y = -2.5, .z = 3.75 }, vv.as(Vector3).?);
    vv.deinit();

    const vc = Variant.init(Color, .{ .r = 0.25, .g = 0.5, .b = 0.75, .a = 1.0 });
    try testing.expectEqual(Color{ .r = 0.25, .g = 0.5, .b = 0.75, .a = 1.0 }, vc.as(Color).?);
    vc.deinit();

    // Zero-FFI POD booleanize & equality semantics (matching Godot 4).
    try testing.expect(!Variant.nil.booleanize());
    try testing.expect(!Variant.init(i64, 0).booleanize());
    try testing.expect(Variant.init(i64, -7).booleanize());
    try testing.expect(!Variant.init(f64, -0.0).booleanize());
    try testing.expect(Variant.init(f64, std.math.nan(f64)).booleanize());
    try testing.expect(!Variant.init(Color, .{ .r = 0, .g = 0, .b = 0, .a = 1 }).booleanize());
    try testing.expect(Variant.init(Color, .{ .r = 0, .g = 0, .b = 0, .a = 0 }).booleanize());

    try testing.expect(Variant.init(i64, 42).eql(Variant.init(i64, 42)));
    try testing.expect(Variant.init(i64, 42).eql(Variant.init(f64, 42.0)));
    try testing.expect(Variant.init(f64, -0.0).eql(Variant.init(f64, 0.0)));
    try testing.expect(!Variant.init(f64, std.math.nan(f64)).eql(Variant.init(f64, std.math.nan(f64))));
    try testing.expect(!Variant.init(i64, 1).eql(Variant.init(bool, true)));
    try testing.expect(Variant.init(Vector3, .{ .x = 1, .y = 2, .z = 3 }).eql(Variant.init(Vector3, .{ .x = 1, .y = 2, .z = 3 })));
    try testing.expect(Variant.init(i64, 1).notEql(Variant.init(i64, 2)));

    // Zero-FFI pointer-POD Variant.as for Transform3d / Basis / Aabb.
    var xf: Transform3d = .identity;
    xf.origin = .{ .x = 9, .y = -3, .z = 4 };
    const vxf = Variant.wrap(Transform3d, &xf);
    try testing.expectEqual(xf.origin, vxf.as(Transform3d).?.origin);
}

test "inline POD Variant operators and getObjectInstanceId" {
    @setEvalBranchQuota(10_000);
    // Zero-FFI comparison, arithmetic, bitwise, logical, StringName eql & getObjectInstanceId.
    try testing.expect(Variant.init(i64, 10).lessThan(Variant.init(i64, 20)));
    try testing.expect(Variant.init(i64, 10).lessThan(Variant.init(f64, 10.5)));
    try testing.expect(!Variant.init(f64, std.math.nan(f64)).lessThan(Variant.init(f64, 1.0)));
    try testing.expect(Variant.init(Vector3, .{ .x = 1, .y = 2, .z = 3 }).lessThan(Variant.init(Vector3, .{ .x = 1, .y = 2, .z = 4 })));
    try testing.expectEqual(@as(i64, 17), (try Variant.init(i64, 10).add(Variant.init(i64, 7))).as(i64).?);
    try testing.expectEqual(@as(f64, 12.5), (try Variant.init(i64, 10).add(Variant.init(f64, 2.5))).as(f64).?);
    try testing.expectEqual(@as(i64, 3), (try Variant.init(i64, 10).div(Variant.init(i64, 3))).as(i64).?);
    try testing.expectError(error.InvalidOperation, Variant.init(i64, 10).div(Variant.init(i64, 0)));
    try testing.expectEqual(@as(i64, -10), (try Variant.init(i64, 10).neg()).as(i64).?);
    try testing.expectEqual(@as(i64, 0x0F), (try Variant.init(i64, 0xFF).bitAnd(Variant.init(i64, 0x0F))).as(i64).?);
    try testing.expectEqual(@as(i64, 16), (try Variant.init(i64, 1).shiftLeft(Variant.init(i64, 4))).as(i64).?);
    try testing.expect(!(try Variant.init(bool, true).logicalAnd(Variant.init(bool, false))).as(bool).?);
    try testing.expect((try Variant.init(bool, false).logicalNot()).as(bool).?);
    try testing.expect(!(try Variant.nil.logicalAnd(Variant.init(bool, true))).as(bool).?);
    try testing.expect((try Variant.nil.logicalOr(Variant.init(i64, 5))).as(bool).?);
    try testing.expect((try Variant.init(i64, 0).logicalXor(Variant.init(f64, 1.5))).as(bool).?);
    try testing.expectEqual(@as(u64, 0), @backingInt(Variant.init(i64, 9).getObjectInstanceId()));
    const fake_obj_var: Variant = .{
        .tag = .object,
        .data = .{ .object = .{ .id = @fromBackingInt(@intCast(777)), .object = @ptrFromInt(0x1000) } },
    };
    try testing.expectEqual(@as(u64, 777), @backingInt(fake_obj_var.getObjectInstanceId()));
    try testing.expect(fake_obj_var.eql(fake_obj_var));
    try testing.expect(!fake_obj_var.notEql(fake_obj_var));
}

test "integer and floating-point Variant values preserve narrow values and return null when extraction is out of range" {
    const expect = std.testing.expect;
    inline for (.{ i8, u8, i16, u16, i32, u32, i64, u64 }) |T| {
        const max = std.math.maxInt(T);
        const v = Variant.init(T, max);
        try expect(v.tag == .int and v.as(T).? == max);
        if (@bitSizeOf(T) < 64) {
            try expect(Variant.init(i64, max + 1).as(T) == null);
            try expect(Variant.init(i64, std.math.minInt(T) - 1).as(T) == null);
        }
    }
    try expect(Variant.init(f32, 1.25).as(f64).? == 1.25);
    try expect(Variant.init(f64, 1.0e100).as(f32) == null);
}

const std = @import("std");
const Atomic = std.atomic.Value;
const Child = std.meta.Child;
const mem = std.mem;
const testing = std.testing;

const precision = @import("build_options").precision;

const c = @import("gdextension");

const gdzig = @import("gdzig");
const raw = &gdzig.raw;
const Aabb = gdzig.builtin.Aabb;
const Array = gdzig.builtin.Array;
const Basis = gdzig.builtin.Basis;
const Callable = gdzig.builtin.Callable;
const CallError = gdzig.CallError;
const CallResult = gdzig.class.ClassDb.CallResult;
const class = gdzig.class;
const Color = gdzig.builtin.Color;
const Dictionary = gdzig.builtin.Dictionary;
const NodePath = gdzig.builtin.NodePath;
const Object = gdzig.class.Object;
const PackedByteArray = gdzig.builtin.PackedByteArray;
const PackedColorArray = gdzig.builtin.PackedColorArray;
const PackedFloat32Array = gdzig.builtin.PackedFloat32Array;
const PackedFloat64Array = gdzig.builtin.PackedFloat64Array;
const PackedInt32Array = gdzig.builtin.PackedInt32Array;
const PackedInt64Array = gdzig.builtin.PackedInt64Array;
const PackedStringArray = gdzig.builtin.PackedStringArray;
const PackedVector2Array = gdzig.builtin.PackedVector2Array;
const PackedVector3Array = gdzig.builtin.PackedVector3Array;
const Plane = gdzig.builtin.Plane;
const Projection = gdzig.builtin.Projection;
const PropertyError = gdzig.PropertyError;
const Quaternion = gdzig.builtin.Quaternion;
const Rect2 = gdzig.builtin.Rect2;
const Rect2i = gdzig.builtin.Rect2i;
const RefCounted = gdzig.class.RefCounted;
const Rid = gdzig.builtin.Rid;
const Signal = gdzig.builtin.Signal;
const String = gdzig.builtin.String;
const StringName = gdzig.builtin.StringName;
const Transform2d = gdzig.builtin.Transform2d;
const Transform3d = gdzig.builtin.Transform3d;
const Vector2 = gdzig.builtin.Vector2;
const Vector2i = gdzig.builtin.Vector2i;
const Vector3 = gdzig.builtin.Vector3;
const Vector3i = gdzig.builtin.Vector3i;
const Vector4 = gdzig.builtin.Vector4;
const Vector4i = gdzig.builtin.Vector4i;

const property_hint = @import("../extension/property_hint.zig");

const slot = @import("../slot.zig");
const SlotType = slot.Type;

const tagged_union = @import("tagged_union.zig");
