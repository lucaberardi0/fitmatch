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
    assert len(all_stores) == 32
    assert "puma" in all_stores
    assert "df_sportspecialist" in all_stores
    for new_sid in (
        "all4cycling", "evolutionbikes", "irun",
        "mistertennis", "oliunid", "athletic", "animasportiva",
        "pennenteoutdoor", "space23", "promstore", "padelproshop",
    ):
        assert new_sid in all_stores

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


def test_nencini_doofinder_parses_prices_sizes_and_filters_oos():
    from fitmatch.scrapers.nencini import NenciniSportScraper

    scraper = NenciniSportScraper()
    fake_resp = MagicMock(status_code=200)
    fake_resp.json.return_value = {
        "results": [
            {
                "title": "Nike Pegasus 42 Uomo",
                "brand": "NIKE",
                "price": 140.0,
                "sale_price": 98.0,
                "link": "https://www.nencinisport.it/it/nike-pegasus-42.html?country_code=IT",
                "image_link": "https://www.nencinisport.it/images/peg42.jpg",
                "group_id": "4114754",
                "availability": "in stock",
                "gender": "male",
                "taglia calzature": ["42", "43", "44"],
            },
            {
                "title": "Scarpa Esaurita",
                "brand": "NIKE",
                "price": 100.0,
                "link": "https://www.nencinisport.it/it/esaurita.html",
                "availability": "out of stock",
            },
        ]
    }
    scraper.session.get = MagicMock(return_value=fake_resp)

    offers = scraper.search("nike pegasus", limit=5)
    assert len(offers) == 1
    assert offers[0].price == 98.0
    assert offers[0].original_price == 140.0
    assert offers[0].url == "https://www.nencinisport.it/it/nike-pegasus-42.html"
    assert "42" in offers[0].available_sizes and "44" in offers[0].available_sizes


def test_sportler_listing_boxes_parses_gtm_and_rejects_challenge():
    from fitmatch.scrapers.sportler import SportlerScraper

    scraper = SportlerScraper()
    assert scraper.parse_listing_boxes("<html>Client Challenge</html>") == []

    html = """
    <div class="singleProductBox" data-gtm-product-click='{"ecommerce":{"items":[{"item_id":"M99","price":"52","discount":"13.00","item_name":"Surge 5 M - scarpe running - uomo","item_brand":"Under Armour"}]}}'>
      <a class="activeVariant" href="/it/p/ua-surge-5-12038935?filterFarbe=Black">
        <img data-srcset="https://img2.sportler.com/small.jpg 220w, https://img2.sportler.com/large.jpg 652w" />
      </a>
    </div>
    """
    offers = scraper.parse_listing_boxes(html, limit=10)
    assert len(offers) == 1
    assert offers[0].price == 52.0
    assert offers[0].original_price == 65.0
    assert offers[0].url == "https://www.sportler.com/it/p/ua-surge-5-12038935"
    assert offers[0].image_url == "https://img2.sportler.com/large.jpg"


def test_price_drop_watcher_uses_secure_rpcs_when_secret_configured(monkeypatch):
    import asyncio
    from fitmatch.price_drop_watcher import PriceDropWatcher

    monkeypatch.setenv("PIPELINE_ADMIN_SECRET", "test-secret-0123456789abcdef")

    mock_sb = MagicMock()
    rpc_endpoints = []

    def fake_request(endpoint, method="GET", data=None, **kwargs):
        rpc_endpoints.append(endpoint)
        if endpoint == "rpc/pipeline_get_active_wishlists":
            return {
                "status": 200,
                "data": [
                    {
                        "id": "11111111-1111-1111-1111-111111111111",
                        "user_id": "22222222-2222-2222-2222-222222222222",
                        "device_id": "dev-1",
                        "product_id": "nike pegasus 42 [shoes]",
                        "canonical_name": "Nike Pegasus 42",
                        "current_price": 140.0,
                        "original_price": 150.0,
                        "is_alert_enabled": True,
                    }
                ],
            }
        if endpoint.startswith("store_offers?product_id=eq."):
            return {
                "status": 200,
                "data": [
                    {
                        "id": "nencini:1",
                        "product_id": "nike pegasus 42 [shoes]",
                        "store_id": "nencini",
                        "store_name": "Nencini Sport",
                        "current_price": 98.0,
                        "original_price": 140.0,
                        "discount_pct": 30.0,
                        "product_url": "https://www.nencinisport.it/it/nike-pegasus-42.html",
                        "image_url": "https://www.nencinisport.it/img.jpg",
                        "available_sizes": ["42", "43"],
                    }
                ],
            }
        if endpoint == "rpc/pipeline_insert_notification":
            return {"status": 200, "data": True}
        if endpoint == "rpc/pipeline_get_device_tokens":
            return {
                "status": 200,
                "data": [{"device_token": "tok-abc", "environment": "sandbox", "min_discount_pct": 5}],
            }
        if endpoint == "rpc/pipeline_update_wishlist_snapshot":
            return {"status": 200, "data": True}
        return {"status": 200, "data": []}

    mock_sb._request.side_effect = fake_request
    mock_push = MagicMock()

    async def fake_send_push(**kwargs):
        return True

    mock_push.send_push.side_effect = fake_send_push

    watcher = PriceDropWatcher(supabase=mock_sb, push_service=mock_push)
    stats = asyncio.run(watcher.run_check())

    assert stats["wishlist_items_scanned"] == 1
    assert stats["drops_detected"] == 1
    assert stats["notifications_dispatched"] == 1
    assert stats["devices_notified"] == 1
    assert "rpc/pipeline_get_active_wishlists" in rpc_endpoints
    assert "rpc/pipeline_insert_notification" in rpc_endpoints
    assert "rpc/pipeline_get_device_tokens" in rpc_endpoints
    assert "rpc/pipeline_update_wishlist_snapshot" in rpc_endpoints



def test_jsonld_price_and_stock_extraction_product_and_product_group():
    from bs4 import BeautifulSoup

    html = """
    <html><head>
      <script type="application/ld+json">
      {
        "@context": "https://schema.org",
        "@type": "ProductGroup",
        "name": "Nike Pegasus 41",
        "hasVariant": [
          {"@type": "Product", "size": "42", "offers": {"price": "119.90", "availability": "https://schema.org/OutOfStock"}},
          {"@type": "Product", "size": "43", "offers": {"price": "109.50", "availability": "https://schema.org/InStock"}}
        ]
      }
      </script>
    </head></html>
    """
    soup = BeautifulSoup(html, "html.parser")
    res = BaseScraper.extract_jsonld_price_and_stock(soup)
    assert res["price"] == 109.5
    assert res["in_stock"] is True


def test_shopify_and_df_sport_pdp_extract_live_prices():
    from fitmatch.scrapers.df_sport import DFSportScraper
    from fitmatch.scrapers.shopify_stores import SportITScraper

    payload = {
        "title": "Hoka Clifton 9 Uomo",
        "type": "Scarpe",
        "price": 12990,
        "compare_at_price": 15000,
        "images": ["//cdn.example.com/clifton-1.jpg"],
        "options": [{"name": "Taglia"}],
        "variants": [
            {"available": False, "price": 12990, "compare_at_price": 15000, "options": ["41"]},
            {"available": True, "price": 11990, "compare_at_price": 15000, "options": ["42"]},
            {"available": True, "price": 12490, "compare_at_price": 15000, "options": ["43"]},
        ],
    }

    for scraper in (DFSportScraper(), SportITScraper()):
        with patch.object(scraper, "_fetch_json", return_value=payload):
            det = scraper.fetch_pdp_details("https://example.com/products/hoka-clifton-9")
        assert det["price"] == 119.90
        assert det["original_price"] == 150.00
        assert det["in_stock"] is True
        assert "42" in det["sizes"]
        assert "41" not in det["sizes"]


def test_cisalfa_and_maxisport_pdp_extract_live_prices():
    from fitmatch.scrapers.cisalfa import CisalfaScraper
    from fitmatch.scrapers.maxisport import MaxiSportScraper

    cisalfa_html = """
    <html><body>
      <span class="strike-through list"><span class="value" content="140.00">140,00 €</span></span>
      <span class="sales"><span class="value" content="99.90">99,90 €</span></span>
      <div class="cc-size-selector">
        <button class="size-attribute cc-available" data-display-value="42">42</button>
        <button class="size-attribute" data-display-value="43">43</button>
      </div>
    </body></html>
    """
    cisalfa = CisalfaScraper()
    with patch.object(cisalfa, "_fetch_html", return_value=cisalfa_html):
        det_c = cisalfa.fetch_pdp_details("https://www.cisalfasport.it/it-it/p/test.html", title="Nike Pegasus 41 Uomo")
    assert det_c["price"] == 99.90
    assert det_c["original_price"] == 140.00
    assert det_c["in_stock"] is True

    maxi_html = """
    <html><body>
      <span data-price-type="finalPrice" data-price-amount="89.50">89,50 €</span>
      <span data-price-type="oldPrice" data-price-amount="130.00">130,00 €</span>
    </body></html>
    """
    maxi = MaxiSportScraper()
    with patch.object(maxi, "_fetch_html", return_value=maxi_html):
        det_m = maxi.fetch_pdp_details("https://www.maxisport.com/test.html", title="Asics Novablast 4 Uomo")
    assert det_m["price"] == 89.50
    assert det_m["original_price"] == 130.00


def test_live_refresher_price_update_404_oos_and_403_safety():
    from fitmatch.live_refresher import LiveOfferRefresher

    mock_sb = MagicMock()
    patches = []

    def fake_request(endpoint, method="GET", data=None, **kwargs):
        if method == "PATCH":
            patches.append((endpoint, data))
            return {"status": 204, "data": None}
        return {"status": 200, "data": []}

    mock_sb._request.side_effect = fake_request
    mock_sb.record_price_history.return_value = True

    fake_scraper = MagicMock()
    fake_scraper.store_id = "cisalfa"
    fake_scraper.fetch_pdp_details.return_value = {
        "price": 84.90,
        "original_price": 120.00,
        "sizes": ["42", "43"],
        "gallery_images": ["https://cdn.example.com/1.jpg", "https://cdn.example.com/2.jpg"],
        "in_stock": True,
    }

    refresher = LiveOfferRefresher(supabase=mock_sb, scrapers_by_store={"cisalfa": fake_scraper})
    offer_row = {
        "id": "cisalfa:123",
        "product_id": "nike pegasus 41 [shoes]",
        "store_id": "cisalfa",
        "store_name": "Cisalfa Sport",
        "raw_title": "Nike Pegasus 41 Uomo",
        "current_price": 109.90,
        "original_price": 120.00,
        "discount_pct": 8.4,
        "product_url": "https://www.cisalfasport.it/it-it/p/pegasus-41.html",
        "available_sizes": ["42"],
        "gallery_images": ["https://cdn.example.com/1.jpg"],
        "in_stock": True,
    }

    # 1. Live price drop updates DB + records price_history
    out = refresher.refresh_single_offer(offer_row, persist=True)
    assert out["updated"] is True
    assert out["price_changed"] is True
    assert out["new_price"] == 84.90
    assert patches[-1][1]["current_price"] == 84.90
    assert patches[-1][1]["discount_pct"] == 29.2
    assert patches[-1][1]["available_sizes"] == ["42", "43"]
    mock_sb.record_price_history.assert_called_once_with("cisalfa:123", 84.90)

    # 2. Genuine HTTP 404 marks in_stock=False and clears sizes
    fake_scraper.fetch_pdp_details.return_value = {"sizes": [], "gallery_images": [], "in_stock": None, "price": None, "original_price": None}
    with patch.object(refresher, "_probe_http_status", return_value={"state": "dead", "reason": "http_404", "status": 404}):
        out_dead = refresher.refresh_single_offer(offer_row, persist=True)
    assert out_dead["updated"] is True
    assert out_dead["marked_oos"] is True
    assert patches[-1][1]["in_stock"] is False
    assert patches[-1][1]["available_sizes"] == []

    # 3. HTTP 403 WAF block NEVER marks offer OOS or modifies DB
    patch_count_before = len(patches)
    with patch.object(refresher, "_probe_http_status", return_value={"state": "blocked", "status": 403}):
        out_403 = refresher.refresh_single_offer(offer_row, persist=True)
    assert out_403["updated"] is False
    assert out_403["status"] == "error"
    assert len(patches) == patch_count_before


def test_live_refresher_product_cooldown_and_stale_circuit_breaker():
    from datetime import datetime, timedelta, timezone
    from fitmatch.live_refresher import LiveOfferRefresher

    stale_ts = (datetime.now(timezone.utc) - timedelta(hours=36)).isoformat()
    mock_sb = MagicMock()
    mock_sb._request.side_effect = lambda ep, method="GET", data=None, **kw: (
        {
            "status": 200,
            "data": [
                {
                    "id": "puma:1",
                    "product_id": "puma velocity nitro 3 [shoes]",
                    "store_id": "puma",
                    "store_name": "Puma",
                    "raw_title": "Puma Velocity Nitro 3",
                    "current_price": 120.0,
                    "original_price": 140.0,
                    "discount_pct": 14.3,
                    "product_url": "https://eu.puma.com/it/it/pd/velocity-nitro-3/377748.html",
                    "image_url": "https://images.puma.com/1.jpg",
                    "gallery_images": ["https://images.puma.com/1.jpg"],
                    "available_sizes": ["42"],
                    "in_stock": True,
                    "last_checked_at": stale_ts,
                }
            ],
        }
        if method == "GET"
        else {"status": 204, "data": None}
    )

    fake_puma = MagicMock()
    fake_puma.store_id = "puma"
    fake_puma.fetch_pdp_details.return_value = {
        "price": 99.0,
        "original_price": 140.0,
        "sizes": ["42", "43"],
        "gallery_images": ["https://images.puma.com/1.jpg"],
        "in_stock": True,
    }
    refresher = LiveOfferRefresher(supabase=mock_sb, scrapers_by_store={"puma": fake_puma}, cooldown_seconds=900)

    res1 = refresher.refresh_product_offers("puma velocity nitro 3 [shoes]", max_age_hours=12.0)
    assert res1["refreshed_count"] == 1
    assert res1["price_changes"] == 1
    assert res1["best_price"] == 99.0
    assert res1["offers"][0]["price"] == 99.0

    # Immediate second call hits in-memory cooldown and makes 0 live scraper calls
    fake_puma.fetch_pdp_details.reset_mock()
    res2 = refresher.refresh_product_offers("puma velocity nitro 3 [shoes]", max_age_hours=12.0)
    assert res2["skipped_reason"] == "cooldown"
    assert res2["refreshed_count"] == 0
    fake_puma.fetch_pdp_details.assert_not_called()

    # Circuit breaker trips early when store is completely blocked
    blocked_rows = [
        {
            "id": f"sportler:{i}",
            "product_id": f"p{i}",
            "store_id": "sportler",
            "store_name": "Sportler",
            "raw_title": f"Item {i}",
            "current_price": 100.0,
            "product_url": f"https://www.sportler.com/it/p/item-{i}",
            "in_stock": True,
            "last_checked_at": stale_ts,
        }
        for i in range(25)
    ]
    mock_sb_cb = MagicMock()
    mock_sb_cb._request.return_value = {"status": 200, "data": blocked_rows}
    fake_sportler = MagicMock()
    fake_sportler.store_id = "sportler"
    fake_sportler.search.return_value = []
    cb_refresher = LiveOfferRefresher(supabase=mock_sb_cb, scrapers_by_store={"sportler": fake_sportler})
    cb_stats = cb_refresher.refresh_stale_offers_for_store("sportler", limit=25, circuit_breaker_threshold=6)
    assert cb_stats["circuit_broken"] is True
    assert cb_stats["checked"] < 25


def test_api_live_refresh_endpoint():
    from fastapi.testclient import TestClient
    import api as api_module

    client = TestClient(api_module.app)
    expected = {
        "product_id": "nike pegasus 41 [shoes]",
        "refreshed_count": 1,
        "checked_count": 1,
        "price_changes": 1,
        "marked_oos": 0,
        "skipped_reason": None,
        "elapsed_ms": 412,
        "best_price": 94.90,
        "highest_price": 94.90,
        "cross_store_savings": 0.0,
        "offers": [],
    }
    with patch.object(api_module.live_refresher, "refresh_product_offers", return_value=expected) as mock_fn:
        resp = client.post(
            "/api/products/live-refresh",
            json={
                "product_id": "nike pegasus 41 [shoes]",
                "preferred_offer_url": "https://www.cisalfasport.it/p/1",
                "max_age_hours": 12.0,
                "max_offers": 6,
            },
        )
    assert resp.status_code == 200
    assert resp.json()["refreshed_count"] == 1
    assert resp.json()["best_price"] == 94.90
    mock_fn.assert_called_once()

    bad = client.post("/api/products/live-refresh", json={"product_id": "   "})
    assert bad.status_code == 400


def test_verify_and_purge_treats_silent_rls_204_empty_delete_as_fallback_oos(monkeypatch):
    """PostgREST returns HTTP 204 / 200 [] when anon lacks DELETE RLS; must fall back to in_stock=False."""
    monkeypatch.delenv("PIPELINE_ADMIN_SECRET", raising=False)
    mock_sb = MagicMock()
    offers_batch = [
        {
            "id": "nike:IO4316-451",
            "product_id": "nike track jacket [top]",
            "store_id": "nike",
            "product_url": "https://www.nike.com/it/t/dead/IO4316-451",
        }
    ]
    delete_kwargs = []
    patched_calls = []

    def fake_request(endpoint, method="GET", data=None, **kwargs):
        if method == "GET" and endpoint.startswith("store_offers?"):
            return {"status": 200, "data": offers_batch}
        if method == "DELETE":
            delete_kwargs.append(kwargs)
            # Silent RLS no-op: HTTP 200 with empty list (or 204 with None)
            return {"status": 200, "data": []}
        if method == "PATCH":
            patched_calls.append((endpoint, data))
            return {"status": 204, "data": None}
        return {"status": 200, "data": []}

    mock_sb._request.side_effect = fake_request

    with (
        patch.object(verify_and_purge_offers, "SupabaseClient", return_value=mock_sb),
        patch.object(
            verify_and_purge_offers,
            "audit_offer_url",
            return_value={
                "id": "nike:IO4316-451",
                "product_id": "nike track jacket [top]",
                "action": "delete",
                "reason": "http_404",
                "url": "https://www.nike.com/it/t/dead/IO4316-451",
            },
        ),
    ):
        stats = verify_and_purge_offers.verify_and_purge_offers(
            batch_size=10,
            max_items=10,
            execute=True,
            store_id="nike",
            touch_live=True,
        )

    assert delete_kwargs and delete_kwargs[0].get("return_representation") is True
    assert stats["deleted"] == 0
    assert stats["marked_oos"] == 1
    assert any(d.get("in_stock") is False and d.get("available_sizes") == [] for _, d in patched_calls)


def test_supabase_upsert_offers_batch_rpc_and_partial_fallback(monkeypatch):
    from fitmatch.models import Offer
    from fitmatch.supabase_client import SupabaseClient

    sb = SupabaseClient(base_url="https://example.supabase.co", api_key="anon-key")
    items = [
        {
            "cluster_key": "nike pegasus 41 [shoes]",
            "canonical_name": "Nike Pegasus 41",
            "brand": "Nike",
            "category": "running_shoes",
            "gender": "Uomo",
            "offer": Offer(
                store_id="cisalfa",
                store_name="Cisalfa Sport",
                product_id="p1",
                title="Nike Pegasus 41",
                brand="Nike",
                price=119.90,
                url="https://www.cisalfasport.it/p/1",
                in_stock=True,
            ),
        },
        {
            "cluster_key": "asics nimbus 26 [shoes]",
            "canonical_name": "Asics Nimbus 26",
            "brand": "Asics",
            "category": "running_shoes",
            "gender": "Uomo",
            "offer": Offer(
                store_id="cisalfa",
                store_name="Cisalfa Sport",
                product_id="p2",
                title="Asics Nimbus 26",
                brand="Asics",
                price=149.90,
                url="https://www.cisalfasport.it/p/2",
                in_stock=True,
            ),
        },
    ]

    # 1. With PIPELINE_ADMIN_SECRET configured, uses atomic 25s RPC
    monkeypatch.setenv("PIPELINE_ADMIN_SECRET", "0123456789abcdef0123456789abcdef")
    calls = []

    def fake_rpc_req(endpoint, method="GET", data=None, **kwargs):
        calls.append((method, endpoint))
        if endpoint == "rpc/pipeline_upsert_catalog_batch":
            return {"status": 200, "data": {"products_upserted": 2, "offers_upserted": 2}}
        return {"status": 200, "data": []}

    with patch.object(sb, "_request", side_effect=fake_rpc_req), patch.object(sb, "record_price_history_batch"):
        saved = sb.upsert_offers_batch(items)
    assert saved == 2
    assert ("POST", "rpc/pipeline_upsert_catalog_batch") in calls

    # 2. Without secret, partial product timeout does NOT discard valid offers in the same batch
    monkeypatch.delenv("PIPELINE_ADMIN_SECRET", raising=False)
    saved_offer_ids = []

    def fake_fallback_req(endpoint, method="GET", data=None, **kwargs):
        if endpoint == "products" and method == "POST":
            if len(data) > 1:
                return {"status": 500, "error": '{"code":"57014"}', "data": None}
            # Row 1 succeeds, row 2 times out
            if data[0]["id"] == "nike pegasus 41 [shoes]":
                return {"status": 201, "data": None}
            return {"status": 500, "error": '{"code":"57014"}', "data": None}
        if endpoint == "store_offers" and method == "POST":
            saved_offer_ids.extend(r["id"] for r in data)
            return {"status": 201, "data": None}
        return {"status": 200, "data": []}

    with patch.object(sb, "_request", side_effect=fake_fallback_req), patch.object(sb, "record_price_history_batch"):
        saved2 = sb.upsert_offers_batch(items)
    assert saved2 == 1
    assert saved_offer_ids == ["cisalfa:p1"]


def test_shopify_collection_parses_directly_without_js_fanout_and_429_backoff():
    from fitmatch.scrapers.shopify_stores import IntersportScraper
    from fitmatch.live_refresher import API_PDP_STORES, _SHOPIFY_STORES

    # Verify tennis_point store_id spelling in LiveOfferRefresher
    assert "tennis_point" in API_PDP_STORES
    assert "tennis_point" in _SHOPIFY_STORES
    assert "tennispoint" not in API_PDP_STORES

    scraper = IntersportScraper()
    collection_payload = {
        "products": [
            {
                "id": 999001,
                "title": "Giacca Sci Pro",
                "handle": "giacca-sci-pro",
                "vendor": "Salomon",
                "product_type": "Abbigliamento Sci",
                "tags": ["uomo", "sci"],
                "options": [
                    {"name": "Color", "position": 1, "values": ["Nero"]},
                    {"name": "Size", "position": 2, "values": ["M", "L", "XL"]},
                ],
                "variants": [
                    {"id": 1, "option1": "Nero", "option2": "M", "price": "199.90", "compare_at_price": "249.90", "available": True},
                    {"id": 2, "option1": "Nero", "option2": "L", "price": "199.90", "compare_at_price": "249.90", "available": False},
                    {"id": 3, "option1": "Nero", "option2": "XL", "price": "189.90", "compare_at_price": "249.90", "available": True},
                ],
                "images": [
                    {"src": "https://cdn.shopify.com/img1.jpg"},
                    {"src": "https://cdn.shopify.com/img2.jpg"},
                ],
            }
        ]
    }

    with (
        patch.object(scraper, "_fetch_json", return_value=collection_payload) as mock_json,
        patch.object(scraper, "_hydrate_candidate_from_js", side_effect=AssertionError("Must not call .js when products.json has availability")),
    ):
        offers = scraper.fetch_collection_offers("sci", limit=10)

    assert mock_json.call_count == 1
    assert len(offers) == 1
    assert offers[0].price == 189.90
    assert offers[0].original_price == 249.90
    assert offers[0].available_sizes == ["M", "XL"]
    assert len(offers[0].gallery_images) == 2

    # Verify BaseScraper retries HTTP 429 honoring Retry-After
    r429 = MagicMock(status_code=429, headers={"Retry-After": "1"}, url="https://example.com/a.json")
    r200 = MagicMock(status_code=200, url="https://example.com/a.json")
    r200.json.return_value = {"ok": True}
    scraper.session.get = MagicMock(side_effect=[r429, r429, r200])
    with patch("fitmatch.scrapers.base.time.sleep") as mock_sleep:
        res = scraper._fetch_json("https://example.com/a.json")
    assert res == {"ok": True}
    assert mock_sleep.call_count == 2
    mock_sleep.assert_called_with(1.0)


def test_refresh_stale_offers_rpc_fallback_and_query_error(monkeypatch):
    from fitmatch.live_refresher import LiveOfferRefresher

    # 1. Uses pipeline_get_stale_offers RPC when PIPELINE_ADMIN_SECRET is set
    monkeypatch.setenv("PIPELINE_ADMIN_SECRET", "0123456789abcdef0123456789abcdef")
    calls = []

    def fake_rpc_req(endpoint, method="GET", data=None, **kwargs):
        calls.append((method, endpoint, data))
        if endpoint == "rpc/pipeline_get_stale_offers":
            return {"status": 200, "data": []}
        return {"status": 200, "data": []}

    mock_sb = MagicMock()
    mock_sb._request.side_effect = fake_rpc_req
    refresher = LiveOfferRefresher(supabase=mock_sb, scrapers_by_store={})
    res = refresher.refresh_stale_offers_for_store("alltricks", limit=25)
    assert res["candidates"] == 0
    assert "query_error" not in res
    assert calls[0][0] == "POST" and calls[0][1] == "rpc/pipeline_get_stale_offers"
    assert calls[0][2]["p_store_id"] == "alltricks"

    # 2. Without secret, falls back to REST with in_stock=is.true and surfaces HTTP 500 query_error
    monkeypatch.delenv("PIPELINE_ADMIN_SECRET", raising=False)
    rest_calls = []

    def fake_rest_err(endpoint, method="GET", data=None, **kwargs):
        rest_calls.append(endpoint)
        return {"status": 500, "error": '{"code":"57014","message":"canceling statement due to statement timeout"}', "data": None}

    mock_sb_err = MagicMock()
    mock_sb_err._request.side_effect = fake_rest_err
    refresher_err = LiveOfferRefresher(supabase=mock_sb_err, scrapers_by_store={})
    res_err = refresher_err.refresh_stale_offers_for_store("alltricks", limit=25)
    assert "in_stock=is.true" in rest_calls[0]
    assert res_err["errors"] == 1
    assert "57014" in res_err["query_error"]


def test_refresh_shopify_store_bulk_updates_prices_sizes_and_oos():
    from fitmatch.live_refresher import LiveOfferRefresher
    from fitmatch.scrapers.shopify_stores import EvolutionBikesScraper

    fake_scraper = MagicMock(spec=EvolutionBikesScraper)
    fake_scraper.store_id = "evolutionbikes"
    fake_scraper.fetch_bulk_catalog_products.return_value = [
        {
            "product_id": "101",
            "handle": "garmin-forerunner-265",
            "url": "https://www.evolutionbikes.it/products/garmin-forerunner-265",
            "in_stock": True,
            "price": 369.00,
            "original_price": 449.00,
            "sizes": ["46mm"],
            "gallery_images": ["https://cdn.example.com/1.jpg", "https://cdn.example.com/2.jpg"],
        },
        {
            "product_id": "102",
            "handle": "sensore-cadenza",
            "url": "https://www.evolutionbikes.it/products/sensore-cadenza",
            "in_stock": False,
            "price": None,
            "original_price": None,
            "sizes": [],
            "gallery_images": [],
        },
    ]

    patched = []
    mock_sb = MagicMock()

    def fake_req(endpoint, method="GET", data=None, **kwargs):
        if method == "GET" and endpoint.startswith("store_offers?"):
            return {
                "status": 200,
                "data": [
                    {
                        "id": "evolutionbikes:101",
                        "product_id": "garmin forerunner 265 [gps_watch]",
                        "product_url": "https://www.evolutionbikes.it/products/garmin-forerunner-265",
                        "current_price": 399.00,
                        "original_price": 449.00,
                        "discount_pct": 11.1,
                        "available_sizes": [],
                        "gallery_images": ["https://cdn.example.com/1.jpg"],
                        "in_stock": True,
                    },
                    {
                        "id": "evolutionbikes:old-oid",
                        "product_id": "sensore [sensor]",
                        "product_url": "https://www.evolutionbikes.it/products/sensore-cadenza",
                        "current_price": 39.00,
                        "original_price": None,
                        "discount_pct": None,
                        "available_sizes": ["One Size"],
                        "gallery_images": [],
                        "in_stock": True,
                    },
                ],
            }
        if method == "PATCH":
            patched.append((endpoint, data))
            return {"status": 204, "data": None}
        return {"status": 200, "data": []}

    mock_sb._request.side_effect = fake_req
    refresher = LiveOfferRefresher(supabase=mock_sb, scrapers_by_store={"evolutionbikes": fake_scraper})
    stats = refresher.refresh_shopify_store_bulk("evolutionbikes")

    assert stats["catalog_fetched"] == 2
    assert stats["matched"] == 2
    assert stats["updated"] == 2
    assert stats["price_changes"] == 1
    assert stats["marked_oos"] == 1
    mock_sb.record_price_history_batch.assert_called_once_with({"evolutionbikes:101": 369.0})
    assert any(d.get("in_stock") is False and d.get("available_sizes") == [] for _, d in patched)
    assert any(d.get("current_price") == 369.0 and d.get("available_sizes") == ["46mm"] for _, d in patched)


def test_price_updater_uses_direct_offer_refresh_without_search_all():
    from fitmatch.updater import PriceUpdater

    mock_sb = MagicMock()
    mock_sb._request.return_value = {
        "status": 200,
        "data": [
            {
                "id": "cisalfa:123",
                "product_id": "nike pegasus 41 [shoes]",
                "store_id": "cisalfa",
                "store_name": "Cisalfa Sport",
                "raw_title": "Nike Pegasus 41",
                "current_price": 129.90,
                "product_url": "https://www.cisalfasport.it/p/123.html",
                "in_stock": True,
                "last_checked_at": "2026-12-01T00:00:00+00:00",
            },
            {
                "id": "nike:fresh",
                "product_id": "nike pegasus 41 [shoes]",
                "store_id": "nike",
                "store_name": "Nike",
                "raw_title": "Nike Pegasus 41",
                "current_price": 129.99,
                "product_url": "https://www.nike.com/it/t/pegasus-41/1",
                "in_stock": True,
                "last_checked_at": "2099-01-01T00:00:00+00:00",
            },
        ],
    }

    mock_db = MagicMock()
    mock_db.use_supabase = True
    mock_db.supabase = mock_sb
    mock_db.get_products_for_update.return_value = [
        {
            "id": "nike pegasus 41 [shoes]",
            "canonical_name": "Nike Pegasus 41",
            "priority_tier": "wishlist",
        }
    ]

    mock_refresher = MagicMock()
    mock_refresher.refresh_single_offer.return_value = {
        "offer_id": "cisalfa:123",
        "store_id": "cisalfa",
        "status": "ok",
        "updated": True,
        "price_changed": True,
        "old_price": 129.90,
        "new_price": 99.90,
        "marked_oos": False,
    }

    updater = PriceUpdater(db=mock_db, refresher=mock_refresher)
    updater.registry.search_all = MagicMock(side_effect=AssertionError("search_all must NOT be called in Supabase direct mode"))

    res = updater.run_update_sync(limit=10, stale_hours=18, max_workers=2)
    assert res["status"] == "success"
    assert res["offers_checked"] == 1
    assert res["offers_refreshed"] == 1
    assert res["prices_updated"] == 1
    assert res["price_drops"] == 1
    assert res["total_savings"] == 30.0
    assert res["priority_tiers"] == {"wishlist": 1}
    # Only the stale cisalfa offer (not the fresh 2099 nike offer) was refreshed
    assert mock_refresher.refresh_single_offer.call_count == 1
    assert mock_refresher.refresh_single_offer.call_args.args[0]["id"] == "cisalfa:123"
    mock_db.touch_product_updated.assert_called_once_with("nike pegasus 41 [shoes]")


def test_verify_and_purge_uses_rpc_when_secret_configured(monkeypatch):
    monkeypatch.setenv("PIPELINE_ADMIN_SECRET", "0123456789abcdef0123456789abcdef")
    mock_sb = MagicMock()
    rpc_calls = []

    def fake_req(endpoint, method="GET", data=None, **kwargs):
        rpc_calls.append((method, endpoint, data))
        if endpoint == "rpc/pipeline_get_stale_offers":
            if data.get("p_offset", 0) == 0:
                return {
                    "status": 200,
                    "data": [
                        {
                            "id": "alltricks:dead1",
                            "product_id": "prod-dead-1",
                            "store_id": "alltricks",
                            "product_url": "https://www.alltricks.it/P-dead1",
                        }
                    ],
                }
            return {"status": 200, "data": []}
        if endpoint == "rpc/pipeline_delete_dead_offers":
            return {"status": 200, "data": {"deleted_offers": 1, "deleted_products": 1}}
        return {"status": 200, "data": []}

    mock_sb._request.side_effect = fake_req

    with (
        patch.object(verify_and_purge_offers, "SupabaseClient", return_value=mock_sb),
        patch.object(
            verify_and_purge_offers,
            "audit_offer_url",
            return_value={
                "id": "alltricks:dead1",
                "product_id": "prod-dead-1",
                "action": "delete",
                "reason": "http_404",
                "url": "https://www.alltricks.it/P-dead1",
            },
        ),
    ):
        stats = verify_and_purge_offers.verify_and_purge_offers(
            batch_size=10,
            max_items=10,
            execute=True,
            store_id="alltricks",
            touch_live=True,
        )

    assert stats["deleted"] == 1
    assert stats["orphaned_products_deleted"] == 1
    assert any(ep == "rpc/pipeline_delete_dead_offers" and d["p_offer_ids"] == ["alltricks:dead1"] for _, ep, d in rpc_calls)


def test_awin_backfill_reconciles_old_disappeared_offers_safely():
    from fitmatch.awin_feed_importer import AwinFeedImporter, _GroupedFeedProduct

    mock_sb = MagicMock()
    patched = []

    # Build >=100 grouped products so feed looks complete; 20 existing rows match, 2 do not (1 old >7d, 1 fresh <7d)
    grouped = {}
    existing_rows = []
    for i in range(110):
        pid = f"sku-{i}"
        grouped[pid] = _GroupedFeedProduct(
            group_key=pid,
            product_id=pid,
            title=f"Nike Shoe {i}",
            brand="Nike",
            price=100.0,
            original_price=None,
            url=f"https://www.nike.com/it/t/shoe-{i}/{pid}",
            image_url="https://static.nike.com/a.jpg",
            gallery_images=["https://static.nike.com/a.jpg"],
            raw_sizes=["42"],
            category_hint="running",
            gender_hint="men",
        )
        if i < 25:
            existing_rows.append(
                {
                    "id": f"nike:{pid}",
                    "current_price": 100.0,
                    "original_price": None,
                    "discount_pct": None,
                    "product_url": f"https://www.nike.com/it/t/shoe-{i}/{pid}",
                    "available_sizes": ["42"],
                    "gallery_images": ["https://static.nike.com/a.jpg"],
                    "last_checked_at": "2026-12-08T00:00:00+00:00",
                }
            )

    # Disappeared offer older than 7 days -> must be marked OOS
    existing_rows.append(
        {
            "id": "nike:old-gone",
            "current_price": 120.0,
            "original_price": None,
            "discount_pct": None,
            "product_url": "https://www.nike.com/it/t/old-gone/999",
            "available_sizes": ["42"],
            "gallery_images": [],
            "last_checked_at": "2020-01-01T00:00:00+00:00",
        }
    )
    # Disappeared offer checked recently -> must NOT be marked OOS yet
    existing_rows.append(
        {
            "id": "nike:recent-unmatched",
            "current_price": 120.0,
            "original_price": None,
            "discount_pct": None,
            "product_url": "https://www.nike.com/it/t/recent-unmatched/998",
            "available_sizes": ["42"],
            "gallery_images": [],
            "last_checked_at": "2099-01-01T00:00:00+00:00",
        }
    )

    def fake_req(endpoint, method="GET", data=None, **kwargs):
        if method == "GET":
            return {"status": 200, "data": existing_rows}
        if method == "PATCH":
            patched.append((endpoint, data))
            return {"status": 204, "data": None}
        return {"status": 200, "data": []}

    mock_sb._request.side_effect = fake_req
    mock_db = MagicMock()
    mock_db.supabase = mock_sb

    importer = AwinFeedImporter(api_key="test-key", db=mock_db)
    stats = importer.backfill_existing_offers_from_feed("nike", grouped)

    assert stats["existing_matched"] == 25
    assert stats["existing_marked_oos"] == 1
    oos_patches = [(ep, d) for ep, d in patched if d.get("in_stock") is False]
    assert len(oos_patches) == 1
    assert "nike%3Aold-gone" in oos_patches[0][0]


def test_matrix_sync_store_sweep_only_skips_crawl_cleanly(tmp_path, monkeypatch):
    summary_file = tmp_path / "summary.md"
    monkeypatch.setenv("GITHUB_STEP_SUMMARY", str(summary_file))

    mock_db = MagicMock()
    mock_refresher = MagicMock()
    mock_refresher.refresh_stale_offers_for_store.return_value = {
        "checked": 10,
        "updated": 10,
        "price_changes": 2,
        "marked_oos": 1,
        "circuit_broken": False,
    }

    with (
        patch.object(CategoryCrawler, "crawl_store", side_effect=AssertionError("crawl_store must not run when limit=0")),
        patch.object(matrix_sync_store, "LiveOfferRefresher", return_value=mock_refresher),
        patch.object(
            matrix_sync_store,
            "verify_and_purge_offers",
            return_value={"audited": 5, "deleted": 1, "marked_oos": 0},
        ),
    ):
        res = matrix_sync_store.run_store_slice(
            store_id="alltricks",
            limit=0,
            enrich_limit=0,
            gallery_limit=0,
            stale_refresh_limit=10,
            verify_limit=5,
            db=mock_db,
        )

    assert res["status"] == "ok"
    assert res["crawled"] == 0
    assert res["stale_checked"] == 10
    assert res["verified_audited"] == 5
