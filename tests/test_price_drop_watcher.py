import asyncio
import pytest
from fitmatch.price_drop_watcher import PriceDropWatcher, _offer_matches_size


class FakePushService:
    def __init__(self):
        self.sent = []

    async def send_push(self, **kwargs):
        self.sent.append(kwargs)
        return {"ok": True}


class FakeSupabase:
    def __init__(self, wishlists, offers_by_pid=None, tokens=None, search_fallback=None):
        self.wishlists = wishlists
        self.offers_by_pid = offers_by_pid or {}
        self.tokens = tokens or []
        self.search_fallback = search_fallback or {}
        self.notifications = []
        self.patches = []
        self.search_calls = []

    def _request(self, endpoint, method="GET", data=None, **kwargs):
        if method == "GET" and endpoint.startswith("wishlists?"):
            return {"status": 200, "data": self.wishlists}
        if method == "GET" and endpoint.startswith("store_offers?product_id=eq."):
            import urllib.parse
            raw_pid = endpoint.split("product_id=eq.", 1)[1].split("&", 1)[0]
            pid = urllib.parse.unquote(raw_pid)
            return {"status": 200, "data": self.offers_by_pid.get(pid, [])}
        if method == "GET" and endpoint.startswith("device_tokens?"):
            return {"status": 200, "data": self.tokens}
        if method == "POST" and endpoint == "notifications":
            self.notifications.append(data)
            return {"status": 201, "data": [data]}
        if method == "PATCH" and endpoint.startswith("wishlists?id=eq."):
            wid = endpoint.split("id=eq.", 1)[1]
            self.patches.append((wid, data))
            return {"status": 200, "data": [data]}
        return {"status": 200, "data": []}

    def search_indexed(self, query):
        self.search_calls.append(query)
        return self.search_fallback.get(query, [])


def test_offer_matches_size_eu_and_comma_normalization():
    assert _offer_matches_size(["EU 42.5", "EU 43"], "42,5") is True
    assert _offer_matches_size(["42 1/2", "44"], "42.5") is True
    assert _offer_matches_size(["40", "41"], "44") is False
    assert _offer_matches_size(["M", "L"], "m") is True


def test_watcher_uses_product_id_and_updates_full_snapshot():
    supa = FakeSupabase(
        wishlists=[
            {
                "id": "w-1",
                "user_id": "u-1",
                "device_id": "dev-1",
                "product_id": "saucony ride 19 [shoes] [Adult]",
                "canonical_name": "Saucony Ride 19",
                "current_price": 120.0,
                "original_price": 160.0,
                "selected_size": "42,5",
                "target_alert_price": 100.0,
                "is_alert_enabled": True,
            }
        ],
        offers_by_pid={
            "saucony ride 19 [shoes] [Adult]": [
                {
                    "id": "o-1",
                    "product_id": "saucony ride 19 [shoes] [Adult]",
                    "store_id": "top4running",
                    "store_name": "Top4Running",
                    "current_price": 85.0,
                    "original_price": 160.0,
                    "product_url": "https://top4running.it/ride-19-no-size",
                    "image_url": "https://img/1.jpg",
                    "available_sizes": ["40", "41"],
                },
                {
                    "id": "o-2",
                    "product_id": "saucony ride 19 [shoes] [Adult]",
                    "store_id": "misterrunning",
                    "store_name": "Mister Running",
                    "current_price": 92.0,
                    "original_price": 160.0,
                    "product_url": "https://misterrunning.com/ride-19",
                    "image_url": "https://img/2.jpg",
                    "available_sizes": ["EU 42.5", "43"],
                },
            ]
        },
        tokens=[{"device_token": "tok-abc", "environment": "production", "min_discount_pct": 5.0}],
    )
    push = FakePushService()
    watcher = PriceDropWatcher(supabase=supa, push_service=push)

    stats = asyncio.run(watcher.run_check())

    # Must NOT have fallen back to text search
    assert supa.search_calls == []
    assert stats["drops_detected"] == 1
    assert stats["notifications_dispatched"] == 1
    assert stats["devices_notified"] == 1

    # Picked the offer that actually has size 42.5 (€92 on Mister Running), NOT €85 without size
    assert supa.notifications[0]["type"] == "target_reached"
    assert supa.notifications[0]["new_price"] == 92.0
    assert supa.notifications[0]["store_name"] == "Mister Running"

    # Full snapshot updated consistently without touching saved_price
    wid, patch = supa.patches[0]
    assert wid == "w-1"
    assert patch["current_price"] == 92.0
    assert patch["store_id"] == "misterrunning"
    assert patch["store_name"] == "Mister Running"
    assert patch["product_url"] == "https://misterrunning.com/ride-19"
    assert patch["discount_pct"] == 42.5
    assert "saved_price" not in patch


def test_watcher_blocks_cross_category_corruption_without_product_id():
    supa = FakeSupabase(
        wishlists=[
            {
                "id": "w-2",
                "user_id": "u-2",
                "device_id": "dev-2",
                "product_id": None,
                "canonical_name": "Ride 19",
                "current_price": 159.95,
                "original_price": 159.95,
                "selected_size": None,
                "target_alert_price": None,
                "is_alert_enabled": True,
            }
        ],
        search_fallback={
            "Ride 19": [
                {
                    "offers": [
                        {
                            "store_id": "maxisport",
                            "store_name": "Maxi Sport",
                            "price": 8.95,
                            "url": "https://maxisport.com/bogus-sock",
                        }
                    ]
                }
            ]
        },
    )
    watcher = PriceDropWatcher(supabase=supa, push_service=FakePushService())
    stats = asyncio.run(watcher.run_check())

    assert stats["drops_detected"] == 0
    assert supa.patches == []
    assert supa.notifications == []


def test_requirements_enables_httpx_http2():
    from pathlib import Path
    req_text = Path("requirements.txt").read_text(encoding="utf-8")
    assert "httpx[http2]" in req_text


def test_apns_push_service_normalizes_escaped_newlines_and_reports_http2():
    from fitmatch.push_service import APNsPushService

    raw_escaped = '"-----BEGIN PRIVATE KEY-----\\nABC123\\n-----END PRIVATE KEY-----"'
    svc = APNsPushService(
        team_id="TEAM123",
        bundle_id="com.example.app",
        key_id="KEY123",
        key_content=raw_escaped,
        use_sandbox=True,
    )
    assert svc.is_configured is True
    assert "\nABC123\n" in (svc._private_key or "")
    status = svc.get_status()
    assert "http2_available" in status
    assert isinstance(status["http2_available"], bool)


def test_watcher_counts_push_failures_and_simulated_responses():
    class FailingPushService:
        def __init__(self, response):
            self.response = response

        async def send_push(self, **kwargs):
            return self.response

    for bad_resp in (
        {"status": "error", "reason": "h2 missing"},
        {"status": "simulated", "reason": "credentials_pending"},
    ):
        supa = FakeSupabase(
            wishlists=[
                {
                    "id": "w-fail",
                    "user_id": "u-1",
                    "device_id": "dev-1",
                    "product_id": "nike pegasus 41 [shoes] [Adult]",
                    "canonical_name": "Nike Pegasus 41",
                    "current_price": 130.0,
                    "original_price": 150.0,
                    "target_alert_price": 110.0,
                    "is_alert_enabled": True,
                }
            ],
            offers_by_pid={
                "nike pegasus 41 [shoes] [Adult]": [
                    {
                        "id": "o-1",
                        "product_id": "nike pegasus 41 [shoes] [Adult]",
                        "store_id": "nike",
                        "store_name": "Nike",
                        "current_price": 100.0,
                        "original_price": 150.0,
                        "product_url": "https://nike.com/peg41",
                        "available_sizes": ["42"],
                    }
                ]
            },
            tokens=[{"device_token": "tok-1", "environment": "sandbox", "min_discount_pct": 5}],
        )
        watcher = PriceDropWatcher(supabase=supa, push_service=FailingPushService(bad_resp))
        stats = asyncio.run(watcher.run_check())
        assert stats["drops_detected"] == 1
        assert stats["devices_notified"] == 0
        assert stats["push_failures"] == 1


def test_watcher_uses_cumulative_and_retail_discount_and_respects_notify_toggle():
    class SentPushService:
        def __init__(self):
            self.sent = []

        async def send_push(self, **kwargs):
            self.sent.append(kwargs)
            return {"status": "sent", "status_code": 200, "apns_id": "apns-1"}

    supa = FakeSupabase(
        wishlists=[
            {
                "id": "w-cum",
                "user_id": "u-1",
                "device_id": "dev-1",
                "product_id": "saucony endorphin pro 5 [shoes] [Adult]",
                "canonical_name": "Saucony Endorphin Pro 5",
                "current_price": 143.91,
                "saved_price": 180.0,
                "original_price": 230.0,
                "target_alert_price": None,
                "is_alert_enabled": True,
            }
        ],
        offers_by_pid={
            "saucony endorphin pro 5 [shoes] [Adult]": [
                {
                    "id": "o-1",
                    "product_id": "saucony endorphin pro 5 [shoes] [Adult]",
                    "store_id": "misterrunning",
                    "store_name": "Mister Running",
                    "current_price": 135.0,  # ~6.2% single-step drop, 25% off saved_price
                    "original_price": 230.0,
                    "product_url": "https://misterrunning.com/ep5",
                    "available_sizes": ["42"],
                }
            ]
        },
        tokens=[
            {"device_token": "tok-enabled", "environment": "sandbox", "min_discount_pct": 20, "notify_price_drop": True},
            {"device_token": "tok-muted", "environment": "sandbox", "min_discount_pct": 5, "notify_price_drop": False},
        ],
    )
    push = SentPushService()
    watcher = PriceDropWatcher(supabase=supa, push_service=push)
    stats = asyncio.run(watcher.run_check())

    assert stats["drops_detected"] == 1
    assert stats["devices_notified"] == 1
    assert stats["push_skipped"] == 1
    assert stats["push_failures"] == 0
    assert len(push.sent) == 1
    assert push.sent[0]["device_token"] == "tok-enabled"


class RichFakeSupabase(FakeSupabase):
    def __init__(
        self,
        wishlists,
        offers_by_pid=None,
        tokens=None,
        recent_notifications=None,
        user_preferences=None,
        price_history=None,
    ):
        super().__init__(wishlists=wishlists, offers_by_pid=offers_by_pid, tokens=tokens)
        self.recent_notifications = recent_notifications or []
        self.user_preferences = user_preferences or []
        self.price_history = price_history or []
        self.deactivated_tokens = []

    def _request(self, endpoint, method="GET", data=None, **kwargs):
        if (method == "GET" and endpoint.startswith("notifications?created_at=gte.")) or endpoint == "rpc/pipeline_get_recent_notifications":
            return {"status": 200, "data": self.recent_notifications}
        if (method == "GET" and endpoint.startswith("user_preferences?")) or endpoint == "rpc/pipeline_get_user_preferences_for_watcher":
            return {"status": 200, "data": self.user_preferences}
        if endpoint == "rpc/pipeline_get_unread_notification_counts":
            return {"status": 200, "data": []}
        if method == "GET" and endpoint.startswith("price_history?"):
            return {"status": 200, "data": self.price_history}
        if endpoint == "rpc/pipeline_deactivate_device_token":
            tok = (data or {}).get("p_device_token")
            if tok:
                self.deactivated_tokens.append(tok)
            return {"status": 200, "data": True}
        if method == "PATCH" and endpoint.startswith("device_tokens?device_token=eq."):
            import urllib.parse
            tok = urllib.parse.unquote(endpoint.split("device_token=eq.", 1)[1])
            self.deactivated_tokens.append(tok)
            return {"status": 200, "data": [data]}
        if endpoint == "rpc/pipeline_get_active_wishlists":
            return {"status": 200, "data": self.wishlists}
        if endpoint == "rpc/pipeline_insert_notification":
            self.notifications.append((data or {}).get("p_payload") or {})
            return {"status": 200, "data": True}
        if endpoint == "rpc/pipeline_get_device_tokens":
            return {"status": 200, "data": self.tokens}
        if endpoint == "rpc/pipeline_update_wishlist_snapshot":
            wid = str((data or {}).get("p_wishlist_id") or "")
            patch = (data or {}).get("p_patch") or {}
            self.patches.append((wid, patch))
            return {"status": 200, "data": True}
        return super()._request(endpoint, method=method, data=data, **kwargs)


def test_watcher_respects_quiet_hours_europe_rome():
    from datetime import datetime, timezone

    supa = RichFakeSupabase(
        wishlists=[
            {
                "id": "w-q",
                "user_id": "u-1",
                "device_id": "dev-1",
                "product_id": "nike pegasus 41 [shoes]",
                "canonical_name": "Nike Pegasus 41",
                "current_price": 130.0,
                "is_alert_enabled": True,
            }
        ],
        offers_by_pid={
            "nike pegasus 41 [shoes]": [
                {"id": "o-1", "product_id": "nike pegasus 41 [shoes]", "store_id": "nike", "store_name": "Nike", "current_price": 90.0}
            ]
        },
        tokens=[{"device_token": "tok-1", "environment": "sandbox", "min_discount_pct": 5}],
    )
    push = FakePushService()
    watcher = PriceDropWatcher(supabase=supa, push_service=push)

    # 22:30 UTC in winter = 23:30 Europe/Rome -> deferred
    night_utc = datetime(2026, 12, 7, 22, 30, tzinfo=timezone.utc)
    night_stats = asyncio.run(watcher.run_check(respect_quiet_hours=True, now_utc=night_utc))
    assert night_stats["deferred_quiet_hours"] is True
    assert night_stats["drops_detected"] == 0
    assert supa.patches == []
    assert push.sent == []

    # 09:00 UTC in winter = 10:00 Europe/Rome -> runs normally
    day_utc = datetime(2026, 12, 7, 9, 0, tzinfo=timezone.utc)
    day_stats = asyncio.run(watcher.run_check(respect_quiet_hours=True, now_utc=day_utc))
    assert day_stats["deferred_quiet_hours"] is False
    assert day_stats["drops_detected"] == 1
    assert day_stats["devices_notified"] == 1


def test_watcher_uses_shipping_inclusive_price_and_blocks_fake_drop():
    supa = RichFakeSupabase(
        wishlists=[
            {
                "id": "w-ship",
                "user_id": "u-1",
                "device_id": "dev-1",
                "product_id": "asics novablast 5 [shoes]",
                "canonical_name": "Asics Novablast 5",
                "current_price": 99.0,
                "original_price": 150.0,
                "is_alert_enabled": True,
            }
        ],
        offers_by_pid={
            "asics novablast 5 [shoes]": [
                {
                    "id": "o-ship",
                    "product_id": "asics novablast 5 [shoes]",
                    "store_id": "store-a",
                    "store_name": "Store A",
                    "current_price": 95.0,
                    "shipping_cost": 9.90,
                    "free_shipping_threshold": 120.0,
                }
            ]
        },
        tokens=[{"device_token": "tok-1", "environment": "sandbox", "min_discount_pct": 5}],
    )
    push = FakePushService()
    watcher = PriceDropWatcher(supabase=supa, push_service=push)
    stats = asyncio.run(watcher.run_check())
    assert stats["drops_detected"] == 0
    assert push.sent == []


def test_watcher_blocks_tiny_noise_drop_on_non_target_item():
    supa = RichFakeSupabase(
        wishlists=[
            {
                "id": "w-noise",
                "user_id": "u-1",
                "device_id": "dev-1",
                "product_id": "hoka clifton 10 [shoes]",
                "canonical_name": "Hoka Clifton 10",
                "current_price": 160.0,
                "original_price": 160.0,
                "target_alert_price": None,
                "is_alert_enabled": True,
            }
        ],
        offers_by_pid={
            "hoka clifton 10 [shoes]": [
                {"id": "o-1", "product_id": "hoka clifton 10 [shoes]", "store_id": "nike", "store_name": "Store", "current_price": 158.50}
            ]
        },
        tokens=[{"device_token": "tok-1", "environment": "sandbox", "min_discount_pct": 5}],
    )
    push = FakePushService()
    watcher = PriceDropWatcher(supabase=supa, push_service=push)
    stats = asyncio.run(watcher.run_check())
    assert stats["drops_detected"] == 0
    assert push.sent == []


def test_watcher_uses_profile_size_fallback_when_wishlist_size_is_none():
    supa = RichFakeSupabase(
        wishlists=[
            {
                "id": "w-size",
                "user_id": "u-1",
                "device_id": "dev-1",
                "product_id": "saucony endorphin pro 5 [shoes] [Adult]",
                "canonical_name": "Saucony Endorphin Pro 5",
                "current_price": 200.0,
                "original_price": 230.0,
                "selected_size": None,
                "is_alert_enabled": True,
            }
        ],
        offers_by_pid={
            "saucony endorphin pro 5 [shoes] [Adult]": [
                {
                    "id": "o-nosize",
                    "product_id": "saucony endorphin pro 5 [shoes] [Adult]",
                    "store_id": "cheap",
                    "store_name": "Cheap",
                    "current_price": 120.0,
                    "available_sizes": ["36", "37"],
                },
                {
                    "id": "o-mysize",
                    "product_id": "saucony endorphin pro 5 [shoes] [Adult]",
                    "store_id": "misterrunning",
                    "store_name": "Mister Running",
                    "current_price": 150.0,
                    "available_sizes": ["EU 42.5", "43"],
                },
            ]
        },
        user_preferences=[
            {
                "user_id": "u-1",
                "device_id": "dev-1",
                "preferred_shoe_size": "42.5",
                "preferred_apparel_size": "M",
                "notifications_enabled": True,
                "min_discount_threshold": 10,
            }
        ],
        tokens=[{"device_token": "tok-1", "environment": "sandbox", "min_discount_pct": 10}],
    )
    push = FakePushService()
    watcher = PriceDropWatcher(supabase=supa, push_service=push)
    stats = asyncio.run(watcher.run_check())
    assert stats["drops_detected"] == 1
    assert supa.notifications[0]["new_price"] == 150.0
    assert supa.notifications[0]["store_name"] == "Mister Running"


def test_watcher_upgrades_title_to_all_time_low_using_price_history():
    supa = RichFakeSupabase(
        wishlists=[
            {
                "id": "w-atl",
                "user_id": "u-1",
                "device_id": "dev-1",
                "product_id": "garmin forerunner 265 [watch]",
                "canonical_name": "Garmin Forerunner 265",
                "current_price": 399.0,
                "original_price": 499.0,
                "is_alert_enabled": True,
            }
        ],
        offers_by_pid={
            "garmin forerunner 265 [watch]": [
                {
                    "id": "o-garmin",
                    "product_id": "garmin forerunner 265 [watch]",
                    "store_id": "deporvillage",
                    "store_name": "Deporvillage",
                    "current_price": 319.0,
                }
            ]
        },
        price_history=[{"price": 349.0}, {"price": 329.0}],
        tokens=[{"device_token": "tok-1", "environment": "sandbox", "min_discount_pct": 20}],
    )
    push = FakePushService()
    watcher = PriceDropWatcher(supabase=supa, push_service=push)
    stats = asyncio.run(watcher.run_check())
    assert stats["drops_detected"] == 1
    assert "Minimo Storico" in supa.notifications[0]["title"]
    assert push.sent[0]["custom_data"]["is_all_time_low"] is True
    assert push.sent[0]["custom_data"]["product_id"] == "garmin forerunner 265 [watch]"


def test_watcher_deduplicates_oscillating_prices_within_24h():
    supa = RichFakeSupabase(
        wishlists=[
            {
                "id": "w-dedup",
                "user_id": "u-1",
                "device_id": "dev-1",
                "product_id": "nike vaporfly 3 [shoes]",
                "canonical_name": "Nike Vaporfly 3",
                "current_price": 210.0,
                "original_price": 260.0,
                "is_alert_enabled": True,
            }
        ],
        offers_by_pid={
            "nike vaporfly 3 [shoes]": [
                {"id": "o-1", "product_id": "nike vaporfly 3 [shoes]", "store_id": "nike", "store_name": "Nike", "current_price": 179.0}
            ]
        },
        recent_notifications=[
            {
                "user_id": "u-1",
                "device_id": "dev-1",
                "product_id": "nike vaporfly 3 [shoes]",
                "product_canonical_name": "Nike Vaporfly 3",
                "new_price": 175.0,
            }
        ],
        tokens=[{"device_token": "tok-1", "environment": "sandbox", "min_discount_pct": 10}],
    )
    push = FakePushService()
    watcher = PriceDropWatcher(supabase=supa, push_service=push)
    stats = asyncio.run(watcher.run_check())
    assert stats["drops_deduplicated"] == 1
    assert stats["drops_detected"] == 0
    assert push.sent == []


def test_watcher_groups_multiple_drops_into_single_push_per_device():
    supa = RichFakeSupabase(
        wishlists=[
            {
                "id": "w-1",
                "user_id": "u-1",
                "device_id": "dev-1",
                "product_id": "p-1",
                "canonical_name": "Scarpa Uno",
                "current_price": 150.0,
                "original_price": 180.0,
                "is_alert_enabled": True,
            },
            {
                "id": "w-2",
                "user_id": "u-1",
                "device_id": "dev-1",
                "product_id": "p-2",
                "canonical_name": "Scarpa Due",
                "current_price": 140.0,
                "original_price": 170.0,
                "is_alert_enabled": True,
            },
        ],
        offers_by_pid={
            "p-1": [{"id": "o-1", "product_id": "p-1", "store_id": "s1", "store_name": "Store 1", "current_price": 100.0}],
            "p-2": [{"id": "o-2", "product_id": "p-2", "store_id": "s2", "store_name": "Store 2", "current_price": 90.0}],
        },
        tokens=[{"device_token": "tok-group", "environment": "sandbox", "min_discount_pct": 10}],
    )
    push = FakePushService()
    watcher = PriceDropWatcher(supabase=supa, push_service=push)
    stats = asyncio.run(watcher.run_check())
    assert stats["drops_detected"] == 2
    assert stats["notifications_dispatched"] == 2
    assert stats["grouped_pushes"] == 1
    assert stats["devices_notified"] == 1
    assert len(push.sent) == 1
    assert "2 ribassi" in push.sent[0]["title"]
    assert push.sent[0]["badge"] >= 2


def test_watcher_deactivates_dead_apns_token_on_410_and_bad_token():
    class DeadTokenPushService:
        def __init__(self, status_code, reason):
            self.status_code = status_code
            self.reason = reason

        async def send_push(self, **kwargs):
            return {"status": "failed", "status_code": self.status_code, "reason": self.reason}

    for code, reason in ((410, '{"reason":"Unregistered"}'), (400, '{"reason":"BadDeviceToken"}')):
        supa = RichFakeSupabase(
            wishlists=[
                {
                    "id": "w-dead",
                    "user_id": "u-1",
                    "device_id": "dev-1",
                    "product_id": "p-dead",
                    "canonical_name": "Scarpa Dead",
                    "current_price": 150.0,
                    "original_price": 180.0,
                    "is_alert_enabled": True,
                }
            ],
            offers_by_pid={
                "p-dead": [{"id": "o-1", "product_id": "p-dead", "store_id": "s1", "store_name": "Store", "current_price": 100.0}]
            },
            tokens=[{"device_token": "dead-tok-123", "environment": "sandbox", "min_discount_pct": 10}],
        )
        watcher = PriceDropWatcher(supabase=supa, push_service=DeadTokenPushService(code, reason))
        stats = asyncio.run(watcher.run_check())
        assert stats["push_failures"] == 1
        assert stats["tokens_deactivated"] == 1
        assert "dead-tok-123" in supa.deactivated_tokens


def test_back_in_stock_records_sold_out_state_without_false_notification():
    supa = RichFakeSupabase(
        wishlists=[
            {
                "id": "w-oos",
                "user_id": "u-1",
                "device_id": "dev-1",
                "product_id": "nike alphafly 3 [shoes]",
                "canonical_name": "Nike Alphafly 3",
                "current_price": 250.0,
                "selected_size": "42.5",
                "last_size_in_stock": None,
                "is_alert_enabled": True,
            }
        ],
        offers_by_pid={
            "nike alphafly 3 [shoes]": [
                {
                    "id": "o-1",
                    "product_id": "nike alphafly 3 [shoes]",
                    "store_id": "nike",
                    "store_name": "Nike",
                    "current_price": 250.0,
                    "available_sizes": ["39", "40"],
                }
            ]
        },
        tokens=[{"device_token": "tok-1", "environment": "sandbox", "min_discount_pct": 20}],
    )
    push = FakePushService()
    watcher = PriceDropWatcher(supabase=supa, push_service=push)
    stats = asyncio.run(watcher.run_check())
    assert stats["restocks_detected"] == 0
    assert stats["drops_detected"] == 0
    assert supa.notifications == []
    assert push.sent == []
    assert supa.patches == [("w-oos", {"last_size_in_stock": False, "updated_at": supa.patches[0][1]["updated_at"]})]


def test_back_in_stock_sets_true_baseline_without_false_alert():
    supa = RichFakeSupabase(
        wishlists=[
            {
                "id": "w-base",
                "user_id": "u-1",
                "device_id": "dev-1",
                "product_id": "nike alphafly 3 [shoes]",
                "canonical_name": "Nike Alphafly 3",
                "current_price": 250.0,
                "selected_size": "42.5",
                "last_size_in_stock": None,
                "is_alert_enabled": True,
            }
        ],
        offers_by_pid={
            "nike alphafly 3 [shoes]": [
                {
                    "id": "o-1",
                    "product_id": "nike alphafly 3 [shoes]",
                    "store_id": "nike",
                    "store_name": "Nike",
                    "current_price": 250.0,
                    "available_sizes": ["42.5", "43"],
                }
            ]
        },
        tokens=[{"device_token": "tok-1", "environment": "sandbox", "min_discount_pct": 20}],
    )
    push = FakePushService()
    watcher = PriceDropWatcher(supabase=supa, push_service=push)
    stats = asyncio.run(watcher.run_check())
    assert stats["restocks_detected"] == 0
    assert supa.notifications == []
    assert push.sent == []
    assert supa.patches[0][0] == "w-base"
    assert supa.patches[0][1]["last_size_in_stock"] is True


def test_back_in_stock_fires_on_false_to_true_transition_even_without_drop():
    supa = RichFakeSupabase(
        wishlists=[
            {
                "id": "w-restock",
                "user_id": "u-1",
                "device_id": "dev-1",
                "product_id": "nike alphafly 3 [shoes]",
                "canonical_name": "Nike Alphafly 3",
                "current_price": 250.0,
                "original_price": 300.0,
                "selected_size": "42.5",
                "last_size_in_stock": False,
                "is_alert_enabled": True,
            }
        ],
        offers_by_pid={
            "nike alphafly 3 [shoes]": [
                {
                    "id": "o-1",
                    "product_id": "nike alphafly 3 [shoes]",
                    "store_id": "misterrunning",
                    "store_name": "Mister Running",
                    "current_price": 250.0,
                    "original_price": 300.0,
                    "available_sizes": ["EU 42.5", "43"],
                }
            ]
        },
        tokens=[{"device_token": "tok-1", "environment": "sandbox", "min_discount_pct": 20}],
    )
    push = FakePushService()
    watcher = PriceDropWatcher(supabase=supa, push_service=push)
    stats = asyncio.run(watcher.run_check())
    assert stats["restocks_detected"] == 1
    assert stats["drops_detected"] == 0
    assert stats["notifications_dispatched"] == 1
    assert stats["devices_notified"] == 1
    assert supa.notifications[0]["type"] == "back_in_stock"
    assert "42.5" in supa.notifications[0]["title"]
    assert supa.patches[0][1]["last_size_in_stock"] is True
    assert len(push.sent) == 1
    assert push.sent[0]["custom_data"]["product_id"] == "nike alphafly 3 [shoes]"
    assert push.sent[0]["custom_data"]["size"] == "42.5"


def test_back_in_stock_plus_price_drop_combines_into_single_notification():
    supa = RichFakeSupabase(
        wishlists=[
            {
                "id": "w-combo",
                "user_id": "u-1",
                "device_id": "dev-1",
                "product_id": "nike alphafly 3 [shoes]",
                "canonical_name": "Nike Alphafly 3",
                "current_price": 250.0,
                "original_price": 300.0,
                "selected_size": "42.5",
                "last_size_in_stock": False,
                "is_alert_enabled": True,
            }
        ],
        offers_by_pid={
            "nike alphafly 3 [shoes]": [
                {
                    "id": "o-1",
                    "product_id": "nike alphafly 3 [shoes]",
                    "store_id": "misterrunning",
                    "store_name": "Mister Running",
                    "current_price": 199.0,
                    "original_price": 300.0,
                    "available_sizes": ["42.5"],
                }
            ]
        },
        tokens=[{"device_token": "tok-1", "environment": "sandbox", "min_discount_pct": 10}],
    )
    push = FakePushService()
    watcher = PriceDropWatcher(supabase=supa, push_service=push)
    stats = asyncio.run(watcher.run_check())
    assert stats["restocks_detected"] == 1
    assert stats["drops_detected"] == 1
    assert stats["notifications_dispatched"] == 1
    assert len(supa.notifications) == 1
    assert len(push.sent) == 1
    assert "Ribasso" in supa.notifications[0]["title"]


def test_back_in_stock_deduplicates_within_24h():
    supa = RichFakeSupabase(
        wishlists=[
            {
                "id": "w-dedup-restock",
                "user_id": "u-1",
                "device_id": "dev-1",
                "product_id": "nike alphafly 3 [shoes]",
                "canonical_name": "Nike Alphafly 3",
                "current_price": 250.0,
                "selected_size": "42.5",
                "last_size_in_stock": False,
                "is_alert_enabled": True,
            }
        ],
        offers_by_pid={
            "nike alphafly 3 [shoes]": [
                {
                    "id": "o-1",
                    "product_id": "nike alphafly 3 [shoes]",
                    "store_id": "nike",
                    "store_name": "Nike",
                    "current_price": 250.0,
                    "available_sizes": ["42.5"],
                }
            ]
        },
        recent_notifications=[
            {
                "user_id": "u-1",
                "device_id": "dev-1",
                "product_id": "nike alphafly 3 [shoes]",
                "product_canonical_name": "Nike Alphafly 3",
                "type": "back_in_stock",
                "new_price": 250.0,
            }
        ],
        tokens=[{"device_token": "tok-1", "environment": "sandbox", "min_discount_pct": 20}],
    )
    push = FakePushService()
    watcher = PriceDropWatcher(supabase=supa, push_service=push)
    stats = asyncio.run(watcher.run_check())
    assert stats["restocks_detected"] == 0
    assert stats["drops_deduplicated"] == 1
    assert push.sent == []
