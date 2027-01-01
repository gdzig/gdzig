# ClassDB validation before registration

`gdzig.extension.classdb_validation` checks a class graph before it is registered with ClassDB. The checks cover class and member names, inheritance order, duplicate members, and missing accessors.

```zig
const validation = gdzig.extension.classdb_validation;
var report = validation.validateBatch(16, classes);
if (!report.isValid()) {
    // Inspect report.slice() before registering the classes.
}
```

`validateBatch` returns a fixed-capacity report. `isValid` is false when the report contains an error. `hasKind` tests for one issue kind.
