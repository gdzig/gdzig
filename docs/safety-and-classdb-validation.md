# Safety levels and ClassDB validation

## Safety levels

The safety tiers are implemented in `src/safety.zig`. That module is not currently re-exported as `gdzig.safety`.

The level type in `src/safety.zig` has three values:

- `strict` enables every diagnostic, including reference-count checks and stale handle checks. Debug and ReleaseSafe use this level by default.
- `balanced` keeps the critical checks for null pointers, invalid instances, and out-of-range access. ReleaseFast and ReleaseSmall use this level by default.
- `disengaged` disables the optional runtime checks.

```zig
// From src/safety.zig:
_ = setGlobalLevel(.balanced);
_ = setThreadLevel(.strict);
```

A thread-local level overrides the global level. Pass `null` to `setThreadLevel` to clear the override.

## Validation before registration

`gdzig.extension.classdb_validation` checks a class graph before it is registered with ClassDB. The checks cover class and member names, inheritance order, duplicate members, and missing accessors.

```zig
const validation = gdzig.extension.classdb_validation;
var report = validation.validateBatch(16, classes);
if (!report.isValid()) {
    // Inspect report.slice() before registering the classes.
}
```

`validateBatch` returns a fixed-capacity report. `isValid` is false when the report contains an error. `hasKind` tests for one issue kind.

## Unified type mapping

`src/type_map.zig` describes scalars, enums, bit flags, unions, builtin wrappers, and object pointers with one canonical description. Binding metadata uses that description.

A non-null object pointer such as `*Node` is registered with argument metadata `object_is_required` on Godot 4.6 and later. Older engines fall back to `.none`. A nullable pointer such as `?*Node` stays nullable.
