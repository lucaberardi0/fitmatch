from datetime import datetime, timedelta, timezone
from unittest.mock import MagicMock

from fastapi.testclient import TestClient

from fitmatch.coupons import (
    AwinCouponSyncer,
    SovrnCouponClient,
    evaluate_coupon_for_offer,
    parse_coupon_rules,
    rank_coupons_for_offer,
)


def test_parse_coupon_rules_solebox_and_adidas_examples():
    winter = parse_coupon_rules(
        title="WINTER SALE - Extra 20% off Sale items",
        description="Get an extra 20% off already reduced items",
        terms="Valid on sale items only. Excludes Nike.",
        offer_type="voucher",
        code="WINTER20",
        store_id="solebox",
    )
    assert winter["discount_type"] == "percent"
    assert winter["discount_value"] == 20.0
    assert winter["only_sale_items"] is True
    assert winter["only_full_price"] is False
    assert winter["excluded_brands"] == ["nike"]
    assert winter["match_confidence"] == "exact"

    vans = parse_coupon_rules(
        title="Vans Deal - 25% off",
        offer_type="voucher",
        code="VANS25",
        store_id="solebox",
    )
    assert vans["discount_type"] == "percent"
    assert vans["discount_value"] == 25.0
    assert vans["applies_to_brands"] == ["vans"]
    assert vans["match_confidence"] == "exact"

    eos = parse_coupon_rules(
        title="End Of Season Sales",
        description="Up to 50% off selected styles",
        offer_type="promotion",
        code=None,
        store_id="adidas",
    )
    assert eos["discount_type"] == "percent"
    assert eos["discount_value"] == 50.0
    assert eos["has_code"] is False
    assert eos["match_confidence"] == "conditional"
    assert eos["applies_to_brands"] == []  # monobrand adidas does not lock brand filter

    min_spend_fixed = parse_coupon_rules(
        title="€15 di sconto su ordini da 100€+",
        terms="Valido su articoli a prezzo pieno, esclusi saldi.",
        offer_type="voucher",
        code="SAVE15",
        store_id="cisalfa",
    )
    assert min_spend_fixed["min_spend"] == 100.0
    assert min_spend_fixed["discount_type"] == "fixed"
    assert min_spend_fixed["discount_value"] == 15.0
    assert min_spend_fixed["only_full_price"] is True
    assert min_spend_fixed["only_sale_items"] is False

    bstn_mov = parse_coupon_rules(
        title="Affiliate Only Sale",
        description="20% Off Selected Styles",
        terms="MOV 160€",
        offer_type="voucher",
        code="AFF20",
        store_id="bstn",
    )
    assert bstn_mov["min_spend"] == 160.0
    assert bstn_mov["discount_value"] == 20.0
    assert bstn_mov["match_confidence"] == "conditional"

    vans_excl = parse_coupon_rules(
        title="Vans Deal - 25% off",
        terms="*Some articles excluded",
        offer_type="voucher",
        code="VANS25",
        store_id="solebox",
    )
    assert vans_excl["applies_to_brands"] == ["vans"]
    assert vans_excl["match_confidence"] == "conditional"

    app_only = parse_coupon_rules(
        title="First App Purchase",
        description="15% for you 1st App Order (in App Only)",
        terms="",
        offer_type="voucher",
        code="APP15",
        store_id="bstn",
    )
    assert app_only["match_confidence"] == "conditional"


def test_evaluate_and_rank_coupons_for_offer():
    now = datetime(2026, 12, 23, 12, 0, tzinfo=timezone.utc)
    sale_coupon = {
        "id": "awin:1",
        "store_id": "solebox",
        "store_name": "Solebox",
        "offer_type": "voucher",
        "code": "WINTER20",
        "title": "WINTER SALE - Extra 20% off Sale items",
        "discount_type": "percent",
        "discount_value": 20.0,
        "min_spend": None,
        "only_sale_items": True,
        "only_full_price": False,
        "applies_to_brands": [],
        "excluded_brands": [],
        "applies_to_categories": [],
        "match_confidence": "exact",
        "regions": ["ALL"],
        "starts_at": (now - timedelta(days=1)).isoformat(),
        "ends_at": (now + timedelta(days=10)).isoformat(),
        "status": "active",
        "is_active": True,
    }
    vans_coupon = {
        **sale_coupon,
        "id": "awin:2",
        "code": "VANS25",
        "title": "Vans Deal - 25% off",
        "discount_value": 25.0,
        "only_sale_items": False,
        "applies_to_brands": ["vans"],
    }
    min_spend_coupon = {
        **sale_coupon,
        "id": "awin:3",
        "code": "EXTRA15",
        "title": "15€ off orders over €100",
        "discount_type": "fixed",
        "discount_value": 15.0,
        "min_spend": 100.0,
        "only_sale_items": False,
        "match_confidence": "conditional",
    }

    # Sale Adidas shoe at €67.89 on Solebox -> WINTER20 applies (€54.31), VANS25 does NOT, EXTRA15 does not meet €100 min spend
    ranked = rank_coupons_for_offer(
        [vans_coupon, min_spend_coupon, sale_coupon],
        store_id="solebox",
        price=67.89,
        original_price=149.99,
        discount_pct=54.7,
        brand="Adidas",
        category="shoes",
        title="adidas Originals BW Army Decon",
        now=now,
    )
    ids = [r["id"] for r in ranked]
    assert ids == ["awin:1", "awin:3"]
    assert ranked[0]["estimated_final_price"] == 54.31
    assert ranked[0]["estimated_savings"] == 13.58
    assert ranked[1]["meets_min_spend"] is False
    assert ranked[1]["estimated_final_price"] is None

    # Full-price Vans shoe at €80 -> VANS25 applies (€60.00), WINTER20 excluded because not on sale
    vans_only = evaluate_coupon_for_offer(
        sale_coupon,
        store_id="solebox",
        price=80.0,
        original_price=None,
        discount_pct=None,
        brand="Vans",
        category="shoes",
        now=now,
    )
    assert vans_only is None

    vans_hit = evaluate_coupon_for_offer(
        vans_coupon,
        store_id="solebox",
        price=80.0,
        original_price=None,
        discount_pct=None,
        brand="Vans",
        category="shoes",
        now=now,
    )
    assert vans_hit is not None
    assert vans_hit["estimated_final_price"] == 60.0


def test_awin_coupon_syncer_normalizes_and_upserts(monkeypatch):
    syncer = AwinCouponSyncer(api_token="tok-123", publisher_id="2519255")

    mock_sb = MagicMock()
    mock_sb._request.return_value = {
        "status": 200,
        "data": [
            {"id": "solebox", "name": "Solebox", "awin_merchant_id": "20964"},
            {"id": "adidas", "name": "Adidas", "awin_merchant_id": "77014"},
        ],
    }
    mock_sb.upsert_coupons.return_value = {"upserted": 2, "expired": 0}
    mock_db = MagicMock()
    mock_db.supabase = mock_sb

    future_start = (datetime.now(timezone.utc) + timedelta(days=3)).isoformat()
    future_end = (datetime.now(timezone.utc) + timedelta(days=20)).isoformat()
    active_start = (datetime.now(timezone.utc) - timedelta(days=1)).isoformat()

    def fake_fetch(*, status="active", page=1, page_size=100):
        if status == "active":
            return {
                "pagination": {"page": 1, "pageSize": 100, "total": 2},
                "data": [
                    {
                        "promotionId": 9001,
                        "advertiser": {"id": 20964, "name": "Solebox"},
                        "type": "voucher",
                        "title": "WINTER SALE - Extra 20% off Sale items",
                        "voucher": {"code": "WINTER20"},
                        "startDate": active_start,
                        "endDate": future_end,
                        "regions": {"all": True},
                        "urlTracking": "https://www.awin1.com/cread.php?awinmid=20964&awinaffid=2519255&ued=https%3A%2F%2Fwww.solebox.com",
                    },
                    {
                        "promotionId": 9002,
                        "advertiser": {"id": 99999, "name": "Nike US"},
                        "type": "voucher",
                        "title": "US Only Deal",
                        "voucher": {"code": "US20"},
                        "regions": {"all": False, "list": ["US"]},
                    },
                ],
            }
        return {
            "pagination": {"page": 1, "pageSize": 100, "total": 1},
            "data": [
                {
                    "promotionId": 9003,
                    "advertiser": {"id": 77014, "name": "adidas IT"},
                    "type": "promotion",
                    "title": "End Of Season Sales",
                    "startDate": future_start,
                    "endDate": future_end,
                    "regions": {"all": False, "list": [{"id": 11, "name": "Italy", "countryCode": "IT"}]},
                }
            ],
        }

    monkeypatch.setattr(syncer, "fetch_promotions_page", fake_fetch)
    res = syncer.sync_all(mock_db)

    assert res["skipped"] is False
    assert res["fetched"] == 2
    assert res["upserted"] == 2
    mock_sb.upsert_coupons.assert_called_once()
    source_arg, rows_arg = mock_sb.upsert_coupons.call_args[0][0], mock_sb.upsert_coupons.call_args[0][1]
    assert source_arg == "awin"
    by_id = {r["id"]: r for r in rows_arg}
    assert by_id["awin:9001"]["code"] == "WINTER20"
    assert by_id["awin:9001"]["only_sale_items"] is True
    assert by_id["awin:9001"]["status"] == "active"
    assert by_id["awin:9003"]["store_id"] == "adidas"
    assert by_id["awin:9003"]["status"] == "upcoming"


def test_sovrn_coupon_client_graceful_and_parsing():
    # Without secret key, must fail closed cleanly with empty list
    unconfigured = SovrnCouponClient(api_key="pub-key", secret_key="")
    assert unconfigured.is_configured is False
    assert unconfigured.fetch_product_coupons(product_url="https://www.tradeinn.com/p", store_id="tradeinn") == []

    configured = SovrnCouponClient(api_key="pub-key", secret_key="sec-key")
    parsed = configured.parse_response_payload(
        {
            "coupons": [
                {
                    "id": "sv-1",
                    "code": "RUN10",
                    "title": "10% off running shoes",
                    "verified": True,
                    "url": "https://redirect.viglink.com?key=pub-key&u=https%3A%2F%2Fwww.misterrunning.com",
                },
                {
                    "id": "sv-2",
                    "code": "BAD50",
                    "title": "Unverified code",
                    "verified": False,
                },
            ]
        },
        store_id="misterrunning",
        store_name="Mister Running",
        product_url="https://www.misterrunning.com/it/shoe-1.html",
        include_unverified=False,
    )
    assert len(parsed) == 1
    assert parsed[0]["source"] == "sovrn"
    assert parsed[0]["code"] == "RUN10"
    assert parsed[0]["discount_type"] == "percent"
    assert parsed[0]["discount_value"] == 10.0


def test_api_coupons_and_for_offer_endpoints(monkeypatch):
    import api as api_module

    sample_coupon = {
        "id": "awin:101",
        "source": "awin",
        "store_id": "solebox",
        "store_name": "Solebox",
        "offer_type": "voucher",
        "code": "WINTER20",
        "title": "WINTER SALE - Extra 20% off Sale items",
        "discount_type": "percent",
        "discount_value": 20.0,
        "min_spend": None,
        "only_sale_items": True,
        "only_full_price": False,
        "applies_to_brands": [],
        "excluded_brands": [],
        "applies_to_categories": [],
        "match_confidence": "exact",
        "regions": ["IT"],
        "status": "active",
        "is_active": True,
    }
    mock_sb = MagicMock()
    mock_sb.get_active_coupons.return_value = [sample_coupon]
    monkeypatch.setattr(api_module.db, "supabase", mock_sb)

    client = TestClient(api_module.app)

    r_list = client.get("/api/coupons", params={"only_with_code": True})
    assert r_list.status_code == 200
    assert r_list.json()["total"] == 1
    assert r_list.json()["coupons"][0]["code"] == "WINTER20"

    r_offer = client.get(
        "/api/coupons/for-offer",
        params={
            "store_id": "solebox",
            "price": 67.89,
            "original_price": 149.99,
            "discount_pct": 55.0,
            "brand": "adidas",
            "category": "shoes",
        },
    )
    assert r_offer.status_code == 200
    body = r_offer.json()
    assert body["total"] == 1
    assert body["coupons"][0]["estimated_final_price"] == 54.31
