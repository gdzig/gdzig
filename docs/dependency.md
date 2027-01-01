# Cross-extension dependencies

`gdzig.extension.dependency` lets an extension declare the classes, singletons, methods, and semantic-version range it needs from another extension, then check them during initialization.

```zig
const dependency = gdzig.extension.dependency;

const required = dependency.Requirement{
    .extension_name = "other_extension",
    .required_classes = &.{"OtherExtensionNode"},
    .required_singletons = &.{"OtherService"},
};
_ = required;
```

A failed check returns a structured report of missing items instead of crashing on a later lookup. Version requirements use `dependency.SemVer`.
