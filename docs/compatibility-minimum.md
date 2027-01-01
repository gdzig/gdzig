# Godot compatibility minimum

Bindings always come from the single current vendored API snapshot. By default,
`gdzig.api_version` is populated with the actual engine version at initialization,
and generated methods try the current hash before compatibility hashes.

## Select a compile-time floor

```sh
zig build -Dgodot_compatibility_minimum=4.6
zig build test -Dgodot_compatibility_minimum=4.6 -Dgodot-path=/absolute/path/to/godot
```

The example accepts the same build option and forwards it to its gdzig dependency.
Downstream builds pass `.godot_compatibility_minimum = "4.6"` in the options to
`b.dependency("gdzig", ...)`.

The grammar is `major.minor[.patch]`. A missing patch means zero, not the latest
patch release. Measured targets in `pkg/bindgen/generated/compatibility.zon` are
used directly without downloading historical engines or running metadata tools.
There is no separate handwritten allowlist.

An uncached minimum downloads that exact stable Godot release through the
`godot-versions` catalog, extracts its API, and appends its measured records to a
build-cache manifest. The vendored manifest is not changed. This path requires
network access. The release must exist in the catalog and cannot be newer than
the current vendored snapshot. Prerelease and malformed values are rejected.
Measuring an older release does not provide missing layout adapters: an
unshimmed method can still fail when it is called.

The build passes the normalized floor to bindgen as
`--godot-compatibility-minimum=4.6.0` and the selected manifest as
`--compatibility=/path/to/compatibility.zon`. Direct bindgen callers can supply
an external manifest with that option. Without it, bindgen uses the vendored
manifest configured when its executable was built. Long options use `=`,
alongside the other required named options.

## Version and binding behavior

`gdzig.api_version` is a read-only pointer to `gdzig.engine_version`. Both
report the actual engine after initialization, even when it is newer than the
vendored snapshot. Read fields with `gdzig.api_version.major` or copy the value
with `gdzig.api_version.*`. Do not assign through the pointer.

For feature checks, replace `gdzig.api_version.gte(.@"4.7")` with
`gdzig.apiAvailability(.@"4.7") != .unavailable` to keep compile-time folding.
The argument must be known at compile time. The result is an `ApiAvailability`:

- `.guaranteed`: the build minimum covers the requirement. Zig resolves this at compile time.
- `.available`: the running engine meets a requirement not guaranteed by the build.
- `.unavailable`: the running engine is too old.

With a 4.6 minimum, checking 4.6 always gives `.guaranteed`. Checking 4.7 gives
`.unavailable` on 4.6.3 and `.available` on 4.7.2. Without a minimum, only the
last two outcomes are possible. Direct comparisons of `api_version` still work
at runtime, not in a `comptime` block.

```zig
const actual = gdzig.engine_version;
std.debug.print("Godot {d}.{d}.{d}\n", .{ actual.major, actual.minor, actual.patch });
```

Optional GDExtension interfaces are gated by measured availability, not by the
header's `@since` tag. Each measured target records the interface names its own
`gdextension_interface.h` lacks, as a per-table delta in the manifest.

In a default build, the generated dispatch table probes `get_godot_version` once
at load time and requests an optional interface only when the running engine is
at least the first measured release that provides it. The generated comparison is
a full version check, including the patch component, so a future patch release
can add an interface without widening an earlier gate.

Interfaces guaranteed by a minimum load unconditionally. For every other
optional interface, gdzig reuses the startup probe. With a 4.6 minimum on
Godot 4.6.3 it skips all three 4.7 interfaces and uses `registerClass4`. The
same binary on 4.7 or newer loads them and uses `registerClass6`, so custom
resources start with one reference. A 4.7 minimum on 4.6.3 rejects the engine
before resolving any dispatch entry.

Because the measured window starts at the oldest cached target, an optional
interface that exists in the current header and in the oldest target is gated at
that oldest target. In a default build, optional interfaces introduced in 4.2
through 4.5 are therefore requested from 4.6.0 onward and not on 4.2 through 4.5
engines. Selecting an older floor adds that release as a measured target and
tightens the interfaces available at the floor.

Interfaces whose verified `@since` tag is 4.1 are present in every measured target
and remain unconditional. They are loaded through `getProcAddress(...).?`, so a
non-nullable field cannot be null on a Godot 4.1 or newer engine for the verified
header. A tag that contradicts the measured interval fails the build with
`InterfaceAvailabilityDisagreement`, and a missing or malformed tag fails with
`InvalidInterfaceSinceTag`.

Unlike feature checks, generated class and builtin methods in minimum builds
still use one binding selected for the floor, with no compatibility
probe loop. ABI-compatible legacy hashes come from the measured target's table.
Methods with no override retain the current API hash, including APIs that did
not exist in the older engine. The option does not filter the API or fabricate
older implementations. Calling a newer-only method on an older engine remains
unsupported.

Incompatible and return-added layouts are handled by generated version dispatch,
not by replacing the modern method's hash. The compile-time floor selects a
private conversion adapter that calls a typed legacy binding. Above the legacy
range, the generated branch and binding are omitted. This preserves the Object,
RichTextLabel and OptimizedTranslation marshaling contracts.

Both the normal extension entrypoint and the IPC test entrypoint query the
actual engine once. If it is older than the floor, initialization returns failure
before registration, initialization callbacks or IPC startup. A diagnostic names
the required and actual numeric versions. Matching and newer engines are accepted.
For example, a 4.6 floor accepts Godot 4.7, while a 4.7 floor rejects Godot 4.6.
Godot may exit successfully despite rejecting an extension, so an exit code alone
is not proof of successful initialization.

## Audited snapshot and maintenance

Minimum selection requires the current API header and raw checksum to match the
manifest's current provenance. A changed snapshot fails with
`StaleCompatibilitySnapshot` and a regeneration diagnostic. Default runtime
selection keeps its existing streaming parse path.

The manifest also pins the current header's interface evidence.
`current_interfaces_sha256` is the SHA-256 of the vendored header's sorted `@name`
entries, one per line, with a trailing newline. The `interfaces` array stores one
delta per method table, listing the interface names that table's release header
lacks. Because the digest covers the header itself, a header-only change that does
not touch `extension_api.json` still invalidates the metadata.

Bindgen compares the parsed header against the manifest on every build, with or
without a compatibility minimum, and fails with `StaleCompatibilityInterfaces` and
a regeneration hint when they differ. Interface evidence that is missing,
duplicated, unsorted, dangling or non-monotonic fails with
`UnresolvedInterfaceEvidence`, `InvalidInterfaceEvidence` or
`NonMonotonicInterfaceEvidence`, and an append whose current digest does not match
the extracted header fails with `InterfaceSnapshotMismatch`.

To move gdzig to a new Godot release, follow [the update steps](../vendor/README.md).

Use the optional maintenance steps to extract and compare historical APIs. `all`
means every release in the manifest, plus the vendored release:

```sh
zig build compat-metadata -Dold=all
zig build check-compat-metadata -Dold=all
zig build update-compat-metadata -Dold=all
```

The preview and per-release reports are installed under `zig-out/compat/`.
Maintenance is separate from ordinary builds and uses the lazy historical-header
dependency only when requested. Review the reports and ABI declarations before
adopting changed metadata. See [the layout audit](runtime-compatibility-hashes.md)
for missing and stale shim diagnostics.
