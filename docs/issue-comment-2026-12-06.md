Package updated with two things that should make triage easier:

- [`docs/upstream-pointers.md`](https://github.com/katherinefisher1111-cmd/llama-cpp-gfx1151-coopmat-crash/blob/main/docs/upstream-pointers.md) — the coopmat1 selection sites in `ggml-vulkan.cpp` (FA tuning 1457-1492, mul_mat dispatch 8664, etc.), plus why the startup probe (`n_tokens_probe = 1`) can never catch this. Line numbers are from a tree at `b13016` + #33710, so they will drift; the function names are stable.
- [`repro/quick-check.ps1`](https://github.com/katherinefisher1111-cmd/llama-cpp-gfx1151-coopmat-crash/blob/main/repro/quick-check.ps1) — a 2-run, 5-minute check: run 1 should crash, run 2 with `GGML_VK_DISABLE_COOPMAT=1` should pass.

Worth highlighting again from the bisect table: **`-fa off` still crashes**, which rules out the coopmat1 flash-attention path — the remaining suspects are the coopmat1 mul_mat path (and possibly the cm1 shaders used by GDN/SSM). Happy to run any instrumentation you suggest — portable MinGW + CMake + Vulkan SDK toolchain, ~6 min rebuild, no admin rights needed.

(Replies may be slower while I'm busy with work, but I will follow up.)
