# Checking Rust snapshots

For everyday edits, run the [Rust checks](../README.md#building) in your checkout. Cargo already reuses its build directory.

The snapshot helper below is for a POSIX-style shell on macOS or Linux with Git, `mktemp` and `tar` supporting `-m`. On Windows, use the [checkout commands](../README.md#building) instead.

To compare trusted commits without switching branches, run one check at a time from the repository root in the same shell. Start a new series for a clean build. If file timestamps may repeat or move backwards, start a new series for every check.

```sh
series=$(mkdir -p target && mktemp -d "$PWD/target/checks.XXXXXXXX")
```

Define this helper once. Each call verifies the archived commit and extracts fresh sources into a new directory. The `-m` in `tar -xm` gives files fresh timestamps so Cargo can detect changes when switching to an older commit. Each series keeps its own build outputs and intermediate files. Local Cargo configuration, including settings in parent directories, still applies.

The example uses the current workspace and [CI commands](../.github/workflows/ci.yml). Check the chosen revision's workspace inputs and workflow first. Omit the formatting check or the `mobile_pack` test only if that revision's workflow lacks it.

```sh
check_snapshot() (
    if [ "$#" -ne 1 ] || [ -z "$1" ]; then
        echo "Pass exactly one revision to check_snapshot" >&2
        exit 1
    fi
    commit=$(git rev-parse --verify --end-of-options "${1}^{commit}") || exit 1
    snapshot=$(mktemp -d "${series:?}/src.XXXXXXXX") || exit 1
    git archive --output="$snapshot/src.tar" "$commit" Cargo.toml Cargo.lock core builder || exit 1
    archived=$(git get-tar-commit-id < "$snapshot/src.tar") || exit 1
    if [ "$archived" != "$commit" ]; then
        echo "Expected $commit, got $archived" >&2
        exit 1
    fi
    tar -xm -f - -C "$snapshot" < "$snapshot/src.tar" || exit 1
    cd "$snapshot" && test -f Cargo.toml || exit 1
    printf 'Checking %s\n' "$commit"
    export CARGO_TARGET_DIR="$series/target" || exit 1
    export CARGO_BUILD_BUILD_DIR="$CARGO_TARGET_DIR" || exit 1
    cargo fmt --all -- --check &&
    cargo test --workspace --locked &&
    cargo test --locked -p dictio-core --example mobile_pack &&
    cargo clippy --workspace --all-targets --locked -- -D warnings
)
```

Pass one revision on **every** run, even for a rerun. Compare the printed commit ID with the one you intend to test. Use the full commit ID in place of `HEAD` to pin the run. Uncommitted source changes are excluded.

```sh
check_snapshot HEAD
```
