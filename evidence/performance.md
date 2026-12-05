# 关闭 coopmat1 之后的实测性能

设备：gfx1151 (Radeon 8060S)，Vulkan 后端，`GGML_VK_DISABLE_COOPMAT=1`，默认批处理（无 -ub 1）
模型：Qwen4-35B-A3B abliterated UD-Q8_K_XL，上下文 131072

| 提示词长度 | prefill | generation | 总耗时 | 备注 |
|---|---|---|---|---|
| ~100 token（"hi"） | 65.5 t/s | 28.0 t/s | — | 短对话 |
| 2 628 token | 373 t/s | 26.9 t/s | 49 s | 含首次加载 40 s |
| 3 375 token（带 12 个 tools 定义） | 440 t/s | — | 9 s | 模拟 Open WebUI |
| 10 428 token | 402 t/s | 26.3 t/s | 23 s | |
| 32 528 token | 254 t/s | 25.7 t/s | 90 s | 128K 上下文下可用 |

对照（`-ub 1` 绕过方案）：prefill 约 30 t/s，且提示词超过约 4 000 token 仍会崩。

结论：关闭 coopmat1 后，预填充提升 8–13 倍，且不再有提示词长度上限。