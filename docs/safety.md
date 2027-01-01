# Safety levels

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
