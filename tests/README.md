# VoltClamp — test harness

We cannot flash a real device in CI, so this harness is how the **safety and
validation logic is proven**. Every case runs against a fake sysfs tree with the
`VC_SYSFS_ROOT` / `VC_DATADIR` overrides (CONTRACTS §1), so no real kernel node
is ever touched.

## Run everything

```sh
sh tests/run.sh      # exit 0 = all green; non-zero = at least one failure
```

`tests/run.sh` is the single entry point. It:

1. Copies `tests/fake-sysfs/` into an isolated, writable tmp tree (the committed
   fixture is never mutated) and stubs the android tools (`pm`/`am`/`dumpsys`) on
   `PATH`.
2. Drives the **real** `module/bin/vc` end-to-end — injection/metacharacter
   rejection, exact arity, every §2.3 validator (uint-clamped snap, enum,
   safe-name traversal, pkg-name, wxh), the `write_node` deny-by-default
   allowlist, profile round-trips over **both** transports (`VC_BODY_JSON` and
   stdin), `--api`, side-effect-free reads (telemetry/caps/drain/get), the
   `apply-boot` fail-safe (guarded-key strip, crash-sentinel, corrupt-profile
   stock no-op) and `panic-reset` stock restore.
3. Delegates to the domain owners' self-contained suites and folds their result
   into the summary.

## Layout

| Path | Owner | What it covers |
|---|---|---|
| `tests/fake-sysfs/` | BE_1 | Realistic fake sysfs tree (2 cpufreq policies, cpu0..7/online, power_supply/battery, thermal_zone0..2, a charge node, kgsl GPU). |
| `tests/run.sh` | BE_1 | Top-level runner + `vc`-dispatch, profile, boot, telemetry, panic-reset cases. |
| `tests/harness/run-domain.sh` | BE_2 | Mini-dispatcher: sources `lib/` + domains and calls one function (used for lib-level assertions like `write_node`). |
| `tests/safety/test_safety.sh` | BE_2 | Adversarial CPU/GPU/charge/thermal safety invariants (§3): cpu0/last-CPU offline refusal, freq snap, min/max reorder, charge 40–100 clamp, battery-fault abort, bypass polarity+watchdog, thermal floor, panic hooks. |
| `tests/soft/{run-soft.sh,test_soft.sh}` | BE_3 | screen / net+doze / app / wakelock / miui / drain / automation + `vc-autod` disable-flag behaviour. |

## Adding cases (hooks for domain owners)

- **`vc`-level behaviour** (a new subcommand, envelope, validator seam): add a
  case block in `tests/run.sh` using the `VC` / `VC_BODY` / `VC_STDIN` / `LIB`
  helpers and the `expect_*` assertions, then bump the section header.
- **Domain-specific safety / behaviour** (cpu/gpu/charge/thermal): append to
  `tests/safety/test_safety.sh` — it runs through the real `lib/` + your handler
  via `run-domain.sh`. `tests/run.sh` picks it up automatically.
- **Soft-domain behaviour** (screen/net/app/wakelock/miui/drain/automation):
  append to `tests/soft/test_soft.sh`. `tests/run.sh` picks it up automatically.

`run.sh` auto-invokes both delegated suites (`tests/safety/test_safety.sh` and
`tests/soft/test_soft.sh`) and turns any non-zero exit into a `FAIL`, so new
cases dropped into those files are enforced without editing `run.sh`.

## Notes

- The vendored `jq` under `module/bin/vendor/` is built for **ARM** (the target
  device). On a non-ARM CI host `run.sh` points `VC_JQ_BIN` at a runnable host
  `jq`; on-device that var is unset and the correct-arch vendored binary is used.
  `vc`'s stock-restore additionally falls back to pure awk, so it works with no
  usable `jq` at all.
- Every run uses `mktemp` working dirs and cleans up on exit — nothing is written
  under the repo. `tests/tmp/` is gitignored if you prefer a fixed scratch dir.
