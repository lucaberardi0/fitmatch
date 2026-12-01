import argparse
import json
from unittest.mock import MagicMock, patch

import pytest

from fitmatch.crawler import CategoryCrawler
from fitmatch.scrapers.base import BaseScraper
from scripts import matrix_orchestrator, matrix_sync_store, verify_and_purge_offers


class _DummyScraper(BaseScraper):
    store_id = "nencini"
    store_name = "Nencini Sport"
    base_url = "https://www.nencinisport.it"

    def search(self, query: str, limit: int = 10):
        return []


class _OtherScraper(BaseScraper):
    store_id = "deporvillage"
    store_name = "Deporvillage"
    base_url = "https://www.deporvillage.it"

    def search(self, query: str, limit: int = 10):
        return []


def test_bucket_cap_distributes_and_absorbs_remainder():
    assert CategoryCrawler._bucket_cap(0, 100, 10) == 10
    assert CategoryCrawler._bucket_cap(20, 100, 4) == 20
    assert CategoryCrawler._bucket_cap(90, 100, 1) == 10
    assert CategoryCrawler._bucket_cap(100, 100, 5) == 0
    assert CategoryCrawler._bucket_cap(0, 20, 14) == 4


def test_scraper_proxy_resolution_precedence(monkeypatch):
    monkeypatch.delenv("SCRAPER_PROXY_URL", raising=False)
    monkeypatch.delenv("SCRAPER_PROXY_STORES", raising=False)
    monkeypatch.delenv("SCRAPER_PROXY_NENCINI", raising=False)
    monkeypatch.delenv("SCRAPER_PROXY_DEPORVILLAGE", raising=False)

    s_none = _DummyScraper()
    assert s_none.proxy_url is None

    # Global proxy defaults to nencini,sportler only
    monkeypatch.setenv("SCRAPER_PROXY_URL", "http://user:pass@proxy.example:8080")
    assert _DummyScraper().proxy_url == "http://user:pass@proxy.example:8080"
    assert _OtherScraper().proxy_url is None

    # Per-store proxy takes precedence over global proxy
    monkeypatch.setenv("SCRAPER_PROXY_NENCINI", "http://dedicated.example:9000")
    assert _DummyScraper().proxy_url == "http://dedicated.example:9000"

    # Wildcard applies to all stores
    monkeypatch.setenv("SCRAPER_PROXY_STORES", "*")
    assert _OtherScraper().proxy_url == "http://user:pass@proxy.example:8080"


def test_crawler_fast_mode_skips_pdp_and_balances_categories():
    mock_db = MagicMock()
    mock_db.upsert_offers_batch.return_value = 4
    crawler = CategoryCrawler(db=mock_db, fast_mode=True)

    fetched_urls = []

    def fake_fetch_html(url, params=None):
        fetched_urls.append(url)
        cat_slug = url.split("/")[-2]
        # Return 10 unique product tiles per category
        tiles = []
        for i in range(10):
            tiles.append(
                f"""
                <div class="product-tile">
                  <div data-itemid="{cat_slug}-{i}"></div>
                  <a class="cc-tile__url-absolute" href="/it-it/p/{cat_slug}-{i}.html">
                    <span class="cc-tile__title">Nike Pegasus {cat_slug} {i}</span>
                  </a>
                  <span class="sales"><span class="value" content="99.90">99,90 €</span></span>
                  <img src="https://cdn.example.com/{cat_slug}-{i}.jpg" />
                </div>
                """
            )
        return "<html><body>" + "".join(tiles) + "</body></html>"

    crawler.cisalfa._fetch_html = fake_fetch_html
    crawler.cisalfa.fetch_pdp_details = MagicMock(side_effect=AssertionError("PDP must not be called in fast_mode"))

    count = crawler.crawl_cisalfa(max_items=20)
    assert count == 20
    crawler.cisalfa.fetch_pdp_details.assert_not_called()
    # Must span multiple distinct categories rather than exhausting all 20 on category #1
    distinct_categories = {u.split("?")[0] for u in fetched_urls}
    assert len(distinct_categories) >= 4


def test_resolve_target_stores():
    all_stores = matrix_orchestrator.resolve_target_stores("all")
    assert len(all_stores) == 21
    assert "puma" in all_stores
    assert "df_sportspecialist" in all_stores

    subset = matrix_orchestrator.resolve_target_stores("puma, df_sport, cisalfa, puma")
    assert subset == ["puma", "df_sportspecialist", "cisalfa"]

    with pytest.raises(ValueError):
        matrix_orchestrator.resolve_target_stores("nonexistent_store")


def test_matrix_sync_store_slice_handles_zero_items_gracefully(tmp_path, monkeypatch):
    summary_file = tmp_path / "summary.md"
    monkeypatch.setenv("GITHUB_STEP_SUMMARY", str(summary_file))

    mock_db = MagicMock()
    with (
        patch.object(CategoryCrawler, "crawl_store", return_value=0),
        patch.object(matrix_sync_store, "enrich_sizes_for_store", return_value=0),
        patch.object(
            matrix_sync_store,
            "verify_and_purge_offers",
            return_value={"audited": 10, "deleted": 1, "marked_oos": 2},
        ),
    ):
        res = matrix_sync_store.run_store_slice(
            store_id="nencini",
            limit=100,
            fast_mode=True,
            enrich_limit=10,
            gallery_limit=5,
            verify_limit=10,
            session_id="sess-123",
            db=mock_db,
        )

    assert res["status"] == "warning_zero_items"
    assert res["crawled"] == 0
    assert res["verified_deleted"] == 1
    assert res["verified_marked_oos"] == 2
    assert "Store `nencini`" in summary_file.read_text(encoding="utf-8")


def test_orchestrator_init_and_post_process(tmp_path, monkeypatch):
    gh_out = tmp_path / "gh_output.txt"
    gh_summary = tmp_path / "gh_summary.md"
    monkeypatch.setenv("GITHUB_OUTPUT", str(gh_out))
    monkeypatch.setenv("GITHUB_STEP_SUMMARY", str(gh_summary))
    monkeypatch.delenv("OPENROUTER_API_KEY", raising=False)

    mock_db = MagicMock()
    mock_db.use_supabase = True
    mock_db.create_sync_session.return_value = "sess-uuid-1"
    mock_db.supabase.get_pipeline_health_snapshot.return_value = {
        "db_size_mb": 444.0,
        "total_offers": 70000,
        "offers_checked_24h": 50000,
        "offers_checked_7d": 65000,
    }
    mock_db.supabase.get_crawl_logs_for_session.return_value = [
        {"store_id": "puma", "items_found": 400, "duration_seconds": 35.2},
        {"store_id": "sportler", "items_found": 0, "duration_seconds": 0.2},
    ]

    with patch("scripts.matrix_orchestrator.ScraperRegistry.sync_stores_to_database", return_value=21):
        init_res = matrix_orchestrator.cmd_init(
            argparse.Namespace(
                session_type="discovery",
                trigger_source="github_actions_matrix",
                stores="puma,sportler",
                limit=400,
            ),
            db=mock_db,
        )

    assert init_res["session_id"] == "sess-uuid-1"
    assert init_res["stores"] == ["puma", "sportler"]
    out_text = gh_out.read_text(encoding="utf-8")
    assert "session_id=sess-uuid-1" in out_text
    assert 'stores_json=["puma", "sportler"]' in out_text

    post_res = matrix_orchestrator.cmd_post_process(
        argparse.Namespace(
            session_id="sess-uuid-1",
            recluster=False,
            embed_limit=0,
            embed_batch_size=50,
            watch_drops=False,
        ),
        db=mock_db,
    )

    assert post_res["total_crawled"] == 400
    assert post_res["zero_item_stores"] == ["sportler"]
    mock_db.update_sync_session.assert_called_once()
    summary_text = gh_summary.read_text(encoding="utf-8")
    assert "FitMatch Matrix Catalog Sync Summary" in summary_text
    assert "`puma`" in summary_text
    assert "`sportler`" in summary_text


def test_verify_and_purge_rls_fallback_and_live_touch():
    mock_sb = MagicMock()
    offers_batch = [
        {"id": "cisalfa:dead1", "product_id": "p1", "store_id": "cisalfa", "product_url": "https://www.cisalfasport.it/p/dead"},
        {"id": "cisalfa:live1", "product_id": "p2", "store_id": "cisalfa", "product_url": "https://www.cisalfasport.it/p/live"},
    ]

    patched_calls = []

    def fake_request(endpoint, method="GET", data=None, **kwargs):
        if method == "GET" and endpoint.startswith("store_offers?"):
            return {"status": 200, "data": offers_batch}
        if method == "DELETE":
            return {"status": 403, "error": "RLS denied"}
        if method == "PATCH":
            patched_calls.append((endpoint, data))
            return {"status": 204, "data": None}
        return {"status": 200, "data": []}

    mock_sb._request.side_effect = fake_request

    def fake_audit(off):
        if off["id"] == "cisalfa:dead1":
            return {"id": off["id"], "product_id": off["product_id"], "action": "delete", "reason": "http_404", "url": off["product_url"]}
        return {"id": off["id"], "product_id": off["product_id"], "action": "keep", "status": 200, "url": off["product_url"]}

    with (
        patch.object(verify_and_purge_offers, "SupabaseClient", return_value=mock_sb),
        patch.object(verify_and_purge_offers, "audit_offer_url", side_effect=fake_audit),
    ):
        stats = verify_and_purge_offers.verify_and_purge_offers(
            batch_size=10,
            max_items=10,
            execute=True,
            store_id="cisalfa",
            touch_live=True,
        )

    assert stats["audited"] == 2
    assert stats["deleted"] == 0
    assert stats["marked_oos"] == 1
    # Verify both the OOS fallback patch and the live-offer last_checked_at rotation patch happened
    assert any(d.get("in_stock") is False for _, d in patched_calls)
    assert any("last_checked_at" in d and "in_stock" not in d for _, d in patched_calls)


def test_api_disables_scheduler_automatically_on_render(monkeypatch):
    import api as api_module

    monkeypatch.setenv("RENDER", "true")
    monkeypatch.delenv("FITMATCH_ENABLE_SCHEDULER", raising=False)
    monkeypatch.delenv("FITMATCH_STARTUP_EMBEDDING_LIMIT", raising=False)

    with (
        patch.object(api_module.ScraperRegistry, "sync_stores_to_database", return_value=21),
        patch.object(api_module.scheduler, "start") as mock_start,
        patch.object(api_module, "_start_embedding_job") as mock_emb,
    ):
        api_module.on_startup()

    mock_start.assert_not_called()
    mock_emb.assert_not_called()
