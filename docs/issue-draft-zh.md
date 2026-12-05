# Issue 草稿：Qwen4-35B-A3B (qwen4exp) 在 gfx1151 Vulkan 上 n_tokens≥2 即崩溃（coopmat1 相关）

> 讨论稿，未发布。目标仓库：ggml-org/llama.cpp
> 建议标签：`bug-unconfirmed` → 若确认则 `bug` + `vulkan`
> 建议标题：**Vulkan: gfx1151 (Strix Halo) crashes with 0xC0000409 on Qwen4-35B-A3B whenever a decode step has more than one token; disabling coopmat1 works around it**

---

## 环境

| 项 | 值 |
|---|---|
| 设备 | Minisforum MS-S1 MAX，Ryzen AI Max+ 395 / Radeon 8060S（**gfx1151**） |
| 内存 | 128 GB 统一内存，BIOS UMA 划 96 GB 给 iGPU（Windows 可见 31.6 GB，Vulkan 可见 111.6 GB） |
| 系统 | Windows 11 |
| 驱动 | AMD Adrenalin 32.0.12079.1014（2025-08-01） |
| 后端 | Vulkan（`-ngl 999`） |
| 模型 | Qwen4-35B-A3B abliterated, UD-Q8_K_XL（58.9 GB，架构 `qwen4exp`） |
| 构建 | 官方 b12995 / b13000 / b13016，自编 b13016（带 PR #33710）均可复现 |

## 现象

只要**单次 decode 的 token 数 ≥ 2**，进程就以 `0xC0000409`（`__fastfail`）退出，**没有任何错误输出**；token 数 = 1 时完全正常。

```
-ub 1        -> OK        (prompt 30 t/s, gen 29 t/s；仅短提示词有效)
-ub 2        -> 0xC0000409
-ub 4        -> 0xC0000409
默认 ubatch  -> 0xC0000409
```

因为 warmup 用 `n_batch` 个 token 跑一次 decode，所以默认配置下表现为“一进 warmup 就崩”。

## 最小复现

```powershell
llama-cli.exe -m Qwen4-35B-A3B-abliterated-UD-Q8_K_XL-00001-of-00002.gguf `
  -ngl 999 -c 2048 -n 8 --no-warmup -p "hi"
# -> exit -1073740791 (0xC0000409)
```

同一条命令加 `-ub 1` 即通过——但注意这只是半个绕过方案：提示词超过约 4 000 token 后即使 `-ub 1` 也会崩（带 tools 的 6–7K token 请求必然触发）。真正稳定的绕过是 `GGML_VK_DISABLE_COOPMAT=1`。

## 定位过程

在自编版本里给 `ggml_backend_vk_graph_compute` 的节点循环加了一行跟踪（`GGML_VK_TRACE=1`），崩溃前最后一个节点是：

```
[vktrace] 182 MUL_MAT ne=1,2,8192,1
```

（`ne[1] = 2`，即两个 token。）

随后二分后端特性开关（每次只改一个）：

| 开关 | 结果 |
|---|---|
| `GGML_VK_FORCE_MMVQ=1` | 仍崩 |
| `GGML_VK_DISABLE_NARROW_MUL_MAT=1` | 仍崩 |
| `GGML_VK_DISABLE_GDN_CHUNKED=1` | 仍崩 |
| `GGML_VK_DISABLE_GRAPH_OPTIMIZE=1` | 仍崩 |
| `GGML_VK_DISABLE_FUSION=1` | 仍崩 |
| **`GGML_VK_DISABLE_COOPMAT=1`** | **通过** |
| `GGML_VK_DISABLE_COOPMAT2=1`（只关 cm2） | 仍崩 |
| `-fa off` | 仍崩 |

**只有关掉 coopmat1 才不崩；关 coopmat2 无效。** 说明问题在 cooperative matrix v1 的路径里，与 flash attention 的开关无关。

## 关闭 coopmat1 之后

```
提示词  2628 token -> prefill 373 t/s, gen 27 t/s
提示词 10428 token -> prefill 402 t/s, gen 26 t/s
提示词 32528 token -> prefill 254 t/s, gen 26 t/s（总耗时 90 秒）
带 tools 的请求（3375 token）-> prefill 440 t/s
```

也就是说：**关掉 coopmat1 之后，功能完整、性能反而大幅提升**（相比 `-ub 1` 的 30 t/s 预填充快 10 倍以上）。

## 为什么会漏掉这个 bug

`src/llama-context.cpp` 里的后端能力探测（`n_tokens_probe = 1 * n_seqs`）**只用 1 个 token 跑一次**，而 coopmat1 的分派在 `n_tokens == 1` 时会走 scalar 路径（见 `ggml-vulkan.cpp` 中 `get_fa_tuning_params` 的 `if (n_rows == 1 && (path == FA_COOPMAT1 || path == FA_COOPMAT2)) path = FA_SCALAR;` 以及 mul_mat 的 `dst->ne[1] == 1` 分支）。所以“1 个 token 的探测通过”完全不能保证 2 个 token 时安全。

## 与 PR #33710 无关

我们一开始怀疑是 #33711 的 hc_post 融合不匹配，编译了带 **PR #33710** 的版本：补丁确实编进去了，但**默认 ubatch 依然崩**，`GGML_VK_DISABLE_FUSION=1` 也依然崩。核对 diff 后确认 #33710 只是把 `SIGMOID → SCALE → DSV4_HC_POST` 合成一次 dispatch（性能 +3%），不改变任何 kernel 行为。**它不是崩溃修复。**

## 临时绕过

```powershell
$env:GGML_VK_DISABLE_COOPMAT = '1'
```

（或在服务里设为环境变量；`llama-server` 没有对应命令行开关。）

## 想请教的问题

1. 是否有已知的 coopmat1 + gfx1151（RDNA3.5 / Strix Halo）+ Windows 驱动组合的问题？是否与 `VK_KHR_cooperative_matrix` 的 `subgroup_size`/`workgroup` 特化有关？
2. 崩溃是静默 fastfail，没有 `GGML_ASSERT` 输出，更像 /GS 栈检查或驱动层 abort。能否在 coopmat1 分派处加形状/能力校验，或对 gfx1151 默认回退到 scalar/tiled 路径？
3. 我这边可以继续做二分（例如定位到 FA coopmat1 还是 mul_mat coopmat1），需要什么信息请告诉我——只要能给出“看哪个变量/加什么日志”，我可以直接在自编版本里跑。

## 附：关键日志

```
ggml_vulkan: Device memory allocation ... (无)
[vktrace] ... [vktrace] 182 MUL_MAT ne=1,2,8192,1
进程退出码 -1073740791 (0xC0000409)
```

---

## English summary (for pasting)

**Title:** Vulkan: gfx1151 (Strix Halo) crashes with 0xC0000409 on Qwen4-35B-A3B whenever a decode step has more than one token; `GGML_VK_DISABLE_COOPMAT=1` works around it

Windows 11, Ryzen AI Max+ 395 / Radeon 8060S (gfx1151), driver 32.0.12079.1014, Qwen4-35B-A3B (arch `qwen4exp`, UD-Q8_K_XL, 58.9 GB), Vulkan backend, official builds b12995/b13000/b13016 and a self-built b13016 with PR #33710.

Any decode step with `n_tokens >= 2` fails fast with `0xC0000409` and no output; `n_tokens == 1` works:

```
-ub 1 -> OK (pp 30 t/s, tg 29 t/s)
-ub 2 -> 0xC0000409
default ubatch -> 0xC0000409
```

Node tracing (`GGML_VK_TRACE=1`) shows the last node before the crash is `MUL_MAT ne=1,2,8192,1`. Bisecting backend options: `GGML_VK_DISABLE_COOPMAT=1` fixes it; `GGML_VK_DISABLE_COOPMAT2=1`, `GGML_VK_DISABLE_FUSION=1`, `GGML_VK_DISABLE_GRAPH_OPTIMIZE=1`, `GGML_VK_FORCE_MMVQ=1`, `GGML_VK_DISABLE_NARROW_MUL_MAT=1`, `-fa off` do not. So it appears to be specific to the cooperative-matrix v1 path, not flash attention or the hc_post fusion (PR #33710 is a perf-only fusion and does not fix it).

With coopmat1 disabled the model runs fine and much faster: pp 373 t/s @2.6K, 402 t/s @10K, 254 t/s @32K tokens, tg ~27 t/s.

The backend capability probe only ever runs with `n_tokens_probe = 1`, while coopmat1/mul_mat take different paths at `n_tokens == 1` vs `>= 2`, so this class of bug is not caught at startup.
