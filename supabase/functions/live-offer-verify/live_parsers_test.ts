import { assertEquals } from "jsr:@std/assert@1";
import {
  extractJsonLdPriceAndStock,
  isAllowedMerchantUrl,
  isPriceSane,
  normalizeSizes,
  parseBstnHtml,
  parseCisalfaHtml,
  parseMaxiSportHtml,
  parseMisterRunningHtml,
  parseNikeWithGtins,
  parseOliunidHtml,
  parseShopifyProductJson,
  parseSoleboxHtml,
  parseTop4RunningHtml,
  parseTradeinnDcJson,
} from "./live_parsers.ts";

Deno.test("SSRF domain allowlist accepts partner stores and rejects internal/arbitrary hosts", () => {
  assertEquals(isAllowedMerchantUrl("https://www.solebox.com/de-at/p/item-99725"), true);
  assertEquals(isAllowedMerchantUrl("https://www.bstn.com/eu_it/p/item-1"), true);
  assertEquals(isAllowedMerchantUrl("https://top4running.it/p/shoe"), true);
  assertEquals(isAllowedMerchantUrl("https://www.mistertennis.com/it/p.html"), true);
  assertEquals(isAllowedMerchantUrl("https://www.oliunid.it/la-sportiva-bushido"), true);
  assertEquals(isAllowedMerchantUrl("https://www.athletic.it/products/nimbus"), true);
  assertEquals(isAllowedMerchantUrl("https://www.animasportiva.com/products/x"), true);
  assertEquals(isAllowedMerchantUrl("https://www.pennenteoutdoor.it/products/x"), true);
  assertEquals(isAllowedMerchantUrl("https://www.space23.it/products/x"), true);
  assertEquals(isAllowedMerchantUrl("https://www.pro-mstore.com/products/x"), true);
  assertEquals(isAllowedMerchantUrl("https://padelproshop.com/it/products/x"), true);
  assertEquals(isAllowedMerchantUrl("http://www.solebox.com/de-at/p/item"), false);
  assertEquals(isAllowedMerchantUrl("https://127.0.0.1/admin"), false);
  assertEquals(isAllowedMerchantUrl("https://169.254.169.254/latest/meta-data/"), false);
  assertEquals(isAllowedMerchantUrl("https://evil.example.com/solebox.com"), false);
});

Deno.test("Solebox HTML parser extracts exact in-stock sizes and excludes sold-out", () => {
  const html = `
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
  `;
  const res = parseSoleboxHtml(html, "https://www.solebox.com/de-at/p/bw-army-99725");
  assertEquals(res.verified, true);
  assertEquals(res.authoritative_sizes, true);
  assertEquals(res.in_stock, true);
  assertEquals(res.price, 67.89);
  assertEquals(res.original_price, 149.99);
  assertEquals(res.sizes, ["41.5", "42", "42.5", "43.5", "44", "44.5", "46.5"]);
});

Deno.test("Solebox HTML parser marks all-sold-out product OOS", () => {
  const html = `
    <sni-lib-product-sizes>
      <button class="size sold-out"><span class="size-name">44</span></button>
    </sni-lib-product-sizes>
  `;
  const res = parseSoleboxHtml(html, "https://www.solebox.com/de-at/p/x-1");
  assertEquals(res.authoritative_sizes, true);
  assertEquals(res.in_stock, false);
  assertEquals(res.sizes, []);
});

Deno.test("BSTN __NEXT_DATA__ parser filters by qty_in_stock > 0", () => {
  const nextData = {
    props: {
      pageProps: {
        productDetails: {
          productDetails: {
            price_range: {
              maximum_price: {
                final_price: { value: 49.99 },
                regular_price: { value: 65.0 },
              },
            },
            configurable_options: [
              {
                label: "UK",
                values: [
                  { label: "7,5", stock: { qty_in_stock: 5 } },
                ],
              },
              {
                label: "CM",
                values: [
                  { label: "26,5", stock: { qty_in_stock: 5 } },
                ],
              },
              {
                label: "Taglia",
                values: [
                  { label: "S", stock: { qty_in_stock: 10 } },
                  { label: "M", stock: { qty_in_stock: 0 } },
                  { label: "L", stock: { qty_in_stock: 0 } },
                  { label: "XL", stock: { qty_in_stock: 2 } },
                ],
              },
            ],
          },
        },
      },
    },
  };
  const html = `<script id="__NEXT_DATA__" type="application/json">${JSON.stringify(nextData)}</script>`;
  const res = parseBstnHtml(html, "https://www.bstn.com/eu_it/p/trunk-1");
  assertEquals(res.verified, true);
  assertEquals(res.authoritative_sizes, true);
  assertEquals(res.in_stock, true);
  assertEquals(res.price, 49.99);
  assertEquals(res.original_price, 65.0);
  assertEquals(res.sizes, ["S", "XL"]);
});

Deno.test("Shopify .js parser handles Footpatrol UK->EU and all-OOS", () => {
  const fpRes = parseShopifyProductJson(
    {
      product_type: "Footwear",
      variants: [
        { id: 1, option1: "7", available: true, price: 12000, compare_at_price: 15000 },
        { id: 2, option1: "8", available: false, price: 12000, compare_at_price: 15000 },
        { id: 3, option1: "9.5", available: true, price: 11500, compare_at_price: 15000 },
      ],
    },
    "footpatrol",
    "https://www.footpatrol.it/products/123",
  );
  assertEquals(fpRes.authoritative_sizes, true);
  assertEquals(fpRes.in_stock, true);
  assertEquals(fpRes.price, 115);
  assertEquals(fpRes.original_price, 150);
  assertEquals(fpRes.sizes, ["40.5", "44"]);

  const oosRes = parseShopifyProductJson(
    {
      variants: [{ id: 1, option1: "42", available: false, price: 9000 }],
    },
    "df_sportspecialist",
    "https://www.df-sportspecialist.it/products/abc",
  );
  assertEquals(oosRes.in_stock, false);
  assertEquals(oosRes.sizes, []);
});

Deno.test("Tradeinn DC JSON parser extracts Italy price, RRP, and stocked sizes", () => {
  const res = parseTradeinnDcJson(
    {
      _source: {
        precio_win_98: 106.99,
        productes: [
          {
            talla: "S",
            baja: "0",
            stock_disponible: 0,
            exist: "0",
            stock_reservat: 0,
            stock_volcado: "3",
            rec: "159.00",
            sellers: [{ stock: 3, stock_de: 0, precios_paises: [{ id_pais: 98, precio: 106.99 }] }],
          },
          {
            talla: "M",
            baja: "0",
            stock_disponible: 0,
            exist: "0",
            stock_reservat: 0,
            stock_volcado: "0",
            rec: "159.00",
            sellers: [],
          },
          {
            talla: "L",
            baja: "0",
            stock_disponible: 1,
            rec: "99999",
            sellers: [{ stock: 1, stock_de: 0, precios_paises: [{ id_pais: 98, precio: 129.99 }] }],
          },
        ],
      },
    },
    "https://www.tradeinn.com/bikeinn/it/helmet/140625000/p",
  );
  assertEquals(res.verified, true);
  assertEquals(res.authoritative_sizes, true);
  assertEquals(res.in_stock, true);
  assertEquals(res.price, 106.99);
  assertEquals(res.original_price, 159);
  assertEquals(res.sizes, ["S", "L"]);
});

Deno.test("Cisalfa, MaxiSport, Top4Running, MisterRunning, and Nike parsers", () => {
  const cis = parseCisalfaHtml(
    `<div class="size-attribute cc-available" data-display-value="42,5"></div>
     <div class="size-attribute" data-display-value="43"></div>`,
    "https://www.cisalfasport.it/p/1",
  );
  assertEquals(cis.authoritative_sizes, true);
  assertEquals(cis.in_stock, true);
  assertEquals(cis.sizes, ["42.5"]);

  const cisSingleOos = parseCisalfaHtml(
    `<div class="size-attribute" data-display-value="42"></div>`,
    "https://www.cisalfasport.it/p/2",
  );
  assertEquals(cisSingleOos.in_stock, false);

  const ms = parseMaxiSportHtml(
    `<span data-price-type="finalPrice" data-price-amount="89.90"></span>
     <script>var x = {"jsonConfig":{"attributes":{"1":{"label":"Taglia","code":"size","options":[{"label":"41","products":["101"]},{"label":"42","products":[]}]}}},"jsonSwatchConfig":{}};</script>`,
    "https://www.maxisport.com/p/1",
  );
  assertEquals(ms.price, 89.9);
  assertEquals(ms.sizes, ["41"]);

  const t4 = parseTop4RunningHtml(
    `<select id="js-detail-select-size">
      <option value="">Scegli</option>
      <option value="1">42 | US 8.5</option>
      <option value="2" disabled>43 | US 9.5</option>
    </select>`,
    "https://top4running.it/p/1",
  );
  assertEquals(t4.sizes, ["42"]);
  assertEquals(t4.in_stock, true);

  const mr = parseMisterRunningHtml(
    `<div class="opt opt_on" data-eu="42.5"><span class="col1">42.5</span></div>
     <div class="opt" data-eu="43"><span class="col1">43</span></div>`,
    "https://www.misterrunning.com/it/p/1",
  );
  assertEquals(mr.sizes, ["42.5"]);

  const nikeNd = {
    props: {
      pageProps: {
        selectedProduct: {
          styleColor: "DV3853-001",
          productType: "FOOTWEAR",
          genders: ["MEN"],
          prices: { currentPrice: 111.99, initialPrice: 139.99 },
          sizes: [
            { localizedLabel: "42", status: "ACTIVE", gtins: [{ gtin: "111" }] },
            { localizedLabel: "43", status: "ACTIVE", gtins: [{ gtin: "222" }] },
          ],
        },
      },
    },
  };
  const nk = parseNikeWithGtins(
    `<script id="__NEXT_DATA__">${JSON.stringify(nikeNd)}</script>`,
    "https://www.nike.com/it/t/pegasus/DV3853-001",
    new Set(["111"]),
  );
  assertEquals(nk.authoritative_sizes, true);
  assertEquals(nk.price, 111.99);
  assertEquals(nk.original_price, 139.99);
  assertEquals(nk.sizes, ["42"]);
});

Deno.test("Price sanity and size normalizer edge cases", () => {
  assertEquals(isPriceSane(99.9, 120), true);
  assertEquals(isPriceSane(0, 120), false);
  assertEquals(isPriceSane(5, 120), false);
  assertEquals(normalizeSizes(["41 1/3", "42 2/3", "41.5", "44"]), ["41.5", "42.5", "44"]);
});

Deno.test("New partner stores: Shopify Gender/option2/Talla, MisterTennis no-JSONLD, Oliunid jsonConfig", () => {
  // Athletic Women US shoe sizes via Gender option
  const ath = parseShopifyProductJson(
    {
      title: "Gel-Nimbus 29",
      product_type: "Running",
      options: [{ name: "Size" }, { name: "Gender", values: ["Women"] }],
      variants: [
        { id: 1, option1: "8", option2: "Women", available: true, price: 18995 },
        { id: 2, option1: "8.5", option2: "Women", available: false, price: 18995 },
      ],
    },
    "athletic",
    "https://www.athletic.it/products/gel-nimbus-29",
  );
  assertEquals(ath.sizes, ["39"]);
  assertEquals(ath.price, 189.95);

  // Pro-M Store option2 "Taglia Scarpe"
  const pm = parseShopifyProductJson(
    {
      title: "Shimano SH-RX600",
      options: [{ name: "Colore" }, { name: "Taglia Scarpe" }],
      variants: [
        { id: 1, option1: "Black", option2: "42", available: true, price: 15215, compare_at_price: 17900 },
        { id: 2, option1: "Black", option2: "43", available: true, price: 15215, compare_at_price: 17900 },
      ],
    },
    "promstore",
    "https://www.pro-mstore.com/products/shimano-sh-rx600",
  );
  assertEquals(pm.sizes, ["42", "43"]);
  assertEquals(pm.price, 152.15);
  assertEquals(pm.original_price, 179);

  // PadelPROShop Spanish "Talla"
  const pp = parseShopifyProductJson(
    {
      title: "Asics Gel-Resolution X Padel",
      options: [{ name: "Talla" }],
      variants: [
        { id: 1, option1: "42.5", available: true, price: 13390 },
      ],
    },
    "padelproshop",
    "https://padelproshop.com/it/products/asics-gel-resolution-x",
  );
  assertEquals(pp.sizes, ["42.5"]);
  assertEquals(pp.price, 133.9);

  // Mister Tennis without JSON-LD
  const mt = parseMisterRunningHtml(
    `<span class="first_price">Prima era € 160,00</span>
     <span class="price offer">€ 99,90</span>
     <div class="opt opt_on" data-eu="42.5"><span class="col1">42.5</span></div>
     <div class="opt" data-eu="43"><span class="col1">43</span></div>`,
    "https://www.mistertennis.com/it/asics.html",
    "mistertennis",
  );
  assertEquals(mt.source, "edge_mistertennis");
  assertEquals(mt.price, 99.9);
  assertEquals(mt.original_price, 160);
  assertEquals(mt.sizes, ["42.5"]);
  assertEquals(mt.in_stock, true);

  // Mister Tennis racket grips
  const mtGrip = parseMisterRunningHtml(
    `<span class="price offer">€ 219,00</span>
     <div class="opt opt_on"><span class="col1">L2</span></div>
     <div class="opt opt_on"><span class="col1">L3</span></div>`,
    "https://www.mistertennis.com/it/babolat-pure-drive.html",
    "mistertennis",
  );
  assertEquals(mtGrip.sizes, ["L2", "L3"]);

  // Oliunid Magento 2 jsonConfig with taglia_scapette
  const ol = parseOliunidHtml(
    `<span data-price-type="finalPrice" data-price-amount="157.9"></span>
     <span data-price-type="oldPrice" data-price-amount="190"></span>
     <script type="text/x-magento-init">
     {"#product": {"swatch": {"jsonConfig": {"attributes": {"188": {"code": "taglia_scapette", "label": "Numero (Taglia)", "options": [{"label": "41", "products": ["1"]}, {"label": "42", "products": []}]}}}}}}
     </script>`,
    "https://www.oliunid.it/la-sportiva-bushido-iii-gtx",
  );
  assertEquals(ol.source, "edge_oliunid");
  assertEquals(ol.price, 157.9);
  assertEquals(ol.original_price, 190);
  assertEquals(ol.sizes, ["41"]);
  assertEquals(ol.in_stock, true);
});

Deno.test("extractJsonLdPriceAndStock ignores ItemList/related products and prefers InStock offers", () => {
  const htmlWithListFirst = `
    <script type="application/ld+json">
      {
        "@context": "https://schema.org",
        "@type": "ItemList",
        "itemListElement": [
          {"@type": "Product", "name": "Calze Running", "offers": {"@type": "Offer", "price": 12.00, "availability": "https://schema.org/InStock"}}
        ]
      }
    </script>
    <script type="application/ld+json">
      {
        "@context": "https://schema.org",
        "@type": "Product",
        "name": "Nike Pegasus 41",
        "offers": [
          {"@type": "Offer", "price": 89.00, "availability": "https://schema.org/OutOfStock"},
          {"@type": "Offer", "price": 129.99, "availability": "https://schema.org/InStock"},
          {"@type": "Offer", "price": 139.99, "availability": "https://schema.org/InStock"}
        ]
      }
    </script>
  `;
  const res = extractJsonLdPriceAndStock(htmlWithListFirst);
  assertEquals(res.price, 129.99);
  assertEquals(res.in_stock, true);

  const htmlAllOos = `
    <script type="application/ld+json">
      {
        "@context": "https://schema.org",
        "@type": ["Product"],
        "offers": [
          {"@type": "Offer", "price": 79.99, "availability": "https://schema.org/OutOfStock"},
          {"@type": "Offer", "price": 99.99, "availability": "https://schema.org/OutOfStock"}
        ]
      }
    </script>
  `;
  const oosRes = extractJsonLdPriceAndStock(htmlAllOos);
  assertEquals(oosRes.price, 79.99);
  assertEquals(oosRes.in_stock, false);
});
