# 时间线（2026-12-04 ~ 12-06）

> 上游 PR #33710 于 12-04 16:02 提交，与本次崩溃**无关**（见文末更正）。

## 12-04

- 模型 Qwen4-35B-A3B（SC117 abliterated, UD-Q8_K_XL, 58.9 GB）下载完成
- llama.cpp Vulkan（b12433 → b12977 → b12995 → b13000）全部在 warmup 崩溃，退出码 `0xC0000409`
- 纯 CPU 构建正常（7–14 t/s），排除显存不足、文件损坏、`-ot` 等因素
- Ollama 0.40.21：默认自动丢弃 iGPU 跑 CPU（约 9 t/s）；强制 `OLLAMA_IGPU_ENABLE=1` 后崩在同一处；换 ROCm 库则 `unable to allocate ROCm0 buffer`（58 GB 模型 vs 31.6 GB 系统可见内存）

## 12-05

- 上游排查：issue #33711 指出 hc_post 的融合模式失配，PR #33710 提出修复（+54/−8）
- 当天验证：`-ub 1` 可绕过，29 t/s（prompt 30 t/s）；输出与 CPU 逐字符一致
- 但提示词超过约 4 000 token 后，即使 `-ub 1` 也崩（新增限制）
- 22:00 后依次验证：
  - b13007 默认 ubatch 仍崩 → 确认补丁未解决
  - Ollama 备用线（CPU）9 t/s，作为临时方案
  - Open WebUI 发现：带 tools 的请求（约 6–7 K token）必然触发崩溃
- 下载 ROCm 预编译包（b13016, 300 MB）实测：`Available devices: (none)`，ROCm 在 Windows + gfx1151 上无可用设备

## 12-06（凌晨）

- 用便携工具链从零编译 llama.cpp（winlibs GCC 14.2 + CMake + Ninja + 手工组装的 Vulkan SDK），全程**不需要管理员权限**
- 编译带 PR #33710 的版本：默认 ubatch 仍崩，`GGML_VK_DISABLE_FUSION=1` 也崩 → 证明补丁与崩溃无关
- 在 `ggml_backend_vk_graph_compute` 加节点追踪，崩溃点定位到 `MUL_MAT ne=1,2,8192,1`
- 逐个二分后端开关：**`GGML_VK_DISABLE_COOPMAT=1` 通过，`DISABLE_COOPMAT2` 无效** → 根因是 cooperative matrix v1 路径
- 关掉 coopmat1 后实测：2.6K / 10K / 32K token 提示词分别 373 / 402 / 254 t/s，生成约 27 t/s，全部正常

## 12-06（白天）—— 根因：驱动

- 维护者在 issue 里指出更可能是驱动问题
- 用 gdb 抓栈：`__fastfail`(0xC0000409) 由 `amdvlk64.dll` 内部抛出，栈顶 20+ 帧全在驱动里
- 升级驱动 `32.0.12079.1014`（2025-08-01）→ **`32.0.32029.2010`（2026-11-18，Adrenalin 26.11.2，Factory Reset 安装）**
- 升级后：`test-backend-ops -o MUL_MAT` **2897/2897 全过**；Qwen4 默认 ubatch 通过，10K token 预填充 **534 t/s**、生成 25 t/s；同机 12 个旧模型无回归
- 新驱动多报一个能力 `bf16: 1`（旧驱动 `0`）
- 本机的 `GGML_VK_DISABLE_COOPMAT=1` 绕过参数已移除，恢复默认路径

## 更正

早期把 PR #33710 当作“修复”是误判。核对 diff 后确认：它只是把 `SIGMOID → SCALE → DSV4_HC_POST` 三次 dispatch 合成一次（性能 +3%），不改变任何 kernel 行为；issue #33711 原文也写明“输出正确”。

**第二次更正（12-06 白天）**：写下“真正的崩溃原因是 coopmat1”时，我们只知道“关掉 coopmat1 就不崩”，那是**症状所在的路径**，不是根因。栈回溯和升级驱动后的复测表明：根因是**旧版 AMD Windows 驱动在 coopmat1 路径上的 bug**，llama.cpp 本身没有问题，`GGML_VK_DISABLE_COOPMAT=1` 只是绕开了这条路径。
