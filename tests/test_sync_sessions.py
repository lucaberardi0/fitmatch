import pytest
from fastapi.testclient import TestClient
import api as api_module
from api import app
from fitmatch.db import Database
from fitmatch.supabase_client import SupabaseClient

client = TestClient(app)


def test_db_sync_session_lifecycle(tmp_path):
    db = Database(db_path=str(tmp_path / "sync_sessions.db"), use_supabase=False)

    # 1. Create a test session
    session_id = db.create_sync_session(
        session_type="test_sync",
        trigger_source="pytest",
        metadata={"unit_test": True},
    )
    assert session_id is not None
    assert len(str(session_id)) > 0

    # 2. Record a crawl log with session_id
    db.record_crawl_log(
        store_id="test_store",
        category="running",
        items_found=42,
        duration_seconds=3.14,
        session_id=session_id,
    )

    # 3. Update session
    updated = db.update_sync_session(
        session_id=session_id,
        status="completed",
        duration_seconds=10.5,
        total_items_processed=42,
        total_items_updated=40,
        total_price_drops=5,
        store_stats={"test_store": 42},
    )
    assert updated is True

    # 4. Fetch session & verify attached crawl_logs
    sess = db.get_sync_session(session_id)
    assert sess is not None
    assert sess.get("status") == "completed"
    assert sess.get("total_items_processed") == 42
    assert sess.get("total_price_drops") == 5
    crawl_logs = sess.get("crawl_logs") or []
    assert len(crawl_logs) == 1
    assert crawl_logs[0].get("store_id") == "test_store"
    assert crawl_logs[0].get("items_found") == 42

    # 5. Fetch sessions list
    sessions = db.get_sync_sessions(limit=10, session_type="test_sync")
    assert isinstance(sessions, list)
    matching = [s for s in sessions if str(s.get("id")) == str(session_id)]
    assert len(matching) == 1

    # 6. Fetch latest session of type
    latest = db.get_latest_sync_session("test_sync")
    assert latest is not None
    assert str(latest.get("id")) == str(session_id)

    # 7. Delete session
    deleted = db.delete_sync_session(session_id)
    assert deleted is True
    assert db.get_sync_session(session_id) is None


def test_api_scheduler_sessions_endpoints(tmp_path, monkeypatch):
    # Test GET /api/scheduler/status
    res_status = client.get("/api/scheduler/status")
    assert res_status.status_code == 200
    data = res_status.json()
    assert "is_running" in data
    assert "discovery" in data
    assert "refresh" in data

    # Test GET /api/scheduler/sessions
    res_sessions = client.get("/api/scheduler/sessions?limit=5")
    assert res_sessions.status_code == 200
    s_data = res_sessions.json()
    assert "total" in s_data
    assert "sessions" in s_data
    assert isinstance(s_data["sessions"], list)

    # Test GET & DELETE /api/scheduler/sessions/{session_id} against isolated local DB
    local_db = Database(db_path=str(tmp_path / "api_sessions.db"), use_supabase=False)
    monkeypatch.setattr(api_module, "db", local_db)

    test_sid = local_db.create_sync_session(session_type="test_del", trigger_source="pytest")
    get_res = client.get(f"/api/scheduler/sessions/{test_sid}")
    assert get_res.status_code == 200
    assert str(get_res.json().get("id")) == str(test_sid)

    del_res = client.delete(f"/api/scheduler/sessions/{test_sid}")
    assert del_res.status_code == 200
    assert del_res.json().get("status") == "success"
    assert local_db.get_sync_session(test_sid) is None


def test_supabase_sync_session_rpc_routing(monkeypatch):
    sc = SupabaseClient(base_url="https://example.supabase.co", api_key="anon-test")
    sample_sid = "11111111-1111-4111-8111-111111111111"

    # 1. With PIPELINE_ADMIN_SECRET configured (>= 16 chars), route through pipeline RPCs
    monkeypatch.setenv("PIPELINE_ADMIN_SECRET", "super-secret-pipeline-token-1234")
    rpc_calls = []

    def fake_rpc_request(endpoint, method="GET", data=None, **kwargs):
        rpc_calls.append((method, endpoint, data))
        if endpoint == "rpc/pipeline_create_sync_session":
            return {"status": 200, "data": sample_sid}
        if endpoint == "rpc/pipeline_record_crawl_log":
            return {"status": 200, "data": 99}
        if endpoint == "rpc/pipeline_update_sync_session":
            return {"status": 200, "data": True}
        if endpoint == "rpc/pipeline_delete_sync_session":
            return {"status": 200, "data": True}
        return {"status": 200, "data": None}

    sc._request = fake_rpc_request

    sid = sc.create_sync_session("discovery", trigger_source="github_actions_matrix", metadata={"k": "v"})
    assert sid == sample_sid
    sc.record_crawl_log("cisalfa", "running", items_found=12, duration_seconds=1.25, session_id=sid)
    assert sc.update_sync_session(sid, status="completed", duration_seconds=5.5, total_items_processed=12) is True
    assert sc.delete_sync_session(sid) is True

    assert [ep for _, ep, _ in rpc_calls] == [
        "rpc/pipeline_create_sync_session",
        "rpc/pipeline_record_crawl_log",
        "rpc/pipeline_update_sync_session",
        "rpc/pipeline_delete_sync_session",
    ]
    for _, _, payload in rpc_calls:
        assert payload["p_secret"] == "super-secret-pipeline-token-1234"

    # 2. Without PIPELINE_ADMIN_SECRET, fall back to direct PostgREST endpoints (service_role environments)
    monkeypatch.delenv("PIPELINE_ADMIN_SECRET", raising=False)
    direct_calls = []

    def fake_direct_request(endpoint, method="GET", data=None, **kwargs):
        direct_calls.append((method, endpoint, data))
        if method == "POST" and endpoint == "sync_sessions":
            return {"status": 201, "data": [{"id": sample_sid}]}
        if method == "PATCH" and endpoint.startswith("sync_sessions?id=eq."):
            return {"status": 204, "data": None}
        if method == "DELETE":
            return {"status": 204, "data": None}
        return {"status": 200, "data": None}

    sc._request = fake_direct_request

    sid2 = sc.create_sync_session("discovery", trigger_source="service_role")
    assert sid2 == sample_sid
    sc.record_crawl_log("cisalfa", "running", items_found=8, duration_seconds=0.75, session_id=sid2)
    assert sc.update_sync_session(sid2, status="completed", duration_seconds=2.0) is True
    assert sc.delete_sync_session(sid2) is True

    assert [(m, ep) for m, ep, _ in direct_calls] == [
        ("POST", "rpc/close_stale_sync_sessions"),
        ("POST", "sync_sessions"),
        ("POST", "crawl_logs"),
        ("PATCH", f"sync_sessions?id=eq.{sample_sid}"),
        ("DELETE", f"crawl_logs?session_id=eq.{sample_sid}"),
        ("DELETE", f"sync_sessions?id=eq.{sample_sid}"),
    ]
