$ErrorActionPreference = 'Stop'
python (Join-Path $PSScriptRoot 'run_axi_uart_boundary.py')
if ($LASTEXITCODE -ne 0) { throw 'AXI boundary simulation failed' }
