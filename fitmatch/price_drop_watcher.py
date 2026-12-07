import logging
import os
import urllib.parse
import uuid
from datetime import datetime, timedelta, timezone
from typing import Any, Dict, List, Optional
from zoneinfo import ZoneInfo

from fitmatch.push_service import APNsPushService
from fitmatch.supabase_client import SupabaseClient

logger = logging.getLogger("fitmatch.price_watcher")

_GENERIC_SIZE_TOKENS = ("standard", "tutte", "tutte le taglie", "all", "none", "", "default")
_FOOTWEAR_KEYWORDS = ("shoe", "scarpe", "running", "trail", "sneaker", "[shoes]")
_APPAREL_KEYWORDS = ("top", "bottom", "jacket", "apparel", "maglia", "short", "pantalon", "[top]", "[bottom]", "[jacket]")


def _normalize_size_token(raw: str) -> str:
    clean = (raw or "").strip().lower().replace(",", ".")
    for prefix in ("eu ", "eur ", "it "):
        if clean.startswith(prefix):
            clean = clean[len(prefix):].strip()
    if clean.endswith(" eu"):
        clean = clean[:-3].strip()
    clean = clean.replace(" 1/2", ".5").replace(" 2/3", ".5").replace(" 1/3", ".5")
    return clean


def _offer_matches_size(available_sizes: Optional[List[Any]], required_size: str) -> bool:
    if not available_sizes:
        return False
    target = _normalize_size_token(required_size)
    if not target:
        return True
    try:
        target_num = float(target)
    except ValueError:
        target_num = None

    for raw_sz in available_sizes:
        sz = _normalize_size_token(str(raw_sz))
        if not sz:
            continue
        if sz == target:
            return True
        if target_num is not None:
            try:
                if abs(float(sz) - target_num) < 0.35:
                    return True
            except ValueError:
                pass
    return False


def _is_quiet_hours(
    now_utc: Optional[datetime] = None,
    tz_name: str = "Europe/Rome",
    start_hour: int = 22,
    end_hour: int = 8,
    end_minute: int = 30,
) -> bool:
    """Return True during overnight quiet hours (default 22:00-08:30 Europe/Rome)."""
    base_utc = now_utc or datetime.now(timezone.utc)
    if base_utc.tzinfo is None:
        base_utc = base_utc.replace(tzinfo=timezone.utc)
    try:
        local_dt = base_utc.astimezone(ZoneInfo(tz_name))
    except Exception:
        local_dt = base_utc.astimezone(timezone(timedelta(hours=1)))

    minutes = local_dt.hour * 60 + local_dt.minute
    return minutes >= (start_hour * 60) or minutes < (end_hour * 60 + end_minute)


def _effective_offer_price(offer: Dict[str, Any]) -> float:
    """Return item price plus shipping cost unless free shipping threshold is met."""
    base = float(offer.get("price") or offer.get("current_price") or 0.0)
    if base <= 0:
        return 0.0
    raw_ship = offer.get("shipping_cost")
    ship = float(raw_ship) if raw_ship is not None else 0.0
    raw_thresh = offer.get("free_shipping_threshold")
    thresh = float(raw_thresh) if raw_thresh is not None else None
    if ship > 0 and not (thresh is not None and thresh > 0 and base >= thresh):
        return round(base + ship, 2)
    return round(base, 2)


def _resolve_fallback_profile_size(item: Dict[str, Any], pref: Optional[Dict[str, Any]]) -> str:
    """Infer user's preferred size from profile when wishlist item has no explicit size."""
    if not pref:
        return ""
    descriptor = f"{item.get('category') or ''} {item.get('product_id') or ''}".lower()
    if any(kw in descriptor for kw in _FOOTWEAR_KEYWORDS):
        return (pref.get("preferred_shoe_size") or "").strip()
    if any(kw in descriptor for kw in _APPAREL_KEYWORDS):
        return (pref.get("preferred_apparel_size") or "").strip()
    return ""


def _is_permanent_apns_token_error(push_res: Any) -> bool:
    """Identify APNs responses indicating a dead/unregistered device token."""
    if not isinstance(push_res, dict):
        return False
    code = push_res.get("status_code")
    if code == 410:
        return True
    if code == 400:
        reason = str(push_res.get("reason") or "")
        return any(k in reason for k in ("BadDeviceToken", "Unregistered", "DeviceTokenNotForTopic"))
    return False


class PriceDropWatcher:
    """Automated server-side monitor for price drops on user saved items (Wishlist).

    Resolves live offers directly via `store_offers.product_id`, ranks offers by
    shipping-inclusive price, checks quiet hours, 24h anti-oscillation cooldown,
    profile size fallbacks, and historical lows (`price_history`), inserts in-app
    notifications, dispatches grouped APNs pushes, and keeps wishlist snapshots
    in sync.
    """

    def __init__(self, supabase: Optional[SupabaseClient] = None, push_service: Optional[APNsPushService] = None):
        if supabase is not None:
            self.supabase = supabase
        else:
            service_key = os.environ.get("SUPABASE_SERVICE_ROLE_KEY")
            self.supabase = SupabaseClient(api_key=service_key) if service_key else SupabaseClient()
        self.push_service = push_service or APNsPushService()
        self.pipeline_secret = (os.environ.get("PIPELINE_ADMIN_SECRET") or "").strip() or None

    def _fetch_wishlists(self) -> List[Dict[str, Any]]:
        if self.pipeline_secret:
            resp = self.supabase._request(
                "rpc/pipeline_get_active_wishlists",
                method="POST",
                data={"p_secret": self.pipeline_secret, "p_limit": 1000},
            )
            if resp.get("status") in (200, 201) and isinstance(resp.get("data"), list) and resp["data"]:
                return resp["data"]
        resp = self.supabase._request("wishlists?select=*&limit=1000")
        return resp.get("data") or []

    def _insert_notification(self, notif_payload: Dict[str, Any]) -> bool:
        if self.pipeline_secret:
            resp = self.supabase._request(
                "rpc/pipeline_insert_notification",
                method="POST",
                data={"p_secret": self.pipeline_secret, "p_payload": notif_payload},
            )
            if resp.get("status") in (200, 201) and resp.get("data") is True:
                return True
        resp = self.supabase._request("notifications", method="POST", data=notif_payload)
        return resp.get("status") in (200, 201, 204)

    def _fetch_device_tokens(self, device_id: Optional[str], user_id: Optional[str]) -> List[Dict[str, Any]]:
        if self.pipeline_secret:
            resp = self.supabase._request(
                "rpc/pipeline_get_device_tokens",
                method="POST",
                data={
                    "p_secret": self.pipeline_secret,
                    "p_device_id": str(device_id) if device_id else None,
                    "p_user_id": str(user_id) if user_id else None,
                },
            )
            if resp.get("status") in (200, 201) and isinstance(resp.get("data"), list) and resp["data"]:
                return resp["data"]
        if not device_id:
            return []
        q_dev = urllib.parse.quote(str(device_id), safe="")
        tokens_resp = self.supabase._request(f"device_tokens?device_id=eq.{q_dev}&is_active=eq.true&select=*")
        return tokens_resp.get("data") or []

    def _update_wishlist_snapshot(self, wishlist_id: str, patch_payload: Dict[str, Any]) -> bool:
        if self.pipeline_secret:
            resp = self.supabase._request(
                "rpc/pipeline_update_wishlist_snapshot",
                method="POST",
                data={
                    "p_secret": self.pipeline_secret,
                    "p_wishlist_id": str(wishlist_id),
                    "p_patch": patch_payload,
                },
            )
            if resp.get("status") in (200, 201) and resp.get("data") is True:
                return True
        resp = self.supabase._request(
            f"wishlists?id=eq.{wishlist_id}",
            method="PATCH",
            data=patch_payload,
        )
        return resp.get("status") in (200, 204)

    def _fetch_recent_notifications(self, since_hours: int = 24) -> List[Dict[str, Any]]:
        try:
            if self.pipeline_secret:
                resp = self.supabase._request(
                    "rpc/pipeline_get_recent_notifications",
                    method="POST",
                    data={"p_secret": self.pipeline_secret, "p_since_hours": since_hours},
                )
                if resp.get("status") in (200, 201) and isinstance(resp.get("data"), list):
                    return resp["data"]
            cutoff = (datetime.now(timezone.utc) - timedelta(hours=since_hours)).isoformat()
            q_cut = urllib.parse.quote(cutoff, safe="")
            resp = self.supabase._request(
                f"notifications?created_at=gte.{q_cut}"
                f"&select=device_id,user_id,product_canonical_name,product_id,new_price,type,created_at&limit=500"
            )
            if resp.get("status") in (200, 201) and isinstance(resp.get("data"), list):
                return resp["data"]
        except Exception as e:
            logger.debug(f"[Watcher] Could not fetch recent notifications: {e}")
        return []

    def _fetch_user_preferences(self) -> Dict[str, Dict[str, Any]]:
        prefs_map: Dict[str, Dict[str, Any]] = {}
        try:
            rows: List[Dict[str, Any]] = []
            if self.pipeline_secret:
                resp = self.supabase._request(
                    "rpc/pipeline_get_user_preferences_for_watcher",
                    method="POST",
                    data={"p_secret": self.pipeline_secret},
                )
                if resp.get("status") in (200, 201) and isinstance(resp.get("data"), list):
                    rows = resp["data"]
            if not rows:
                resp = self.supabase._request(
                    "user_preferences?select=user_id,device_id,preferred_shoe_size,preferred_apparel_size,"
                    "notifications_enabled,min_discount_threshold&limit=2000"
                )
                if resp.get("status") in (200, 201) and isinstance(resp.get("data"), list):
                    rows = resp["data"]
            for row in rows:
                if row.get("user_id"):
                    prefs_map[f"u:{row['user_id']}"] = row
                if row.get("device_id"):
                    prefs_map[f"d:{row['device_id']}"] = row
        except Exception as e:
            logger.debug(f"[Watcher] Could not fetch user preferences: {e}")
        return prefs_map

    def _fetch_unread_counts(self) -> Dict[str, int]:
        counts: Dict[str, int] = {}
        if not self.pipeline_secret:
            return counts
        try:
            resp = self.supabase._request(
                "rpc/pipeline_get_unread_notification_counts",
                method="POST",
                data={"p_secret": self.pipeline_secret},
            )
            if resp.get("status") in (200, 201) and isinstance(resp.get("data"), list):
                for row in resp["data"]:
                    cnt = int(row.get("unread_count") or 0)
                    if row.get("user_id"):
                        k = f"u:{row['user_id']}"
                        counts[k] = counts.get(k, 0) + cnt
                    if row.get("device_id"):
                        k = f"d:{row['device_id']}"
                        counts[k] = counts.get(k, 0) + cnt
        except Exception as e:
            logger.debug(f"[Watcher] Could not fetch unread counts: {e}")
        return counts

    def _deactivate_device_token(self, device_token: str, reason: str = "") -> bool:
        clean_token = (device_token or "").strip()
        if not clean_token:
            return False
        try:
            if self.pipeline_secret:
                resp = self.supabase._request(
                    "rpc/pipeline_deactivate_device_token",
                    method="POST",
                    data={"p_secret": self.pipeline_secret, "p_device_token": clean_token, "p_reason": reason},
                )
                if resp.get("status") in (200, 201) and resp.get("data") is True:
                    return True
            q_tok = urllib.parse.quote(clean_token, safe="")
            resp = self.supabase._request(
                f"device_tokens?device_token=eq.{q_tok}",
                method="PATCH",
                data={"is_active": False, "updated_at": datetime.now(timezone.utc).isoformat()},
            )
            return resp.get("status") in (200, 204)
        except Exception as e:
            logger.warning(f"[Watcher] Could not deactivate device token {clean_token[:10]}...: {e}")
            return False

    def _fetch_historical_min_price(self, offer_ids: List[str]) -> Optional[float]:
        clean_ids = [str(oid).strip() for oid in offer_ids if oid]
        if not clean_ids:
            return None
        try:
            quoted = ",".join(f'"{urllib.parse.quote(oid, safe="")}"' for oid in clean_ids[:40])
            resp = self.supabase._request(
                f"price_history?offer_id=in.({quoted})&select=price&order=price.asc&limit=5"
            )
            rows = resp.get("data") or []
            if not isinstance(rows, list) or len(rows) < 2:
                return None
            prices = [float(r["price"]) for r in rows if r.get("price") is not None and float(r["price"]) > 0]
            return min(prices) if len(prices) >= 2 else None
        except Exception as e:
            logger.debug(f"[Watcher] Could not fetch price_history min: {e}")
            return None

    def _fetch_live_offers_for_group(
        self,
        product_id: Optional[str],
        canonical_name: str,
    ) -> List[Dict[str, Any]]:
        """Fetch live in-stock offers anchored by product_id when available."""
        if product_id:
            q_pid = urllib.parse.quote(product_id, safe="")
            resp = self.supabase._request(
                f"store_offers?product_id=eq.{q_pid}"
                f"&in_stock=neq.false&current_price=gt.0"
                f"&order=current_price.asc&limit=60"
                f"&select=id,product_id,store_id,store_name,current_price,original_price,discount_pct,"
                f"product_url,image_url,available_sizes,shipping_cost,free_shipping_threshold"
            )
            rows = resp.get("data") or []
            if rows:
                return [
                    {
                        "id": r.get("id"),
                        "product_id": r.get("product_id"),
                        "store_id": r.get("store_id"),
                        "store_name": r.get("store_name"),
                        "price": float(r.get("current_price") or 0.0),
                        "original_price": r.get("original_price"),
                        "discount_pct": r.get("discount_pct"),
                        "url": r.get("product_url"),
                        "image_url": r.get("image_url"),
                        "available_sizes": r.get("available_sizes") or [],
                        "shipping_cost": r.get("shipping_cost"),
                        "free_shipping_threshold": r.get("free_shipping_threshold"),
                    }
                    for r in rows
                    if float(r.get("current_price") or 0.0) > 0
                ]

        # Fallback to indexed search ONLY if product_id is unavailable
        live_matches = self.supabase.search_indexed(canonical_name)
        if not live_matches:
            return []
        top_product = live_matches[0]
        return top_product.get("offers") or []

    async def run_check(
        self,
        min_drop_amount: float = 1.0,
        respect_quiet_hours: bool = False,
        now_utc: Optional[datetime] = None,
    ) -> Dict[str, Any]:
        """Runs a complete price drop scan across all user wishlists and alerts."""
        logger.info("[Watcher] Starting server-side price drop check...")
        stats = {
            "wishlist_items_scanned": 0,
            "drops_detected": 0,
            "restocks_detected": 0,
            "notifications_dispatched": 0,
            "devices_notified": 0,
            "push_failures": 0,
            "push_skipped": 0,
            "drops_deduplicated": 0,
            "tokens_deactivated": 0,
            "deferred_quiet_hours": False,
            "grouped_pushes": 0,
            "items_updated": [],
        }

        if respect_quiet_hours and _is_quiet_hours(now_utc):
            stats["deferred_quiet_hours"] = True
            logger.info("[Watcher] Quiet hours active (22:00-08:30 Europe/Rome); deferring scan to morning run.")
            return stats

        # 1. Fetch active wishlist items from Supabase (both guest and authenticated via secure RPC)
        try:
            wishlist_rows = self._fetch_wishlists()
        except Exception as e:
            logger.error(f"[Watcher] Failed to fetch wishlists from Supabase: {e}")
            return stats

        stats["wishlist_items_scanned"] = len(wishlist_rows)
        if not wishlist_rows:
            logger.info("[Watcher] No wishlist items currently registered.")
            return stats

        recent_notifs = self._fetch_recent_notifications(since_hours=24)
        prefs_map = self._fetch_user_preferences()
        unread_map = self._fetch_unread_counts()

        recent_price_index: Dict[tuple, float] = {}
        recent_restock_keys: set = set()
        for rn in recent_notifs:
            rec_keys = []
            if rn.get("user_id"):
                rec_keys.append(f"u:{rn['user_id']}")
            if rn.get("device_id"):
                rec_keys.append(f"d:{rn['device_id']}")
            prod_keys = []
            if rn.get("product_id"):
                prod_keys.append(f"pid:{str(rn['product_id']).strip().lower()}")
            if rn.get("product_canonical_name"):
                prod_keys.append(f"name:{str(rn['product_canonical_name']).strip().lower()}")
            if (rn.get("type") or "").lower() == "back_in_stock":
                for rk in rec_keys:
                    for pk in prod_keys:
                        recent_restock_keys.add((rk, pk))
            if rn.get("new_price") is None:
                continue
            r_price = float(rn["new_price"])
            for rk in rec_keys:
                for pk in prod_keys:
                    prev = recent_price_index.get((rk, pk))
                    if prev is None or r_price < prev:
                        recent_price_index[(rk, pk)] = r_price

        # Group by (product_id or lower(canonical_name)) to minimize DB queries
        grouped: Dict[str, Dict[str, Any]] = {}
        for row in wishlist_rows:
            c_name = (row.get("canonical_name") or "").strip()
            pid = (row.get("product_id") or "").strip() or None
            if not c_name and not pid:
                continue
            key = f"pid:{pid}" if pid else f"name:{c_name.lower()}"
            bucket = grouped.setdefault(key, {"product_id": pid, "canonical_name": c_name, "items": []})
            bucket["items"].append(row)

        hist_min_cache: Dict[str, Optional[float]] = {}
        pending_pushes: Dict[str, Dict[str, Any]] = {}

        for group_key, group in grouped.items():
            pid = group["product_id"]
            c_name = group["canonical_name"]
            user_items = group["items"]

            try:
                offers = self._fetch_live_offers_for_group(pid, c_name)
            except Exception as e:
                logger.warning(f"[Watcher] Live offer lookup failed for '{c_name}' (pid={pid}): {e}")
                continue

            if not offers:
                continue

            has_size_data = any(bool(o.get("available_sizes")) for o in offers)

            for item in user_items:
                device_id = item.get("device_id")
                user_id = item.get("user_id")
                if not device_id and not user_id:
                    continue

                if item.get("is_alert_enabled") is False:
                    continue

                pref = (
                    prefs_map.get(f"u:{user_id}") if user_id else None
                ) or (
                    prefs_map.get(f"d:{device_id}") if device_id else None
                )
                if pref and pref.get("notifications_enabled") is False:
                    stats["push_skipped"] += 1
                    continue

                old_price = float(item.get("current_price") or 0.0)
                if old_price <= 0:
                    continue

                req_size = (item.get("selected_size") or "").strip()
                is_specific_size = bool(req_size and req_size.lower() not in _GENERIC_SIZE_TOKENS)
                if not is_specific_size and has_size_data:
                    fallback_size = _resolve_fallback_profile_size(item, pref)
                    if fallback_size and fallback_size.lower() not in _GENERIC_SIZE_TOKENS:
                        req_size = fallback_size
                        is_specific_size = True

                target_price = float(item["target_alert_price"]) if item.get("target_alert_price") is not None else None

                valid_offers = []
                for o in offers:
                    o_price = float(o.get("price") or o.get("current_price") or 0.0)
                    if o_price <= 0:
                        continue
                    # Sanity guard when product_id was not anchored: avoid cross-category mismatches
                    if not pid and old_price >= 60.0 and o_price < (old_price * 0.35):
                        continue
                    if is_specific_size and not _offer_matches_size(o.get("available_sizes"), req_size):
                        continue
                    valid_offers.append(o)

                prev_size_in_stock = item.get("last_size_in_stock")

                if not valid_offers:
                    if is_specific_size and has_size_data and prev_size_in_stock is not False and item.get("id"):
                        try:
                            self._update_wishlist_snapshot(
                                str(item["id"]),
                                {"last_size_in_stock": False, "updated_at": datetime.now(timezone.utc).isoformat()},
                            )
                        except Exception as e:
                            logger.debug(f"[Watcher] Failed setting last_size_in_stock=False for {item.get('id')}: {e}")
                    continue

                best_offer = min(valid_offers, key=_effective_offer_price)
                best_price = float(best_offer.get("price") or best_offer.get("current_price") or 0.0)
                best_effective_price = _effective_offer_price(best_offer)

                is_target_reached = bool(target_price is not None and best_effective_price <= target_price + 0.01)
                savings = old_price - best_effective_price
                disc_pct = round((savings / old_price) * 100.0, 1) if old_price > 0 else 0.0

                is_price_drop_alert = bool(
                    (target_price is None or is_target_reached)
                    and best_effective_price < (old_price - min_drop_amount)
                    and (is_target_reached or savings >= max(min_drop_amount, 5.0) or disc_pct >= 5.0)
                )

                rec_keys = ([f"u:{user_id}"] if user_id else []) + ([f"d:{device_id}"] if device_id else [])
                prod_keys = ([f"pid:{pid.lower()}"] if pid else []) + ([f"name:{c_name.lower()}"] if c_name else [])

                is_restock_alert = bool(is_specific_size and prev_size_in_stock is False)
                if is_restock_alert and any((rk, pk) in recent_restock_keys for rk in rec_keys for pk in prod_keys):
                    is_restock_alert = False
                    stats["drops_deduplicated"] += 1

                if not is_price_drop_alert and not is_restock_alert:
                    if is_specific_size and prev_size_in_stock is None and item.get("id"):
                        try:
                            self._update_wishlist_snapshot(
                                str(item["id"]),
                                {"last_size_in_stock": True, "updated_at": datetime.now(timezone.utc).isoformat()},
                            )
                        except Exception as e:
                            logger.debug(f"[Watcher] Failed setting baseline last_size_in_stock=True for {item.get('id')}: {e}")
                    continue

                # Server-side 24h anti-oscillation deduplication for price drops
                if is_price_drop_alert:
                    prev_notified_price: Optional[float] = None
                    for rk in rec_keys:
                        for pk in prod_keys:
                            cand = recent_price_index.get((rk, pk))
                            if cand is not None and (prev_notified_price is None or cand < prev_notified_price):
                                prev_notified_price = cand

                    if prev_notified_price is not None:
                        is_dup_price = (best_effective_price >= (prev_notified_price - 0.50)) or (
                            not is_target_reached
                            and prev_notified_price > 0
                            and ((prev_notified_price - best_effective_price) / prev_notified_price) < 0.10
                        )
                        if is_dup_price:
                            stats["drops_deduplicated"] += 1
                            if not is_restock_alert:
                                continue
                            is_price_drop_alert = False

                if group_key not in hist_min_cache:
                    offer_ids = [str(o.get("id")) for o in offers if o.get("id")]
                    hist_min_cache[group_key] = self._fetch_historical_min_price(offer_ids)
                hist_min = hist_min_cache[group_key]
                is_all_time_low = bool(
                    is_price_drop_alert and hist_min is not None and best_price <= (hist_min + 0.01) and best_price < old_price
                )

                orig_price = float(item.get("original_price") or best_offer.get("original_price") or 0.0)
                saved_ref = float(item.get("saved_price") or 0.0)
                drop_from_saved_pct = (
                    round(((saved_ref - best_price) / saved_ref) * 100.0, 1)
                    if saved_ref > best_price > 0
                    else 0.0
                )
                total_discount_pct = (
                    round(((orig_price - best_price) / orig_price) * 100.0, 1)
                    if orig_price > best_price > 0
                    else float(best_offer.get("discount_pct") or 0.0)
                )
                effective_discount_pct = max(disc_pct, drop_from_saved_pct, total_discount_pct)

                store_id = best_offer.get("store_id") or item.get("store_id")
                store_name = best_offer.get("store_name") or item.get("store_name") or "Negozio Partner"
                offer_url = best_offer.get("url") or best_offer.get("product_url") or item.get("product_url")
                img_url = best_offer.get("image_url") or item.get("image_url")
                resolved_pid = best_offer.get("product_id") or pid

                ship_note = f" (€{best_effective_price:.2f} sped. incl.)" if best_effective_price > best_price else ""

                if is_restock_alert and is_price_drop_alert:
                    notif_type = "back_in_stock"
                    title = f"✅ Taglia {req_size} Tornata + Ribasso!"
                    subtitle = f"{c_name} disponibile in taglia {req_size} a €{best_price:.2f} (-{disc_pct:.0f}%)"
                    body = f"Tornata su {store_name} a €{best_price:.2f}{ship_note} (era €{old_price:.2f}). Affrettati!"
                elif is_restock_alert:
                    notif_type = "back_in_stock"
                    title = f"✅ Taglia {req_size} Tornata Disponibile!"
                    subtitle = f"{c_name} è di nuovo disponibile in taglia {req_size}"
                    body = f"Disponibile su {store_name} a €{best_price:.2f}{ship_note}. Tocca per vedere l'offerta."
                elif is_target_reached and is_all_time_low:
                    notif_type = "target_reached"
                    title = "🏆 Minimo Storico e Soglia Raggiunta!"
                    subtitle = f"{c_name} è sceso sotto €{target_price:.2f} al minimo storico!"
                    body = f"Nuovo prezzo: €{best_price:.2f}{ship_note} su {store_name} (era €{old_price:.2f})."
                elif is_target_reached:
                    notif_type = "target_reached"
                    title = "🎯 Soglia Raggiunta FitMatch!"
                    subtitle = f"{c_name} è sceso sotto €{target_price:.2f}!"
                    body = f"Nuovo prezzo: €{best_price:.2f}{ship_note} su {store_name} (era €{old_price:.2f}). Approfittane subito!"
                elif is_all_time_low:
                    notif_type = "price_drop"
                    title = "🏆 Minimo Storico FitMatch!"
                    subtitle = f"{c_name} al prezzo più basso di sempre (-{disc_pct:.0f}%)"
                    body = f"Nuovo minimo: €{best_price:.2f}{ship_note} su {store_name} (era €{old_price:.2f})."
                else:
                    notif_type = "price_drop"
                    title = "🔥 Calo Prezzo FitMatch!"
                    subtitle = f"{c_name} è calato di €{savings:.2f} (-{disc_pct:.0f}%)"
                    body = f"Nuovo miglior prezzo: €{best_price:.2f}{ship_note} su {store_name} (era €{old_price:.2f})."

                if is_price_drop_alert:
                    stats["drops_detected"] += 1
                if is_restock_alert:
                    stats["restocks_detected"] += 1
                logger.info(
                    f"[Watcher] Alert for '{c_name}': €{old_price:.2f} -> €{best_price:.2f} "
                    f"(eff €{best_effective_price:.2f}, drop={is_price_drop_alert}, restock={is_restock_alert}, atl={is_all_time_low}) on {store_name}"
                )

                # 1. Insert in-app notification in Supabase
                notif_id = str(uuid.uuid4())
                notif_payload = {
                    "id": notif_id,
                    "device_id": device_id,
                    "user_id": user_id,
                    "type": notif_type,
                    "title": title,
                    "subtitle": subtitle,
                    "body": body,
                    "product_canonical_name": c_name,
                    "product_id": resolved_pid,
                    "store_id": store_id,
                    "store_name": store_name,
                    "old_price": old_price if is_price_drop_alert else (orig_price if orig_price > best_price else None),
                    "new_price": best_price,
                    "discount_pct": disc_pct if is_price_drop_alert else (total_discount_pct if total_discount_pct > 0 else None),
                    "action_url": offer_url,
                    "image_url": img_url,
                    "is_read": False,
                }
                try:
                    if self._insert_notification(notif_payload):
                        stats["notifications_dispatched"] += 1
                except Exception as e:
                    logger.error(f"[Watcher] Error recording notification in Supabase: {e}")

                for rk in rec_keys:
                    for pk in prod_keys:
                        if is_price_drop_alert:
                            recent_price_index[(rk, pk)] = best_effective_price
                        if is_restock_alert:
                            recent_restock_keys.add((rk, pk))

                # 2. Queue APNs push payloads per active device token (sent grouped after scan)
                if device_id or user_id:
                    try:
                        tokens = self._fetch_device_tokens(device_id, user_id)
                        for t_rec in tokens:
                            token = t_rec.get("device_token")
                            if not token or t_rec.get("notify_price_drop") is False:
                                stats["push_skipped"] += 1
                                continue
                            env = t_rec.get("environment", "production")
                            min_pct = float(t_rec.get("min_discount_pct") or 0.0)

                            if (
                                not is_target_reached
                                and not is_all_time_low
                                and not is_restock_alert
                                and effective_discount_pct < min_pct
                            ):
                                stats["push_skipped"] += 1
                                logger.info(
                                    f"[Watcher] Skipping APNs push for '{c_name}': effective discount {effective_discount_pct:.1f}% < min {min_pct:.1f}%"
                                )
                                continue

                            bundle = pending_pushes.setdefault(
                                token,
                                {
                                    "environment": env,
                                    "user_id": user_id,
                                    "device_id": device_id,
                                    "alerts": [],
                                },
                            )
                            bundle["alerts"].append(
                                {
                                    "notification_id": notif_id,
                                    "product": c_name,
                                    "product_id": resolved_pid,
                                    "type": notif_type,
                                    "title": title,
                                    "subtitle": subtitle,
                                    "body": body,
                                    "url": offer_url,
                                    "price": best_price,
                                    "old_price": old_price,
                                    "disc_pct": disc_pct,
                                    "store_name": store_name,
                                    "store_id": store_id,
                                    "image_url": img_url,
                                    "is_target_reached": is_target_reached,
                                    "is_all_time_low": is_all_time_low,
                                    "is_restock": is_restock_alert,
                                    "size": req_size if is_specific_size else None,
                                }
                            )
                    except Exception as e:
                        logger.error(f"[Watcher] Error collecting push tokens for device {device_id}: {e}")

                # 3. Sync full best-offer snapshot on wishlist row (keeping saved_price untouched!)
                try:
                    w_id = item.get("id")
                    if w_id:
                        patch_payload: Dict[str, Any] = {
                            "current_price": best_price,
                            "store_name": store_name,
                            "discount_pct": total_discount_pct,
                            "updated_at": datetime.now(timezone.utc).isoformat(),
                        }
                        if is_specific_size:
                            patch_payload["last_size_in_stock"] = True
                        if store_id:
                            patch_payload["store_id"] = store_id
                        if offer_url:
                            patch_payload["product_url"] = offer_url
                        if img_url:
                            patch_payload["image_url"] = img_url
                        if resolved_pid and not item.get("product_id"):
                            patch_payload["product_id"] = resolved_pid

                        self._update_wishlist_snapshot(str(w_id), patch_payload)
                        stats["items_updated"].append({"id": w_id, "name": c_name, "new_price": best_price})
                except Exception as e:
                    logger.error(f"[Watcher] Error updating wishlist item price: {e}")

        # 4. Dispatch at most 1 grouped push per device token, with real unread badge and dead-token cleanup
        for token, bundle in pending_pushes.items():
            alerts = bundle["alerts"]
            if not alerts:
                continue

            uid = bundle.get("user_id")
            did = bundle.get("device_id")
            unread_base = (
                unread_map.get(f"u:{uid}", 0) if uid else unread_map.get(f"d:{did}", 0)
            )
            badge = max(1, unread_base + len(alerts))

            if len(alerts) == 1:
                alert = alerts[0]
                push_title = alert["title"]
                push_subtitle = alert["subtitle"]
                push_body = alert["body"]
                custom_data = {
                    "notification_id": alert["notification_id"],
                    "product": alert["product"],
                    "product_id": alert["product_id"],
                    "type": alert["type"],
                    "url": alert["url"],
                    "price": alert["price"],
                    "old_price": alert["old_price"],
                    "store_name": alert["store_name"],
                    "store_id": alert["store_id"],
                    "image_url": alert["image_url"],
                    "is_all_time_low": alert["is_all_time_low"],
                }
                if alert.get("size"):
                    custom_data["size"] = alert["size"]
            else:
                alerts_sorted = sorted(
                    alerts,
                    key=lambda a: (
                        bool(a["is_target_reached"]),
                        bool(a.get("is_restock")),
                        bool(a["is_all_time_low"]),
                        float(a["disc_pct"]),
                    ),
                    reverse=True,
                )
                top = alerts_sorted[0]
                if all(a.get("is_restock") for a in alerts_sorted):
                    push_title = f"✅ {len(alerts_sorted)} taglie tornate disponibili!"
                elif any(a.get("is_restock") for a in alerts_sorted):
                    push_title = f"🔥 {len(alerts_sorted)} aggiornamenti nella tua Wishlist!"
                else:
                    push_title = f"🔥 {len(alerts_sorted)} ribassi nella tua Wishlist!"
                push_subtitle = f"{top['product']} a €{top['price']:.2f} e altri {len(alerts_sorted) - 1}"
                push_body = " • ".join(f"{a['product']} (€{a['price']:.2f})" for a in alerts_sorted[:3])
                custom_data = {
                    "type": "price_drop_digest",
                    "count": len(alerts_sorted),
                    "notification_id": top["notification_id"],
                    "product": top["product"],
                    "product_id": top["product_id"],
                    "url": top["url"],
                    "image_url": top["image_url"],
                }
                if top.get("size"):
                    custom_data["size"] = top["size"]
                stats["grouped_pushes"] += 1

            try:
                push_res = await self.push_service.send_push(
                    device_token=token,
                    title=push_title,
                    subtitle=push_subtitle,
                    body=push_body,
                    badge=badge,
                    sound="default",
                    custom_data=custom_data,
                    environment=bundle["environment"],
                )
                push_ok = (
                    push_res is True
                    or (
                        isinstance(push_res, dict)
                        and (push_res.get("status") == "sent" or push_res.get("ok") is True)
                    )
                )
                if push_ok:
                    stats["devices_notified"] += 1
                else:
                    stats["push_failures"] += 1
                    logger.warning(f"[Watcher] APNs push not delivered to {str(token)[:10]}...: {push_res}")
                    if _is_permanent_apns_token_error(push_res):
                        if self._deactivate_device_token(token, str(push_res.get("reason") or "")):
                            stats["tokens_deactivated"] += 1
            except Exception as e:
                stats["push_failures"] += 1
                logger.error(f"[Watcher] Error dispatching APNs push to {str(token)[:10]}...: {e}")

        logger.info(f"[Watcher] Price drop check complete: {stats}")
        return stats
