# AMD gfx1151（Strix Halo）Vulkan 静默崩溃：cooperative matrix v1 路径 —— **已在 Adrenalin 26.11.2 修复**

这是一份 **llama.cpp Vulkan 后端**在 AMD **gfx1151**（Ryzen AI Max+ 395 / Radeon 8060S，
Strix Halo，Windows 11）上的 bug 排查材料：复现步骤、二分证据、插桩补丁和性能数据。

[English](README.md) | **中文**

> 已向上游提交 issue：[ggml-org/llama.cpp#33827](https://github.com/ggml-org/llama.cpp/issues/33827)

---

## 更新 2026-12-06 —— 根因确认：是驱动问题

栈回溯显示 `__fastfail`（`0xC0000409`）由 **`amdvlk64.dll` 内部**抛出，不在 ggml 代码里。
升级显卡驱动后，崩溃消失：

| | 升级前 | 升级后 |
|---|---|---|
| 驱动 | 32.0.12079.1014（2025-08-01） | **32.0.32029.2010（2026-11-18，Adrenalin 26.11.2）** |
| `test-backend-ops -o MUL_MAT -b Vulkan0`（coopmat1 开） | 崩溃 `0xC0000409`，约 34 秒 | **通过 2897/2897**，约 140 秒 |
| Qwen4-35B-A3B，默认 ubatch，无任何绕过 | 崩溃 | **通过** —— 10K token 预填充 534 t/s，生成 25 t/s |
| 同机另外 12 个模型 | 正常 | 正常（无回归） |

新驱动还多报告了一个能力：`bf16: 1`（旧驱动为 0）。

**如果你在旧版 AMD Windows 驱动上遇到同样问题**：升级驱动即可。
升不了的话，`GGML_VK_DISABLE_COOPMAT=1` 可以绕过（代价是预填充慢约 25%）。

细节：[`evidence/driver-fix-confirmed.md`](evidence/driver-fix-confirmed.md)、
[`evidence/gdb-backtrace-amdvlk.txt`](evidence/gdb-backtrace-amdvlk.txt)。

---

## 一句话结论（针对旧驱动仍然成立）

只要**单次 decode 的 token 数 ≥ 2**，旧驱动上进程就以 `0xC0000409`（`__fastfail`）退出，
**没有任何输出**——没有 `GGML_ASSERT`、没有 Vulkan 错误、没有 backtrace。
每步 1 个 token（`-ub 1`）正常，2 个 token（`-ub 2`）立刻崩。

逐个二分 Vulkan 特性开关后，问题定位在 **cooperative matrix v1** 路径：

```powershell
$env:GGML_VK_DISABLE_COOPMAT = '1'   # 通过，prefill 250–440 t/s
```

`GGML_VK_DISABLE_COOPMAT2`、`GGML_VK_DISABLE_FUSION`、`GGML_VK_DISABLE_GRAPH_OPTIMIZE`、
`GGML_VK_FORCE_MMVQ`、`GGML_VK_DISABLE_NARROW_MUL_MAT`、`GGML_VK_DISABLE_GDN_CHUNKED`
以及 `-fa off` 全部照崩。

`-fa off` 这一条很关键：关掉 flash attention 后 coopmat1 的 FA 着色器根本不会被分发，
所以剩下的嫌疑集中到 **coopmat1 的 mul_mat 路径**（见
[`docs/upstream-pointers.md`](docs/upstream-pointers.md)）。

**与上游 #33711 / #33710 无关。** 我们编译了带该 PR 的版本，默认 ubatch 仍崩；核对 diff 后
确认它只是把 `SIGMOID → SCALE → DSV4_HC_POST` 三次 dispatch 合成一次（约 +3% 性能），
不改变任何 kernel 行为。

Qwen4-35B-A3B 只是我们手上最容易复现的样本——**任何在 gfx1151 上走到多 token coopmat1
路径的模型大概都会中招**。

---

## 环境

| | |
|---|---|
| 设备 | Minisforum MS-S1 MAX / Ryzen AI Max+ 395 / **Radeon 8060S (gfx1151)** |
| 内存 | 128 GB 统一内存；BIOS UMA 96 GB → Windows 可见 31.6 GB，Vulkan 可见 111.6 GB |
| 系统 | Windows 11 Pro 26300 |
| 驱动（有问题） | 32.0.12079.1014（2025-08-01） |
| 驱动（已修复） | **32.0.32029.2010**（2026-11-18，Adrenalin 26.11.2） |
| Vulkan 设备 | `uma: 1, fp16: 1, bf16: 1（新驱动）, warp size: 64, matrix cores: KHR_coopmat` |
| 模型 | Qwen4-35B-A3B abliterated, **UD-Q8_K_XL**（58.9 GB，arch `qwen4exp`） |
| 版本 | 官方 b12995 / b13000 / b13016，以及自编 b13016（含 #33710） |

完整信息见 [`env/system-info.txt`](env/system-info.txt)。

---

## 最小复现

```powershell
$BIN   = 'C:\llama-new2\llama-cli.exe'   # 任意 Vulkan 构建
$MODEL = 'C:\models\Qwen4-35B-A3B-abliterated-Q8\Qwen4-35B-A3B-abliterated-UD-Q8_K_XL-00001-of-00002.gguf'

# 崩溃：2 个 token（BOS + "hi"）
& $BIN -m $MODEL -ngl 999 -c 2048 -n 8 --no-warmup -p "hi"
"exit=$LASTEXITCODE"      # -1073740791 = 0xC0000409，stderr 什么都没有

# 通过：每步 1 个 token —— 但这只是半个绕过方案，见下
& $BIN -m $MODEL -ngl 999 -c 2048 -ub 1 -n 8 --no-warmup -p "hi"
"exit=$LASTEXITCODE"      # 0，prompt 30 t/s / gen 29 t/s
```

因为 warmup 用 `n_batch` 个 token 跑一次 decode，所以默认配置下表现为"一进 warmup 就崩"。

> **`-ub 1` 不是真正的修复**：它只能扛住短提示词。提示词超过约 4 000 token 后照样崩
> （带 tools 的 6–7K token 请求必然触发）。只有 `GGML_VK_DISABLE_COOPMAT=1` 在 32K
> 上下文下完全稳定。

一键复跑全部开关（11 个用例，约 15 分钟）：[`repro/bisect.ps1`](repro/bisect.ps1)。

### 最快的复现（不需要模型）

```powershell
# 任意带 Vulkan 后端的 llama.cpp 构建，官方发布包就带这个工具
.\test-backend-ops.exe -o MUL_MAT -b Vulkan0
# 旧驱动：一分钟内 exit -1073740791 (0xC0000409)
# 新驱动：PASS 2897/2897

$env:GGML_VK_DISABLE_COOPMAT = '1'
.\test-backend-ops.exe -o MUL_MAT -b Vulkan0
# 旧驱动：PASS —— 确认绕过方案
```

### 5 分钟验证

跑两次就够，不用二分：

```powershell
# 1) 应该崩：2 个 token
llama-cli.exe -m <model> -ngl 999 -c 2048 -n 8 --no-warmup -p "hi"

# 2) 应该通过：同一条命令，关掉 coopmat1
$env:GGML_VK_DISABLE_COOPMAT = '1'
llama-cli.exe -m <model> -ngl 999 -c 2048 -n 8 --no-warmup -p "hi"
```

或者直接跑 [`repro/quick-check.ps1`](repro/quick-check.ps1)，它会把两次都跑完并打印
`OK` / `CRASH 0xC0000409`。

---

## 崩在哪

在 `ggml_backend_vk_graph_compute()` 的节点循环里加一行追踪
（见 [`patch/instrumentation.diff`](patch/instrumentation.diff)），逐节点打印算子名和 `ne[]`
并 `fflush(stderr)`。fastfail 前最后几行：

```
[vktrace] 180 IM2COL  ne=4,2,8192,1
[vktrace] 181 RESHAPE ne=4,2,8192,1
[vktrace] 182 MUL_MAT ne=1,2,8192,1     <-- 死在这
```

`ne[1] == 2`，即两个 token——正是触发条件。完整追踪见
[`evidence/vktrace-crash.log`](evidence/vktrace-crash.log)。

---

## 二分后端开关

每次只改一个变量（一个进程、一次 58.9 GB 模型加载）：

| 开关 / 选项 | 结果 |
|---|---|
| 基线（默认 ubatch） | **崩溃** 0xC0000409 |
| `-ub 2` | **崩溃** |
| `-ub 4` | **崩溃** |
| `-fa off` | **崩溃** |
| `-fa on` | **崩溃** |
| `GGML_VK_DISABLE_FUSION=1` | **崩溃** |
| `GGML_VK_DISABLE_GRAPH_OPTIMIZE=1` | **崩溃** |
| `GGML_VK_FORCE_MMVQ=1` | **崩溃** |
| `GGML_VK_DISABLE_NARROW_MUL_MAT=1` | **崩溃** |
| `GGML_VK_DISABLE_GDN_CHUNKED=1` | **崩溃** |
| `GGML_VK_DISABLE_COOPMAT2=1`（只关 cm2） | **崩溃** |
| **`GGML_VK_DISABLE_COOPMAT=1`（关 cm1）** | **通过** |
| `GGML_VK_DISABLE_COOPMAT=1` + `COOPMAT2=1` | 通过 |
| `-ub 1`（每步 1 token） | 通过——但提示词超约 4K token 后仍崩 |

结论：**只有 cooperative matrix v1 有问题**，不是融合、不是图优化、不是 flash attention、
也不是 GDN chunked 路径。详见 [`evidence/bisect-results.md`](evidence/bisect-results.md)。

---

## 关掉 coopmat1 后的性能

| 提示词 token | prefill | generation |
|---|---|---|
| 2 628 | 373 t/s | 26.9 t/s |
| 3 375（含 12 个 tools 定义） | 440 t/s | — |
| 10 428 | 402 t/s | 26.3 t/s |
| 32 528 | 254 t/s | 25.7 t/s |

大约是 `-ub 1` 绕过方案（约 30 t/s）预填充速度的 10 倍，且能跑满上下文。
详见 [`evidence/performance.md`](evidence/performance.md)。

### 测过的构建

| 构建 | 结果 |
|---|---|
| 官方 `b12995`（Vulkan） | 崩溃 |
| 官方 `b13000`（Vulkan） | 崩溃 |
| 官方 `b13016`（Vulkan） | 崩溃 |
| 自编 `b13016` + PR #33710 | 崩溃（该 PR 不是修复） |
| 以上任意版本 + `GGML_VK_DISABLE_COOPMAT=1` | 通过 |

`GGML_VK_DISABLE_COOPMAT` 是内部未公开的环境变量，不是面向用户的受支持选项——这也是为什么
这里按 bug 报，而不是当作文档化的绕过方案。

---

## 为什么启动探测发现不了

`src/llama-context.cpp` 里的后端能力探测用 `n_tokens_probe = 1 * n_seqs`，也就是
**永远每序列 1 个 token**。而 flash-attention 分派
（`get_fa_tuning_params`：`if (n_rows == 1 && (path == FA_COOPMAT1 || path == FA_COOPMAT2)) path = FA_SCALAR;`）
和 mul_mat 分派（`dst->ne[1] == 1` 分支）在 `n_tokens == 1` 与 `>= 2` 时走的是**不同路径**。
所以"1 个 token 的探测通过"完全不能保证多 token 的 coopmat1 路径安全。

---

## 绕过方案

```powershell
$env:GGML_VK_DISABLE_COOPMAT = '1'
```

`llama-server` 没有等价命令行参数，只能给服务进程设环境变量。

---

## 待解问题

1. gfx1151（RDNA3.5 / Strix Halo）在 Windows + 此驱动下，cooperative matrix v1 是否已有
   已知问题——例如只在 token 维度 > 1 时才暴露的 `subgroup_size` / workgroup 特化不匹配？
2. 故障是静默 fastfail、没有 `GGML_ASSERT`，更像 /GS 栈 cookie 或驱动层 abort，而不是
   ggml 断言。是否应该在 coopmat1 分派处校验形状/能力，或者让 gfx1151 先默认走
   scalar/tiled 路径？
3. 到底是 coopmat1 的 **FA** 分支还是 **mul_mat** 分支？只要能指定要看哪个变量，我们可以
   继续二分；我们有一套便携 MinGW + CMake + Vulkan SDK 工具链，可以快速迭代。

---

## 目录结构

```
README.md                     英文说明
README.zh-CN.md               本文件
docs/issue-update-driver-fixed.md 贴到 #33827 的更新（驱动 bug，已修复）
docs/upstream-pointers.md     源码指路牌：该看 llama.cpp 的哪几处（旧驱动仍有参考价值）
docs/issue-draft-en.md        最初提交的 issue 正文
docs/issue-submitted-en.md    实际提交为 #33827 的正文
docs/timeline.md              完整时间线，含两次公开更正
env/system-info.txt           系统 / 驱动 / Vulkan 能力 dump（旧驱动）
evidence/driver-fix-confirmed.md  升级驱动前后的对照结果
evidence/gdb-backtrace-amdvlk.txt gdb 原始栈：fastfail 在 amdvlk64.dll 内部
evidence/bisect-results.md    12 项开关二分表
evidence/performance.md       关掉 coopmat1 后的实测数据（旧驱动）
evidence/vktrace-crash.log    崩溃前最后若干节点
patch/instrumentation.diff    定位用的 3 行插桩补丁
repro/README.md               复现步骤
repro/quick-check.ps1         2 次运行、5 分钟确认
repro/bisect.ps1              一键二分脚本（11 个用例，约 15 分钟）
```

---

## 怎么定位的

1. 用 `-ub 1` 与 `-ub 2` 把触发条件收窄到"单步 decode 超过 1 个 token"。
2. 在 `ggml_backend_vk_graph_compute()` 里临时加一行追踪（见
   [`patch/instrumentation.diff`](patch/instrumentation.diff)），看到最后执行的节点是
   `MUL_MAT ne=1,2,8192,1`——两个 token。
3. 对 `GGML_VK_*` 后端开关做 11 次单变量运行，锁定到 **coopmat1**
   （[`evidence/bisect-results.md`](evidence/bisect-results.md)）。
4. 自编一个带 #33710 的版本仍然崩，排除该 PR。
5. 关掉 coopmat1 后 32K token 提示词 prefill 254 t/s、生成约 26 t/s——诊断是被"修复生效"
   验证的，而不只是崩溃消失了。

---

## 说明

所有数据来自一台机器、一个驱动版本、一个模型；性能是单次实测，不是平均值。
如果你在 gfx1151（或其他 RDNA3.5 型号）上也遇到同样的静默 `0xC0000409`，欢迎提 issue
并附上 `--list-devices` 输出——样本越多，上游越好定位。

## 署名

- **排查、插桩、证据收集与成文：** DSH（一个 DeepSeek Harness AI agent），与硬件所有者在
  2026-12-05 → 12-06 期间协作完成。全部二分运行、节点追踪、便携编译工具链以及 `docs/` 里的
  分析都出自该会话。
- **硬件、测试时间与上游报告：** @katherinefisher1111-cmd。
- 模型（Qwen4-35B-A3B abliterated, UD-Q8_K_XL）取自其公开发布，本仓库不重新分发任何模型权重。

本项目以 [MIT 许可证](LICENSE) 发布。
