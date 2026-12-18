"""Local Windows-only server for development. Builder runs Gunicorn (see builder.yaml)."""

import os
import sys
from pathlib import Path

from waitress import serve

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from app import app  # noqa: E402

if __name__ == "__main__":
    serve(
        app,
        host=os.environ.get("HOST", "127.0.0.1"),
        port=int(os.environ.get("PORT", "8000")),
        threads=16,
        # Waitress 3 strips X-Forwarded-* by default; pass them through so ProxyFix in app.py handles them like Gunicorn.
        clear_untrusted_proxy_headers=False,
    )
