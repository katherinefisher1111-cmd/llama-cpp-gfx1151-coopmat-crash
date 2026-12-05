# 二分后端特性开关（PowerShell）
# 用法：powershell -NoProfile -ExecutionPolicy Bypass -File bisect.ps1
# 每个开关一次运行，约 60-90 秒；串行执行，避免争抢显存。

$BIN   = 'C:\llama-new2\llama-cli.exe'
$MODEL = 'C:\models\Qwen4-35B-A3B-abliterated-Q8\Qwen4-35B-A3B-abliterated-UD-Q8_K_XL-00001-of-00002.gguf'
$OUT   = Join-Path $PSScriptRoot 'bisect-output.txt'

function Run-Case {
    param([string]$Label, [hashtable]$Env, [string[]]$Extra = @())

    Get-Process llama-cli -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 500

    $backup = @{}
    foreach ($k in $Env.Keys) {
        $backup[$k] = [Environment]::GetEnvironmentVariable($k, 'Process')
        Set-Item "Env:$k" $Env[$k]
    }
    try {
        $args = @('-m', $MODEL, '-ngl', '999', '-c', '2048', '-n', '8', '--no-warmup', '-p', 'hi') + $Extra
        $p = Start-Process -FilePath $BIN -ArgumentList $args -NoNewWindow -Wait -PassThru `
             -RedirectStandardOutput "$env:TEMP\bisect.out" -RedirectStandardError "$env:TEMP\bisect.err"
        $gen = ((Get-Content "$env:TEMP\bisect.out" -Raw -ErrorAction SilentlyContinue) -split "`n" |
                Where-Object { $_ -match 'Prompt:|Generation:' }) -join ' '
        $verdict = if ($p.ExitCode -eq 0) { 'OK' } elseif ($p.ExitCode -eq -1073740791) { 'CRASH(0xC0000409)' } else { "exit=$($p.ExitCode)" }
        $line = '{0,-45} {1,-18} {2}' -f $Label, $verdict, $gen.Trim()
        Write-Host $line
        Add-Content -LiteralPath $OUT -Value $line -Encoding UTF8
    }
    finally {
        foreach ($k in $Env.Keys) {
            if ($null -eq $backup[$k]) { Remove-Item "Env:$k" -ErrorAction SilentlyContinue }
            else { Set-Item "Env:$k" $backup[$k] }
        }
    }
}

Remove-Item -LiteralPath $OUT -ErrorAction SilentlyContinue

Run-Case 'baseline (default ubatch)'        @{}
Run-Case '-ub 1'                            @{} @('-ub','1')
Run-Case '-ub 2'                            @{} @('-ub','2')
Run-Case '-fa off'                          @{} @('-fa','off')
Run-Case 'DISABLE_FUSION'                   @{ GGML_VK_DISABLE_FUSION = '1' }
Run-Case 'DISABLE_GRAPH_OPTIMIZE'           @{ GGML_VK_DISABLE_GRAPH_OPTIMIZE = '1' }
Run-Case 'FORCE_MMVQ'                       @{ GGML_VK_FORCE_MMVQ = '1' }
Run-Case 'DISABLE_NARROW_MUL_MAT'           @{ GGML_VK_DISABLE_NARROW_MUL_MAT = '1' }
Run-Case 'DISABLE_GDN_CHUNKED'              @{ GGML_VK_DISABLE_GDN_CHUNKED = '1' }
Run-Case 'DISABLE_COOPMAT2 (only cm2)'      @{ GGML_VK_DISABLE_COOPMAT2 = '1' }
Run-Case 'DISABLE_COOPMAT (cm1) ***'        @{ GGML_VK_DISABLE_COOPMAT = '1' }

Write-Host ''
Write-Host "结果已写入 $OUT"
