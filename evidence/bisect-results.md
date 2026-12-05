# 后端特性开关二分结果

方法：每次只改一个开关，其余不变。命令模板：

```powershell
$env:GGML_VK_<开关> = '1'
llama-cli.exe -m Qwen4-...-00001-of-00002.gguf -ngl 999 -c 2048 -n 8 --no-warmup -p "hi"
```

| 开关 / 参数 | 结果 | 备注 |
|---|---|---|
| （基线，默认） | 崩溃 0xC0000409 | token 数 2 |
| `-ub 1` | 通过 | 30 t/s / 29 t/s（**仅短提示词**；提示词 > 约 4 000 token 仍崩，不算修复） |
| `-ub 2` | 崩溃 | 说明阈值就是 2 |
| `-ub 4` | 崩溃 | |
| `-fa off` | 崩溃 | 与 flash attention 开关无关 |
| `-fa on` | 崩溃 | |
| `GGML_VK_DISABLE_FUSION=1` | 崩溃 | 融合全部关闭仍崩 |
| `GGML_VK_DISABLE_GRAPH_OPTIMIZE=1` | 崩溃 | |
| `GGML_VK_FORCE_MMVQ=1` | 崩溃 | 强制走 mat-vec 无效 |
| `GGML_VK_DISABLE_NARROW_MUL_MAT=1` | 崩溃 | |
| `GGML_VK_DISABLE_GDN_CHUNKED=1` | 崩溃 | SSM/GDN 分块路径排除 |
| `GGML_VK_DISABLE_COOPMAT2=1` | 崩溃 | 只关 coopmat2 无效 |
| **`GGML_VK_DISABLE_COOPMAT=1`** | **通过** | 只关 coopmat1 即修复 |
| `GGML_VK_DISABLE_COOPMAT=1` + `COOPMAT2=1` | 通过 | 同上 |

结论：问题在 |cooperative matrix v1（coopmat1）| 的路径里。