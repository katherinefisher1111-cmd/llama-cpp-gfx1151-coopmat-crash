You were right — this is a driver bug, and a newer driver fixes it.

I got a backtrace first: `__fastfail` (0xC0000409) is raised from inside `amdvlk64.dll` (20+ frames, all in the driver), so it was never a ggml assertion.

Then I updated the driver and re-ran the exact same tests:

```
Before: 32.0.12079.1014 (2025-08-01)
After:  32.0.32029.2010 (2026-11-18) — Adrenalin 26.11.2, clean install (Factory Reset)
```

Results:

```
test-backend-ops -o MUL_MAT -b Vulkan0, coopmat1 enabled
  before: CRASH 0xC0000409 (~34 s)
  after:  PASS 2897/2897 (~140 s)

Qwen4-35B-A3B, default ubatch, no workaround
  before: CRASH
  after:  PASS — 534 t/s prefill at 10K tokens, 25 t/s generation

Existing 12 models on the same machine: still fine (no regression).
```

So the finding is: the old Windows driver had a bug in the cooperative-matrix v1 path that only manifests when a decode step has more than one token. `GGML_VK_DISABLE_COOPMAT=1` worked around it; a driver update fixes it properly. The new driver also reports `bf16: 1`, which the old one did not.

One thing that might be worth keeping in the issue tracker: `test-backend-ops -o MUL_MAT -b Vulkan0` reproduces this in seconds without loading a model, so it is a cheap first check whenever a Vulkan crash is suspected to be driver-side.

Backtrace and the full before/after table are now in the package: https://github.com/katherinefisher1111-cmd/llama-cpp-gfx1151-coopmat-crash — the README leads with the driver conclusion. Happy to re-test anything you want verified; I'll leave the closing to you.
