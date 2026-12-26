# Checking Rust snapshots

For everyday edits, run the [Rust checks](../README.md#building) in your checkout. Cargo already reuses its build directory.

To compare committed revisions without switching branches, give each snapshot fresh sources and reuse a Cargo target directory for the series. Use this only for trusted revisions in one worktree, one check at a time. Start from the repository root and stay in the same shell.

```sh
mkdir -p target &&
series=$(mktemp -d "$PWD/target/checks.XXXXXXXX")
```

For each revision, set `rev` to the commit you want to check. This excludes uncommitted edits. The `-m` in `tar -xm` gives the files fresh modification times. Keeping an older commit's timestamps can make Cargo run a previous snapshot's test binary.

```sh
rev=HEAD
snapshot=$(mktemp -d "${series:?}/src.XXXXXXXX") &&
git archive --output="$snapshot/src.tar" "$rev" Cargo.toml Cargo.lock core builder &&
tar -xm -f "$snapshot/src.tar" -C "$snapshot"
```

After extraction succeeds, run the checks. To check the same snapshot again, repeat just this block.

```sh
(
    cd "${snapshot:?}" && test -f Cargo.toml || exit 1
    export CARGO_TARGET_DIR="${series:?}/target"
    cargo test --workspace --locked &&
    cargo clippy --workspace --all-targets --locked -- -D warnings
)
```

The first run builds dependencies. For another revision, keep `series` and repeat the extraction and checks. Start a new series whenever a clean build is required.
