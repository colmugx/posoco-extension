///|
/// Formally verified character capacity bound for `truncate_chars` and
/// `sanitize_path`. Clamps non-positive capacities or lengths to 0 and bounds
/// the result by both `len` and `cap`.
#inline
pub fn effective_char_cap(
  len : Int32,
  cap : Int32,
) -> Int32 where {
  proof_ensure: result => cap_invariants(len, cap, result),
} {
  if cap <= 0 || len <= 0 {
    0
  } else if len <= cap {
    len
  } else {
    cap
  }
}

///|
/// Formally verified overflow-safe ceiling division `ceil(chars / 4)` for
/// non-negative character counts used across compact kits.
#inline
pub fn ceil_div4(
  chars : Int32,
) -> Int32 where {
  proof_require: chars <= 2_147_483_647,
  proof_ensure: result => ceil_div4_invariants(chars, result),
} {
  if chars <= 0 {
    0
  } else {
    chars / 4 + (if chars % 4 == 0 { 0 } else { 1 })
  }
}

///|
/// Formally verified kept-token formula for a transcript cut at `cut_prefix_tokens`
/// after a protected prefix of `head_tokens` (including leading system and
/// pre-first-user orphan messages).
#inline
pub fn kept_tokens_for_cut(
  head_tokens : Int32,
  total_tokens : Int32,
  cut_prefix_tokens : Int32,
) -> Int32 where {
  proof_require: head_tokens >= 0 &&
    cut_prefix_tokens >= 0 &&
    total_tokens >= cut_prefix_tokens &&
    total_tokens <= 2_147_483_647 &&
    head_tokens <= cut_prefix_tokens,
  proof_ensure: result =>
    kept_cut_invariants(head_tokens, total_tokens, cut_prefix_tokens, result),
} {
  head_tokens + (total_tokens - cut_prefix_tokens)
}

///|
/// Formally verified protected-turn floor for tool-result eviction (`>= 1`).
#inline
pub fn clamp_protected_turns(
  protect_user_turns : Int32,
) -> Int32 where {
  proof_ensure: result => protected_turns_invariants(protect_user_turns, result),
} {
  if protect_user_turns < 1 {
    1
  } else {
    protect_user_turns
  }
}

///|
/// Formally verified 12-hour clock hour conversion for English reset timestamps
/// (`1..=12` am/pm -> `0..=23`, rejecting `0` or `> 12`).
#inline
pub fn convert_12h_clock(
  hour_raw : Int32,
  is_pm : Bool,
) -> Int32? where {
  proof_ensure: result => clock_12h_invariants(hour_raw, result),
} {
  if hour_raw < 1 || hour_raw > 12 {
    None
  } else if is_pm {
    if hour_raw < 12 {
      Some(hour_raw + 12)
    } else {
      Some(12)
    }
  } else if hour_raw == 12 {
    Some(0)
  } else {
    Some(hour_raw)
  }
}
