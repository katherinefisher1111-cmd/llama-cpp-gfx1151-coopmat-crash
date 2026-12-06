# Silent Vulkan crash on AMD gfx1151 (Strix Halo): cooperative matrix v1 path — **fixed in Adrenalin 26.11.2**

Investigation notes, evidence and reproduction scripts for a crash in **llama.cpp's Vulkan
backend** on AMD **gfx1151** (Ryzen AI Max+ 395 / Radeon 8060S, Strix Halo, Windows 11).

**English** | [中文](README.zh-CN.md)

> Upstream report: [ggml-org/llama.cpp#33827](https://github.com/ggml-org/llama.cpp/issues/33827) — the maintainer's first guess was right: it was the driver, not llama.cpp.

---

## Update 2026-12-06 — root cause found: it was the driver

A backtrace shows the `__fastfail` (`0xC0000409`) is raised **inside `amdvlk64.dll`**, not in
ggml code. After upgrading the graphics driver the crash is gone:

| | Before | After |
|---|---|---|
| Driver | 32.0.12079.1014 (2025-08-01) | **32.0.32029.2010 (2026-11-18, Adrenalin 26.11.2)** |
| `test-backend-ops -o MUL_MAT -b Vulkan0` (coopmat1 on) | CRASH `0xC0000409`, ~34 s | **PASS 2897/2897**, ~140 s |
| Qwen4-35B-A3B, default ubatch, no workaround | CRASH | **PASS** — 534 t/s prefill @10K tokens, 25 t/s generation |
| 12 unrelated models on the same machine | OK | OK (no regression) |

The new driver also reports `bf16: 1`; the old one reported `0`.

**If you are on an old AMD Windows driver and hit this:** upgrade the driver. If you cannot,
`GGML_VK_DISABLE_COOPMAT=1` works around it (at ~25% lower prefill).

Details: [`evidence/driver-fix-confirmed.md`](evidence/driver-fix-confirmed.md),
[`evidence/gdb-backtrace-amdvlk.txt`](evidence/gdb-backtrace-amdvlk.txt).

---

## TL;DR (original finding, still useful on old drivers)

Any decode step that processes **more than one token** made the process exit with
`0xC0000409` (`__fastfail`), with **no output at all** — no `GGML_ASSERT`, no Vulkan error,
no backtrace. One token per step (`-ub 1`) worked; two tokens (`-ub 2`) crashed immediately.

Bisecting the Vulkan feature flags pinned it on the **cooperative matrix v1** path:

```powershell
$env:GGML_VK_DISABLE_COOPMAT = '1'   # works on old drivers: 250–440 t/s prefill
```

`GGML_VK_DISABLE_COOPMAT2`, `GGML_VK_DISABLE_FUSION`, `GGML_VK_DISABLE_GRAPH_OPTIMIZE`,
`GGML_VK_FORCE_MMVQ`, `GGML_VK_DISABLE_NARROW_MUL_MAT`, `GGML_VK_DISABLE_GDN_CHUNKED`
and `-fa off` all still crashed.

**Not related to upstream #33711 / #33710.** A tree built with that PR applied still
crashed; the patch only merges three dispatches into one (`SIGMOID → SCALE →
DSV4_HC_POST`, ~+3% perf) and changes no kernel behaviour.

Qwen4-35B-A3B is just the easiest reproducer — **anything on gfx1151 that reaches the
multi-token coopmat1 path is likely affected** on the same old driver.

---

## Fastest reproduction (no model needed)

```powershell
# any llama.cpp build with the Vulkan backend, official releases include this tool
.\test-backend-ops.exe -o MUL_MAT -b Vulkan0
# old driver: exit -1073740791 (0xC0000409) within a minute
# new driver: PASS 2897/2897

$env:GGML_VK_DISABLE_COOPMAT = '1'
.\test-backend-ops.exe -o MUL_MAT -b Vulkan0
# old driver: PASS — confirms the workaround
```

With a model:

```powershell
llama-cli.exe -m Qwen4-...-00001-of-00002.gguf -ngl 999 -c 2048 -n 8 --no-warmup -p "hi"
# old driver: exit -1073740791, nothing on stderr
# new driver: normal output
```

Or [`repro/quick-check.ps1`](repro/quick-check.ps1).

---

## Environment

| | |
|---|---|
| Device | Minisforum MS-S1 MAX, Ryzen AI Max+ 395, **Radeon 8060S (gfx1151)** |
| Memory | 128 GB unified; BIOS UMA 96 GB → Windows sees 31.6 GB, Vulkan sees ~111 GB |
| OS | Windows 11 Pro 26300 |
| Driver (broken) | 32.0.12079.1014 (2025-08-01) |
| Driver (fixed) | **32.0.32029.2010** (2026-11-18, Adrenalin 26.11.2) |
| Vulkan device | `uma: 1, fp16: 1, bf16: 1 (new driver), warp size: 64, matrix cores: KHR_coopmat` |
| Model | Qwen4-35B-A3B abliterated, **UD-Q8_K_XL** (58.9 GB, arch `qwen4exp`) |
| Builds | official b12995 / b13000 / b13016 / b13024, plus self-built b13016 with #33710 |

Full dump: [`env/system-info.txt`](env/system-info.txt).

---

## Where it died

A one-line trace inside `ggml_backend_vk_graph_compute()`'s node loop
(see [`patch/instrumentation.diff`](patch/instrumentation.diff)) prints op name and `ne[]`
before each node, with `fflush(stderr)`. The last line before the fastfail:

```
[vktrace] 180 IM2COL  ne=4,2,8192,1
[vktrace] 181 RESHAPE ne=4,2,8192,1
[vktrace] 182 MUL_MAT ne=1,2,8192,1     <-- dies here
```

`ne[1] == 2` — two tokens, exactly the triggering condition.
Full trace: [`evidence/vktrace-crash.log`](evidence/vktrace-crash.log).

---

## Bisecting the backend flags

Each run changed exactly one variable (one process, one 58.9 GB model load per run):

| Flag / option | Result |
|---|---|
| baseline (default ubatch) | **CRASH** 0xC0000409 |
| `-ub 2` | **CRASH** |
| `-ub 4` | **CRASH** |
| `-fa off` / `-fa on` | **CRASH** |
| `GGML_VK_DISABLE_FUSION=1` | **CRASH** |
| `GGML_VK_DISABLE_GRAPH_OPTIMIZE=1` | **CRASH** |
| `GGML_VK_FORCE_MMVQ=1` | **CRASH** |
| `GGML_VK_DISABLE_NARROW_MUL_MAT=1` | **CRASH** |
| `GGML_VK_DISABLE_GDN_CHUNKED=1` | **CRASH** |
| `GGML_VK_DISABLE_COOPMAT2=1` (cm2 only) | **CRASH** |
| **`GGML_VK_DISABLE_COOPMAT=1` (cm1)** | **OK** |
| `-ub 1` (1 token per step) | OK — but crashed again above ~4K prompt tokens |

Details: [`evidence/bisect-results.md`](evidence/bisect-results.md).

---

## Why the startup capability probe doesn't catch it

`src/llama-context.cpp` probes backend support with `n_tokens_probe = 1 * n_seqs`, i.e.
**always one token per sequence**. But both flash-attention tuning
(`get_fa_tuning_params`: `if (n_rows == 1 && (path == FA_COOPMAT1 || path == FA_COOPMAT2)) path = FA_SCALAR;`)
and mul_mat dispatch (`dst->ne[1] == 1` branch) take a **different path at `n_tokens == 1`
than at `>= 2`**. So "the probe with one token passes" says nothing about the multi-token
coopmat1 path.

---

## Workaround (old drivers only)

```powershell
$env:GGML_VK_DISABLE_COOPMAT = '1'
```

There is no equivalent `llama-server` command-line flag. This is an internal, undocumented
environment variable — not a supported user-facing option.

---

## Repository layout

```
README.md                     this file
README.zh-CN.md               中文说明
docs/issue-update-driver-fixed.md  the update posted to #33827 (driver bug, fixed)
docs/upstream-pointers.md     where to look in llama.cpp (still useful on old drivers)
docs/issue-draft-en.md        the original issue text (as filed)
docs/issue-submitted-en.md    the text actually filed as #33827
docs/timeline.md              full timeline, including two public corrections
env/system-info.txt           OS / driver / Vulkan capability dump (old driver)
evidence/driver-fix-confirmed.md  before/after driver upgrade results
evidence/gdb-backtrace-amdvlk.txt raw gdb backtrace: fastfail inside amdvlk64.dll
evidence/bisect-results.md    12-flag bisection table
evidence/performance.md       measured numbers with coopmat1 disabled (old driver)
evidence/vktrace-crash.log    last nodes before the crash
patch/instrumentation.diff    3-line tracing patch used to locate the dying node
repro/README.md               how to run the repro
repro/quick-check.ps1         2-run, 5-minute confirmation
repro/bisect.ps1              one-command bisection (11 cases, ~15 min)
```

---

## Credits

- **Investigation, instrumentation, evidence collection and write-up:** DSH
  (a DeepSeek Harness AI agent), working with the hardware owner over 2026-12-05 → 12-06.
  All bisection runs, the node trace, the gdb backtrace, the portable build toolchain and
  the analysis in `docs/` were produced in that session.
- **Hardware, testing time, and the upstream report:** @katherinefisher1111-cmd.
- The model (Qwen4-35B-A3B abliterated, UD-Q8_K_XL) was downloaded from its public release;
  no model weights are redistributed here.
