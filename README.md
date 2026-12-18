# App Service Builder: Flask sample

A Flask 3.1 application on Python 3.14, served by Gunicorn, used as a framework-compatibility test fixture for
[Azure App Service Builder](https://builder.appservice.azure.com/docs/). It exercises the Flask server features
that are most sensitive to Builder's proxy path: Jinja server rendering, forwarded host and scheme handling,
CSRF-protected form posts, and streamed responses (chunked HTML, text, and server-sent events).

**App Service Builder is in Private Preview. Use this sample for development and testing, not as a production
application template.** Every result below was produced locally, directly and behind a local simulator of the
Builder proxy path. Nothing here establishes that a feature works on a deployed Builder app.

## Feature test matrix

`scripts/verify.ps1` checks every row. "Expected to work" means it passed behind the local Builder proxy
simulator; it has not been verified on a deployed Builder app.

| Feature | Route | How `verify.ps1` checks it | Builder expectation |
|---|---|---|---|
| Home page | `/` | 200 and contains `Flask is running` | Expected to work |
| Health check | `/api/health` (also `/health`) | 200 and `{"status":"ok"}` | Expected to work |
| Version info | `/api/version` | 200 and `"app":"flask"`; also reports Flask, Werkzeug, Flask-WTF, Python, and server versions | Expected to work |
| Jinja SSR with request-time data | `/dynamic` | 200 and `Dynamic server-rendered page` | Expected to work |
| Dynamic route | `/products/widget-1` | 200 and `Widget 1` | Expected to work |
| Real 404 + custom 404 template | `/products/unknown`, `/missing-page` | 404 and `Flask page not found`; `/api/missing` returns JSON 404 | Expected to work |
| Redirect | `/legacy` | 302 with `Location: /` (relative) | Expected to work |
| `after_request` response header | `/middleware-check` | 200 and `x-builder-apps-proxy: active` | Expected to work |
| Static file | `/static/sample.txt` | 200 and file contents | Expected to work |
| Forwarded host and scheme (`ProxyFix`) | `/api/whoami` | `request.host` equals the public host, `request.scheme` equals the expected public scheme, and `url_for(..., _external=True)` builds the public URL | Expected to work |
| Form POST with CSRF token | `/form` | GET token + session cookie, then POST with `Origin`/`Referer` = public origin returns 200 `Form submitted: Builder` | Expected to work |
| Cross-origin POST rejected | `/form` | POST from `Origin: https://evil.example` without a token returns 400 `The CSRF token is missing.`; forged token returns 400 | Expected to work |
| HTTPS Referer check (`WTF_CSRF_SSL_STRICT`) | `/form` | With `-ExpectedScheme https`: valid token with foreign `Referer` returns 400 `The referrer does not match the host.` | Expected to work |
| Streaming HTML (`stream_with_context`) | `/streaming` | Shell arrives immediately, deferred section ~2 s later; first bytes ≥ 1 s before completion | Expected to work |
| Streaming text | `/api/stream` | 5 `text/plain` chunks 500 ms apart; first bytes ≥ 1 s before completion | Expected to work |
| Server-sent events | `/api/events` | `text/event-stream`, 5 `tick` events 500 ms apart then `done`; first bytes ≥ 1 s before completion | Expected to work |
| Long-lived SSE (> 100 s idle) | — | Not tested. Builder closes a response after 100 s without bytes; send a comment heartbeat (`: ping`) more often than that | Untested on Builder |

## How the app is served

`builder.yaml` declares one Python web component:

```yaml
components:
  - name: web
    role: web
    platform: python
    platformVersion: "3.14"
    path: /
    run:
      port: 8000
      start: gunicorn --bind 0.0.0.0:8000 --workers 2 --worker-class gthread --threads 8 --preload --access-logfile - app:app
      healthCheckPath: /api/health
```

Builder's Oryx build installs `requirements.txt` and runs the start command. `requirements.in` lists the direct
dependencies (Flask, Flask-WTF, Gunicorn); `requirements.txt` is the fully pinned lock generated from it with
`uv pip compile` (command in the file header). Test-only tools (pytest, Waitress) are in `requirements-dev.txt`.

### Why the `gthread` worker

Gunicorn's default `sync` worker serves one request per process, so an open stream or SSE connection blocks that
whole worker. The `gthread` worker serves each request on its own thread: 2 workers × 8 threads allow 16
concurrent requests, including long streams, without blocking others. Gunicorn's worker timeout watches the
worker's main loop, not individual request threads, so a long stream is not killed by `--timeout`. Increase
`--threads` if you expect more simultaneous open streams. `gevent` would scale further but adds a dependency and
monkey-patching; `gthread` needs neither.

`--preload` imports the app once in the Gunicorn master so both workers share the same fallback `SECRET_KEY`.

### Secret key

Flask-WTF signs the CSRF token into Flask's session cookie with `SECRET_KEY`. If the `SECRET_KEY` environment
variable is unset, the app generates a random key at startup. That works for one replica, but tokens become
invalid after a restart or on another replica. Set a `SECRET_KEY` variable in Builder, or set **Maximum
replicas = 1** while testing. Never commit the value.

## Proxy configuration and caveats

Builder's request path is client → Envoy → YARP → internal ADC proxy → app. The app receives `Host: <internal ADC
host>`; the public host arrives only in `X-Forwarded-Host`, with `X-Forwarded-Proto: https`.

- **`ProxyFix(x_for=1, x_proto=1, x_host=1)`** in `app.py` makes `request.host`, `request.scheme`,
  `url_for(_external=True)`, and redirects use the public host and HTTPS. Without it, `request.host` is the
  internal ADC host.
- **Flask-WTF's HTTPS Referer check depends on it.** With `WTF_CSRF_SSL_STRICT` (the default), an HTTPS POST must
  carry a `Referer` matching `https://<request.host>/`. Behind Builder, `request.host` is only the public host
  because of `ProxyFix`; without it, every HTTPS form post fails with `The referrer does not match the host.`
  CSRF protection stays enabled; nothing is disabled.
- **Gunicorn's own forwarded handling** trusts `X-Forwarded-Proto` only from `FORWARDED_ALLOW_IPS`
  (default `127.0.0.1,::1`). Builder's proxy is not loopback, so Gunicorn alone would report `http`;
  `ProxyFix` supplies the scheme. Gunicorn passes `X-Forwarded-Host` through to the app unchanged.
- **Waitress (local Windows runs only)** strips `X-Forwarded-*` by default in Waitress 3.
  `scripts/serve_waitress.py` sets `clear_untrusted_proxy_headers=False` so `ProxyFix` sees them.
- **Simulator scheme mismatch.** The simulator is plain HTTP but tells the app `X-Forwarded-Proto: https`.
  A real browser on Builder uses HTTPS, so its `Origin`/`Referer` are `https://...`. When verifying through the
  simulator, pass `-ExpectedScheme https` so `verify.ps1` sends the `https://` origin a browser would send.
  Sending `http://localhost:<port>/form` as Referer fails the HTTPS Referer check with HTTP 400.
- **Idle timeout.** Builder closes responses after 100 s with no bytes and caps stream duration at about
  35 minutes. Open streams do not keep a scaled-to-zero app awake.
- Streaming routes send `Cache-Control: no-cache, no-transform` and `X-Accel-Buffering: no`.

## Run locally

Prerequisites: Python 3.14, PowerShell 7 for `verify.ps1`, and Node.js 24 for the proxy simulator.

### Linux or macOS (Gunicorn, the same server Builder runs)

```sh
python3.14 -m venv .venv
. .venv/bin/activate
python -m pip install -r requirements-dev.txt
python -m pytest -q
gunicorn --bind 0.0.0.0:8000 --workers 2 --worker-class gthread --threads 8 --preload --access-logfile - app:app
```

### Windows (Waitress, local development only)

Gunicorn does not run on Windows. Use Waitress for local runs; Builder still runs Gunicorn.

```powershell
py -3.14 -m venv .venv
.\.venv\Scripts\python -m pip install -r requirements-dev.txt
.\.venv\Scripts\python -m pytest -q
$env:PORT = "8000"; .\.venv\Scripts\python scripts\serve_waitress.py
```

Open `http://localhost:8000/`.

## Verify

With the app running on port 8000:

```powershell
# Directly against the app
pwsh -NoProfile -File ./scripts/verify.ps1 -BaseUrl http://localhost:8000

# Behind the local Builder proxy simulator
node scripts/builder-proxy-sim.mjs --target http://127.0.0.1:8000 --port 9080
pwsh -NoProfile -File ./scripts/verify.ps1 -BaseUrl http://localhost:9080 -ExpectedScheme https

# A deployed app
pwsh -NoProfile -File ./scripts/verify.ps1 -BaseUrl https://<app-runtime-url>
```

The script prints a `PASS` line per check, throws on the first failure, and ends with
`All Flask endpoint checks passed.` Streaming checks read with `HttpCompletionOption.ResponseHeadersRead` and fail
if the response is buffered (first bytes less than 1 s before completion).

GitHub Actions (`.github/workflows/validate.yml`) runs pytest, then starts the exact `run.start` command from
`builder.yaml` with Gunicorn on Ubuntu and runs `verify.ps1` directly and behind the simulator.

## Deploy with App Service Builder

Builder deploys committed GitHub source, not local files.

**Portal:** follow the [Portal quickstart](https://builder.appservice.azure.com/docs/quickstarts/portal/). Fork
this repository, connect GitHub, create an app from your fork's `main` branch with the repository root as the
source directory, start a deployment, and wait for a successful terminal status. Optionally add a `SECRET_KEY`
variable before deploying.

**CLI:** use `builder app create` as described in the
[Builder CLI quickstart](https://builder.appservice.azure.com/docs/quickstarts/builder-cli/).

Then run `verify.ps1 -BaseUrl https://<app-runtime-url>`.

## Resources and contributions

- [App Service Builder documentation](https://builder.appservice.azure.com/docs/)
- [Manifest guide](https://builder.appservice.azure.com/docs/guides/builder-yaml/)
- [Flask proxy setup](https://flask.palletsprojects.com/en/stable/deploying/proxy_fix/)
- [Flask streaming](https://flask.palletsprojects.com/en/stable/patterns/streaming/)
- [Gunicorn worker types](https://docs.gunicorn.org/en/stable/design.html)
- [Contributing](CONTRIBUTING.md) · [Code of Conduct](.github/CODE_OF_CONDUCT.md) · [Security](SECURITY.md) ·
  [Changelog](CHANGELOG.md) · [MIT license](LICENSE.md)
