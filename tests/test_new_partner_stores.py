from unittest.mock import MagicMock, patch

from fitmatch.affiliate import affiliate_manager, resolve_store_id_from_url
from fitmatch.matcher.normalizer import ProductNormalizer
from fitmatch.models import STORE_SHIPPING_RULES
from fitmatch.scrapers import (
    AnimaSportivaScraper,
    AthleticScraper,
    MisterTennisScraper,
    OliunidScraper,
    PadelPROShopScraper,
    PennenteOutdoorScraper,
    ProMStoreScraper,
    Space23Scraper,
)
from fitmatch.scrapers.registry import ScraperRegistry
from fitmatch.scrapers.shopify_base import ShopifyBaseScraper


NEW_STORE_IDS = (
    "mistertennis",
    "oliunid",
    "athletic",
    "animasportiva",
    "pennenteoutdoor",
    "space23",
    "promstore",
    "padelproshop",
)


def test_registry_and_shipping_rules_include_all_8_new_stores():
    reg = ScraperRegistry()
    by_id = {s.store_id: s for s in reg.scrapers}
    assert len(reg.scrapers) == 32
    for sid in NEW_STORE_IDS:
        assert sid in by_id, f"Missing {sid} in ScraperRegistry"
        assert sid in STORE_SHIPPING_RULES, f"Missing {sid} in STORE_SHIPPING_RULES"
        rule = STORE_SHIPPING_RULES[sid]
        assert rule["standard"] > 0
        assert rule["free_threshold"] is not None and rule["free_threshold"] > 0
        assert rule["courier"]
        assert getattr(by_id[sid], "logo_url", "").endswith(f"/{sid}.png")


def test_shopify_clean_product_url_handles_locale_prefix():
    url = ShopifyBaseScraper._clean_product_url(
        "https://padelproshop.com/it",
        "/it/products/scarpe-padel-asics-gel-resolution-x?variant=123",
    )
    assert url == "https://padelproshop.com/it/products/scarpe-padel-asics-gel-resolution-x"

    url2 = ShopifyBaseScraper._clean_product_url(
        "https://www.athletic.it",
        "/products/asics-gel-nimbus-29?pos=1",
    )
    assert url2 == "https://www.athletic.it/products/asics-gel-nimbus-29"


def test_shopify_gender_option_and_spanish_talla_and_option2():
    # Athletic / Space23: bare US sizes + Gender=Women option + genderless title
    ath = AthleticScraper()
    payload_women = {
        "id": 1001,
        "title": "Gel-Nimbus 29",
        "vendor": "Asics",
        "type": "Running",
        "images": ["//www.athletic.it/cdn/shop/files/nimbus.jpg"],
        "options": [
            {"name": "Size", "values": ["8", "8.5"]},
            {"name": "Gender", "values": ["Women"]},
        ],
        "variants": [
            {"id": 1, "available": True, "price": 18995, "options": ["8", "Women"]},
            {"id": 2, "available": False, "price": 18995, "options": ["8.5", "Women"]},
        ],
    }
    with patch.object(ath, "_fetch_json", return_value=payload_women):
        offer = ath._hydrate_candidate_from_js({"url": "https://www.athletic.it/products/gel-nimbus-29"})
    assert offer is not None
    assert "Donna" in offer.title
    assert offer.price == 189.95
    assert offer.available_sizes == ["39"]  # Women's US 8 -> EU 39 (NOT Men's 41!)

    # Pro-M Store: option2 "Taglia Scarpe"
    pm = ProMStoreScraper()
    payload_pm = {
        "id": 2002,
        "title": "Scarpe Shimano SH-RX600",
        "vendor": "Shimano",
        "type": "Scarpe",
        "options": [{"name": "Colore"}, {"name": "Taglia Scarpe"}],
        "variants": [
            {"id": 10, "available": True, "price": 15215, "compare_at_price": 17900, "options": ["Black", "42"]},
            {"id": 11, "available": True, "price": 15215, "compare_at_price": 17900, "options": ["Black", "43"]},
            {"id": 12, "available": False, "price": 15215, "compare_at_price": 17900, "options": ["Black", "44"]},
        ],
        "images": [],
    }
    with patch.object(pm, "_fetch_json", return_value=payload_pm):
        det = pm.fetch_pdp_details("https://www.pro-mstore.com/products/shimano-sh-rx600")
    assert det["price"] == 152.15
    assert det["original_price"] == 179.00
    assert det["sizes"] == ["42", "43"]

    # PadelPROShop: Spanish "Talla" option
    pp = PadelPROShopScraper()
    payload_pp = {
        "id": 3003,
        "title": "Asics Gel-Challenger 15 Padel",
        "vendor": "Asics Padel",
        "type": "Scarpe",
        "options": [{"name": "Talla"}],
        "variants": [
            {"id": 21, "available": True, "price": 10390, "compare_at_price": 12995, "options": ["41.5"]},
            {"id": 22, "available": True, "price": 10390, "compare_at_price": 12995, "options": ["42.5"]},
        ],
        "images": [],
    }
    with patch.object(pp, "_fetch_json", return_value=payload_pp):
        det_pp = pp.fetch_pdp_details("https://padelproshop.com/it/products/asics-gel-challenger-15")
    assert det_pp["price"] == 103.90
    assert det_pp["original_price"] == 129.95
    assert det_pp["sizes"] == ["41.5", "42.5"]


def test_mistertennis_search_pdp_and_racket_grips():
    mt = MisterTennisScraper()
    clerk_payload = {
        "status": "ok",
        "product_data": [
            {
                "id": 51318,
                "name": "Asics Gel Resolution X Scarpe Tennis Uomo",
                "brand": "ASICS",
                "price": 99.90,
                "list_price": 160.00,
                "image": "https://www.mistertennis.com/media/products/1041a481.jpg",
                "url": "https://www.mistertennis.com/it/asics-gel-resolution-x.html",
                "sizes": ["42", "43"],
            }
        ],
    }
    pdp_html = """
    <html><body>
      <span class="first_price">Prima era € 160,00</span>
      <span class="price offer">€ 99,90</span>
      <div class="gallery">
        <a href="/media/products/1041a481_a.jpg"><img src="/media/products/1041a481_a.jpg"/></a>
        <a href="/media/products/1041a481_b.jpg"><img src="/media/products/1041a481_b.jpg"/></a>
      </div>
      <div class="opt opt_on" data-eu="42"><span class="col1">42</span></div>
      <div class="opt opt_on" data-eu="42.5"><span class="col1">42.5</span></div>
      <div class="opt" data-eu="43"><span class="col1">43</span></div>
    </body></html>
    """
    with (
        patch.object(mt, "_fetch_json", return_value=clerk_payload),
        patch.object(mt, "_fetch_html", return_value=pdp_html),
    ):
        offers = mt.search("asics gel resolution", limit=1)
    assert len(offers) == 1
    assert offers[0].price == 99.90
    assert offers[0].original_price == 160.00
    assert offers[0].available_sizes == ["42", "42.5"]
    assert len(offers[0].gallery_images) == 3
    assert "https://www.mistertennis.com/media/products/1041a481_a.jpg" in offers[0].gallery_images
    assert "https://www.mistertennis.com/media/products/1041a481_b.jpg" in offers[0].gallery_images

    grip_html = """
    <html><body>
      <span class="price offer">€ 219,00</span>
      <div class="opt opt_on"><span class="col1">L2</span></div>
      <div class="opt opt_on"><span class="col1">L3</span></div>
      <div class="opt"><span class="col1">L4</span></div>
    </body></html>
    """
    with patch.object(mt, "_fetch_html", return_value=grip_html):
        det_g = mt.fetch_pdp_details(
            "https://www.mistertennis.com/it/babolat-pure-drive-racchetta-tennis.html",
            title="Babolat Pure Drive Racchetta Tennis",
        )
    assert det_g["sizes"] == ["L2", "L3"]
    assert det_g["in_stock"] is True

    oos_html = """
    <html><body>
      <span class="price offer">€ 120,00</span>
      <div class="opt" data-eu="42"><span class="col1">42</span></div>
    </body></html>
    """
    with patch.object(mt, "_fetch_html", return_value=oos_html):
        det_oos = mt.fetch_pdp_details("https://www.mistertennis.com/it/oos.html", title="Scarpa Tennis")
    assert det_oos["in_stock"] is False
    assert det_oos["sizes"] == []


def test_oliunid_search_magento_jsonconfig_gallery_and_oos():
    ol = OliunidScraper()
    pdp_html = """
    <html><body>
      <h1>La Sportiva Bushido III GTX Scarpe Trail Running</h1>
      <span data-price-type="finalPrice" data-price-amount="157.9"></span>
      <span data-price-type="oldPrice" data-price-amount="190"></span>
      <script type="text/x-magento-init">
      {
        "*": {
          "Magento_Swatches/js/swatch-renderer": {
            "jsonConfig": {
              "attributes": {
                "188": {
                  "code": "taglia_scapette",
                  "label": "Numero (Taglia)",
                  "options": [
                    {"id": "1", "label": "41", "products": ["201"]},
                    {"id": "2", "label": "41 ½", "products": ["202"]},
                    {"id": "3", "label": "42", "products": []}
                  ]
                }
              }
            }
          }
        }
      }
      </script>
      <script type="text/x-magento-init">
      {"[data-gallery-role=gallery-placeholder]": {"mage/gallery/gallery": {"data": [
        {"thumb": "https://www.oliunid.it/media/thumb1.jpg", "img": "https://www.oliunid.it/media/img1.jpg", "full": "https://www.oliunid.it/media/full1.jpg"},
        {"thumb": "https://www.oliunid.it/media/thumb2.jpg", "img": "https://www.oliunid.it/media/img2.jpg", "full": "https://www.oliunid.it/media/full2.jpg"}
      ]}}}
      </script>
    </body></html>
    """
    with patch.object(ol, "_fetch_html", return_value=pdp_html):
        det = ol.fetch_pdp_details("https://www.oliunid.it/la-sportiva-bushido-iii-gtx")
    assert det["price"] == 157.9
    assert det["original_price"] == 190.0
    assert det["sizes"] == ["41", "41.5"]
    assert det["in_stock"] is True
    assert det["gallery_images"] == [
        "https://www.oliunid.it/media/full1.jpg",
        "https://www.oliunid.it/media/full2.jpg",
    ]

    oos_html = """
    <html><body>
      <span data-price-type="finalPrice" data-price-amount="140"></span>
      <script type="text/x-magento-init">
      {"#p": {"swatch": {"jsonConfig": {"attributes": {"1": {"code": "size", "label": "Taglia", "options": [{"label": "M", "products": []}]}}}}}}
      </script>
    </body></html>
    """
    with patch.object(ol, "_fetch_html", return_value=oos_html):
        det_oos = ol.fetch_pdp_details("https://www.oliunid.it/oos-jacket", title="Patagonia Giacca")
    assert det_oos["in_stock"] is False
    assert det_oos["sizes"] == []


def test_affiliate_domains_and_normalizer_brands_for_new_stores():
    expected = {
        "https://www.mistertennis.com/it/p.html": "mistertennis",
        "https://www.oliunid.it/scarpa": "oliunid",
        "https://www.athletic.it/products/x": "athletic",
        "https://www.animasportiva.com/products/x": "animasportiva",
        "https://www.pennenteoutdoor.it/products/x": "pennenteoutdoor",
        "https://www.space23.it/products/x": "space23",
        "https://www.pro-mstore.com/products/x": "promstore",
        "https://padelproshop.com/it/products/x": "padelproshop",
    }
    for url, sid in expected.items():
        assert resolve_store_id_from_url(url) == sid
        assert affiliate_manager.get_active_network(store_id=sid, target_url=url) in ("awin", "sovrn", "direct")

    norm = ProductNormalizer()
    assert norm.canonicalize_brand("Asics Padel", "Scarpe Gel-Resolution X") == "Asics"
    assert norm.canonicalize_brand("Nike Jordan", "Air Jordan 1 Mid") == "Jordan"
    assert norm.canonicalize_brand("LASPORTIVA", "Bushido III") == "La Sportiva"
    assert norm.canonicalize_brand("Mister Tennis", "Babolat Pure Drive") == "Babolat"
    assert norm.canonicalize_brand("Oliunìd", "Petzl Corax") == "Petzl"
    assert norm.canonicalize_brand("Pro-M Store", "Oakley Sutro") == "Oakley"
    assert norm.canonicalize_brand("PadelPROShop", "Bullpadel Vertex 05") == "Bullpadel"
    assert isinstance(AnimaSportivaScraper(), ShopifyBaseScraper)
    assert isinstance(PennenteOutdoorScraper(), ShopifyBaseScraper)
    assert isinstance(Space23Scraper(), ShopifyBaseScraper)


def test_padel_shoes_and_hoody_classification_and_clustering():
    from fitmatch.models import Offer

    norm = ProductNormalizer()
    # Padel shoes from Mister Tennis must classify as "shoes" and cluster under [shoes] [Adult], NOT [racket]
    padel_shoes = [
        Offer(
            store_id="mistertennis",
            store_name="Mister Tennis",
            title="Asics Game Ff Padel - Saba Blue/cool Grey",
            price=44.90,
            url="https://www.mistertennis.com/it/asics-game-ff-padel-scarpe-da-padel-uomo-saba-blue-cool-grey-1041a493-402.html",
            available_sizes=["40", "41", "42", "42.5", "43"],
        ),
        Offer(
            store_id="mistertennis",
            store_name="Mister Tennis",
            title="adidas Crazyquick Boost Padel - Core Black/gold Metallic/solar Turbo",
            price=89.90,
            url="https://www.mistertennis.com/it/adidas-crazyquick-boost-padel-scarpe-da-padel-uomo-core-black-kj1903.html",
            available_sizes=["42", "43", "44", "44.5"],
        ),
        Offer(
            store_id="mistertennis",
            store_name="Mister Tennis",
            title="Asics Gel Resolution X Padel - Jewel Green/energy Orange",
            price=99.90,
            url="https://www.mistertennis.com/it/asics-gel-resolution-x-scarpe-da-padel-uomo-jewel-green-1041a492-300.html",
            available_sizes=["40", "40.5", "41", "42"],
        ),
    ]
    for off in padel_shoes:
        assert norm.detect_article_type(off.title, url=off.url, available_sizes=off.available_sizes) == "shoes"
        key = norm.extract_cluster_key(off)
        assert key.endswith("[shoes] [Adult]"), f"Unexpected cluster key for {off.title}: {key}"

    # Also verify size-based fallback without URL hint
    assert norm.detect_article_type("Asics Game Ff Padel", url="https://example.com/item", available_sizes=["41", "42", "43"]) == "shoes"

    # Hoody spelling must classify as "top" (not "gear")
    assert norm.detect_article_type("PATAGONIA '73 Skyline Uprisal Hoody Unisex", url="https://www.pennenteoutdoor.it/products/gpi-148v") == "top"

    # True padel rackets must STILL classify as "racket"
    assert norm.detect_article_type("Bullpadel Hack 04 2026", url="https://padelproshop.com/it/products/bullpadel-hack-04-2026") == "racket"
    assert norm.detect_article_type("Babolat Technical Viper", url="https://padelproshop.com/it/products/babolat-technical-viper") == "racket"
    assert norm.detect_article_type("Nox AT10 Genius 18K", url="https://padelproshop.com/it/products/nox-at10-genius-18k") == "racket"
