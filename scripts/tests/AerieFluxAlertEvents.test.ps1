# The delivery verdict Test-Observability's check D1.3 makes from the events
# notification-controller records on an Alert.
# Plain objects in, no cluster: the script around it cannot run in CI.
# Run by `make script-tests`; throws on the first failure.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot 'lib/Assert.ps1')
. (Join-Path $PSScriptRoot '../lib/AerieFluxAlertEvents.ps1')

function New-AlertEvent {
    # An Event as ConvertFrom-Json hands it over. Only what is passed is set:
    # a real Event has lastTimestamp or eventTime, rarely both.
    param(
        [string]$Message,
        [string]$Name = 'grafana-annotations',
        [string]$Kind = 'Alert',
        [string]$Reason = 'NotificationDispatchFailed',
        [string]$LastTimestamp,
        [string]$EventTime,
        [string]$Created = '2026-12-09T10:00:00Z'
    )
    $event = [ordered]@{
        reason         = $Reason
        message        = $Message
        involvedObject = [pscustomobject]@{ kind = $Kind; name = $Name }
        metadata       = [pscustomobject]@{ creationTimestamp = $Created }
    }
    if ($LastTimestamp) { $event.lastTimestamp = $LastTimestamp }
    if ($EventTime) { $event.eventTime = $EventTime }
    return [pscustomobject]$event
}

function New-EventList {
    param([object[]]$Items)
    return [pscustomobject]@{ items = @($Items) }
}

$alert = 'grafana-annotations'
$unauthorized = 'unable to send alert to grafana: 401 Unauthorized, token ****'

# --- events that could not be listed: not evaluated ------------------------------------
$verdict = Get-AerieAlertDispatchVerdict -EventList $null -AlertName $alert
Assert-True (-not $verdict.Passed) 'a list that is $null does not pass'
Assert-Match $verdict.Detail '^not evaluated' 'and says it was not evaluated'
$verdict = Get-AerieAlertDispatchVerdict -EventList ([pscustomobject]@{}) -AlertName $alert
Assert-True (-not $verdict.Passed) 'the probe''s {} fallback does not pass'
Assert-Match $verdict.Detail 'not evaluated - events in flux-system could not be listed' 'and says why'
Complete-Test 'events that could not be listed are not evaluated, never a pass'

# --- a real list with nothing in it passes ---------------------------------------------
$verdict = Get-AerieAlertDispatchVerdict -EventList (New-EventList @()) -AlertName $alert
Assert-True $verdict.Passed 'an empty list passes'
Assert-Match $verdict.Detail 'no NotificationDispatchFailed event' 'and says nothing failed'
Assert-Match $verdict.Detail 'expire after about an hour' 'and that the window is short'
Complete-Test 'an empty list passes'

# --- one failure fails, with the count and the message ---------------------------------
$verdict = Get-AerieAlertDispatchVerdict -EventList (New-EventList @((New-AlertEvent $unauthorized -LastTimestamp '2026-12-09T10:05:00Z'))) -AlertName $alert
Assert-True (-not $verdict.Passed) 'a failed delivery fails'
Assert-Match $verdict.Detail '^1 failed deliveries; newest: ' 'the detail holds the count'
Assert-Match $verdict.Detail '401 Unauthorized' 'and the controller''s message'
Complete-Test 'one failed delivery fails, quoting the controller'

# --- another Alert's failure and another reason are ignored ----------------------------
$noise = New-EventList @(
    (New-AlertEvent $unauthorized -Name 'some-other-alert' -LastTimestamp '2026-12-09T10:05:00Z')
    (New-AlertEvent 'reconciled' -Reason 'Progressing' -LastTimestamp '2026-12-09T10:06:00Z')
    (New-AlertEvent $unauthorized -Kind 'Provider' -LastTimestamp '2026-12-09T10:07:00Z')
)
$verdict = Get-AerieAlertDispatchVerdict -EventList $noise -AlertName $alert
Assert-True $verdict.Passed 'failures of another Alert, another reason or another kind are ignored'
Complete-Test 'events that are not this Alert''s dispatch failures are ignored'

# --- two failures: the count, and the newer message wins -------------------------------
$two = New-EventList @(
    (New-AlertEvent 'older message' -LastTimestamp '2026-12-09T10:05:00Z')
    (New-AlertEvent 'newer message' -LastTimestamp '2026-12-09T10:15:00Z')
)
$verdict = Get-AerieAlertDispatchVerdict -EventList $two -AlertName $alert
Assert-Equal '2 failed deliveries; newest: newer message' $verdict.Detail 'two failures are counted and the newer message is quoted'
$reversed = New-EventList @($two.items[1], $two.items[0])
$verdict = Get-AerieAlertDispatchVerdict -EventList $reversed -AlertName $alert
Assert-Equal '2 failed deliveries; newest: newer message' $verdict.Detail 'the order of the list does not decide which is newest'

# An event with only eventTime is placed by it, and wins over an older lastTimestamp.
$withEventTime = New-EventList @(
    (New-AlertEvent 'older message' -LastTimestamp '2026-12-09T10:05:00Z')
    (New-AlertEvent 'event time message' -EventTime '2026-12-09T10:20:00.123456Z')
)
$verdict = Get-AerieAlertDispatchVerdict -EventList $withEventTime -AlertName $alert
Assert-Equal '2 failed deliveries; newest: event time message' $verdict.Detail 'an event with only eventTime is ordered by it'

# An event with neither falls back to its creationTimestamp.
$createdOnly = New-EventList @(
    (New-AlertEvent 'older message' -LastTimestamp '2026-12-09T10:05:00Z')
    (New-AlertEvent 'created message' -Created '2026-12-09T10:30:00Z')
)
$verdict = Get-AerieAlertDispatchVerdict -EventList $createdOnly -AlertName $alert
Assert-Equal '2 failed deliveries; newest: created message' $verdict.Detail 'an event with neither time is ordered by its creationTimestamp'

# ConvertFrom-Json turns an ISO timestamp into a DateTime; that orders the same.
$parsed = '{"items":[{"reason":"NotificationDispatchFailed","message":"old","involvedObject":{"kind":"Alert","name":"grafana-annotations"},"lastTimestamp":"2026-12-09T10:05:00Z"},{"reason":"NotificationDispatchFailed","message":"new","involvedObject":{"kind":"Alert","name":"grafana-annotations"},"lastTimestamp":"2026-12-09T10:15:00Z"}]}' | ConvertFrom-Json
$verdict = Get-AerieAlertDispatchVerdict -EventList $parsed -AlertName $alert
Assert-Equal '2 failed deliveries; newest: new' $verdict.Detail 'a list parsed from JSON is ordered the same way'
Complete-Test 'two failures are counted and the newest message is quoted'

# --- a long, multi-line message becomes one short line ---------------------------------
$long = "unable to send alert:`n`tPOST http://example.invalid/api/annotations: 401`n" + ('word ' * 80)
$verdict = Get-AerieAlertDispatchVerdict -EventList (New-EventList @((New-AlertEvent $long -LastTimestamp '2026-12-09T10:05:00Z'))) -AlertName $alert
$quoted = $verdict.Detail -replace '^1 failed deliveries; newest: ', ''
Assert-True ($quoted.Length -le 160) 'the quoted message is at most 160 characters'
Assert-True ($quoted -notmatch '\s{2}|[\r\n\t]') 'and holds no newline, tab or run of spaces'
Assert-True ($quoted.EndsWith('…')) 'and ends in an ellipsis where it was cut'
Assert-Match $quoted '^unable to send alert: POST ' 'and starts where the message does'
Complete-Test 'a long multi-line message becomes one line of at most 160 characters'
