from unittest.mock import patch
from fitmatch.scrapers.puma import PumaScraper
from fitmatch.scrapers.registry import ScraperRegistry
from fitmatch.models import STORE_SHIPPING_RULES


def test_puma_scraper_instantiation_and_registry():
    scraper = PumaScraper()
    assert scraper.store_id == "puma"
    assert scraper.store_name == "Puma"
    assert "eu.puma.com/it/it" in scraper.base_url
    assert scraper.country == "IT"
    assert scraper.accent_color == "#181818"
    assert scraper.logo_url == "https://goopfdvnqhdmsoutkldp.supabase.co/storage/v1/object/public/store-logos/puma.png"

    registry = ScraperRegistry()
    assert any(s.store_id == "puma" for s in registry.scrapers)
    assert len(registry.scrapers) >= 21


def test_puma_shipping_rules():
    assert "puma" in STORE_SHIPPING_RULES
    rule = STORE_SHIPPING_RULES["puma"]
    assert rule["standard"] == 4.95
    assert rule["free_threshold"] == 50.0
    assert rule["courier"] == "DHL"


def test_puma_image_url_normalization_escapes_unicode_and_upgrades_resolution():
    raw = "https://images.puma.com/image/upload/f_auto,q_auto,b_rgb:fafafa,w_2000,h_2000/global/312127/03/sv01/fnd/EEA/fmt/png/Scarpe-da-running-Deviate-NITRO™-Elite-4-da-uomo"
    norm = PumaScraper.normalize_puma_image_url(raw)
    assert norm is not None
    assert norm.isascii()
    assert "w_800,h_800" in norm
    assert "%E2%84%A2" in norm


def test_puma_extract_prices_respects_sale_elapsed_and_ignores_omnibus_best_price():
    # Active sale
    p1, orig1 = PumaScraper.extract_prices({"price": 150, "salePrice": 120, "bestPrice": 99, "isSalePriceElapsed": False})
    assert p1 == 120.0
    assert orig1 == 150.0

    # Elapsed sale must fall back to list price, never bestPrice
    p2, orig2 = PumaScraper.extract_prices({"price": 150, "salePrice": 120, "bestPrice": 99, "isSalePriceElapsed": True})
    assert p2 == 150.0
    assert orig2 is None

    # Regular price with Omnibus lower historical bestPrice must NOT show fake discount
    p3, orig3 = PumaScraper.extract_prices({"price": 250, "salePrice": 250, "bestPrice": 200, "isSalePriceElapsed": False})
    assert p3 == 250.0
    assert orig3 is None


def test_puma_competitor_brand_guard_short_circuits():
    scraper = PumaScraper()
    with patch.object(scraper, "search_catalog_graphql") as mock_gql:
        assert scraper.search("Nike Pegasus 41", limit=5) == []
        mock_gql.assert_not_called()


def test_puma_verified_sizes_and_swatch_scoping():
    scraper = PumaScraper()
    fake_product = {
        "id": "312127",
        "name": "Scarpe da running Deviate NITRO™ Elite 4 da uomo",
        "slug": "scarpe-da-running-deviate-nitro-elite-4-da-uomo",
        "orderable": True,
        "variations": [
            {
                "id": "312127_03",
                "colorValue": "03",
                "gender": "Male",
                "orderable": True,
                "preview": "https://images.puma.com/image/upload/w_2000,h_2000/global/312127/03/sv01/NITRO™.png",
                "images": [
                    {"href": "https://images.puma.com/image/upload/w_2000,h_2000/global/312127/03/sv01/NITRO™.png"},
                    {"href": "https://images.puma.com/image/upload/w_2000,h_2000/global/312127/03/fnd/NITRO™.png"},
                ],
                "sizeGroups": [
                    {
                        "label": None,
                        "sizes": [
                            {"label": "41", "orderable": True, "maxOrderableQuantity": 5},
                            {"label": "42", "orderable": False, "maxOrderableQuantity": 0},
                            {"label": "42.5", "orderable": True, "maxOrderableQuantity": 0},
                            {"label": "43", "orderable": True, "maxOrderableQuantity": 2},
                        ],
                    }
                ],
            },
            {
                "id": "312127_06",
                "colorValue": "06",
                "gender": "Male",
                "orderable": False,
                "images": [],
                "sizeGroups": [
                    {
                        "label": None,
                        "sizes": [
                            {"label": "41", "orderable": False, "maxOrderableQuantity": 0},
                        ],
                    }
                ],
            },
        ],
    }

    with patch.object(scraper, "fetch_product_details_by_master", return_value=fake_product):
        pdp_03 = scraper.fetch_pdp_details(
            "https://eu.puma.com/it/it/pd/scarpe-da-running-deviate-nitro-elite-4-da-uomo/312127?swatch=03"
        )
        assert pdp_03["sizes"] == ["41", "43"]
        assert pdp_03["in_stock"] is True
        assert len(pdp_03["gallery_images"]) == 2
        assert all(u.isascii() and "w_800,h_800" in u for u in pdp_03["gallery_images"])

        pdp_06 = scraper.fetch_pdp_details(
            "https://eu.puma.com/it/it/pd/scarpe-da-running-deviate-nitro-elite-4-da-uomo/312127?swatch=06"
        )
        assert pdp_06["sizes"] == []
        assert pdp_06["in_stock"] is False


def test_puma_apparel_sizes_and_female_context():
    scraper = PumaScraper()
    fake_variation = {
        "id": "528993_99",
        "colorValue": "99",
        "gender": "Female",
        "orderable": True,
        "sizeGroups": [
            {
                "label": None,
                "sizes": [
                    {"label": "XS", "orderable": True, "maxOrderableQuantity": 10},
                    {"label": "S", "orderable": False, "maxOrderableQuantity": 0},
                    {"label": "M", "orderable": True, "maxOrderableQuantity": 8},
                    {"label": "L", "orderable": True, "maxOrderableQuantity": 3},
                ],
            }
        ],
    }
    sizes = scraper.extract_verified_sizes_from_variation(
        fake_variation,
        title="Pantaloni da running PUMA x SAYSKY da donna",
        url="https://eu.puma.com/it/it/pd/pantaloni-da-running/528993?swatch=99",
    )
    assert sizes == ["XS", "M", "L"]


def test_puma_search_live_and_sizes():
    scraper = PumaScraper()
    offers = scraper.search("Deviate Nitro", limit=3)
    assert isinstance(offers, list)
    assert len(offers) > 0

    first = offers[0]
    assert first.store_id == "puma"
    assert first.store_name == "Puma"
    assert first.brand == "Puma"
    assert first.price > 0
    assert "eu.puma.com/it/it/pd/" in first.url
    assert first.image_url is not None and first.image_url.isascii()
    assert isinstance(first.in_stock, bool)

    # Verify PDP size extraction matches live stock
    in_stock_offer = next((o for o in offers if o.in_stock), first)
    sizes = scraper.fetch_sizes(in_stock_offer.url, title=in_stock_offer.title)
    assert isinstance(sizes, list)
    if in_stock_offer.in_stock:
        assert len(sizes) > 0
