"""Security-related tests: headers, CSRF protection and error pages."""
import re


def extract_csrf_token(html: str) -> str:
    match = re.search(r'name="csrf_token" value="([^"]+)"', html)
    assert match, "CSRF token input not found in page"
    return match.group(1)


def test_security_headers_are_present(client):
    response = client.get("/")
    assert response.headers["X-Content-Type-Options"] == "nosniff"
    assert response.headers["X-Frame-Options"] == "DENY"
    assert response.headers["Referrer-Policy"] == "same-origin"
    csp = response.headers["Content-Security-Policy"]
    assert "default-src 'self'" in csp
    assert "frame-ancestors 'none'" in csp
    assert "script-src 'self'" in csp


def test_forms_include_csrf_token(client):
    page = client.get("/plants/new").get_data(as_text=True)
    token = extract_csrf_token(page)
    assert len(token) > 20


def test_post_without_csrf_token_is_rejected(app, client):
    app.config["WTF_CSRF_ENABLED"] = True
    try:
        response = client.post(
            "/plants/new",
            data={"name": "No token", "watering_interval_days": "7", "light_needs": "medium"},
        )
        assert response.status_code == 400
        assert "Form could not be verified" in response.get_data(as_text=True)
    finally:
        app.config["WTF_CSRF_ENABLED"] = False


def test_post_with_valid_csrf_token_succeeds(app, client):
    app.config["WTF_CSRF_ENABLED"] = True
    try:
        page = client.get("/plants/new").get_data(as_text=True)
        token = extract_csrf_token(page)
        response = client.post(
            "/plants/new",
            data={
                "name": "Mint",
                "watering_interval_days": "3",
                "light_needs": "medium",
                "csrf_token": token,
            },
        )
        assert response.status_code == 302
    finally:
        app.config["WTF_CSRF_ENABLED"] = False


def test_unknown_url_returns_custom_404_page(client):
    response = client.get("/does-not-exist")
    assert response.status_code == 404
    body = response.get_data(as_text=True)
    assert "Page not found" in body
    assert "Back to plants" in body
