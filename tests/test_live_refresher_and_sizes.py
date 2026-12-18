import json
from unittest.mock import MagicMock

from fitmatch.awin_feed_importer import (
    AwinFeedImporter,
    _resolve_canonical_offer_product_id,
    _strip_trailing_size_from_title,
)
from fitmatch.live_refresher import _parse_bstn_pdp, _parse_solebox_pdp
from fitmatch.scrapers.cisalfa import CisalfaScraper
from fitmatch.scrapers.maxisport import MaxiSportScraper


def test_strip_trailing_size_from_title_and_solebox_id():
    cases = [
        ("adidas Originals BW Army Decon Sneaker Male grey Size 41 1/3", "adidas Originals BW Army Decon Sneaker Male grey", "41 1/3"),
        ("adidas Originals Wmns BW Army Lux Sneaker Female beige Size 36 2/3", "adidas Originals Wmns BW Army Lux Sneaker Female beige", "36 2/3"),
        ("adidas Originals Italy 26 Home Replica Jersey Apparel Male blue Size XXL", "adidas Originals Italy 26 Home Replica Jersey Apparel Male blue", "XXL"),
        ("New Era Heritage Series 9Fifty Accessories Unisex black Size S/ M", "New Era Heritage Series 9Fifty Accessories Unisex black", "S/ M"),
        ("Crocs Classic EXP Low Shoe Male white Size 41/42", "Crocs Classic EXP Low Shoe Male white", "41/42"),
        ("Nike Reactx Rejuven8 Slide Sneaker Male grey", "Nike Reactx Rejuven8 Slide Sneaker Male grey", ""),
    ]
    for raw, expected_clean, expected_sz in cases:
        clean, sz = _strip_trailing_size_from_title(raw)
        assert clean == expected_clean
        assert sz == expected_sz

    # Solebox canonical offer ID uses parent_product_id/item_group_id or URL numeric ID
    assert (
        _resolve_canonical_offer_product_id(
            {
                "merchant_product_id": "1077417",
                "merchant_deep_link": "https://www.solebox.com/de-at/p/adidas-originals-bw-army-decon-grau-99725",
            },
            "solebox",
        )
        == "99725"
    )
    assert (
        _resolve_canonical_offer_product_id(
            {
                "parent_product_id": "parent-99725",
                "merchant_product_id": "1077417",
                "merchant_deep_link": "https://www.solebox.com/de-at/p/adidas-originals-bw-army-decon-grau-99725",
            },
            "solebox",
        )
        == "parent-99725"
    )


def test_parse_solebox_pdp_extracts_stocked_sizes_and_handles_oos():
    html = """
    <html>
      <script type="application/ld+json">
        {"@context":"https://schema.org/","@type":"Product","offers":{"@type":"Offer","price":67.89,"availability":"https://schema.org/InStock"}}
      </script>
      <del>149,99 €</del>
      <sni-lib-product-sizes>
        <button class="size-system-name active"> EU </button>
        <button class="size cursor-pointer"><span class="size-name">41 ⅓</span></button>
        <button class="size cursor-pointer"><span class="size-name">42</span></button>
        <button class="size cursor-pointer"><span class="size-name">42 ⅔</span></button>
        <button class="size cursor-pointer"><span class="size-name">43 ⅓</span></button>
        <button class="size cursor-pointer"><span class="size-name">44</span></button>
        <button class="size cursor-pointer"><span class="size-name">44 ⅔</span></button>
        <button class="size sold-out cursor-pointer"><span class="size-name">45 ⅓</span></button>
        <button class="size sold-out cursor-pointer"><span class="size-name">46</span></button>
        <button class="size cursor-pointer"><span class="size-name">46 ⅔</span></button>
      </sni-lib-product-sizes>
    </html>
    """
    res = _parse_solebox_pdp(html, "adidas Originals BW Army Decon", "https://www.solebox.com/de-at/p/bw-army-99725")
    assert res["verified"] is True
    assert res["in_stock"] is True
    assert res["price"] == 67.89
    assert res["original_price"] == 149.99
    assert res["sizes"] == ["41.5", "42", "42.5", "43.5", "44", "44.5", "46.5"]

    oos_html = """
    <html>
      <sni-lib-product-sizes>
        <button class="size sold-out"><span class="size-name">44</span></button>
      </sni-lib-product-sizes>
    </html>
    """
    oos = _parse_solebox_pdp(oos_html, "Sold Out Shoe", "https://www.solebox.com/de-at/p/x-1")
    assert oos["verified"] is True
    assert oos["in_stock"] is False
    assert oos["sizes"] == []


def test_parse_bstn_pdp_filters_by_qty_in_stock():
    nd = {
        "props": {
            "pageProps": {
                "productDetails": {
                    "productDetails": {
                        "price_range": {
                            "maximum_price": {
                                "final_price": {"value": 49.99},
                                "regular_price": {"value": 69.99},
                            }
                        },
                        "configurable_options": [
                            {
                                "label": "Taglia",
                                "values": [
                                    {"label": "S", "stock": {"qty_in_stock": 5}},
                                    {"label": "M", "stock": {"qty_in_stock": 0}},
                                    {"label": "XL", "stock": {"qty_in_stock": 2}},
                                ],
                            }
                        ],
                    }
                }
            }
        }
    }
    html = f'<html><script id="__NEXT_DATA__" type="application/json">{json.dumps(nd)}</script></html>'
    res = _parse_bstn_pdp(html, "Polo Ralph Lauren Trunk", "https://www.bstn.com/eu_it/p/trunk-1")
    assert res["verified"] is True
    assert res["in_stock"] is True
    assert res["price"] == 49.99
    assert res["original_price"] == 69.99
    assert res["sizes"] == ["S", "XL"]


    shoe_nd = {
        "props": {
            "pageProps": {
                "productDetails": {
                    "productDetails": {
                        "price_range": {
                            "maximum_price": {
                                "final_price": {"value": 144.99},
                                "regular_price": {"value": 169.99},
                            }
                        },
                        "configurable_options": [
                            {
                                "label": "EU",
                                "values": [
                                    {"label": "42", "stock": {"qty_in_stock": 1}},
                                    {"label": "42,5", "stock": {"qty_in_stock": 3}},
                                    {"label": "43,5", "stock": {"qty_in_stock": 4}},
                                    {"label": "44", "stock": {"qty_in_stock": 1}},
                                ],
                            },
                            {
                                "label": "UK",
                                "values": [
                                    {"label": "7,5", "stock": {"qty_in_stock": 1}},
                                    {"label": "8,0", "stock": {"qty_in_stock": 3}},
                                ],
                            },
                            {
                                "label": "CM",
                                "values": [
                                    {"label": "27,0", "stock": {"qty_in_stock": 1}},
                                ],
                            },
                        ],
                    }
                }
            }
        }
    }
    shoe_html = f'<html><script id="__NEXT_DATA__" type="application/json">{json.dumps(shoe_nd)}</script></html>'
    shoe_res = _parse_bstn_pdp(shoe_html, "ASICS GEL-KAYANO 20", "https://www.bstn.com/eu_it/p/asics-1")
    assert shoe_res["verified"] is True
    assert shoe_res["in_stock"] is True
    assert shoe_res["sizes"] == ["42", "42.5", "43.5", "44"]


def test_cisalfa_and_maxisport_single_option_oos():
    cis = CisalfaScraper()
    cis._fetch_html = MagicMock(
        return_value="""
        <html>
          <div class="prices"><span class="sales"><span class="value" content="99.99">99,99</span></span></div>
          <div class="size-attribute" data-display-value="42"></div>
        </html>
        """
    )
    det_cis = cis.fetch_pdp_details("https://www.cisalfasport.it/it-it/p/test.html")
    assert det_cis["in_stock"] is False
    assert det_cis["sizes"] == []

    ms = MaxiSportScraper()
    ms._fetch_html = MagicMock(
        return_value="""
        <html>
          <span data-price-type="finalPrice" data-price-amount="89.90"></span>
          <script>
            var cfg = {"jsonConfig": {"attributes": {"1": {"label": "Taglia", "code": "size", "options": [{"label": "42", "products": []}]}}}, "jsonSwatchConfig": {}};
          </script>
        </html>
        """
    )
    det_ms = ms.fetch_pdp_details("https://www.maxisport.com/p/test.html")
    assert det_ms["in_stock"] is False
    assert det_ms["sizes"] == []


def test_awin_parse_feed_rows_strips_title_size_and_merges_sizes():
    importer = AwinFeedImporter(api_key="dummy", publisher_id="2519255", db=MagicMock())
    rows = [
        {
            "merchant_product_id": "1077417",
            "product_name": "BW Army Decon Sneaker Male grey Size 41 1/3",
            "brand_name": "adidas Originals",
            "search_price": "67.89",
            "rrp_price": "149.99",
            "currency": "EUR",
            "in_stock": "1",
            "merchant_deep_link": "https://www.solebox.com/de-at/p/adidas-originals-bw-army-decon-grau-99725",
            "merchant_category": "Shoes,Sneakers",
        },
        {
            "merchant_product_id": "1077418",
            "product_name": "BW Army Decon Sneaker Male grey Size 44",
            "brand_name": "adidas Originals",
            "search_price": "67.89",
            "rrp_price": "149.99",
            "currency": "EUR",
            "in_stock": "1",
            "merchant_deep_link": "https://www.solebox.com/de-at/p/adidas-originals-bw-army-decon-grau-99725",
            "merchant_category": "Shoes,Sneakers",
        },
    ]
    items, _ = importer.parse_feed_rows(rows, store_id="solebox", store_name="Solebox", max_items=10)
    assert len(items) == 1
    offer = items[0]["offer"]
    assert "Size" not in offer.title
    assert offer.available_sizes == ["41.5", "44"]
