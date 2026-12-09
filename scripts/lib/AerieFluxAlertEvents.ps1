<#
.SYNOPSIS
    Judges whether Flux's notification-controller has failed to deliver an
    Alert's events.

.DESCRIPTION
    Dot-source this from a script that holds the events of the flux-system
    namespace as a parsed `kubectl get events -o json` object:

        . (Join-Path $PSScriptRoot '..\lib\AerieFluxAlertEvents.ps1')
        $verdict = Get-AerieAlertDispatchVerdict -EventList $events -AlertName 'grafana-annotations'

    The v1beta3 Alert and Provider carry no status, so neither can report that
    it works. The one place a broken Provider shows is the controller itself:
    notification-controller records a Warning event with reason
    NotificationDispatchFailed on the Alert whenever a dispatch or a send
    fails, a Grafana 401 among them, with the token masked in the message
    (v1.9.3, internal/server/event_handlers.go). That event is what this reads.

    An event expires after about an hour, so a pass means nothing failed within
    that window. It does not prove an attempt was made.

    Plain functions over plain objects, with no cluster in sight, so the
    verdict is tested without one (scripts/tests/AerieFluxAlertEvents.test.ps1).
#>

function Get-AerieEventValue {
    <#
    .SYNOPSIS
        A dotted path into a parsed object ('involvedObject.kind'), $null when
        any step is absent - safe under Set-StrictMode.
    #>
    param(
        [AllowNull()]$Object,
        [Parameter(Mandatory)][string]$Path
    )
    $current = $Object
    foreach ($segment in $Path -split '\.') {
        if ($null -eq $current) { return $null }
        $property = $current.PSObject.Properties[$segment]
        if ($null -eq $property) { return $null }
        $current = $property.Value
    }
    return $current
}

function ConvertTo-AerieEventTime {
    <#
    .SYNOPSIS
        A timestamp as ConvertFrom-Json left it, a DateTime or the ISO string,
        as a UTC DateTime; $null when there is none or it does not parse.
    #>
    param([AllowNull()]$Value)
    if ($null -eq $Value) { return $null }
    if ($Value -is [datetime]) { return $Value.ToUniversalTime() }
    $text = [string]$Value
    if ([string]::IsNullOrWhiteSpace($text)) { return $null }
    $parsed = [datetime]::MinValue
    $styles = [Globalization.DateTimeStyles]::AssumeUniversal -bor [Globalization.DateTimeStyles]::AdjustToUniversal
    if ([datetime]::TryParse($text, [Globalization.CultureInfo]::InvariantCulture, $styles, [ref]$parsed)) { return $parsed }
    return $null
}

function Get-AerieEventWhen {
    <#
    .SYNOPSIS
        When an event last happened: lastTimestamp, else eventTime, else the
        object's creationTimestamp. The oldest possible time when it has none.
    #>
    param([AllowNull()]$Event)
    foreach ($path in 'lastTimestamp', 'eventTime', 'metadata.creationTimestamp') {
        $when = ConvertTo-AerieEventTime (Get-AerieEventValue $Event $path)
        if ($null -ne $when) { return $when }
    }
    return [datetime]::MinValue
}

function Get-AerieAlertDispatchVerdict {
    <#
    .SYNOPSIS
        Pass when the Alert has no NotificationDispatchFailed event; fail with
        the count and the newest message when it has one.

    .PARAMETER EventList
        The parsed list: an object whose `items` are the events. $null, or an
        object with no `items` (the probe's `|| echo {}` fallback), means the
        events could not be listed. A real list always carries `items`, even
        when it is empty.

    .PARAMETER AlertName
        The Alert's name. Events about another Alert, or with another reason,
        are ignored here even when the caller's selector already left them out.

    .OUTPUTS
        .Passed and .Detail.
    #>
    param(
        [AllowNull()]$EventList,
        [Parameter(Mandatory)][string]$AlertName,
        [int]$MaxLength = 160
    )

    if ($null -eq $EventList -or $null -eq $EventList.PSObject.Properties['items']) {
        return [pscustomobject]@{ Passed = $false; Detail = 'not evaluated - events in flux-system could not be listed' }
    }
    $items = $EventList.items

    $failed = @(@($items) | Where-Object {
            $_ -and
            (Get-AerieEventValue $_ 'reason') -eq 'NotificationDispatchFailed' -and
            (Get-AerieEventValue $_ 'involvedObject.kind') -eq 'Alert' -and
            (Get-AerieEventValue $_ 'involvedObject.name') -eq $AlertName
        })

    if ($failed.Count -eq 0) {
        return [pscustomobject]@{ Passed = $true; Detail = 'no NotificationDispatchFailed event (events expire after about an hour)' }
    }

    $newest = $failed | Sort-Object -Property { Get-AerieEventWhen $_ } -Descending | Select-Object -First 1
    $message = ([string](Get-AerieEventValue $newest 'message')) -replace '\s+', ' '
    $message = $message.Trim()
    if ($message.Length -gt $MaxLength) { $message = $message.Substring(0, $MaxLength - 1) + '…' }
    return [pscustomobject]@{ Passed = $false; Detail = "$($failed.Count) failed deliveries; newest: $message" }
}
