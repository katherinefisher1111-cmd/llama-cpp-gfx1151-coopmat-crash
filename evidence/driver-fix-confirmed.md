# 结论更新：这是驱动 bug，新驱动已修复（2026-12-06）

## 一句话

维护者 0cc4m 的判断是对的：崩溃发生在 AMD 的 Vulkan 驱动内部，**升级驱动后彻底消失**，不需要任何绕过参数。

## 证据链

1. **gdb 抓栈**：`__fastfail`(0xC0000409) 由 `amdvlk64.dll` 内部抛出，栈顶 20+ 帧全在驱动里
   （见 `evidence/gdb-backtrace-amdvlk.txt`）；
2. **驱动升级**：`32.0.12079.1014`（2025-08-01）→ **`32.0.32029.2010`（2026-11-18，Adrenalin 26.11.2）**，
   安装时勾了 Factory Reset；
3. **升级后对照**：

| 测试 | 升级前 | 升级后 |
|---|---|---|
| `test-backend-ops -o MUL_MAT`（coopmat1 开） | CRASH (0xC0000409)，约 34 s | **PASS 2897/2897**，约 140 s |
| `test-backend-ops -o MUL_MAT`（coopmat1 关） | PASS 2897/2897 | PASS 2897/2897 |
| Qwen4 默认 ubatch（无任何绕过） | CRASH | **PASS** |
| Qwen4 长提示词 | 不可用 | **prefill 534 t/s @10K token，gen 25 t/s** |
| 现有 12 个模型 | 正常 | **正常**（回归通过，模型数与加载均正常） |

4. **新驱动还多了能力**：`bf16: 1`（旧驱动是 0）。

## 性能对比（Qwen4，10K token 提示词）

| 配置 | prefill | generation |
|---|---|---|
| 旧驱动 + cm1 关（唯一可用方案） | 402 t/s | 26 t/s |
| 旧驱动 + `-ub 1`（更早的绕过） | 30 t/s | 28 t/s |
| **新驱动 + 默认（cm1 开）** | **534 t/s** | **25 t/s** |

## 最终结论

- **根因**：旧版 AMD Windows 驱动在 cooperative matrix v1 路径上的 bug（多 token 时 fastfail）；
- **不是** ggml 代码错误，也**不是** PR #33710 相关；
- **修复方式**：升级到 Adrenalin 26.11.2（驱动 32.0.32029.2010）或更新版本；
- **临时绕过**（旧驱动下）：`GGML_VK_DISABLE_COOPMAT=1`，代价是预填充慢约 25%；
- 本机的绕过参数已移除，恢复默认路径。

## 这个案例的价值

1. 给旧驱动用户一个明确的解法（升级驱动），而不是让他们去改代码或降级；
2. `test-backend-ops -o MUL_MAT -b Vulkan0` 是一个 4 秒级、不需要模型的复现器，
   任何人都能验证自己的机器是否有同样问题；
3. 说明「启动探测只用 1 token」这个设计盲区确实会漏掉多 token 的驱动/后端问题。
