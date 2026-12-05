# 5-minute check (2 runs)
# Usage: powershell -NoProfile -ExecutionPolicy Bypass -File quick-check.ps1

$BIN   = 'C:\llama-new2\llama-cli.exe'   # any Vulkan build of llama.cpp
$MODEL = 'C:\models\Qwen4-35B-A3B-abliterated-Q8\Qwen4-35B-A3B-abliterated-UD-Q8_K_XL-00001-of-00002.gguf'

if (-not (Test-Path $BIN))   { throw "找不到 llama-cli.exe，请改脚本里的 `$BIN" }
if (-not (Test-Path $MODEL)) { throw "找不到模型，请改脚本里的 `$MODEL（指向两分片中的第一片即可）" }

function Show-Result {
    param([string]$Label, [int]$Code, [string]$OutFile)
    $gen = ((Get-Content $OutFile -Raw -ErrorAction SilentlyContinue) -split "`n" |
            Where-Object { $_ -match 'Prompt:|Generation:' }) -join ' '
    $verdict = switch ($Code) {
        0            { 'OK (no crash)' }
        -1073740791  { 'CRASH 0xC0000409 (expected for run 1)' }
        default      { "exit=$Code" }
    }
    "{0,-28} {1,-40} {2}" -f $Label, $verdict, $gen.Trim()
}

# ---------- run 1: should crash ----------
Get-Process llama-cli -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 500
$p1 = Start-Process -FilePath $BIN -NoNewWindow -Wait -PassThru `
      -ArgumentList @('-m',$MODEL,'-ngl','999','-c','2048','-n','8','--no-warmup','-p','hi') `
      -RedirectStandardOutput "$env:TEMP\qc1.out" -RedirectStandardError "$env:TEMP\qc1.err"
Show-Result 'default ubatch (2 tokens)' $p1.ExitCode "$env:TEMP\qc1.out"

# ---------- run 2: should pass ----------
Get-Process llama-cli -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 500
$env:GGML_VK_DISABLE_COOPMAT = '1'
try {
    $p2 = Start-Process -FilePath $BIN -NoNewWindow -Wait -PassThru `
          -ArgumentList @('-m',$MODEL,'-ngl','999','-c','2048','-n','8','--no-warmup','-p','hi') `
          -RedirectStandardOutput "$env:TEMP\qc2.out" -RedirectStandardError "$env:TEMP\qc2.err"
    Show-Result 'GGML_VK_DISABLE_COOPMAT=1' $p2.ExitCode "$env:TEMP\qc2.out"
}
finally {
    Remove-Item Env:GGML_VK_DISABLE_COOPMAT -ErrorAction SilentlyContinue
}

Write-Host ''
Write-Host 'If run 1 crashes and run 2 passes, you have reproduced the bug.'
Write-Host 'Full 11-case bisection: repro/bisect.ps1'
