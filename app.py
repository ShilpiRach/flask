"""Flask sample for App Service Builder framework-compatibility testing."""

import os
import platform
import secrets
import time
import uuid
from datetime import UTC, datetime
from importlib.metadata import version

from flask import (
    Flask,
    Response,
    abort,
    jsonify,
    redirect,
    render_template,
    request,
    stream_with_context,
    url_for,
)
from flask_wtf import FlaskForm
from flask_wtf.csrf import CSRFError, CSRFProtect
from werkzeug.middleware.proxy_fix import ProxyFix
from wtforms import StringField
from wtforms.validators import DataRequired, Length

APP_NAME = "flask"

PRODUCTS = {
    "widget-1": {"name": "Widget 1", "price": "19.99"},
    "gadget-2": {"name": "Gadget 2", "price": "42.00"},
}

STREAM_CHUNKS = 5
STREAM_INTERVAL_SECONDS = 0.5
STREAMING_PAGE_DELAY_SECONDS = 2.0

csrf = CSRFProtect()


class MessageForm(FlaskForm):
    name = StringField("Name", validators=[DataRequired(), Length(max=80)])


def create_app(config=None):
    app = Flask(__name__)
    app.config.update(
        # Set SECRET_KEY as an app variable for stable sessions across restarts and replicas.
        SECRET_KEY=os.environ.get("SECRET_KEY") or secrets.token_hex(32),
        SESSION_COOKIE_SAMESITE="Lax",
        SESSION_COOKIE_HTTPONLY=True,
        # Kept at the Flask-WTF default: on HTTPS requests the Referer must match the request host.
        WTF_CSRF_SSL_STRICT=True,
    )
    if config:
        app.config.update(config)

    # Builder sends Host: <internal ADC host>; the public host and scheme arrive only in
    # X-Forwarded-Host and X-Forwarded-Proto. Trust exactly one proxy hop for each.
    app.wsgi_app = ProxyFix(app.wsgi_app, x_for=1, x_proto=1, x_host=1)

    csrf.init_app(app)

    @app.after_request
    def add_proxy_header(response):
        response.headers["x-builder-apps-proxy"] = "active"
        return response

    @app.errorhandler(404)
    def not_found(error):
        if request.path.startswith("/api/"):
            return jsonify(error="not_found", path=request.path), 404
        return render_template("404.html", path=request.path), 404

    @app.errorhandler(CSRFError)
    def csrf_error(error):
        return render_template("csrf_error.html", reason=error.description), 400

    @app.get("/")
    def home():
        return render_template("home.html", products=PRODUCTS)

    @app.get("/health")
    @app.get("/api/health")
    def health():
        return jsonify(status="ok")

    @app.get("/api/version")
    def api_version():
        return jsonify(
            app=APP_NAME,
            framework="Flask",
            flaskVersion=version("flask"),
            werkzeugVersion=version("werkzeug"),
            flaskWtfVersion=version("flask-wtf"),
            python=platform.python_version(),
            server=request.environ.get("SERVER_SOFTWARE", "unknown"),
        )

    @app.get("/api/whoami")
    def whoami():
        return jsonify(
            host=request.host,
            scheme=request.scheme,
            isSecure=request.is_secure,
            remoteAddr=request.remote_addr,
            externalHomeUrl=url_for("home", _external=True),
        )

    @app.get("/dynamic")
    def dynamic():
        return render_template(
            "dynamic.html",
            rendered_at=datetime.now(UTC).isoformat(),
            request_id=uuid.uuid4().hex,
            user_agent=request.headers.get("User-Agent", "unknown"),
        )

    @app.get("/products/<slug>")
    def product(slug):
        item = PRODUCTS.get(slug)
        if item is None:
            abort(404)
        return render_template("product.html", slug=slug, product=item)

    @app.get("/legacy")
    def legacy():
        return redirect(url_for("home"), code=302)

    @app.get("/middleware-check")
    def middleware_check():
        return render_template("middleware.html")

    @app.route("/form", methods=["GET", "POST"])
    def form():
        message_form = MessageForm()
        submitted = None
        if message_form.validate_on_submit():
            submitted = message_form.name.data
        status = 400 if request.method == "POST" and submitted is None else 200
        return render_template("form.html", form=message_form, submitted=submitted), status

    @app.get("/streaming")
    def streaming():
        @stream_with_context
        def generate():
            yield render_template("streaming_shell.html")
            time.sleep(STREAMING_PAGE_DELAY_SECONDS)
            yield render_template(
                "streaming_tail.html",
                resolved_at=datetime.now(UTC).isoformat(),
                path=request.path,
            )

        return Response(generate(), mimetype="text/html", headers={"X-Accel-Buffering": "no"})

    @app.get("/api/stream")
    def api_stream():
        def generate():
            for index in range(1, STREAM_CHUNKS + 1):
                yield f"chunk {index} of {STREAM_CHUNKS} at {datetime.now(UTC).isoformat()}\n"
                if index < STREAM_CHUNKS:
                    time.sleep(STREAM_INTERVAL_SECONDS)

        return Response(
            generate(),
            mimetype="text/plain",
            headers={"Cache-Control": "no-cache, no-transform", "X-Accel-Buffering": "no"},
        )

    @app.get("/api/events")
    def api_events():
        def generate():
            yield "retry: 5000\n\n"
            for index in range(1, STREAM_CHUNKS + 1):
                yield f"id: {index}\nevent: tick\ndata: {{\"index\": {index}, \"total\": {STREAM_CHUNKS}}}\n\n"
                if index < STREAM_CHUNKS:
                    time.sleep(STREAM_INTERVAL_SECONDS)
            yield "event: done\ndata: complete\n\n"

        return Response(
            generate(),
            mimetype="text/event-stream",
            headers={"Cache-Control": "no-cache, no-transform", "X-Accel-Buffering": "no"},
        )

    return app


app = create_app()
