# Contributing to App Service Builder: Flask sample

This project welcomes contributions and suggestions.

## Contributor License Agreement

Most contributions require a Contributor License Agreement (CLA) declaring
that you have the right to grant us the rights to use your contribution.
See [Microsoft Contributor License Agreements](https://cla.opensource.microsoft.com/).
Follow any CLA instructions shown on your pull request.

## Code of Conduct

This project follows the
[Microsoft Open Source Code of Conduct](.github/CODE_OF_CONDUCT.md).

## Issues and feature requests

Search [existing issues](https://github.com/ShilpiRach/flask/issues)
before opening a new one. Include reproduction steps, expected and actual
behavior, Python version, server (Gunicorn or Waitress), operating system, and sanitized logs.
For larger changes, open an issue to discuss the proposal first.

Do not include credentials, private environment values, or other sensitive
information. For security concerns, follow [the security policy](SECURITY.md)
instead of opening a public issue.

## Development and pull requests

1. Fork the repository and create a branch for your change.
2. Create a Python 3.14 virtual environment and run `python -m pip install -r requirements-dev.txt`.
3. Keep the sample standalone, small, and free of external service dependencies.
4. Add or update tests for behavior changes and update relevant documentation.
   Every feature listed in the README must be exercised by `scripts/verify.ps1`.
5. Run the checks below and describe the changes and results in your pull request.

```sh
python -m pytest -q
```

For startup, routing, form, or streaming changes, run the server and `scripts/verify.ps1`
directly and behind `scripts/builder-proxy-sim.mjs` as described in [the README](README.md).

Preserve the `/api/health` response and the startup contract in `builder.yaml`.
Local tests do not replace deployment verification when the manifest changes.
Do not commit `.venv/`, `__pycache__/`, environment files, credentials, or logs.
