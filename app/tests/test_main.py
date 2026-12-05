"""Unit tests for the API.

Run from the app/ directory:
    python -m pytest tests/ -v

cwd must be app/ because main.py mounts StaticFiles(directory="static") relatively.
"""

import pytest
from fastapi.testclient import TestClient

import main


@pytest.fixture()
def client():
    return TestClient(main.app)


def test_health(client):
    r = client.get("/health")
    assert r.status_code == 200
    body = r.json()
    assert body["status"] == "ok"
    # Outside a cluster the in-cluster config is unavailable
    assert body["k8s_api_available"] is False


def test_index_serves_static(client):
    r = client.get("/")
    assert r.status_code == 200
    assert "html" in r.headers["content-type"]


def test_ask_returns_503_when_ollama_unreachable(client):
    # "ollama" does not resolve outside the cluster -> RequestError -> HTTP 503
    r = client.post("/ask", json={"question": "what is a CrashLoopBackOff?"})
    assert r.status_code == 503
    assert "Ollama unreachable" in r.json()["detail"]


def test_diagnose_returns_503_when_ollama_unreachable(client):
    # Context gathering works without the K8s API, but the Ollama call fails
    r = client.post("/diagnose", json={"question": "why are pods restarting?"})
    assert r.status_code == 503
