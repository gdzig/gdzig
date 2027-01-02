# HEAD

- **Unified type map**: `gdzig.type_map.describe(T)` reports the category, variant type, argument metadata and ptrcall slot kind of a Zig type at compile time. Method argument and return metadata is now derived from it.

- **Async coroutines and resource loading**:
  - Added typed async resource loading directly on `gdzig.async.Coroutine` (`gdzig.Coroutine` / `gdzig.Fiber`), returning an owned `gdzig.Ref(T)` with optional `type_hint`, `on_progress` callbacks, configurable `cache_mode` / `use_sub_threads` / polling clock / polling interval / timeout, clean cancellation unwinding, and leak-free `error.TypeMismatch` downcast handling.
  - Exported `LoadThreadedError`, `LoadThreadedOptions`, and `LoadThreadedProgressFn` from `gdzig.async` and top-level `gdzig`.
  - `gdzig.extension.fiber` uses a compact user-space Windows x64 ABI context switch preserving `xmm6..xmm15`, `MXCSR`/`FCW`, callee-saved GPRs, and Windows TEB stack bounds without `CreateFiber`/`SwitchToFiber` overhead, and `gdzig.async` eliminates per-yield `WaitSpec` stack copies and unnecessary bitmask updates.
  - **Breaking — async wait errors**: A wait that cannot be armed returns its own error from the coroutine (`InvalidWaitDuration`, `InvalidSignalSource`, `SignalConnectionFailed`, `InvalidFuture`, `EmptyGroup`, `TooManyChildren`, `TooManySignalArgs`) instead of `error.Cancelled`. A state-machine step logs a warning and fails. NaN durations, empty `waitAny` and more than 16 signal arguments are rejected rather than accepted or truncated. `async.all`/`any`/`timeout`/`allChecked`/`anyChecked`, `signalArgsTruncated` and `error.UnsupportedFiberPlatform` are removed; use `waitAll`/`waitAny`/`waitTimeout`.

- **Declarative exports and objects**:
  - **Default arguments and inspector buttons**: Declarative methods accept trailing default values through `.defaults` or `.withDefaults(...)`. Editor-only inspector buttons can be declared with `.toolButton(...)` or anonymous `.tool_button` entries; each button exposes a `Callable` bound to the current instance.
  - **Declarative `gdzig.Ref(T)` property export**: Extension classes using `gdzig.Ref(T)` (for `Resource` / `RefCounted` subclasses) participate in declarative `godot_exports` auto-registration with automatic `Hint.resourceType` / `class_name` inference, safe reference-counted getter/setter wrappers, and compile-time rejection of non-`RefCounted` targets.
  - **Parameter names for exported methods**: `.methods` include entries accept `arg_names`, and `.withArgs("takeDamage", &.{"amount"})` is the shorthand. ClassDB then reports those names, so the editor's method lists and signal connection dialog show them. The list must match the exported argument count (a mismatch is a compile error). Methods without it keep Godot's `_unnamed_argN` placeholders.
  - **Breaking — stricter export metadata**: `.methods` no longer accepts `.auto = bool`, a bare bool, or `.decl` in `include` entries (use `.mode` and `.decl_name`), and `.exclude` requires `.mode = .auto`. `Hint.range` rejects non-finite values, and list-form enum, suggestion and flag hints reject empty lists, empty items and items containing `,`.
  - **`gdzig.class.instanceFromId(T, id)`**: typed lookup of a live object by instance id.

- **Inline math and `Variant` operations**:
  - `pkg/bindgen` emits `inline fn` pure-Zig implementations directly for POD `copy` and value-conversion constructors (`Basis.fromQuaternion`, `Vector*`/`Rect2*` int/float conversions, `Color.initRGB`/`fromColorAlpha`, `Plane` constructors), operators and hot methods on `Vector2/2i/3/3i/4/4i`, `Color`, `Quaternion`, `Basis`, `Transform2d`, `Transform3d`, `Rect2/2i`, `Aabb`, `Plane`, `StringName.eql`/`notEql`, and 40+ `gdzig.math.*` scalar helpers—eliminating cross-DLL `variantGetPtr*` calls and lazy `var *_ptr` caches while preserving Godot 4.8 C++ semantics across both `single` (`f32`) and `double` (`f64`) precision builds.
  - Uses explicit `@Vector(4, ...)` SIMD in both single- and double-precision builds for `Vector4`, `Vector4i`, `Color`, `Quaternion` (including 4-wide Hamilton multiplication), and `Projection` (`fromTransform3d`, `mulVector4`, `mul`, `eql`/`notEql`, `flippedY`, `jitterOffseted`, `isOrthogonal`, `determinant`), preserving Godot 4.8 C++ NaN and assert-free `CLAMP` semantics.
  - Inlined spatial, transform, quaternion, color, and vector methods/operators in `pkg/bindgen/inline_math.zig` across `single` and `double` precision builds: `Aabb` (`hasSurface`, `intersects`, `encloses`, `intersection`, `merge`, `expand`, `grow`, `getSupport`, `getEndpoint`, `getLongestAxisIndex`, `getShortestAxisIndex`, `mulTransform3d`), `Transform3d` (`initXAxisYAxisZAxisOrigin`, `fromProjection`, `mulAabb`), `Rect2`/`Rect2i` (`intersects`, `encloses`, `intersection`, `merge`, `expand`, `grow`, `growSide`, `growIndividual`, `getSupport`, `mulTransform2d`), `Transform2d` (`initRotationPosition`, `getRotation`, `getScale`, `rotated`, `rotatedLocal`, `mulRect2`), `Quaternion` (`initAxisAngle`, `@Vector(4)` SIMD `slerp`, `angleTo`), `Color` (`@Vector(4, f32)` SIMD `clamp`/`blend`, `fromRgba8`), and `Vector2/3/4` (`minf`/`maxf`, `minAxisIndex`/`maxAxisIndex`, `limitLength`, `bounce`/`reflect`, `fromAngle`, `inverse`, `sign`, inverse-transform `mul*`).
  - Also implements `Basis` (`initAxisAngle`, `orthonormalized`, `rotated`, `getScale`, `isOrthonormal`, `getRotationQuaternion`), `Quaternion` (`fromBasis`, `slerpni`, `getAxis`, `getAngle`), `Transform3d` (`orthonormalized`, `rotated`, `rotatedLocal`, `mulPlane`), `Plane` (`initPoint1Point2Point3`, `hasPoint`, `mulTransform3d`), `Aabb` (`intersectsPlane`, `getLongestAxis`/`Size`, `getShortestAxis`/`Size`), `Vector3` (`rotated`, `angleTo`, `signedAngleTo`, `outer`), `Vector2` (`angleTo`, `angleToPoint`), and `Color` (`srgbToLinear`, `linearToSrgb`) in both single- and double-precision builds.
  - `gdzig.builtin.Variant` evaluates inline POD comparison, arithmetic, bitwise, logical, `StringName` equality, and `getObjectInstanceId()` directly in Zig.

- **Batched SIMD (`gdzig.simd`)**:
  - Provides zero-allocation SoA (8-wide `f32` / 4-wide `f64`) and 4-channel SIMD batch operations over slices and `PackedVector3Array` / `PackedColorArray` / `PackedVector4Array` (`transformPoints3d`, `transformDirections3d`, `rotateVectors3d`, `addVec3`/`subVec3`/`scaleVec3`/`scaleAddVec3`/`lerpVec3`, `normalizeVec3`, `dotVec3`, `computeAabb3d`, `lerpColor`/`mulColor`, `addVec4`/`lerpVec4`, `transformVec4Projection`).
  - Supports 2D operations (`transformPoints2d`, `transformDirections2d`, `addVec2`/`subVec2`/`scaleVec2`/`scaleAddVec2`/`lerpVec2`, `normalizeVec2`, `dotVec2`, `computeRect2` + `PackedVector2Array` wrappers), 16-wide SIMD for `f32` / `PackedFloat32Array` (`sumF32`, `minMaxF32`, `scaleAddF32`, `lerpF32`, `clampF32`), and 2x `@Vector(8, Real)` unrolled `addVec4`/`lerpVec4` & 4x unrolled `transformVec4Projection`.
  - Provides SoA SIMD batch 3D spatial culling (`intersectAabbs3d`, `cullAabbsByPlanes`) and quaternion batch helpers (`normalizeQuat`, `nlerpQuat`) in `src/simd.zig`, with single/double precision unit tests and ReleaseFast microbenchmarks.
  - `simd.dotVec3` computes its scalar tail in `Real` precision, consistent with the precision used by its SIMD loop.

- **Strings, caching, and hot reload**:
  - `gdzig.builtin.String` uses SIMD/wide-store UTF-32 -> UTF-8 encoding for both ASCII and 3-byte BMP/CJK runs and unifies `toUtf8Alloc` on the shared encoder.
  - The UTF-32 to UTF-8 encoder includes 16-wide BMP/CJK length scanning, pure-SIMD `@Vector` 8-wide and 4-wide BMP3 packing, and 4-wide ASCII fast paths. `toUtf8Alloc` has a single-pass stack-buffered fast path for strings up to 256 codepoints.
  - **Atomic caches for hot lookups**: `StringName` comptime literals, Variant type constructors and custom extension class tags are cached with atomic loads and stores.
  - Added fast paths to `hot_reload.DestroyGuard` and `PredeleteTracker`, and added pure-Zig microbenchmarks (`zig build bench`).

- **Memory management and correctness fixes**:
  - Fixed `Object.emit` / `Object.emitAlloc` Variant refcount/heap leaks by borrowing non-allocating signal fields with `Variant.wrap`. Applied the same zero-copy borrow in `tagged_union.encode`. Fixed `Callable.fromClosure` mistakenly calling `deinit()` on an interned comptime `StringName`.
  - Fixes compilation of `Variant.getObjectInstanceId()`.
  - **Fixed ptrcall builtin return leaks**: A bound method returning a builtin releases the value already held in the `ptrcall` return slot before writing its result, and destroys the returned builtin when the caller discards it (`ret == null`).

- **Zig compatibility**: Zig 0.17.1 remains supported. Builds also track Zig master on a best-effort basis. The example uses `b.getInstallStep()` rather than `b.default_step` so it works on both.
- **Vendored GDExtension bindings**: Normal builds no longer need translate-c or Codeberg. Godot declarations in `gdzig.c` keep their names. Incidental C system typedefs, target macros and translator helpers are no longer exported. Use Zig types such as `usize` for `size_t` and `isize` for `ptrdiff_t`, `@import("builtin").target` for target information, or your own C bindings for platform APIs. See `vendor/README.md` for regeneration.

- **Godot 4.8**: Bindings now come from the Godot 4.8 API, with 33 new classes and about 180 new methods on existing classes. Extensions still run on Godot 4.6 and 4.7, where the new classes and methods are not available. Native CI runs the full suite on 4.6.3, 4.7.2 and 4.8. What to change in your code:
  - `Image.compress` and `Image.compressFromChannels` take `.profile` instead of `.astc_format`. They did not compile before this release. On Godot 4.6 and 4.7, `.compress_profile_max_compression` gives 8x8 blocks and every other profile gives 4x4.
  - **Breaking**: `DisplayServer.getDisplayCutouts`, `DisplayServer.getDisplaySafeArea`, `Skeleton3d.resetBonePose` and `Skeleton3d.resetBonePoses` have a new optional argument. Add `.{}` to existing calls. Godot 4.6 and 4.7 ignore the new argument.
  - **Breaking**: `GdScriptTextDocument` loses `codeLens`, `colorPresentation` and `foldingRange`, which Godot removed.
  - **Breaking**: `ScriptEditor` extends `EditorDock` instead of `PanelContainer`. Do not call `EditorDock` methods on it on Godot 4.6 or 4.7.
  - **Breaking**: The `orientation` field of `DisplayServer.OrientationChanged` is a `DisplayServer.SensorOrientation` instead of an `i64`.
  - Godot 4.8 rejects a method, property, signal or constant that has the same name as another member of the class or of a parent class. Rename the member in your extension class.
  - Godot 4.8 rejects new members on a class once a child class is registered. `Registry` already registers in the right order. If you call `ClassDb` directly, register all members of the parent class first.
  - If you implement `TextServerExtension`, the `Glyph` struct that Godot reads has a new last field, `int span_index = -1`. Godot 4.6 and 4.7 still use the old struct.
  - `AudioEffectInstance._process` and `MovieWriter._writeFrame` have more specific pointer types in Godot's API. Existing hooks work without changes.

- **Fixed methods that use an enum with an acronym in its name**: 84 methods did not compile, because their signatures used Godot's spelling of the enum (`Viewport.MSAA`) instead of the declared name (`Viewport.Msaa`). Examples are `Viewport.setMsaa2d`, `Environment.setBackground` and `Image.compress`.

- **Breaking: one source for the vendored Godot files**: Godot now exports both the API and `gdextension_interface.h`, so the `godot_cpp` dependency and the `-Dregenerate-interface` build option are gone. Six function types in `gdzig.c` change to Godot's own spelling, such as `GDExtensionInterfacePlaceHolderScriptInstanceCreate`. See `vendor/README.md` for the update steps.

- **Fixed `Callable.bind` and `gdzig.general.str` crashes**: Both now read the native value Godot returns. Before, every call panicked with `attempt to use null value`.
- **Builtin vararg methods accept `Variant` arguments**: `Callable.bind`, `call`, `callDeferred`, `rpc`, `rpcId` and `Signal.emit` take a `Variant` as is. The caller still owns it.
- **Fixed crashes after an extension reload**: The entry point now creates a new registry on every load, so the editor can unload and load a `reloadable` extension again. Instance bindings no longer live in global memory pools that were freed on exit. On Godot 4.6 and later, an object that survives a reload also drops its old destroy binding, so `destroy()` works on it afterwards. `PropertyListInstanceBinding.cleanup()` and `DestroyInstanceBinding.cleanup()` are gone. A custom entry point must drop those calls and create its registry inside the entry point, before it registers classes.

- **Fixed custom resource leaks on Godot 4.7+**: A 4.6 minimum now allows newer class registration and optional interfaces when the engine supports them. Generated method layouts still target the minimum.
  - **Breaking**: `gdzig.api_version` is now a read-only pointer to the running engine version, not a compile-time minimum. Replace `gdzig.api_version.gte(required)` with `gdzig.apiAvailability(required) != .unavailable`. Requirements covered by the minimum fold to `.guaranteed`. Other checks return `.available` or `.unavailable` at runtime.

- **Measured GDExtension interface availability**: Compatibility metadata now records, per method table, the interface names each target release's own `gdextension_interface.h` lacks, plus a digest of the vendored header's sorted `@name` entries. The generated dispatch table probes `get_godot_version` once and gates every optional interface on the first measured release that provides it, so the three 4.7-only interfaces are requested on 4.7.x and skipped on 4.6.x (176 requests on 4.6.3, 179 on 4.7.2). Header `@since` tags are cross-checked against the measured window, and stale, dangling or contradictory evidence fails with named build errors. Verified 4.1 interfaces stay unconditional.

- **Fixed `_validateProperty` on extension classes**: Classes that declare the `_validateProperty` hook now compile. The hook signature is unchanged.

- **Custom extension class names**: `Registry.addClass` and `Registry.createClass` accept `.name` in their options to override the ClassDB name. This supports types whose Zig name is not stable, such as types returned from generic factory functions. The name is used for the class, its members, base classes, instance bindings, and downcasts.

- **Godot 4.6 runtime compatibility**: Bindings try the primary method hash, then compatibility hashes in API order. `Object.isClass`, `RichTextLabel.addImage`, and `RichTextLabel.updateImage` use runtime-selected marshaling for the changed 4.6 signatures. On 4.6, image dimensions truncate to integers and `.image_unit_em` maps to percent. `alt_text` is retained on both runtimes. `OptimizedTranslation.generate` returns initialized `false` on 4.6 (where the native method returns void), while still generating translations. Native CI runs the full suite on 4.6.3 and 4.7.2. The virtuals `OpenXRExtensionWrapper._on_register_metadata` and `PhysicsServer2DExtension._body_set_shape_as_one_way_collision` remain 4.7-only.

- **Fixed custom Resource refcounts on Godot 4.7+**: RefCounted/Resource extension classes now register Godot 4.7's `create_instance3` callback and return a Godot-owned reference when instantiated through ClassDB/GDScript, preventing the extra starting refcount and ObjectDB leaks when script references are dropped. Godot 4.4–4.6 remain supported through the deprecated `create_instance2` path, but this leak fix depends on the 4.7 ownership contract.
- **Breaking — type-selected scalar math**: The 62 fixed-arity `gdzig.math` helpers with scalar float/integer results now require a leading result type. Float-returning helpers accept `f32` or `f64` (for example, `gdzig.math.lerpAngle(f32, from, to, weight)`); integer-returning helpers accept `i32` or `i64` (for example, `gdzig.math.clampi(i32, value, min, max)`). Inputs are converted to Godot's `f64`/`i64` utility-function ABI and results are returned with the selected type. Existing untyped calls must add `f64` or `i64` to preserve their previous result type.
- **Updated dependencies**: Zig 0.14.1 and Godot 4.4 support
- **Fully commented bindgens**: All generated bindings include complete documentation from Godot's API for convenient ZLS hover docs
  - Comprehensive reference docs are also now available at https://gdzig.github.io/gdzig/
- **Eliminated `usingnamespace`**: Generated explicit methods for parent class functionality
  - Uses compile-time reflection to generate proper method forwarding
  - Cleaner namespace without implicit imports
- **Explicit casting system**: Replaced `anytype` polymorphism with explicit cast helpers
  - `godot.meta.upcast(T, value)` for safe upcasting to parent types
  - `godot.meta.downcast(T, value)` for checked downcasting to child types
  - Generated `T.upcast(value)` and `T.downcast(value)` helper methods on engine classes
  - No more implicit casting or `anytype` parameters
- **Type-safe enums and flags**: Generated proper Zig enum types and packed structs instead of integer constants
  - `Error.ok` instead of `OK` constant
  - `MouseButton.mouse_button_left` instead of `MOUSE_BUTTON_LEFT`
  - `KeyModifierMask{ .key_mask_shift = true }` instead of bitmask integers
- **Consistent camelCase naming**: Methods now follow Zig conventions (`setPosition` instead of `set_position`)
  - Virtual methods now follow the `_prefixedSnakeCase` convention.
- **Direct field access on builtin types**: Access fields directly instead of through methods
  - `color.r`, `color.g`, `color.b`, `color.a` instead of getter methods
  - `vector.x`, `vector.y`, `vector.z` for direct component access
- **Operator methods on builtin types**: Mathematical operations exposed as methods
  - `Vector2.add()`, `Vector2.subtract()`, `Vector2.multiply()` etc.
  - Consistent API across all vector and mathematical types
- **Opaque engine classes**: Engine classes are now opaque types making pointer semantics clear
  - `base: *Node` instead of `base: Node`
  - Clearer distinction between value types (builtins) and reference types (engine classes)
- **Modular namespace organization**: Classes, builtins, and globals are now organized into logical submodules
  - `godot.class.*` - All Godot classes (Node, Control, etc.)
  - `godot.builtin.*` - Core types (String, Vector2/3/4, Array, Dictionary, Color)
  - `godot.global.*` - Global enumerations and constants
  - `godot.general.*`, `godot.math.*`, `godot.random.*` - Utility functions
- **Better error messages**: Improved compile-time diagnostics with `godot.debug` assertions
- **Type introspection**: `godot.meta` module provides runtime type hierarchy inspection
- **Flexible header options**: Choose between generated, vendored, or custom headers
- **Improved bindgen**: Completely rewritten and more robust code generation that allowed us to implement all of the above
- **Fixed varcall return ownership**: A bound method returning a builtin (`Array`, `Dictionary`, `String`, etc.) now transfers ownership to the caller on both the `ptrcall` and `varcall` entry points; previously `varcall` copied the value into a `Variant` and leaked the callee's local
  - **Breaking**: if your method returned a *borrowed* builtin (one whose handle you kept and reused), that call was only correct on `varcall` before — it is now a double-free. Return a fresh copy instead of a borrowed handle
  - Full return contract: builtin returns are moved/adopted by the caller on both paths; `*RefCounted` object returns are borrowed on both paths (`Variant`/`varcall` and `ptrcall` both take their own reference for the caller, so the callee's is untouched)
- **Fixed varcall argument ownership**: builtin arguments (`Array`, `Dictionary`, `String`, etc.) are borrowed for the duration of a registered method call; gdzig releases the temporary value after the method returns
  - Do not call `deinit()` on an incoming method parameter
  - To mutate or retain an incoming builtin argument, use `.copy()` to create an owned local value and call `deinit()` on that copy when done
