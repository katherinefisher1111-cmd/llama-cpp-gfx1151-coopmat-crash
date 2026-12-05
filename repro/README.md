# 复现步骤

前置（路径按自己机器改）：

```powershell
$BIN   = 'C:\llama-new2\llama-cli.exe'      # 任意 Vulkan 构建（官方 b12995 即可）
$MODEL = 'C:\models\Qwen4-35B-A3B-abliterated-Q8\Qwen4-35B-A3B-abliterated-UD-Q8_K_XL-00001-of-00002.gguf'
```

模型是两分片 GGUF，**加载第一片即可**，llama.cpp 会自动找第二片。

## 1. 复现崩溃

```powershell
# 崩溃：2 个 token（BOS + "hi"）
& $BIN -m $MODEL -ngl 999 -c 2048 -n 8 --no-warmup -p "hi"
"exit=$LASTEXITCODE"   # 期望 -1073740791 (0xC0000409)
```

注意：**stderr 里什么都看不到**，崩溃是静默 fastfail。这是本 bug 的一个特征。

## 2. 验证绕过

```powershell
$env:GGML_VK_DISABLE_COOPMAT = '1'
& $BIN -m $MODEL -ngl 999 -c 8192 -n 16 --no-warmup -p "hi"
"exit=$LASTEXITCODE"   # 期望 0，并打印 Prompt/Generation 速度
Remove-Item Env:GGML_VK_DISABLE_COOPMAT
```

对照实验：把环境变量换成 `GGML_VK_DISABLE_COOPMAT2=1`，应当仍然崩溃——这说明问题在
coopmat1 而不是 coopmat2。

## 3. 二分全部开关

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\bisect.ps1
```

每个开关跑一次，每次约 60–90 秒（大部分时间花在加载 58.9 GB 模型上）；脚本把结果写到同目录的
`bisect-output.txt`。完整 12 项结果见 [`../evidence/bisect-results.md`](../evidence/bisect-results.md)。

**注意**：显存只够同时跑一个实例，脚本里已有 `Stop-Process llama-cli` 串行保护。

## 4. 看崩溃点（可选）

```powershell
$env:GGML_VK_TRACE = '1'
& $BIN -m $MODEL -ngl 999 -c 2048 -n 8 --no-warmup -p "hi"
```

需要先应用 [`../patch/instrumentation.diff`](../patch/instrumentation.diff)。最后一行应当是
`[vktrace] 182 MUL_MAT ne=1,2,8192,1`。

## 关于 `-ub 1`

`-ub 1` 只对短提示词有效：提示词超过约 4 000 token 后照样崩。**不要把它当成修复**，
本文档第 2 步的 `GGML_VK_DISABLE_COOPMAT=1` 才是稳定绕过。
