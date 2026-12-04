# Toolchain: version pin, Dyad upgrades, dependencies, CI

## Version pin

`DYAD_STUDIO_VERSION` in `mise.toml` is the one line that pins the toolchain. It names the Dyad
Studio release (the VSIX on Open VSX) whose compiler generates `generated/`. The Studio and kernel
versions differ: CI installs the Julia build of the kernel that compiler reports, and
`scripts/check-generated` requires `[dyad] kernel` in `Project.toml` to match it.

## Upgrading Dyad

Upgrade only through the Dyad Studio extension, in a PR of its own:

1. Let the extension migrate the project, including the kernel channel in
   `.vscode/settings.json`.
2. Set `DYAD_STUDIO_VERSION` to the installed Studio version.
3. Regenerate `generated/` with `mise run compile`.
4. Regenerate the `dyad-cli` skill with `node "$DYAD_CLI" install skills --project .`.
5. Commit all of it together.

Done when `mise run check` passes; it fails while the pin, `Project.toml` and `generated/`
disagree. Then recheck the redeclaration rule in `docs/agents/examples.md`: Dyad 3.5
ignores a redeclaration written at a declaration site. Work through `docs/agents/stdlib-upgrades.md`
for the library parts the new standard library replaces.

## Dependencies

The Dyad build bundles the Dyad standard libraries in its system image, so they need no registry and
no precompiling. Every other dependency is in General, except `DiscreteComponents` (with its
`SynchJulia` and `SynchToolkit`), which only DyadRegistry serves: it supplies the clocks, samplers
and holds of clocked components, and the public Dyad build does not bundle it. DyadRegistry is
private, so installing it takes a JuliaHub token.

CI gets the token from the repository secret `JULIAHUB_AUTH_TOML`: the whole `auth.toml` a JuliaHub
sign-in writes (access, id and refresh tokens and their expiry), for a long-lived token that a
JuliaHub admin issues and renews. `setup-dyad` writes it to
`~/.julia/servers/juliahub.com/auth.toml`, points `JULIA_PKG_SERVER` at `https://juliahub.com`, and
adds General and DyadRegistry (uuid `07e6f81e-a02a-4ea6-9289-c3820c24b8ed`) before
`Pkg.instantiate`. Pkg renews an expired access token with the refresh token, so CI breaks when the
refresh token expires or is revoked: every CI and nightly run then fails at "Add General and
DyadRegistry" with an error naming the secret; ask a JuliaHub admin for a new token and replace the
secret with its `auth.toml`. Pull requests from forks get no secrets, so their runs stop earlier, at
"Sign in to the JuliaHub package server".

Locally, sign in with `node "$DYAD_CLI" auth login` (it writes the same `auth.toml`), and add the
registry once through the JuliaHub package server:

```sh
JULIA_PKG_SERVER=https://juliahub.com scripts/dyad-julia -e \
  'using Pkg; Pkg.Registry.add(uuid = "07e6f81e-a02a-4ea6-9289-c3820c24b8ed")'
```

`node "$DYAD_CLI" doctor` reports whether the sign-in has expired for the server
`JULIA_PKG_SERVER` names.

## CI

The workflows in `.github/workflows/` and the `setup-dyad` action are the source of truth for what
runs. `scripts/check-generated` also fails on files left in `generated/` by a deleted module.
