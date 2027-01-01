# Typed containers and HashMap export

`gdzig.TypedArray(T)` and `gdzig.TypedDictionary(K, V)` describe element types with Zig type parameters. Each value holds one native Godot container handle. Ordinary assignment copies the handle bits and does not increase the reference count. Call `copy` to hold the same container independently, and call `deinit` once for each owner.

## Read and write

```zig
const Prices = gdzig.TypedArray(i16);
const Stock = gdzig.TypedDictionary(u32, i16);

var prices = Prices.init();
defer prices.deinit();
if (!prices.append(18)) return error.ReadOnly;
const price = prices.get(0) orelse return error.InvalidPrice;

var stock = try Stock.tryInit();
defer stock.deinit();
if (!stock.set(42, price)) return error.InvalidStock;
const count = stock.get(42) orelse return error.MissingEntry;
_ = count;
```

- Arrays use `get`, `set`, `append`, and `size`. Dictionaries also provide `has` and `erase`.
- `get` returns `null` when the index is out of range, the key is missing, or the stored value cannot be decoded as `T`.
- A write to a read-only container returns `false`.
- `Prices.fromArray`, `Stock.fromDictionary`, and `variant.as(Prices)` check the engine type and then copy the handle. A type mismatch returns `null` and leaves the input container unchanged.
- `TypedDictionary` can set native type information starting with Godot 4.4. On an older engine, use `tryInit` and handle `error.UnsupportedEngine`. Godot 4.8 can call `init` directly.

## Export a HashMap

`try gdzig.exportHashMap(&map)` exports a standard `HashMap` or `HashMapUnmanaged` as an independent typed dictionary. It copies the entries and converts `[]const u8` text into an engine `String`. The caller releases the snapshot. The original map stays owned by Zig.

For managed maps whose keys and values are integers, floats, booleans, or enums, a script can write the whole dictionary back. `try gdzig.containers.replaceHashMap(&map, dict)` does the same from Zig. The conversion builds a temporary map and replaces the old map only after every entry succeeds. A range error, key conflict, or allocation failure leaves the original map unchanged.

Maps without an allocator, `StringHashMap` values that borrow text keys, and maps with other external ownership export a read-only snapshot.

## Declarative fields

```zig
prices: gdzig.TypedArray(i16),
stock: gdzig.TypedDictionary(u32, i16),
counts: std.AutoHashMap(u32, i16),

pub const godot_exports: gdzig.extension.Registry.Exports = .{
    .properties = &.{ .field("prices"), .field("stock"), .field("counts") },
};
```

Automatic registration and a manual `addProperty` can infer Inspector hints for typed containers. An explicit hint takes precedence.

See also [declarative exports](declarative-exports-and-auto-registration.md).
