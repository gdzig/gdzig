# Vendored Godot API inputs

The default build uses two checked-in files. Godot exports both of them:

- `extension_api.json` is the extension API, with documentation.
- `gdextension_interface.h` is the GDExtension interface header.

These files keep normal builds independent of the local Godot version. Do not edit
them by hand. Export both from the same Godot release, so that they always match.

## Update to a new Godot release

1. Change the Godot version in `mise.toml`, then install it:

   ```sh
   mise install
   mise lock
   ```

2. Export the API and the header:

   ```sh
   (cd vendor && mise exec -- godot --headless --dump-extension-api-with-docs --dump-gdextension-interface)
   ```

3. Regenerate the compatibility metadata. `all` means every release already in the
   metadata, plus the release you exported:

   ```sh
   mise exec -- zig build update-compat-metadata -Dold=all
   ```

   This step downloads the older releases. If it cannot find one, update the
   `godot_versions` package, then run the step again:

   ```sh
   mise exec -- zig fetch --save=godot_versions git+https://github.com/gdzig/godot-versions.git
   ```

4. List the methods that need an adapter for older releases:

   ```sh
   mise exec -- zig build compat-metadata -Dold=all
   jq -r '.comparison.overrides[] | select(.layout == "incompatible" or .layout == "return_added") | "\(.owner).\(.method)"' zig-out/compat/reports/*.json | sort -u
   ```

   Write an adapter for each method that does not have one yet. See the
   [layout audit](../docs/runtime-compatibility-hashes.md). Without an adapter, a
   call to the method panics on the older releases.

5. Run the tests on the new release, and on each older release that CI covers:

   ```sh
   mise exec -- zig build test
   mise exec -- zig build test -Dgodot-path=/path/to/older/godot
   ```

   CI also runs them with each `-Dgodot_compatibility_minimum`.

   If the release adds interface functions, the tests that list them fail. Update
   the counts in `src/gdzig.mixin.zig` and the lists in
   `pkg/bindgen/testdata/dispatch_gates/`.

6. Add the release to `.github/workflows/test.yml`, `README.md`, `CLAUDE.md` and
   `CHANGELOG.md`.
