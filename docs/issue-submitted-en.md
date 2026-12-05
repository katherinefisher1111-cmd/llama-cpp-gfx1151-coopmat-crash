**Full package** (evidence, repro scripts, tracing patch): <https://github.com/katherinefisher1111-cmd/llama-cpp-gfx1151-coopmat-crash>

## TL;DR

On AMD **gfx1151** (Ryzen AI Max+ 395 / Radeon 8060S, Strix Halo) with the **Vulkan** backend, `Qwen4-35B-A3B` (`qwen4exp`) hits a silent `__fastfail` (`0xC0000409`) as soon as a single decode step processes **more than one token**. One token per step (`-ub 1`) works for short prompts only (it crashes again above ~4 K prompt tokens); two tokens (`-ub 2`) crashes.

Bisecting backend feature flags: **`GGML_VK_DISABLE_COOPMAT=1` fixes it completely.** `GGML_VK_DISABLE_COOPMAT2`, `GGML_VK_DISABLE_FUSION`, `GGML_VK_DISABLE_GRAPH_OPTIMIZE`, `GGML_VK_FORCE_MMVQ`, `GGML_VK_DISABLE_NARROW_MUL_MAT`, `GGML_VK_DISABLE_GDN_CHUNKED` and `-fa off` do **not**.

With coopmat1 disabled the model runs fine — and much faster than the `-ub 1` workaround: prefill 250–440 t/s vs ~30 t/s, generation ~27 t/s.

This is **not** related to #33711 / #33710. We built a tree with that PR applied and it still crashes; that patch only merges three dispatches into one (`SIGMOID → SCALE → DSV4_HC_POST`, +3% perf) and does not change any kernel behavior.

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
| Builds | official b12995 / b13000 / b13016, and a self-built b13016 with #33710 applied |

`llama-bench --list-devices`:

```
ggml_vulkan: 0 = AMD Radeon(TM) 8060S Graphics (AMD proprietary driver) | uma: 1 | rebar: 0 |
  fp16: 1 | bf16: 0 | fp4: 0 | warp size: 64 | shared memory: 32768 | int dot: 1 |
  matrix cores: KHR_coopmat
```

---

## Symptom

```
-ub 1          -> OK      (prompt 30 t/s, generation 29 t/s — short prompts only)
-ub 2          -> 0xC0000409, no output
-ub 4          -> 0xC0000409, no output
default ubatch -> 0xC0000409, no output
```

Because warmup runs one decode with `n_batch` tokens, the default configuration appears to "crash immediately during warmup".

Exit code is `-1073740791` = `0xC0000409` (`__fastfail`). **Nothing is printed to stderr — no `GGML_ASSERT`, no Vulkan error, no backtrace.** This is one of the distinguishing features of this bug.

---

## Minimal reproduction

```powershell
llama-cli.exe -m Qwen4-35B-A3B-abliterated-UD-Q8_K_XL-00001-of-00002.gguf `
  -ngl 999 -c 2048 -n 8 --no-warmup -p "hi"
# exit -1073740791 (0xC0000409)

# same command with -ub 1 passes
llama-cli.exe -m ... -ngl 999 -c 2048 -ub 1 -n 8 --no-warmup -p "hi"
# exit 0, Prompt 30 t/s / Generation 29 t/s
```

(`-p "hi"` with BOS is already 2 tokens, so it hits the multi-token path.)

---

## Investigation

### 1. Where does it die

I added a one-line trace inside `ggml_backend_vk_graph_compute()`'s node loop (`ggml/src/ggml-vulkan/ggml-vulkan.cpp`), printing op name and `ne[]` before each node, with `fflush(stderr)`:

```c
if (getenv("GGML_VK_TRACE")) { fprintf(stderr, "[vktrace] %d %s ne=%lld,%lld,%lld,%lld\n",
    i, ggml_op_name(cgraph->nodes[i]->op),
    (long long)cgraph->nodes[i]->ne[0], (long long)cgraph->nodes[i]->ne[1],
    (long long)cgraph->nodes[i]->ne[2], (long long)cgraph->nodes[i]->ne[3]); fflush(stderr); }
```

The last line before the fastfail is:

```
[vktrace] 182 MUL_MAT ne=1,2,8192,1
```

`ne[1] == 2` — two tokens, i.e. exactly the condition that triggers the crash.

### 2. Bisecting backend feature flags

Each run changes exactly one variable (one process, one 58.9 GB model load per run):

| Flag / option | Result |
|---|---|
| baseline (default ubatch) | **CRASH** 0xC0000409 |
| `-ub 1` | OK (prompt 30 t/s, gen 29 t/s) — short prompts only, crashes above ~4K prompt tokens |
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

So: **cooperative matrix v1 only**, and it is not the fusion path, not graph optimization, not flash attention, not the GDN chunked path.

### 3. Performance after disabling coopmat1

| Prompt tokens | prefill | generation |
|---|---|---|
| 2 628 | 373 t/s | 26.9 t/s |
| 3 375 (+ 12 tool definitions) | 440 t/s | — |
| 10 428 | 402 t/s | 26.3 t/s |
| 32 528 | 254 t/s | 25.7 t/s |

For comparison, the `-ub 1` workaround gives ~30 t/s prefill, and additionally cannot handle prompts larger than ~4 000 tokens (it crashes again above that).

---

## Why the startup capability probe doesn't catch it

`src/llama-context.cpp` probes backend support with `n_tokens_probe = 1 * n_seqs`, i.e. **always one token per sequence**. Meanwhile both flash-attention tuning (`get_fa_tuning_params`: `if (n_rows == 1 && (path == FA_COOPMAT1 || path == FA_COOPMAT2)) path = FA_SCALAR;`) and mul_mat dispatch (`dst->ne[1] == 1` branch) take a *different* path at `n_tokens == 1` than at `>= 2`. So "probe with one token passes" says nothing about the multi-token coopmat1 path.

---

## Workaround

```powershell
$env:GGML_VK_DISABLE_COOPMAT = '1'
```

There is no equivalent `llama-server` command-line flag, so it has to be an environment variable on the server process.

---

## Questions

1. Is there a known issue with cooperative matrix v1 on gfx1151 (RDNA3.5 / Strix Halo) on Windows with this driver — e.g. a mismatch in `subgroup_size` / workgroup specialization that only manifests when the token dimension exceeds 1?
2. The failure is a silent fastfail with no `GGML_ASSERT` output, which points at /GS stack-cookie or driver-level abort rather than a ggml assertion. Would it make sense to (a) validate shapes/capabilities at coopmat1 dispatch time, or (b) default gfx1151 to the scalar/tiled path until this is understood?
3. I can keep bisecting — e.g. narrow it down to the FA coopmat1 branch vs. the mul_mat coopmat1 branch — if you tell me which variable or log line to look at. I have a working portable build toolchain (MinGW + CMake + Vulkan SDK) and can iterate quickly, and can run any instrumentation you suggest. If a 59 GB model is inconvenient, I can also try to reproduce with a small (~7 B) model on the same setup.

---

## Attachments in this package

| File | Content |
|---|---|
| [`env/system-info.txt`](https://github.com/katherinefisher1111-cmd/llama-cpp-gfx1151-coopmat-crash/blob/main/env/system-info.txt) | full system / driver / Vulkan capability dump |
| [`evidence/vktrace-crash.log`](https://github.com/katherinefisher1111-cmd/llama-cpp-gfx1151-coopmat-crash/blob/main/evidence/vktrace-crash.log) | last 40 nodes (137–182) before the crash, last line = crash point |
| [`evidence/bisect-results.md`](https://github.com/katherinefisher1111-cmd/llama-cpp-gfx1151-coopmat-crash/blob/main/evidence/bisect-results.md) | the flag bisection table |
| [`evidence/performance.md`](https://github.com/katherinefisher1111-cmd/llama-cpp-gfx1151-coopmat-crash/blob/main/evidence/performance.md) | numbers with coopmat1 disabled |
| [`repro/bisect.ps1`](https://github.com/katherinefisher1111-cmd/llama-cpp-gfx1151-coopmat-crash/blob/main/repro/bisect.ps1) | one-command reproduction (11 cases, ~15 min) |
| [`patch/instrumentation.diff`](https://github.com/katherinefisher1111-cmd/llama-cpp-gfx1151-coopmat-crash/blob/main/patch/instrumentation.diff) | the 3-line tracing patch used above |
| [`repro/README.md`](https://github.com/katherinefisher1111-cmd/llama-cpp-gfx1151-coopmat-crash/blob/main/repro/README.md) | how to run the repro step by step |

---

## Note

This likely affects more than Qwen4 — anything on gfx1151 that reaches the multi-token coopmat1 path. Qwen4-35B-A3B is just the easiest reproducer we had (it crashes on every message, including `hi`).

*Replies may be slower while I'm busy with work, but I will follow up on every question above.*
