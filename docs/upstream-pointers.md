# Where to look in llama.cpp (for maintainers)

Line numbers are from a tree at `b13016` + PR #33710 (2026-12-06). They will drift; function
names are stable.

## 1. Is it flash attention? Probably not

`-fa off` **still crashes** (see `evidence/bisect-results.md`). With FA disabled, the
coopmat1 flash-attention path (`FA_COOPMAT1`) is never taken, so the coopmat1 FA shaders
are very likely not the culprit.

That leaves the other coopmat1 consumers below.

## 2. coopmat1 selection sites

| Where | What |
|---|---|
| `ggml-vulkan.cpp:1457-1492` `get_fa_tuning_params` | picks `FA_COOPMAT2 / FA_COOPMAT1 / FA_SCALAR`; line 1489 forces `FA_SCALAR` when `n_rows == 1` — this is exactly the 1→2 token switch |
| `ggml-vulkan.cpp:1354-1425` `get_fa_tuning_params_coopmat1` | coopmat1 FA tiling (`double_block_rows` / `q_in_regs` / `flip` all require `n_rows >= 64`) |
| `ggml-vulkan.cpp:8664` `ggml_vk_mul_mat` | `dst->ne[1] == 1` → `mul_mat_vec`; `2..8` → `mul_mat_vec` with `NUM_COLS = n`; `>= 9` → tiled mul_mat |
| `ggml-vulkan.cpp:1741` `ggml_vk_mul_mat_vec_max_cols` | returns 4 instead of 8 when coopmat2 is usable — i.e. coopmat availability changes the mul_mat dispatch range |
| `ggml-vulkan.cpp:12203-12320` | GDN / SSM compute path, `n_tokens` pushed as a constant; `use_cm` needs `n_tokens >= 64` (RDNA3 threshold 4096), so a 2-token run should not enter the chunked cm path |
| shader side | `vulkan-shaders/*cm1*`, `flash_attn_cm1.comp`, `mul_mm_cm1.comp` (cooperative matrix v1 variants) |

## 3. Why it can hide for a long time

- `src/llama-context.cpp` backend probe uses `n_tokens_probe = 1 * n_seqs` — one token.
- At `n_tokens == 1`, coopmat1 FA is bypassed (`:1489`) and mul_mat uses the `NUM_COLS = 1`
  variant. Both "safe" paths are the only ones ever tested by the probe.
- The failure is a silent `__fastfail` (no `GGML_ASSERT` text), so nothing is logged.

## 4. Quick way to confirm the region

Two runs, ~5 minutes: `repro/quick-check.ps1`.

If you want to narrow coopmat1 FA vs coopmat1 mul_mat further, the discriminating test is a
**prefill-only** workload with `-fa off -ub 512` (if it still dies, it is not FA), versus a
decode-only workload with `-ub 1` (works). We are happy to run any instrumentation you
suggest — we have a portable MinGW + CMake + Vulkan SDK toolchain and can rebuild in ~6
minutes, without admin rights.

## 5. Open questions from our side

1. Is `GGML_VK_DISABLE_COOPMAT` the intended escape hatch for this class of problem, or
   should gfx1151 default to the scalar/tiled path until the root cause is known?
2. Does this reproduce on Linux (RADV) on the same hardware? We only have Windows 11 here —
   we can install a Linux distro on a spare partition if that data would help.
3. Is the `subgroup_size` / workgroup specialization for `VK_KHR_cooperative_matrix` on
   gfx1151 known to be fragile (warp size 64 + `coopmat_support_16x16x16_*`)?
