#requires -Version 7.4
$ErrorActionPreference = 'Stop'
$schemaDir = Join-Path $PSScriptRoot '../docs/ai/v1'

function Assert-AiContract {
    param([string]$Schema, [hashtable]$Message, [bool]$Expected = $true)

    $json = $Message | ConvertTo-Json -Depth 10 -Compress
    $file = Join-Path $schemaDir "$Schema.schema.json"
    $valid = Test-Json -Json $json -SchemaFile $file -ErrorAction SilentlyContinue
    if ($valid -ne $Expected) {
        throw "Unexpected validation result for $Schema (expected $Expected) on $json"
    }
}

$inference = @{
    version = 1
    requestId = 'r1'
    alias = 'fitz-auto'
    deadline = '2026-12-19T01:00:00Z'
    messages = @(@{ role = 'user'; content = 'fixture' })
    stream = $true
}
Assert-AiContract inference $inference
Assert-AiContract inference ($inference + @{ workerId = 'override' }) $false

$worker = @{
    version = 1
    workerId = 'w1'
    poolId = 'private'
    lastHeartbeatAt = '2026-12-19T00:55:00Z'
    status = 'ONLINE'
    models = @(@{ name = 'local' })
}
Assert-AiContract inventory $worker
Assert-AiContract inventory ($worker + @{ freeVramMiB = -1 }) $false

Assert-AiContract credential-validation @{ version = 1; requestId = 'r1'; scope = 'chat:write' }
Assert-AiContract credential-validation @{ version = 1; allowed = $false; reason = 'invalid' }
$grant = @{ version = 1; allowed = $true; subjectId = 'u1'; poolIds = @('private'); remainingRequests = 0 }
Assert-AiContract credential-validation $grant
Assert-AiContract credential-validation ($grant + @{ secret = 'fixture' }) $false
$grant.Remove('poolIds')
Assert-AiContract credential-validation $grant $false

$event = @{
    version = 1
    requestId = 'r1'
    sequence = 1
    at = '2026-12-19T00:56:00Z'
    type = 'assigned'
    assignments = @(@{ workerId = 'w1'; model = 'local' })
    reason = 'eligible'
}
Assert-AiContract routing-event $event
Assert-AiContract routing-event ($event + @{ prompt = 'fixture' }) $false
$event.type = 'terminated'
$event.reason = 'completed'
Assert-AiContract routing-event $event $false
$event.assignments = @()
Assert-AiContract routing-event $event
Write-Output 'AI v1 contract checks passed.'
