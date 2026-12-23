import type { MatchedProductOut, WebSource } from "../catalog.ts";

export type SearchV2IntentType =
  | "product_search"
  | "refinement"
  | "correction"
  | "comparison"
  | "advice_qa"
  | "off_topic";

export type SearchV2Gender = "Uomo" | "Donna" | "Unisex" | "Junior";
export type SearchV2SortBy = "price_asc" | "price_desc" | "discount_desc";

export interface SearchV2Intent {
  intent_type: SearchV2IntentType;
  needs_catalog: boolean;
  search_subject_it: string;
  search_subject_en: string;
  lexical_queries: string[];
  semantic_query: string;
  negative_concepts: string[];
  brand: string | null;
  excluded_brands: string[];
  store: string | null;
  excluded_stores: string[];
  gender: SearchV2Gender | null;
  gender_is_soft_for_accessories: boolean;
  max_price: number | null;
  min_price: number | null;
  size: string | null;
  sizes: string[];
  color: string | null;
  free_shipping: boolean;
  on_sale: boolean;
  min_discount: number | null;
  sort_by: SearchV2SortBy | null;
  comparison_models: string[];
  specific_model_tokens: string[];
  is_exact_model_query: boolean;
  reset_filters: boolean;
  off_topic_reason: string | null;
  parser_source: "llm" | "fallback";
}

export interface CandidateProduct extends MatchedProductOut {
  category: string | null;
  lexical_score: number;
  semantic_similarity: number;
  rrf_score: number;
  matched_query_count: number;
  has_negative_hint: boolean;
}

export interface JudgeSection {
  title: string;
  subtitle: string;
  indices: number[];
}

export interface JudgeComparativeNote {
  index: number;
  model_name: string;
  ideal_for: string;
  strengths: string;
}

export interface JudgeDecision {
  relevant_indices: number[];
  badges_by_index: Record<string, string>;
  header_it: string;
  summary_it: string;
  sections: JudgeSection[];
  comparative_notes: JudgeComparativeNote[];
  follow_up_suggestions: string[];
  judge_source: "llm" | "fallback";
}

export interface SearchV2RequestParams {
  q: string;
  mode?: string | null;
  maxPriceParam?: string | null;
  sizeParam?: string | null;
  categoryParam?: string | null;
  storeParam?: string | null;
  contextQuery?: string | null;
  sessionId?: string | null;
  deviceId?: string | null;
  userId?: string | null;
  preferredSize?: string | null;
  preferredGender?: string | null;
  userSports: string[];
  userBrands: string[];
  userImageUrl?: string | null;
  limit: number;
  noCache: boolean;
  loadMore: boolean;
  excludeIds: string[];
  clientContextState?: Record<string, unknown> | null;
}

export interface SearchV2Hooks {
  emitStep?: (step: Record<string, unknown>) => void;
  emitPartial?: (payload: Record<string, unknown>) => void;
}

export interface SearchV2Response {
  search_mode: "classic" | "deep_dive";
  is_deep_dive: boolean;
  is_conversational_advice: boolean;
  conversational_header: string;
  conversational_summary: string;
  searched_queries: string[];
  curated_sections: Array<{
    id: string;
    title: string;
    subtitle: string;
    products: MatchedProductOut[];
  }>;
  comparative_cards: Array<{
    product: MatchedProductOut;
    model_name: string;
    ideal_for: string;
    strengths: string;
    section_title: string | null;
  }>;
  featured_cards: Array<{
    product: MatchedProductOut;
    badge_text: string | null;
    highlights: string[];
  }>;
  spotlight: {
    product: MatchedProductOut;
    badge_text: string | null;
    highlights: string[];
  } | null;
  follow_up_suggestions: string[];
  web_sources: WebSource[];
  used_web_search: boolean;
  recommended_models: string[];
  intent: Record<string, unknown>;
  chips: Array<{ id: string; label: string; param_key: string; value: string }>;
  total_found: number;
  has_more: boolean;
  context_state: Record<string, unknown>;
  results: MatchedProductOut[];
  is_off_topic: boolean;
  is_unsafe: boolean;
  session_id: string | null;
  turn_id: string | null;
  user_image_url: string | null;
  cache_hit?: boolean;
}
