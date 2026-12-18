import re

import pytest

import app as app_module


@pytest.fixture()
def client():
    flask_app = app_module.create_app({"TESTING": True})
    return flask_app.test_client()


def csrf_token(html):
    match = re.search(r'name="csrf_token" type="hidden" value="([^"]+)"', html)
    assert match, "csrf_token hidden field not rendered"
    return match.group(1)


def test_home_lists_routes(client):
    response = client.get("/")
    body = response.get_data(as_text=True)
    assert response.status_code == 200
    assert "Flask is running" in body
    for route in ["/dynamic", "/products/widget-1", "/legacy", "/form", "/streaming", "/api/stream", "/api/events"]:
        assert f'href="{route}"' in body
    assert response.headers["x-builder-apps-proxy"] == "active"


def test_health_and_version(client):
    assert client.get("/api/health").get_json() == {"status": "ok"}
    assert client.get("/health").get_json() == {"status": "ok"}
    info = client.get("/api/version").get_json()
    assert info["app"] == "flask"
    assert info["framework"] == "Flask"
    assert info["flaskVersion"]


def test_dynamic_renders_per_request(client):
    first = client.get("/dynamic").get_data(as_text=True)
    second = client.get("/dynamic").get_data(as_text=True)
    assert "Dynamic server-rendered page" in first
    id_pattern = r'id="request-id">([0-9a-f]+)<'
    assert re.search(id_pattern, first).group(1) != re.search(id_pattern, second).group(1)


def test_products_and_custom_404(client):
    assert "Widget 1" in client.get("/products/widget-1").get_data(as_text=True)
    missing = client.get("/products/unknown")
    assert missing.status_code == 404
    assert "Flask page not found" in missing.get_data(as_text=True)
    api_missing = client.get("/api/missing")
    assert api_missing.status_code == 404
    assert api_missing.get_json()["error"] == "not_found"


def test_legacy_redirect(client):
    response = client.get("/legacy")
    assert response.status_code == 302
    assert response.headers["Location"] == "/"


def test_static_file(client):
    response = client.get("/static/sample.txt")
    assert response.status_code == 200
    assert b"Static file served by Flask" in response.data


def test_proxy_fix_uses_forwarded_host_and_proto(client):
    response = client.get(
        "/api/whoami",
        headers={
            "Host": "adc-internal.builder.invalid:8000",
            "X-Forwarded-Host": "myapp.example.net",
            "X-Forwarded-Proto": "https",
            "X-Forwarded-For": "203.0.113.7",
        },
    )
    info = response.get_json()
    assert info["host"] == "myapp.example.net"
    assert info["scheme"] == "https"
    assert info["remoteAddr"] == "203.0.113.7"
    assert info["externalHomeUrl"] == "https://myapp.example.net/"


def test_form_accepts_valid_csrf_token(client):
    token = csrf_token(client.get("/form").get_data(as_text=True))
    response = client.post("/form", data={"csrf_token": token, "name": "Ada"})
    assert response.status_code == 200
    assert "Form submitted: Ada" in response.get_data(as_text=True)


def test_form_rejects_missing_csrf_token(client):
    response = client.post("/form", data={"name": "Mallory"}, headers={"Origin": "https://evil.example"})
    assert response.status_code == 400
    assert "The CSRF token is missing." in response.get_data(as_text=True)


def test_form_https_requires_matching_referrer(client):
    forwarded = {"Host": "internal:8000", "X-Forwarded-Host": "myapp.example.net", "X-Forwarded-Proto": "https"}
    token = csrf_token(client.get("/form", headers=forwarded).get_data(as_text=True))

    accepted = client.post(
        "/form",
        data={"csrf_token": token, "name": "Ada"},
        headers={**forwarded, "Referer": "https://myapp.example.net/form"},
    )
    assert accepted.status_code == 200

    rejected = client.post(
        "/form",
        data={"csrf_token": token, "name": "Ada"},
        headers={**forwarded, "Referer": "https://evil.example/form"},
    )
    assert rejected.status_code == 400
    assert "The referrer does not match the host." in rejected.get_data(as_text=True)


@pytest.mark.parametrize(
    ("path", "mimetype", "first", "last"),
    [
        ("/streaming", "text/html", "Streaming shell rendered", "Deferred section resolved"),
        ("/api/stream", "text/plain", "chunk 1 of 5", "chunk 5 of 5"),
        ("/api/events", "text/event-stream", "retry: 5000", "event: done"),
    ],
)
def test_streaming_responses_yield_multiple_chunks(client, monkeypatch, path, mimetype, first, last):
    monkeypatch.setattr(app_module.time, "sleep", lambda seconds: None)
    response = client.get(path, buffered=False)
    assert response.mimetype == mimetype
    chunks = [chunk.decode() for chunk in response.response]
    response.close()
    assert len(chunks) >= 2
    assert first in chunks[0]
    assert last in chunks[-1]
    assert last not in chunks[0]
