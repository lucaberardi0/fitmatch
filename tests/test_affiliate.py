import gzip
import urllib.parse
from unittest.mock import MagicMock, patch

import pytest

from fitmatch.affiliate import (
    AffiliateManager,
    parse_awin_merchant_ids,
    resolve_store_id_from_awin_name,
)
from fitmatch.awin_feed_importer import AwinFeedImporter


def test_affiliate_manager_fallback_without_key():
    mgr = AffiliateManager(sovrn_api_key="", awin_publisher_id="", awin_merchant_ids={})
    target = "https://www.nike.com/it/t/scarpa-alphafly-3-road-racing-p3"
    result = mgr.build_monetized_url(target, store_id="nike")
    assert result == target
    assert mgr.get_active_network(store_id="nike", target_url=target) == "direct"


def test_affiliate_manager_with_sovrn_key():
    test_key = "abc123def456sovrnkey789"
    mgr = AffiliateManager(sovrn_api_key=test_key, awin_publisher_id="", awin_merchant_ids={})
    target = "https://www.nike.com/it/t/scarpa-alphafly-3-road-racing-p3"

    monetized = mgr.build_monetized_url(
        target,
        store_id="nike",
        offer_id="nike:12345",
        device_id="iphone_test",
    )

    assert "https://redirect.viglink.com?" in monetized
    assert f"key={test_key}" in monetized
    assert "cuid=fm_nike_" in monetized
    assert "https%3A%2F%2Fwww.nike.com" in monetized
    assert mgr.get_active_network(store_id="nike", target_url=target) == "sovrn"


def test_affiliate_manager_awin_first_with_sovrn_fallback():
    mgr = AffiliateManager(
        sovrn_api_key="sovrn_fallback_key",
        awin_publisher_id="2519255",
        awin_merchant_ids={
            "cisalfa": "16143",
            "nike": "16327",
            "adidas": "26455",
            "bstn": "44556",
            "footpatrol": "55667",
        },
        awin_datafeed_api_key="",
    )

    # Joined Awin advertiser routes through Awin cread.php directly
    nike_url = "https://www.nike.com/it/t/pegasus-41"
    monetized_awin = mgr.build_monetized_url(nike_url, store_id="nike", offer_id="nike:1", cuid="fm_nike_abc123")
    parsed = urllib.parse.urlparse(monetized_awin)
    qs = urllib.parse.parse_qs(parsed.query)
    assert parsed.netloc == "www.awin1.com"
    assert qs["awinmid"] == ["16327"]
    assert qs["awinaffid"] == ["2519255"]
    assert qs["clickref"] == ["fm_nike_abc123"]
    assert qs["ued"] == [nike_url]
    assert mgr.get_active_network(store_id="nike", target_url=nike_url) == "awin"

    # Domain inference works even if store_id is omitted
    bstn_url = "https://www.bstn.com/eu_it/p/asics-gel-kayano-14"
    monetized_bstn = mgr.build_monetized_url(bstn_url)
    assert "awinmid=44556" in monetized_bstn
    assert "awinaffid=2519255" in monetized_bstn

    # Non-Awin partner store falls back cleanly to Sovrn //Commerce
    mr_url = "https://www.misterrunning.com/it/asics-novablast-5.html"
    monetized_sovrn = mgr.build_monetized_url(mr_url, store_id="misterrunning")
    assert monetized_sovrn.startswith("https://redirect.viglink.com?")
    assert "key=sovrn_fallback_key" in monetized_sovrn
    assert mgr.get_active_network(store_id="misterrunning", target_url=mr_url) == "sovrn"

    # Already-wrapped Awin URL is not double-wrapped; clickref is injected cleanly
    existing_awin = "https://www.awin1.com/cread.php?awinmid=16143&awinaffid=2519255&ued=https%3A%2F%2Fwww.cisalfasport.it%2Fp%2F1"
    re_wrapped = mgr.build_monetized_url(existing_awin, store_id="cisalfa", cuid="fm_cisalfa_999")
    assert re_wrapped.count("cread.php") == 1
    assert "clickref=fm_cisalfa_999" in re_wrapped


def test_awin_helpers_parse_mids_and_names():
    assert parse_awin_merchant_ids("cisalfa:16143, nike=16327, df_sport:99999") == {
        "cisalfa": "16143",
        "nike": "16327",
        "df_sportspecialist": "99999",
    }
    assert parse_awin_merchant_ids('{"adidas": "26455", "bstn": 44556}') == {
        "adidas": "26455",
        "bstn": "44556",
    }

    assert resolve_store_id_from_awin_name("Cisalfa Sport IT") == "cisalfa"
    assert resolve_store_id_from_awin_name("adidas IT") == "adidas"
    assert resolve_store_id_from_awin_name("Nike IT") == "nike"
    assert resolve_store_id_from_awin_name("BSTN IT") == "bstn"
    assert resolve_store_id_from_awin_name("Footpatrol IT") == "footpatrol"
    # Reject explicit non-IT regional programs
    assert resolve_store_id_from_awin_name("Nike UK", language="en", primary_region="GB") is None
    assert resolve_store_id_from_awin_name("adidas DE", language="de", primary_region="DE") is None


def test_awin_feed_importer_discovers_joined_it_feeds_and_aggregates_sizes():
    master_csv = "\n".join([
        "Advertiser ID,Advertiser Name,Primary Region,Membership Status,Feed ID,Feed Name,Language,Vertical,Last Imported,Last Checked,No of products,URL",
        "16143,Cisalfa Sport IT,IT,joined,101,Cisalfa IT Full,Italian,Retail,2026-12-01,2026-12-01,12500,https://productdata.awin.com/datafeed/download/101.csv.gz",
        "26455,adidas IT,IT,joined,102,adidas IT Full,Italian,Retail,2026-12-01,2026-12-01,8400,https://productdata.awin.com/datafeed/download/102.csv.gz",
        "99999,Nike UK,GB,joined,103,Nike UK,English,Retail,2026-12-01,2026-12-01,9000,https://productdata.awin.com/datafeed/download/103.csv.gz",
        "88888,Sportler IT,IT,not joined,104,Sportler IT,Italian,Retail,2026-12-01,2026-12-01,5000,https://productdata.awin.com/datafeed/download/104.csv.gz",
        "44556,BSTN IT,IT,joined,105,BSTN IT,Italian,Retail,2026-12-01,2026-12-01,6200,https://productdata.awin.com/datafeed/download/105.csv.gz",
    ])

    feeds = AwinFeedImporter.parse_feed_list_csv(master_csv)
    by_store = {f.store_id: f for f in feeds}
    assert set(by_store.keys()) == {"cisalfa", "adidas", "bstn"}
    assert by_store["adidas"].advertiser_id == "26455"

    # Build a realistic gzipped product feed CSV with multi-size rows, OOS row, and non-EUR row
    product_csv = "\n".join([
        "merchant_product_id,parent_product_id,product_name,brand_name,search_price,rrp_price,currency,in_stock,merchant_deep_link,merchant_image_url,alternate_image,merchant_category,Fashion:size,Fashion:suitable_for,colour",
        "SKU-41,ADIZERO-SL2-BLK,Adizero SL2 Scarpe Running Uomo,adidas,99.90,130.00,EUR,1,https://www.adidas.it/adizero-sl2/IF1156.html?size=41,https://assets.adidas.com/sl2-1.jpg,https://assets.adidas.com/sl2-2.jpg,Scarpe Running,41,Uomo,Nero",
        "SKU-42,ADIZERO-SL2-BLK,Adizero SL2 Scarpe Running Uomo,adidas,94.90,130.00,EUR,1,https://www.adidas.it/adizero-sl2/IF1156.html?size=42,https://assets.adidas.com/sl2-1.jpg,,Scarpe Running,42,Uomo,Nero",
        "SKU-43,ADIZERO-SL2-BLK,Adizero SL2 Scarpe Running Uomo,adidas,99.90,130.00,EUR,1,https://www.adidas.it/adizero-sl2/IF1156.html?size=43,https://assets.adidas.com/sl2-1.jpg,,Scarpe Running,43,Uomo,Nero",
        "SKU-44,ADIZERO-SL2-BLK,Adizero SL2 Scarpe Running Uomo,adidas,99.90,130.00,EUR,0,https://www.adidas.it/adizero-sl2/IF1156.html?size=44,https://assets.adidas.com/sl2-1.jpg,,Scarpe Running,44,Uomo,Nero",
        "SKU-GBP,UK-ITEM,Adizero SL2 Scarpe Running,adidas,85.00,110.00,GBP,1,https://www.adidas.co.uk/adizero,https://assets.adidas.com/uk.jpg,,Running,42,Men,Black",
    ])
    gz_bytes = gzip.compress(product_csv.encode("utf-8"))

    mock_db = MagicMock()
    mock_db.upsert_offers_batch.side_effect = lambda batch: len(batch)
    importer = AwinFeedImporter(api_key="test-feed-key", db=mock_db)

    fake_resp_list = MagicMock(status_code=200, text=master_csv)
    fake_resp_feed = MagicMock(status_code=200, content=gz_bytes)

    def fake_get(url, **kwargs):
        if "datafeed/list" in url:
            return fake_resp_list
        return fake_resp_feed

    with patch("fitmatch.awin_feed_importer.cffi_requests.get", side_effect=fake_get):
        summary = importer.sync_all_joined_feeds(target_stores=["adidas"], max_items_per_store=100, session_id="sess-1")

    assert summary["status"] == "ok"
    assert summary["feeds_discovered"] == 1
    assert summary["total_indexed"] == 1
    assert summary["merchant_ids"] == {"adidas": "26455"}

    mock_db.upsert_store.assert_called_once()
    upserted_batch = mock_db.upsert_offers_batch.call_args[0][0]
    assert len(upserted_batch) == 1
    offer = upserted_batch[0]["offer"]
    assert offer.store_id == "adidas"
    assert offer.price == 94.90
    assert offer.original_price == 130.00
    assert offer.url == "https://www.adidas.it/adizero-sl2/IF1156.html"
    assert offer.available_sizes == ["41", "42", "43"]
    assert "44" not in offer.available_sizes
    assert len(offer.gallery_images) == 2
    mock_db.record_crawl_log.assert_called_once()


def test_affiliate_manager_cuid_max_length():
    mgr = AffiliateManager(sovrn_api_key="dummy_key", awin_publisher_id="")
    cuid = mgr.generate_cuid(
        store_id="runningwarehouse_europe_very_long_name",
        offer_id="offer_987654321_abcdef",
        device_id="device_uuid_very_long_identifier"
    )
    assert len(cuid) <= 32
    assert cuid.startswith("fm_")


def test_api_outbound_redirect_endpoint():
    from fastapi.testclient import TestClient
    from api import app

    client = TestClient(app)
    target = "https://www.nike.com/it/t/scarpa-alphafly-3"

    response = client.get(
        "/api/outbound/redirect",
        params={
            "url": target,
            "store_id": "nike",
            "offer_id": "nike:123",
            "source": "unit_test",
        },
        follow_redirects=False,
    )

    assert response.status_code == 302
    assert "location" in response.headers
    redirect_target = response.headers["location"]
    assert "nike.com" in redirect_target

    stats_res = client.get("/api/admin/affiliate/stats")
    assert stats_res.status_code == 200
    data = stats_res.json()
    assert "total_clicks" in data
    assert "by_store" in data
    assert "awin_active" in data
    assert "sovrn_active" in data


def test_awin_feed_google_format_cisalfa_colorway_and_nike_sku_dedup():
    mock_db = MagicMock()
    importer = AwinFeedImporter(api_key="dummy", publisher_id="2519255", db=mock_db)

    # 1. Cisalfa collapses |<COLOR>|<SIZE> rows into 1 colorway offer
    cisalfa_rows = [
        {
            "merchant_product_id": "S5975793|5A2|XS",
            "parent_product_id": "S5975793",
            "product_name": "The North Face Stormgap W - Pile - Donna",
            "brand_name": "The North Face",
            "search_price": "73",
            "product_price_old": "135.0 EUR",
            "in_stock": "1",
            "merchant_deep_link": "https://www.cisalfasport.it/it-it/p/pile-S5975793%7C5A2%7CXS.html",
            "merchant_image_url": "https://www.cisalfasport.it/img1.jpg",
            "Fashion:size": "XS",
            "Fashion:suitable_for": "female",
            "merchant_category": "donna>Abbigliamento>Outdoor>PILE",
        },
        {
            "merchant_product_id": "S5975793|5A2|M",
            "parent_product_id": "S5975793",
            "product_name": "The North Face Stormgap W - Pile - Donna",
            "brand_name": "The North Face",
            "search_price": "73",
            "product_price_old": "135.0 EUR",
            "in_stock": "1",
            "merchant_deep_link": "https://www.cisalfasport.it/it-it/p/pile-S5975793%7C5A2%7CM.html",
            "merchant_image_url": "https://www.cisalfasport.it/img1.jpg",
            "Fashion:size": "M",
            "Fashion:suitable_for": "female",
            "merchant_category": "donna>Abbigliamento>Outdoor>PILE",
        },
    ]
    items_c, _ = importer.parse_feed_rows(cisalfa_rows, store_id="cisalfa", store_name="Cisalfa Sport")
    assert len(items_c) == 1
    assert items_c[0]["offer"].product_id == "S5975793|5A2"
    assert items_c[0]["offer"].available_sizes == ["XS", "M"]
    assert items_c[0]["offer"].original_price == 135.0

    # 2. Nike keeps distinct colorways separate even when sharing parent_product_id
    nike_rows = [
        {
            "merchant_product_id": "001",
            "parent_product_id": "FD2722",
            "mpn": "FD2722-101",
            "product_name": "Nike Pegasus 41 Scarpe Running Uomo - Bianco",
            "brand_name": "Nike",
            "search_price": "119.99",
            "product_price_old": "139.99",
            "currency": "EUR",
            "in_stock": "1",
            "merchant_deep_link": "https://www.nike.com/it/t/pegasus-41/FD2722-101",
            "merchant_image_url": "https://static.nike.com/101.jpg",
            "Fashion:size": "42",
        },
        {
            "merchant_product_id": "002",
            "parent_product_id": "FD2722",
            "mpn": "FD2722-001",
            "product_name": "Nike Pegasus 41 Scarpe Running Uomo - Nero",
            "brand_name": "Nike",
            "search_price": "109.99",
            "product_price_old": "139.99",
            "currency": "EUR",
            "in_stock": "1",
            "merchant_deep_link": "https://www.nike.com/it/t/pegasus-41/FD2722-001",
            "merchant_image_url": "https://static.nike.com/001.jpg",
            "Fashion:size": "43",
        },
    ]
    items_n, _ = importer.parse_feed_rows(nike_rows, store_id="nike", store_name="Nike")
    assert len(items_n) == 2
    assert {it["offer"].product_id for it in items_n} == {"FD2722-101", "FD2722-001"}

    # 3. Google Product Feed format columns work out of the box
    google_rows = [
        {
            "id": "G-1",
            "title": "Hoka Clifton 9 Scarpe Running Uomo",
            "brand": "Hoka",
            "price": "150.00 EUR",
            "sale_price": "114.90 EUR",
            "availability": "in_stock",
            "link": "https://www.bstn.com/eu_it/p/hoka-clifton-9?size=42",
            "image_link": "https://img.bstn.com/clifton-1.jpg",
            "additional_image_link": "https://img.bstn.com/clifton-2.jpg,https://img.bstn.com/clifton-3.jpg",
            "size": "42",
            "gender": "male",
            "google_product_category": "Apparel & Accessories > Shoes > Running Shoes",
        },
        {
            "id": "G-2",
            "title": "Hoka Clifton 9 Scarpe Running Uomo",
            "brand": "Hoka",
            "price": "150.00 EUR",
            "sale_price": "114.90 EUR",
            "availability": "in_stock",
            "link": "https://www.bstn.com/eu_it/p/hoka-clifton-9?size=43",
            "image_link": "https://img.bstn.com/clifton-1.jpg",
            "size": "43",
            "gender": "male",
            "google_product_category": "Apparel & Accessories > Shoes > Running Shoes",
        },
    ]
    items_g, _ = importer.parse_feed_rows(google_rows, store_id="bstn", store_name="BSTN")
    assert len(items_g) == 1
    assert items_g[0]["offer"].price == 114.90
    assert items_g[0]["offer"].original_price == 150.00
    assert items_g[0]["offer"].available_sizes == ["42", "43"]
    assert len(items_g[0]["offer"].gallery_images) == 3


def test_awin_feed_backfill_existing_offers_fills_sizes_and_prices():
    mock_db = MagicMock()
    mock_sb = MagicMock()
    mock_db.supabase = mock_sb

    patches = []

    def fake_request(endpoint, method="GET", data=None, **kwargs):
        if method == "GET" and endpoint.startswith("store_offers?"):
            return {
                "status": 200,
                "data": [
                    {
                        "id": "adidas:JP9217",
                        "raw_title": "Scarpe da running Duramo SL 2",
                        "current_price": 65.00,
                        "original_price": None,
                        "discount_pct": None,
                        "product_url": "https://www.adidas.it/it/scarpe-da-running-duramo-sl-2/JP9217.html",
                        "available_sizes": [],
                        "gallery_images": [],
                    }
                ],
            }
        if method == "PATCH":
            patches.append((endpoint, data))
            return {"status": 204, "data": None}
        return {"status": 200, "data": []}

    mock_sb._request.side_effect = fake_request
    importer = AwinFeedImporter(api_key="dummy", publisher_id="2519255", db=mock_db)

    feed_rows = [
        {
            "merchant_product_id": "JP9217-0001",
            "product_name": "Scarpe da running Duramo SL 2",
            "brand_name": "Adidas",
            "search_price": "45.50",
            "product_price_old": "65.00",
            "currency": "EUR",
            "in_stock": "1",
            "merchant_deep_link": "https://www.adidas.it/scarpe-da-running-duramo-sl-2/JP9217.html",
            "merchant_image_url": "https://assets.adidas.com/jp9217-1.jpg",
            "Fashion:size": "42",
            "Fashion:suitable_for": "Uomo",
            "merchant_category": "Scarpe,Running",
        },
        {
            "merchant_product_id": "JP9217-0002",
            "product_name": "Scarpe da running Duramo SL 2",
            "brand_name": "Adidas",
            "search_price": "45.50",
            "product_price_old": "65.00",
            "currency": "EUR",
            "in_stock": "1",
            "merchant_deep_link": "https://www.adidas.it/scarpe-da-running-duramo-sl-2/JP9217.html",
            "merchant_image_url": "https://assets.adidas.com/jp9217-1.jpg",
            "Fashion:size": "43 1/3",
            "Fashion:suitable_for": "Uomo",
            "merchant_category": "Scarpe,Running",
        },
    ]
    importer.parse_feed_rows(feed_rows, store_id="adidas", store_name="Adidas", max_items=10)
    stats = importer.backfill_existing_offers_from_feed("adidas", importer._last_grouped_products)

    assert stats["existing_scanned"] == 1
    assert stats["existing_matched"] == 1
    assert stats["existing_updated"] == 1
    assert stats["existing_sizes_filled"] == 1
    assert stats["existing_price_changes"] == 1
    assert patches[0][1]["current_price"] == 45.50
    assert patches[0][1]["original_price"] == 65.00
    assert patches[0][1]["available_sizes"] == ["42", "43.5"]
    mock_sb.record_price_history_batch.assert_called_once_with({"adidas:JP9217": 45.50})


def test_awin_domain_fallback_and_already_wrapped_never_fall_back_to_sovrn():
    mgr = AffiliateManager(
        sovrn_api_key="sovrn_fallback_key",
        awin_publisher_id="2519255",
        awin_merchant_ids={
            "cisalfa": "16259",
            "nike": "16337",
            "adidas": "77014",
            "bstn": "104981",
            "footpatrol": "18937",
            "solebox": "20964",
        },
        awin_datafeed_api_key="",
    )

    # Display-name or unrecognized store_id must still resolve via destination domain to Awin, never Sovrn
    domain_cases = [
        ("Cisalfa Sport IT", "https://www.cisalfasport.it/it-it/p/123.html", "16259"),
        ("Nike Italia", "https://www.nike.com/it/t/pegasus-41/1", "16337"),
        ("Adidas Official", "https://www.adidas.it/scarpe/1.html", "77014"),
        ("BSTN Store", "https://www.bstn.com/eu_it/p/item-1", "104981"),
        ("Footpatrol IT", "https://www.footpatrol.it/products/abc", "18937"),
        ("Solebox DE", "https://www.solebox.com/it_IT/p/xyz", "20964"),
    ]
    for raw_sid, url, expected_mid in domain_cases:
        monetized = mgr.build_monetized_url(url, store_id=raw_sid, cuid="fm_test_123")
        parsed = urllib.parse.urlparse(monetized)
        qs = urllib.parse.parse_qs(parsed.query)
        assert parsed.netloc == "www.awin1.com", f"Expected Awin for {raw_sid}, got {monetized}"
        assert qs["awinmid"] == [expected_mid]
        assert "viglink.com" not in monetized
        assert mgr.get_active_network(store_id=raw_sid, target_url=url) == "awin"

    # Already-wrapped Awin URL with store_id=None must stay on Awin and update clickref
    wrapped_awin = "https://www.awin1.com/cread.php?awinmid=16259&awinaffid=2519255&ued=https%3A%2F%2Fwww.cisalfasport.it%2Fp%2F1"
    re_wrapped = mgr.build_monetized_url(wrapped_awin, store_id=None, cuid="fm_none_abc123")
    assert "viglink.com" not in re_wrapped
    parsed_rewrapped = urllib.parse.urlparse(re_wrapped)
    assert parsed_rewrapped.netloc == "www.awin1.com"
    assert urllib.parse.parse_qs(parsed_rewrapped.query)["clickref"] == ["fm_none_abc123"]
    assert mgr.get_active_network(store_id=None, target_url=wrapped_awin) == "awin"


def test_awin_feed_importer_forwards_awin_merchant_id_on_store_registration():
    mock_db = MagicMock()
    importer = AwinFeedImporter(api_key="dummy", publisher_id="2519255", db=mock_db)

    importer.ensure_store_registered("bstn", advertiser_name="BSTN IT", advertiser_id="104981")

    mock_db.upsert_store.assert_called_once()
    payload = mock_db.upsert_store.call_args[0][0]
    assert payload["id"] == "bstn"
    assert payload["awin_merchant_id"] == "104981"
