param(
    [Parameter(Mandatory = $true)]
    [ValidatePattern("^https?://")]
    [string]$BaseUrl,

    # Scheme Flask should report in /api/whoami. Defaults to the BaseUrl scheme. Use "https" when
    # verifying through the local Builder proxy simulator, which sends X-Forwarded-Proto: https.
    [ValidateSet("http", "https")]
    [string]$ExpectedScheme
)

$ErrorActionPreference = "Stop"
$base = $BaseUrl.TrimEnd("/")
$baseUri = [Uri]$base
if (-not $ExpectedScheme) { $ExpectedScheme = $baseUri.Scheme }
# The origin a browser sends for the public URL. Behind the simulator the client speaks HTTP to the
# simulator while the app is told X-Forwarded-Proto: https, so the browser-equivalent origin is https.
$publicOrigin = "${ExpectedScheme}://$($baseUri.Authority)"

function New-Client {
    param([switch]$NoRedirect)
    $handler = [System.Net.Http.HttpClientHandler]::new()
    $handler.AllowAutoRedirect = -not $NoRedirect
    $handler.UseCookies = $true
    $handler.CookieContainer = [System.Net.CookieContainer]::new()
    $client = [System.Net.Http.HttpClient]::new($handler)
    $client.Timeout = [TimeSpan]::FromSeconds(60)
    return $client
}

function Assert-Response {
    param(
        [string]$Path,
        [int]$ExpectedStatus,
        [string]$ExpectedContent,
        [hashtable]$ExpectedHeaders = @{}
    )

    try {
        $response = Invoke-WebRequest -Uri "$base$Path" -SkipHttpErrorCheck
    }
    catch {
        throw "Request to $Path failed: $($_.Exception.Message)"
    }

    if ($response.StatusCode -ne $ExpectedStatus) {
        throw "$Path returned $($response.StatusCode); expected $ExpectedStatus."
    }

    $content = if ($response.Content -is [byte[]]) { [Text.Encoding]::UTF8.GetString($response.Content) } else { $response.Content }
    if ($ExpectedContent -and $content -notmatch [regex]::Escape($ExpectedContent)) {
        throw "$Path did not contain expected content: $ExpectedContent"
    }

    foreach ($header in $ExpectedHeaders.GetEnumerator()) {
        $actual = $response.Headers[$header.Key] -join ","
        if ($actual -ne $header.Value) {
            throw "$Path header $($header.Key) was '$actual'; expected '$($header.Value)'."
        }
    }

    Write-Host "PASS $Path ($ExpectedStatus)"
}

function Assert-Redirect {
    param([string]$Path, [int]$ExpectedStatus, [string]$ExpectedLocation)

    $client = New-Client -NoRedirect
    try {
        $response = $client.GetAsync("$base$Path").GetAwaiter().GetResult()
        $statusCode = [int]$response.StatusCode
        $location = $response.Headers.Location.OriginalString
        if ($statusCode -ne $ExpectedStatus) { throw "$Path returned $statusCode; expected $ExpectedStatus." }
        if ($location -ne $ExpectedLocation) { throw "$Path redirected to '$location'; expected '$ExpectedLocation'." }
        Write-Host "PASS $Path ($ExpectedStatus -> $ExpectedLocation)"
    }
    finally {
        $client.Dispose()
    }
}

function Assert-Whoami {
    $info = Invoke-RestMethod -Uri "$base/api/whoami"
    $expectedHost = $baseUri.Authority
    $expectedExternal = "${ExpectedScheme}://$expectedHost/"
    if ($info.host -ne $expectedHost) { throw "/api/whoami host was '$($info.host)'; expected '$expectedHost'." }
    if ($info.scheme -ne $ExpectedScheme) { throw "/api/whoami scheme was '$($info.scheme)'; expected '$ExpectedScheme'." }
    if ($info.externalHomeUrl -ne $expectedExternal) {
        throw "/api/whoami externalHomeUrl was '$($info.externalHomeUrl)'; expected '$expectedExternal'."
    }
    Write-Host "PASS /api/whoami (host=$($info.host), scheme=$($info.scheme), url_for external=$($info.externalHomeUrl))"
}

function Send-FormPost {
    param($Client, [hashtable]$Fields, [string]$Origin, [string]$Referer)

    $pairs = [System.Collections.Generic.List[System.Collections.Generic.KeyValuePair[string, string]]]::new()
    foreach ($field in $Fields.GetEnumerator()) {
        $pairs.Add([System.Collections.Generic.KeyValuePair[string, string]]::new($field.Key, $field.Value))
    }
    $request = [System.Net.Http.HttpRequestMessage]::new([System.Net.Http.HttpMethod]::Post, "$base/form")
    $request.Content = [System.Net.Http.FormUrlEncodedContent]::new($pairs)
    if ($Origin) { $request.Headers.Add("Origin", $Origin) }
    if ($Referer) { $request.Headers.Referrer = [Uri]$Referer }
    $response = $Client.SendAsync($request).GetAwaiter().GetResult()
    return [pscustomobject]@{
        Status = [int]$response.StatusCode
        Body   = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult()
    }
}

function Assert-Form {
    $client = New-Client
    try {
        $page = $client.GetStringAsync("$base/form").GetAwaiter().GetResult()
        $match = [regex]::Match($page, 'name="csrf_token" type="hidden" value="([^"]+)"')
        if (-not $match.Success) { throw "/form did not render a csrf_token field." }
        $token = $match.Groups[1].Value

        $ok = Send-FormPost -Client $client -Fields @{ csrf_token = $token; name = "Builder" } -Origin $publicOrigin -Referer "$publicOrigin/form"
        if ($ok.Status -ne 200 -or $ok.Body -notmatch "Form submitted: Builder") {
            throw "Same-origin form POST returned $($ok.Status); expected 200 with 'Form submitted: Builder'. Body: $($ok.Body)"
        }
        Write-Host "PASS POST /form same-origin with CSRF token (200, Origin=$publicOrigin)"

        $evil = Send-FormPost -Client (New-Client) -Fields @{ name = "Mallory" } -Origin "https://evil.example" -Referer "https://evil.example/attack"
        if ($evil.Status -ne 400 -or $evil.Body -notmatch "The CSRF token is missing") {
            throw "Cross-origin POST without token returned $($evil.Status); expected 400 'The CSRF token is missing'."
        }
        Write-Host "PASS POST /form cross-origin without CSRF token rejected (400)"

        $badToken = Send-FormPost -Client $client -Fields @{ csrf_token = "forged"; name = "Mallory" } -Origin $publicOrigin -Referer "$publicOrigin/form"
        if ($badToken.Status -ne 400 -or $badToken.Body -notmatch "The CSRF token is invalid") {
            throw "POST with forged token returned $($badToken.Status); expected 400 'The CSRF token is invalid'."
        }
        Write-Host "PASS POST /form with forged CSRF token rejected (400)"

        if ($ExpectedScheme -eq "https") {
            # WTF_CSRF_SSL_STRICT: on HTTPS the Referer must match https://<request.host>/.
            $wrongReferer = Send-FormPost -Client $client -Fields @{ csrf_token = $token; name = "Mallory" } -Origin "https://evil.example" -Referer "https://evil.example/attack"
            if ($wrongReferer.Status -ne 400 -or $wrongReferer.Body -notmatch "The referrer does not match the host") {
                throw "HTTPS POST with valid token but foreign Referer returned $($wrongReferer.Status); expected 400 'The referrer does not match the host'."
            }
            Write-Host "PASS POST /form with valid token but cross-origin Referer rejected over HTTPS (400, WTF_CSRF_SSL_STRICT)"
        }
        else {
            Write-Host "INFO Referer check (WTF_CSRF_SSL_STRICT) applies only to HTTPS requests; not exercised at $ExpectedScheme."
        }
    }
    finally {
        $client.Dispose()
    }
}

function Assert-Streaming {
    param([string]$Path, [string]$FirstMarker, [string]$LastMarker, [string]$ExpectedContentType)

    $client = New-Client
    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        $response = $client.GetAsync("$base$Path", [System.Net.Http.HttpCompletionOption]::ResponseHeadersRead).GetAwaiter().GetResult()
        if ([int]$response.StatusCode -ne 200) { throw "$Path returned $([int]$response.StatusCode); expected 200." }
        $mediaType = $response.Content.Headers.ContentType.MediaType
        if ($mediaType -ne $ExpectedContentType) { throw "$Path content type was '$mediaType'; expected '$ExpectedContentType'." }

        $stream = $response.Content.ReadAsStreamAsync().GetAwaiter().GetResult()
        $buffer = [byte[]]::new(8192)
        $text = [System.Text.StringBuilder]::new()
        $firstAt = $null
        while (($read = $stream.ReadAsync($buffer, 0, $buffer.Length).GetAwaiter().GetResult()) -gt 0) {
            [void]$text.Append([Text.Encoding]::UTF8.GetString($buffer, 0, $read))
            if ($null -eq $firstAt -and $text.ToString().Contains($FirstMarker)) { $firstAt = $stopwatch.Elapsed.TotalSeconds }
        }
        $doneAt = $stopwatch.Elapsed.TotalSeconds
        $body = $text.ToString()

        if ($null -eq $firstAt) { throw "$Path never returned first marker '$FirstMarker'." }
        if (-not $body.Contains($LastMarker)) { throw "$Path never returned final marker '$LastMarker'." }
        $gap = $doneAt - $firstAt
        if ($gap -lt 1.0) {
            throw ("$Path appears buffered: first bytes at {0:N2}s, complete at {1:N2}s (gap {2:N2}s < 1s)." -f $firstAt, $doneAt, $gap)
        }
        Write-Host ("PASS $Path streamed (first bytes {0:N2}s, complete {1:N2}s)" -f $firstAt, $doneAt)
    }
    finally {
        $client.Dispose()
    }
}

Assert-Response -Path "/" -ExpectedStatus 200 -ExpectedContent "Flask is running"
Assert-Response -Path "/api/health" -ExpectedStatus 200 -ExpectedContent '"status":"ok"'
Assert-Response -Path "/health" -ExpectedStatus 200 -ExpectedContent '"status":"ok"'
Assert-Response -Path "/api/version" -ExpectedStatus 200 -ExpectedContent '"app":"flask"'
Assert-Response -Path "/dynamic" -ExpectedStatus 200 -ExpectedContent "Dynamic server-rendered page"
Assert-Response -Path "/products/widget-1" -ExpectedStatus 200 -ExpectedContent "Widget 1"
Assert-Response -Path "/products/unknown" -ExpectedStatus 404 -ExpectedContent "Flask page not found"
Assert-Response -Path "/missing-page" -ExpectedStatus 404 -ExpectedContent "Flask page not found"
Assert-Response -Path "/api/missing" -ExpectedStatus 404 -ExpectedContent '"error":"not_found"'
Assert-Redirect -Path "/legacy" -ExpectedStatus 302 -ExpectedLocation "/"
Assert-Response -Path "/middleware-check" -ExpectedStatus 200 -ExpectedContent "after_request hook check" -ExpectedHeaders @{
    "x-builder-apps-proxy" = "active"
}
Assert-Response -Path "/static/sample.txt" -ExpectedStatus 200 -ExpectedContent "Static file served by Flask"
Assert-Whoami
Assert-Form
Assert-Streaming -Path "/streaming" -FirstMarker "Streaming shell rendered" -LastMarker "Deferred section resolved" -ExpectedContentType "text/html"
Assert-Streaming -Path "/api/stream" -FirstMarker "chunk 1 of 5" -LastMarker "chunk 5 of 5" -ExpectedContentType "text/plain"
Assert-Streaming -Path "/api/events" -FirstMarker "event: tick" -LastMarker "event: done" -ExpectedContentType "text/event-stream"

Write-Host "All Flask endpoint checks passed."
