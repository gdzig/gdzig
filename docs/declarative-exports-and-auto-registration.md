# Inspector Export Enhancements, Declarative Metadata, and One-Line Auto Registration

## 1. Background and goals

In the current GDZig extension registration system, defining a custom class with Inspector properties, groups, hints, methods, signals, enums/bit flags, and tagged unions usually requires dozens of lines of repetitive boilerplate in `register(r: *Registry)` (`createClass`, `addMethod`, `addProperty`, `createGroup`, `addSignal`, `addEnum`, `addFlags`, `addUnion`, and so on). The experience also had these gaps:

1. **Property group prefixes and ordering were incomplete**:
   - `Registry.Class(T)` only provided builder-based `createGroup(name)` / `createSubgroup(name)`. The implementation hard-coded an empty prefix `String.empty`, did not expose Godot's native `prefix` filtering and name stripping, and did not provide `addPropertyGroup(name, prefix)` / `addPropertySubgroup(name, prefix)` that can be interleaved in declaration order.
   - The old `Group.register()` / `Subgroup.register()` constructed a temporary `String.fromLatin1(...)` without calling `deinit()`, and `ungrouped_properties` and `groups` were stored separately, so mixed registration order did not match the declaration.
2. **Inspector `PropertyHint` construction was verbose and error-prone**:
   - Manually assembling Godot's `hint_string` conventions (for example `"-360,360,1,or_greater,exp,suffix:deg"`, `"Zero,One,Three:3"`, `"*.png,*.jpg"`) easily produced spelling, format, or type mismatches. Holding a `String` directly could not be constructed at compile time, and a missed destructor could leak.
3. **Registration was separated from the class definition, so field and method names were not declared nearby or checked together at compile time**:
   - Field names, method names, property hints, and groups were scattered outside the class struct, so renames could drift. Public bound methods had to be registered one by one with `addMethod`, which was easy to miss or to duplicate with getters/setters generated for properties.

The following features address these limitations while remaining fully backward compatible with the manual `createClass` + `add*` API:

- **Complete Inspector group/subgroup and prefix support**: add `addPropertyGroup(name, prefix)` and `addPropertySubgroup(name, prefix)` in `src/extension/class.zig` and `Registry.Class(T)`, register properties and group headers in declaration order, and remove temporary `String` leaks.
- **Provide type-safe, compile-time `PropertyHint` helpers**: add `src/extension/property_hint.zig`, covering numeric ranges/exponential sliders, resource types, file/directory paths, enums/bit flags, multiline text, colors without alpha, node path types, layer masks, and custom hints.
- **Implement zero-wrapper declarative export metadata and one-line auto registration**: add `src/extension/auto_register.zig`. Class fields stay native Zig types (also compatible with `Owned(T)` and `OnReady(T)`). A compile-time checked `pub const godot_exports` is written next to the class, and `r.autoRegister(MyClass, userdata, options)` or `c.autoRegister()` completes registration in one line.

---

## 2. Module split and file boundaries

To follow GDZig's existing convention of standalone core modules (the same pattern as `hot_reload.zig`, `owned.zig`, and `virtual_error.zig`), both new core modules keep zero external module dependencies (depending only on `std`). They can run pure Zig unit tests directly with `zig test`, and are then wired into the Godot runtime by `class.zig` and `Registry.zig`:

| File | Responsibility | Dependencies |
| --- | --- | --- |
| `src/extension/property_hint.zig` | Defines `HintKind`, `UsageFlags`, `Hint`, the compile-time `PropertyHint` helpers, type compatibility checks, and automatic inference | Pure Zig (`std` only), with unit tests |
| `src/extension/auto_register.zig` | Defines declarative metadata such as `Exports`, anonymous-struct normalization, compile-time checks (fields/methods/types/duplicate names), public method discovery, and the registration engine | Pure Zig (`std` + `property_hint.zig`), with unit tests |
| `src/extension/class.zig` | Adds the low-level `addPropertyGroup`, `addPropertySubgroup`, and `autoRegister` entry points, and constructs temporary UTF-8 `String` values that are released immediately with `deinit()` | Uses `gdzig.class.ClassDb` |
| `src/extension/Registry.zig` | Adds ordered `property_entries`, `addPropertyGroup` / `addPropertySubgroup`, `createGroupWithPrefix` / `createSubgroupWithPrefix`, getter/setter deduplication, `Property.CreateOptions.hint_spec`, and `autoRegister()` on `Class(T)`; adds `r.autoRegister(...)` and `r.createAutoClass(...)` on `Registry`, and exports `property_hint` / `Hint` / `Exports` / `auto_register` | Uses `class.zig`, `property_hint.zig`, and `auto_register.zig` |
| `test/auto_register/root.zig` | Integration tests against a real Godot 4.8 runtime, covering `ClassDB` reflection, group order and prefixes, PropertyHint, property reads and writes, automatic method discovery/exclusion, signals, enums/bit flags, tagged unions, mixing with the manual API, and zero leaks | Real Godot integration tests |

---

## 3. Inspector export improvements

### 3.1 `addPropertyGroup` and `addPropertySubgroup`

Godot's `ClassDB` stores ordinary properties, property group headers (`PROPERTY_USAGE_GROUP`), and subgroup headers (`PROPERTY_USAGE_SUBGROUP`) in one property list, in registration order. When a non-empty `prefix` is given, Godot places only later properties whose names start with `prefix` into that group, and hides the prefix in the Inspector. Passing empty strings `("", "")` explicitly closes the current group.

Design points:

1. **Low-level interface (`src/extension/class.zig`)**:
   - `pub fn addPropertyGroup(comptime T: type, name: []const u8, prefix: []const u8) void`
   - `pub fn addPropertySubgroup(comptime T: type, name: []const u8, prefix: []const u8) void`
   - Non-empty `name` / `prefix` values are converted to temporary Godot `String`s with `String.fromUtf8` (falling back to `String.fromLatin1`), passed to `ClassDb.registerPropertyGroup` / `ClassDb.registerPropertySubgroup`, and released immediately with `defer deinit()`. Unicode group names display correctly, and no string leaks.
2. **Ordered registration model (`src/extension/Registry.zig`)**:
   - `Class(T)` stores both ungrouped properties and groups in one ordered list `property_entries: ArrayListUnmanaged(PropertyEntry)`, where `PropertyEntry` is a tagged union:
     - `.property`: a single property;
     - `.group_header`: a group/subgroup header inserted by `addPropertyGroup` / `addPropertySubgroup` (the name and prefix are copied into `registry.arena`, so runtime-concatenated strings are supported and reclaimed automatically by `Registry.deinit()`);
     - `.group`: the backward-compatible scoped group object from `createGroup` / `createGroupWithPrefix`.
   - After `commit()` resolves and registers all methods and signals, it submits entries strictly in `property_entries` declaration order, so the relative positions of properties, groups, and subgroups match what the user wrote.
   - The existing `Group.register()` and `Subgroup.register()` are corrected to delegate to `class.addPropertyGroup` / `class.addPropertySubgroup`, fixing the earlier temporary `String` leak, and `createGroupWithPrefix` and `createSubgroupWithPrefix` are added.

### 3.2 `PropertyHint` helpers (`src/extension/property_hint.zig`)

Core types:

- **`HintKind`**: a non-exhaustive `enum(i32)` whose values match the Godot 4 `PropertyHint` ABI exactly (`none = 0`, `range = 1`, `@"enum" = 2`, and so on).
- **`UsageFlags`**: a `packed struct(u32)` with the same 32-bit layout as Godot `PropertyUsageFlags`, providing presets such as `.default`, `.none`, `.no_editor`, `.editor_only`, and `.read_only_default`, plus zero-cost bidirectional bit conversion through `toGodot(GodotUsageFlags)` / `fromGodot(flags)`.
- **`Hint`**: contains `kind: HintKind`, `hint_string: [:0]const u8`, and `skip_type_check: bool`. Every constructor is evaluated at compile time, performs no heap allocation, supports dot-syntax inference (for example `.hint = .range(0, 100, .{ .step = 0.5 })`), and provides `toGodotHint(gdzig.global.PropertyHint)` and `applyToPropertyInfo(...)` for compatibility with the existing `PropertyInfo` / `PropertyHint`.

Main constructors:

| Category | Constructors | Generated Godot `hint` / `hint_string` and compile-time checks |
| --- | --- | --- |
| Numeric sliders | `range(min, max, opts)`, `expRange(min, max, opts)` | `property_hint_range`, supporting `step`, `or_greater`, `or_less`, `exp`, `radians_as_degrees`, `degrees`, `prefer_slider`, `hide_control`, and `suffix`; compile-time checks for `min <= max`, `step > 0`, and numeric types |
| Easing and units | `expEasing(opts)`, `link(unit_suffix)`, `suffix(unit)` | `property_hint_exp_easing` / `property_hint_link` / `property_hint_none` (with `suffix:`) |
| Resources and nodes | `resourceType(spec)`, `nodeType(spec)`, `nodePathValidTypes(spec)` | Accepts a string, a string list/tuple, or a Zig class type (automatically normalizing `Node2d`/`Texture2d` to `Node2D`/`Texture2D`) |
| Files and directories | `file(filters)`, `filePath(filters)`, `globalFile(filters)`, `saveFile(filters)`, `globalSaveFile(filters)`, `dir()`, `globalDir()` | Accepts one string (`"*.png,*.jpg"`) or a slice/tuple (`&.{ "*.png", "*.jpg" }`) |
| Enums and bit flags | `enumHint(spec)`, `enumFrom(E)`, `enumSuggestion(spec)`, `flags(spec)`, `flagsFrom(F)` | A Zig `enum` automatically generates a Godot enum hint string with explicit values (for example `"idle,running:2,err:-1"`); a Zig `packed struct` generates a bit-flag string from `@bitOffsetOf` (skipping non-`bool` padding bits and handling non-contiguous bit offsets exactly) |
| Text and color | `multilineText()`, `multilineTextWith(opts)`, `placeholderText(text)`, `password()`, `expression()`, `localeId()`, `colorNoAlpha()` | Multiline text (optional `monospace`/`no_wrap`), placeholder, password, expression, locale id, and color without alpha |
| Layers and advanced hints | Seven layer masks such as `layers2dRender()`, `hideQuaternionEdit()`, `oneshot()`, `groupEnable(opts)`, `inputName(opts)`, `toolButton(text, icon)`, `arrayType(t)`, `dictionaryType(k, v)` | Common advanced Godot 4 Inspector controls |
| Custom escape hatch | `custom(kind, hint_string)`, `fromRaw(raw_hint, hint_string)` | Accepts any `HintKind`, an existing `gdzig.global.PropertyHint`, or a raw `i32`, and skips strict type checks |

### 3.3 Compatibility with existing `Property.CreateOptions`

`Registry.Property(T, name).CreateOptions` keeps the original `hint` and `hint_string` fields and adds:

- `hint_spec: ?property_hint.Hint = null`: when set, it is converted automatically to a Godot `PropertyHint`, passed to `ClassDb.registerProperty` in `doRegister()` through a temporary `String.fromUtf8`, and released immediately with `defer deinit()`;
- `class_name: ?[:0]const u8 = null`: optionally sets `PropertyInfo.class_name` (for object/resource properties);
- `CreateOptions.withHint(spec)`: a convenience constructor for manual calls such as `c.addProperty("speed", .withHint(.range(0, 100, .{})))`.

---

## 4. Declarative export metadata and one-line auto registration

### 4.1 Zero-wrapper field rule

Fields of a custom class struct stay native Zig types. User code always reads and writes `self.speed`, `self.health`, and `self.state` directly, without a `.value` wrapper:

- Native scalars, enums, bit flags, Godot builtins, tagged unions, and class pointers can be exported directly;
- A `gdzig.Owned(T)` field is unwrapped at compile time to its inner type for hint inference and type checks, and at runtime keeps the transparent read/write and safe destruction of `Owned(T)` in `method.zig`;
- `gdzig.OnReady(T)` fields can coexist freely with exported fields in the same struct, and auto registration does not interfere with their deferred `_ready` binding. If an `OnReady` / `base` / `Allocator` field is listed in `.properties`, compilation reports a clear `@compileError`.

### 4.2 Two declaration styles (typed + zero-import anonymous struct)

Metadata is declared next to the class with `pub const godot_exports`. Two fully equivalent styles are supported:

#### Style A: typed `Exports` (recommended, with full dot-syntax inference and IDE completion)

```zig
const Export = gdzig.extension.Registry.auto_register;

const Hero = struct {
    base: *gdzig.class.Node,
    speed: f64 = 200.0,
    health: i64 = 100,
    display_name: gdzig.Owned(gdzig.builtin.String) = .empty,
    marker: gdzig.OnReady(?*gdzig.class.Node) = .init("Marker"),
    mode: Mode = .idle,
    abilities: Abilities = .{},
    action: Action = .none,

    pub const godot_exports: Export.Exports = .{
        .properties = &.{
            .group("Movement", ""),
            .prop("speed", .{ .hint = .range(0, 1000, .{ .step = 1, .suffix = "px/s" }) }),
            .group("Combat", ""),
            .prop("health", .{ .hint = .range(0, 9999, .{ .step = 1 }) }),
            .subgroup("Status", ""),
            .field("mode"),
            .field("abilities"),
            .field("action"),
            .endGroup(),
            .prop("display_name", .{ .name = "hero_name", .hint = .placeholderText("Hero") }),
        },
        .signals = &.{HealthChanged},
        .enums = &.{Mode},
        .flags = &.{Abilities},
        .unions = &.{Action},
        .constants = &.{.named("MAX_LEVEL")},
        .methods = .{ .exclude = &.{"internalHelper"} },
    };
};
```

#### Style B: zero-import anonymous struct literal (supports string field shorthand)

```zig
pub const godot_exports = .{
    .properties = .{
        .{ .group = "Movement", .prefix = "" },
        .{ .field = "speed", .hint = Hint.range(0, 1000, .{ .step = 1 }) },
        "health",
    },
    .signals = .{ HealthChanged },
    .enums = .{ Mode },
    .flags = .{ Abilities },
    .unions = .{ Action },
    .constants = .{ "MAX_LEVEL" },
    .methods = .{ .exclude = .{ "internalHelper" } },
};
```

If a class does not declare `godot_exports`, calling `r.autoRegister(MyClass, userdata, options)` is still valid. In that case, eligible public bound methods are discovered and registered by default.

### 4.2.1 Default arguments and inspector buttons

Declare default arguments and inspector buttons in an extension class that implements `create` and `destroy`, and register the class with `Registry.autoRegister`. Clicking **Reset preview** calls `resetPreview` on the current object. Reading the button property only returns a `Callable`.

```zig
const Registry = gdzig.extension.Registry;
preview_count: i32 = 0,

pub const godot_exports: Registry.Exports = .{
    .properties = &.{
        .toolButton("resetPreview", .{ .text = "Reset preview", .icon = "Reload" }),
    },
    .methods = .{ .mode = .explicit, .include = &.{
        .withDefaults("addPreview", .{ 1, true }),
        .renamed("resetPreview", "reset_preview"),
    } },
};

pub fn addPreview(self: *@This(), count: i32, enabled: bool) void {
    if (enabled) self.preview_count += count;
}

pub fn resetPreview(self: *@This()) void {
    self.preview_count = 0;
}
```

`add_preview()` is equivalent to `add_preview(1, true)`, and `add_preview(3)` is equivalent to `add_preview(3, true)`. Default values are listed in declaration order and aligned to the final parameters; the instance receiver is not counted. To specify an alias and parameter names as well, replace the `.withDefaults` entry above with:

```zig
.{
    .decl_name = "addPreview",
    .name = "preview",
    .arg_names = &.{ "count", "enabled" },
    .defaults = Registry.auto_register.normalizeDefaults(.{true}),
},
```

In this case, only `enabled` can be omitted. Supported values are booleans, integers within Godot's signed integer range, enum values, finite floating-point numbers, UTF-8 text, and `null` for optional objects. Text is converted to `String`, `StringName`, or `NodePath` according to the parameter type. Types, argument counts, and numeric ranges are checked at compile time. Manually registered `default_arguments` still accept borrowed Variant pointers and cannot be combined with `defaults` on the same method.

A button target must be a public instance method that accepts only `*Self` or `*const Self` and returns `void` or an error union containing `void`. The icon is optional. Neither the label nor the icon name may contain a comma. The default property name is the final method name followed by `_button`, and can be overridden with `.name`. Anonymous declarations use `.tool_button` to specify the target method.

Buttons appear in the inspector group in which they are declared, are visible only in the editor, and are not serialized. Explicit mode automatically registers button targets, and multiple buttons with different property names can share an action. Button methods are responsible for managing undo and redo.

Run `zig build test-exports-unit` to check declarations and expected compilation errors. Run `zig build test-auto_register -Dgodot-path=<godot-path>` with bindings matching the engine precision to check ClassDB registration, GDScript calls, and button behavior.

### 4.3 Compile-time checks

`auto_register.zig` checks metadata strictly at compile time, so spelling or contract errors are located during compilation:

1. **Unknown configuration keys**: a misspelled key in an anonymous `godot_exports`, or in a single property/group/method configuration item, immediately raises `@compileError`.
2. **Field existence and exportability**: every Zig field referenced by `.properties` must pass `@hasField(T, field_name)`. Exporting `base`, `std.mem.Allocator`, or `OnReady(...)` fields is forbidden.
3. **Duplicate names**: exported Godot property names in one class must not repeat, and `signals`, `enums`, `flags`, and `unions` must not contain duplicate types.
4. **Type and hint compatibility**:
   - `.signals` members must be non-tuple structs; `.enums` must be `enum(i32)`; `.flags` must be `packed struct(u32)`; `.unions` must be tagged unions; declarations referenced by `.constants` must be integer types.
   - If a field does not specify `.hint` and `auto_hint = true` (the default), a Zig `enum` field infers `Hint.enumFrom`, and a `packed struct` bit-flag field infers `Hint.flagsFrom`.
   - Known hint kinds are checked against the static type (for example, using `range` on `bool`, or `colorNoAlpha` or `file` on `i64`, raises `@compileError` directly). `custom` / `fromRaw` remain the expert escape hatch.
5. **Custom accessors**: when `.getter` / `.setter` is specified, the corresponding declaration must exist on `T` and be a function. Disabling both getter and setter is forbidden. A computed property (without `.field`) must provide at least one explicit accessor.
6. **Method `include` / `exclude`**: every declaration name in the lists must exist on `T`, and `include` and `exclude` must not overlap.

### 4.4 Public bound-method discovery and deduplication

In `.methods.mode = .auto` (the default), `std.meta.declarations(T)` is walked (only `pub` declarations):

- **Automatically excluded**:
  1. Non-function declarations (constants, type aliases, `godot_exports`, and so on);
  2. Generic functions, `varargs` functions, functions with `comptime` / `anytype` parameters (including `hotReloadSave` / `hotReloadRestore`), and type constructors that return `type`;
  3. All functions whose names start with an underscore (`decl_name[0] == '_'`), covering every Godot virtual function and callback hook (`_enterTree`, `_exitTree`, `_ready`, `_process`, `_physicsProcess`, `_input`, `_unhandledInput`, `_notification`, `_set`, `_get`, `_getPropertyList`, `_validateProperty`, `_toString`, and so on), which are handled automatically by `UserClassVTable` and class callbacks in `class.zig`;
  4. Lifecycle and convention hooks: `create`, `destroy`, `recreate`, `init`, `deinit`, `hotReloadSave`, `hotReloadRestore`, `register`, `unregister`;
  5. Methods explicitly excluded by `.methods.exclude`.
- **Explicit control**:
  - `.methods.mode = .explicit`: register only methods in `.methods.include` (plus getters/setters required by exported properties);
  - `.methods.mode = .none`: do not auto-register extra methods (keep only getters/setters required by exported properties);
  - `.methods.exclude` is meaningful only in `.auto` mode; writing it in other modes is a compile error. Keys of an `include` struct item are `decl_name` and `name`;
  - `.methods.include`: can explicitly include specific methods (even underscore methods), and can customize the Godot method name with `.renamed(decl, godot_name)`.
- **Method name conversion and deduplication**:
  - When wired into `Registry.zig`, `common.godot_case.method` converts the Zig declaration name to a Godot `snake_case` method name and binds it directly through `Method(T).fromDecl`;
  - If a `pub fn` (for example `getHealth` / `setHealth`) is also referenced as a getter/setter by an exported property, both `Class(T).getOrCreateDeclMethod` and the `auto_register` compile-time plan deduplicate it, so the same Godot method name is registered only once in `ClassDB` and duplicate-registration warnings are avoided.

### 4.5 One-line registration and backward-compatible mixing

```zig
pub fn register(r: *gdzig.extension.Registry) void {
    // Option 1: the shortest one-line registration
    r.autoRegister(Hero, {}, .auto);

    // Option 2: obtain *Class(T) and mix freely with the manual API
    const mixed = r.createAutoClass(MixedNode, {}, .auto);
    mixed.addPropertyGroup("Manual Extra", "manual_");
    mixed.addProperty("manual_bonus", .withHint(.range(0, 50, .{ .step = 1 })));
    mixed.addMethod("manual_ping", .auto);
}
```

`c.autoRegister()` can also be called directly after an existing `const c = r.createClass(T, userdata, options);`. The signatures and semantics of the original `createClass` / `addClass` / `addProperty` / `createGroup` / `addMethod` / `addSignal` / `addEnum` / `addFlags` / `addUnion` / `addConst` remain 100% compatible.

---

## 5. Test and verification strategy

1. **Pure Zig unit tests (run directly with `zig test`)**:
   - `src/extension/property_hint.zig`: verify `HintKind` and exact `hint_string` output of all common constructors, inference of non-contiguous enums and sparse bit flags, `UsageFlags` bit layout and conversion, `applyToPropertyInfo`, and type-compatibility helpers.
   - `src/extension/auto_register.zig`: use a pure Zig mock registration recorder to verify both the typed `Exports` style and the anonymous `godot_exports` style, ordered interleaving of groups/subgroups, custom names, custom getters/setters, computed properties, coexistence of `Owned(T)` / `OnReady(T)`, automatic method discovery with exclude/include/rename, getter/setter deduplication, classes without `godot_exports`, and `toSnakeCase` conversion.
2. **Real Godot 4.8 integration tests (`test/auto_register/root.zig`)**:
   - Verify groups, subgroups, prefixes, order, and each property's `hint` / `hint_string` / `usage` in `ClassDb.classGetPropertyList`;
   - Verify that native fields, `Owned(String)`, `Owned(Array)`, enums, bit flags, tagged unions, custom-named fields, read-only properties, custom getters/setters, and computed properties read and write correctly through `Object.get` / `Object.set`;
   - Verify that `ClassDb.classHasMethod` includes public instance and static methods, excludes `create`, `destroy`, `init`, `deinit`, `_ready`, `_process`, `_notification`, `hotReloadSave`, and `.exclude` methods, and that `Object.call` actually invokes them;
   - Verify signal `connect` / `emit` / `disconnect`, and reflection queries of enums, bit flags, tagged unions, and standalone constants in `ClassDB`;
   - Verify that `OnReady` node fields work under `NOTIFICATION_READY` (without depending on `SceneTree`, so both the default `initialization` mode and `deferred` mode pass cleanly);
   - Verify mixing `c.autoRegister()` with manual `addPropertyGroup` / `addProperty` / `addMethod`, and zero ObjectDB / `RefCounted` / allocator leaks throughout.
