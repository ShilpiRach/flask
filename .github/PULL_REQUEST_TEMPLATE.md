## Purpose

Describe the change and link any related issue.

## Type of change

- [ ] Bug fix
- [ ] Feature
- [ ] Documentation
- [ ] Tests or maintenance

## Validation

- [ ] `python -m pip install -r requirements-dev.txt`
- [ ] `python -m pytest -q`
- [ ] `scripts/verify.ps1` against the app directly and behind `scripts/builder-proxy-sim.mjs`
- [ ] Relevant documentation and tests updated
- [ ] No secrets, environment files, or virtual environments included

For startup or routing changes, describe the endpoint checks performed and which server
(Gunicorn or local Waitress) ran them. For deployment changes, distinguish local validation
from live App Service Builder results.

## Breaking changes

Describe any changed endpoints, environment variables, or deployment behavior.
