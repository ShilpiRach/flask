# Changelog

## 1.0.0 - 2026-12-18

- Initial Flask 3.1 sample for App Service Builder on Python 3.14, served by Gunicorn (gthread workers).
- Jinja server-rendered pages, dynamic product route with a custom 404 page, redirect, `after_request`
  header, and a static file.
- `ProxyFix` configuration and `/api/whoami` for forwarded host and scheme behind the Builder proxy.
- Flask-WTF form with CSRF protection, including the HTTPS Referer check.
- Streamed HTML page (`stream_with_context`), chunked text stream, and server-sent events.
- pytest tests, `scripts/verify.ps1`, a local Builder proxy simulator, and GitHub Actions validation that runs
  the real Gunicorn start command directly and behind the simulator.
