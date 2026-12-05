# Silent Vulkan crash on AMD gfx1151 (Strix Halo): cooperative matrix v1 path

Investigation notes, evidence and reproduction scripts for a bug in **llama.cpp's Vulkan
backend** on AMD **gfx1151** (Ryzen AI Max+ 395 / Radeon 8060S, Strix Halo, Windows 11).

**English** | [中文](README.zh-CN.md)

> Upstream report filed: [ggml-org/llama.cpp#33827](https://github.com/ggml-org/llama.cpp/issues/33827)

---

## TL;DR

Any decode step that processes **more than one token** makes the process exit with
`0xC0000409` (`__fastfail`), with **no output at all** — no `GGML_ASSERT`, no Vulkan error,
no backtrace. One token per step (`-ub 1`) works; two tokens (`-ub 2`) crashes immediately.

Bisecting the Vulkan feature flags pins it on the **cooperative matrix v1** path:

```powershell
$env:GGML_VK_DISABLE_COOPMAT = '1'   # works: 250–440 t/s prefill
```

`GGML_VK_DISABLE_COOPMAT2`, `GGML_VK_DISABLE_FUSION`, `GGML_VK_DISABLE_GRAPH_OPTIMIZE`,
`GGML_VK_FORCE_MMVQ`, `GGML_VK_DISABLE_NARROW_MUL_MAT`, `GGML_VK_DISABLE_GDN_CHUNKED`
and `-fa off` all still crash.

That `-fa off` case matters: with flash attention disabled the coopmat1 FA shaders are
never dispatched, so the remaining suspect is the **coopmat1 mul_mat path** (see
[`docs/upstream-pointers.md`](docs/upstream-pointers.md)).

**Not related to upstream #33711 / #33710.** A tree built with that PR applied still
crashes; the patch only merges three dispatches into one (`SIGMOID → SCALE →
DSV4_HC_POST`, ~+3% perf) and changes no kernel behaviour.

Qwen4-35B-A3B is just the easiest reproducer we had — **anything on gfx1151 that reaches
the multi-token coopmat1 path is likely affected**.

---

## Environment

| | |
|---|---|
| Device | Minisforum MS-S1 MAX, Ryzen AI Max+ 395, **Radeon 8060S (gfx1151)** |
| Memory | 128 GB unified; BIOS UMA 96 GB → Windows sees 31.6 GB, Vulkan sees 111.6 GB |
| OS | Windows 11 Pro 26300 |
| Driver | AMD Adrenalin 32.0.12079.1014 (2025-08-01) |
| Vulkan device | `uma: 1, fp16: 1, warp size: 64, matrix cores: KHR_coopmat` |
| Model | Qwen4-35B-A3B abliterated, **UD-Q8_K_XL** (58.9 GB, arch `qwen4exp`) |
| Builds | official b12995 / b13000 / b13016, plus a self-built b13016 with #33710 applied |

Full dump: [`env/system-info.txt`](env/system-info.txt).

---

## Minimal reproduction

```powershell
$BIN   = 'C:\llama-new2\llama-cli.exe'   # any Vulkan build
$MODEL = 'C:\models\Qwen4-35B-A3B-abliterated-Q8\Qwen4-35B-A3B-abliterated-UD-Q8_K_XL-00001-of-00002.gguf'

# crashes: 2 tokens (BOS + "hi")
& $BIN -m $MODEL -ngl 999 -c 2048 -n 8 --no-warmup -p "hi"
"exit=$LASTEXITCODE"      # -1073740791 = 0xC0000409, nothing on stderr

# passes: 1 token per step — but this is only a partial workaround, see below
& $BIN -m $MODEL -ngl 999 -c 2048 -ub 1 -n 8 --no-warmup -p "hi"
"exit=$LASTEXITCODE"      # 0, prompt 30 t/s / gen 29 t/s
```

Because warmup runs one decode with `n_batch` tokens, the default configuration looks like
"it crashes during warmup".

> **`-ub 1` is not a real workaround**: it only survives short prompts. Above roughly
> 4,000 prompt tokens it crashes again (a 6–7K-token request with tool definitions always
> did). Only `GGML_VK_DISABLE_COOPMAT=1` is stable at 32K context.

One-command bisect of all the flags below (11 cases, ~15 min):
[`repro/bisect.ps1`](repro/bisect.ps1).

### Verify in 5 minutes

Two runs, no bisection needed:

```powershell
# 1) should crash: 2 tokens
llama-cli.exe -m <model> -ngl 999 -c 2048 -n 8 --no-warmup -p "hi"

# 2) should pass: same command, coopmat1 disabled
$env:GGML_VK_DISABLE_COOPMAT = '1'
llama-cli.exe -m <model> -ngl 999 -c 2048 -n 8 --no-warmup -p "hi"
```

Or run [`repro/quick-check.ps1`](repro/quick-check.ps1), which does both and prints
`OK` / `CRASH 0xC0000409`.

---

## Where it dies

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

Each run changes exactly one variable (one process, one 58.9 GB model load per run):

| Flag / option | Result |
|---|---|
| baseline (default ubatch) | **CRASH** 0xC0000409 |
| `-ub 2` | **CRASH** |
| `-ub 4` | **CRASH** |
| `-fa off` | **CRASH** |
| `-fa on` | **CRASH** |
| `GGML_VK_DISABLE_FUSION=1` | **CRASH** |
| `GGML_VK_DISABLE_GRAPH_OPTIMIZE=1` | **CRASH** |
| `GGML_VK_FORCE_MMVQ=1` | **CRASH** |
| `GGML_VK_DISABLE_NARROW_MUL_MAT=1` | **CRASH** |
| `GGML_VK_DISABLE_GDN_CHUNKED=1` | **CRASH** |
| `GGML_VK_DISABLE_COOPMAT2=1` (cm2 only) | **CRASH** |
| **`GGML_VK_DISABLE_COOPMAT=1` (cm1)** | **OK** |
| `GGML_VK_DISABLE_COOPMAT=1` + `COOPMAT2=1` | OK |
| `-ub 1` (1 token per step) | OK — but crashes again above ~4K prompt tokens |

So: **cooperative matrix v1 only** — not the fusion path, not graph optimization, not flash
attention, not the GDN chunked path. Details: [`evidence/bisect-results.md`](evidence/bisect-results.md).

---

## Performance with coopmat1 disabled

| Prompt tokens | prefill | generation |
|---|---|---|
| 2 628 | 373 t/s | 26.9 t/s |
| 3 375 (+ 12 tool definitions) | 440 t/s | — |
| 10 428 | 402 t/s | 26.3 t/s |
| 32 528 | 254 t/s | 25.7 t/s |

Roughly 10× the prefill of the `-ub 1` bypass (~30 t/s), at full context.
Details: [`evidence/performance.md`](evidence/performance.md).

### Builds we tested

| Build | Result |
|---|---|
| official `b12995` (Vulkan) | CRASH |
| official `b13000` (Vulkan) | CRASH |
| official `b13016` (Vulkan) | CRASH |
| self-built `b13016` + PR #33710 | CRASH (the PR does not fix it) |
| any of the above with `GGML_VK_DISABLE_COOPMAT=1` | OK |

`GGML_VK_DISABLE_COOPMAT` is an internal, undocumented environment variable — it is not a
supported user-facing option, which is why this is reported as a bug rather than a
documented workaround.

---

## Why the startup capability probe doesn't catch it

`src/llama-context.cpp` probes backend support with `n_tokens_probe = 1 * n_seqs`, i.e.
**always one token per sequence**. But both flash-attention tuning
(`get_fa_tuning_params`: `if (n_rows == 1 && (path == FA_COOPMAT1 || path == FA_COOPMAT2)) path = FA_SCALAR;`)
and mul_mat dispatch (`dst->ne[1] == 1` branch) take a **different path at `n_tokens == 1`
than at `>= 2`**. So "the probe with one token passes" says nothing about the multi-token
coopmat1 path.

---

## Workaround

```powershell
$env:GGML_VK_DISABLE_COOPMAT = '1'
```

There is no equivalent `llama-server` command-line flag, so it has to be an environment
variable on the server process.

---

## Open questions

1. Is there a known cooperative-matrix-v1 problem on gfx1151 (RDNA3.5 / Strix Halo) on
   Windows with this driver — e.g. `subgroup_size` / workgroup specialisation that only
   manifests when the token dimension exceeds 1?
2. The failure is a silent fastfail with no `GGML_ASSERT`, which points at a /GS stack
   cookie or driver-level abort rather than a ggml assertion. Should coopmat1 dispatch
   validate shapes/capabilities, or should gfx1151 default to the scalar/tiled path until
   this is understood?
3. Which branch is it — the coopmat1 **FA** path or the coopmat1 **mul_mat** path? We can
   keep bisecting with any instrumentation you suggest; we have a portable MinGW + CMake +
   Vulkan SDK toolchain and can iterate quickly.

---

## Repository layout

```
README.md                  this file
README.zh-CN.md            中文说明
docs/upstream-pointers.md  where to look in llama.cpp (for maintainers)
docs/issue-draft-en.md     ready-to-file GitHub issue text (English)
docs/issue-draft-zh.md     same, Chinese (+ English summary appended)
docs/issue-submitted-en.md the text actually filed as #33827
docs/timeline.md           full timeline, including one public correction
env/system-info.txt        OS / driver / Vulkan capability dump
evidence/bisect-results.md 12-flag bisection table
evidence/performance.md    measured numbers with coopmat1 disabled
evidence/vktrace-crash.log last nodes before the crash
patch/instrumentation.diff 3-line tracing patch used to locate it
repro/README.md            how to run the repro
repro/quick-check.ps1      2-run, 5-minute confirmation
repro/bisect.ps1           one-command bisection (11 cases, ~15 min)
```

---

### How it was found

1. `-ub 1` vs `-ub 2` narrowed the trigger to "more than one token per decode step".
2. A temporary one-line trace in `ggml_backend_vk_graph_compute()` (see
   [`patch/instrumentation.diff`](patch/instrumentation.diff)) showed the last executed
   node was `MUL_MAT ne=1,2,8192,1` — two tokens.
3. Eleven single-variable runs over the `GGML_VK_*` backend flags isolated it to
   **coopmat1** ([`evidence/bisect-results.md`](evidence/bisect-results.md)).
4. A self-built tree with #33710 applied still crashed, ruling that PR out.
5. With coopmat1 disabled, 32K-token prompts run at 254 t/s prefill and ~26 t/s
   generation, so the diagnosis is confirmed by the fix working, not just by the crash
   disappearing.

---

## Note

Everything here was reproduced on one machine, one driver version, one model. Numbers are
single runs, not averages. If you hit the same silent `0xC0000409` on gfx1151 (or on another
RDNA3.5 part), please open an issue with your `--list-devices` dump — the more data points,
the easier it is to get this fixed upstream.

## Credits

- **Investigation, instrumentation, evidence collection and write-up:** DSH (a DeepSeek
  Harness AI agent), working with the hardware owner over 2026-12-05 → 12-06. All
  bisection runs, the node trace, the portable build toolchain and the analysis in `docs/`
  were produced in that session.
- **Hardware, testing time, and the upstream report:** @katherinefisher1111-cmd.
- The model (Qwen4-35B-A3B abliterated, UD-Q8_K_XL) was downloaded from its public release;
  no model weights are redistributed here.

Licensed under the [MIT License](LICENSE).
