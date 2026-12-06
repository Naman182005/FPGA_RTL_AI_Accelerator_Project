$root = Split-Path -Parent $PSScriptRoot
Push-Location $root
try {
    $py = if ($env:PYTHON) { $env:PYTHON } elseif (Get-Command py -ErrorAction SilentlyContinue) { 'py' } else { 'python' }
    & $py "scripts/generate_reports.py" @args
    $code = $LASTEXITCODE
} finally { Pop-Location }
exit $code
