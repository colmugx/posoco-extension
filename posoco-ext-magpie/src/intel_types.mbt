///|
/// intel_types.mbt — typed snapshots of Magpie's control and observability
/// endpoints.
///
/// Field sets follow the documented gateway behavior and the observed
/// responses; optional fields distinguish unknown from explicitly declared
/// values. Nothing here is inferred from model identifiers, and nothing
/// carries credentials. Account attribution (user emails on quota cards)
/// appears only because the gateway reports it to an authorized caller.

///|
/// The observability services this client can query.
#derive(Eq, Debug)
pub(all) enum MagpieService {
  Route
  Quotas
  Accounts
  Plan
  Limit
  Usage
  UsageRequests
  Concurrency
}

///|
pub extend MagpieService with Eq::{not_equal, equal}

///|
pub extend MagpieService with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub impl Show for MagpieService with fn to_string(self : MagpieService) -> String {
  match self {
    Route => "route"
    Quotas => "quotas"
    Accounts => "accounts"
    Plan => "plan"
    Limit => "limit"
    Usage => "usage"
    UsageRequests => "usage/requests"
    Concurrency => "concurrency"
  }
}

///|
pub extend MagpieService with Show::{to_string, output}

///|
/// Gateway service availability, independent from the inference connection:
/// one unavailable monitoring endpoint never invalidates working model
/// execution.
#derive(Eq, Debug)
pub(all) enum MagpieServiceAvailability {
  /// Supported and accessible.
  Accessible
  /// Supported but forbidden for this credential (401/403, e.g. a held
  /// gateway key).
  Forbidden
  /// Temporarily unavailable (429, 5xx, unreachable gateway).
  TemporarilyUnavailable
  /// Not supported by this gateway version (404).
  NotSupported
  /// Never probed.
  Unknown
}

///|
pub extend MagpieServiceAvailability with Eq::{not_equal, equal}

///|
pub extend MagpieServiceAvailability with @moonbitlang/core/debug.Debug::{
  to_repr,
}

///|
pub impl Show for MagpieServiceAvailability with fn to_string(
  self : MagpieServiceAvailability,
) -> String {
  match self {
    Accessible => "Accessible"
    Forbidden => "Forbidden"
    TemporarilyUnavailable => "TemporarilyUnavailable"
    NotSupported => "NotSupported"
    Unknown => "Unknown"
  }
}

///|
pub extend MagpieServiceAvailability with Show::{to_string, output}

///|
/// The session's latest routing state (`GET /v1/magpie/route`). `route` is
/// `None` before the session has one; the gateway's own fields are carried
/// verbatim — asked, group, rule, the member being tried, the tries with
/// their fallback reasons, and the post-reply done/status/served facts.
#derive(Eq, Debug)
pub(all) struct MagpieRouteSnapshot {
  session : String
  seq : Int32?
  route : MagpieRouteDecision?
}

///|
pub extend MagpieRouteSnapshot with Eq::{not_equal, equal}

///|
pub extend MagpieRouteSnapshot with @moonbitlang/core/debug.Debug::{to_repr}

///|
#derive(Eq, Debug)
pub(all) struct MagpieRouteDecision {
  /// The model the agent named, verbatim.
  asked : String?
  /// The routing group that matched, when one did.
  group : String?
  /// The group rule that matched; its shape is the gateway's.
  rule : Json?
  /// The effort the rule's decision model picked.
  rule_pick : String?
  /// The upstream member being tried, as `provider/model`.
  model : String?
  /// The reasoning effort the member was sent at.
  effort : String?
  /// The upstream that actually served the reply, once done.
  served : String?
  done : Bool?
  status : Json?
  /// One entry per member tried; a failed try carries its fallback reason.
  tries : Array[MagpieRouteTry]?
}

///|
pub extend MagpieRouteDecision with Eq::{not_equal, equal}

///|
pub extend MagpieRouteDecision with @moonbitlang/core/debug.Debug::{to_repr}

///|
#derive(Eq, Debug)
pub(all) struct MagpieRouteTry {
  model : String?
  effort : String?
  /// Why this member was fallen back from, when it failed.
  fail : String?
}

///|
pub extend MagpieRouteTry with Eq::{not_equal, equal}

///|
pub extend MagpieRouteTry with @moonbitlang/core/debug.Debug::{to_repr}

///|
/// One subscription/plan/key quota card.
#derive(Eq, Debug)
pub(all) struct MagpieQuotaCard {
  provider : String
  name : String?
  kind : String?
  plan : String?
  /// Account attribution, as reported to the authorized caller.
  user : String?
  /// User-defined alias; unlike an email it is safe to use as a compact label.
  account_alias : String?
  /// Key plan seat name when a card stands in for a key plan.
  seat : String?
  /// Stable account/key pin (`"<provider>/<id>"`), matching `/v1/magpie/accounts`.
  pin : String?
  /// Gateway-wide last service, NOT attribution to the current session.
  last_served_at : String?
  last : Bool?
  /// Cached observations and deferrals must not be treated as live guarantees.
  as_of : String?
  read_deferred : Bool?
  read_when_asked : Bool?
  read_error : String?
  from : String?
  balance : String?
  windows : Array[MagpieQuotaWindow]?
  read_at : String?
  /// The card's own read error, when the vendor refused.
  error : String?
  until : String?
  renew : String?
  resets_count : Int32?
  resets_until : String?
  resets_each_until : Array[String]?
}

///|
pub extend MagpieQuotaCard with Eq::{not_equal, equal}

///|
pub extend MagpieQuotaCard with @moonbitlang/core/debug.Debug::{to_repr}

///|
/// One usage window: percentage-shaped (`used`/`remaining`) or
/// amount-shaped (`amount`/`limit`), with the gateway's own display string
/// when it has one.
#derive(Eq, Debug)
pub(all) struct MagpieQuotaWindow {
  name : String
  used : Double?
  remaining : Double?
  resets_at : String?
  reset_secs : Int32?
  not_read_since : String?
  /// A vendor's pool may be shared across models or accounts.
  pool : String?
  unlimited : Bool?
  display : String?
  text : Bool?
  lane : String?
  aside : Bool?
  amount : Double?
  limit : Double?
  unit : String?
  balance : Double?
  balance_text : String?
  runs_out_at : String?
  runs_out : Double?
  free : Bool?
}

///|
pub extend MagpieQuotaWindow with Eq::{not_equal, equal}

///|
pub extend MagpieQuotaWindow with @moonbitlang/core/debug.Debug::{to_repr}

///|
/// The quota card list (`GET /v1/magpie/quotas`, `?kept=1` answers from what
/// the gateway last read without asking any vendor).
#derive(Eq, Debug)
pub(all) struct MagpieQuotaSnapshot {
  cards : Array[MagpieQuotaCard]
  /// True when the answer came from the gateway's kept cache (`kept=1`).
  kept : Bool
}

///|
pub extend MagpieQuotaSnapshot with Eq::{not_equal, equal}

///|
pub extend MagpieQuotaSnapshot with @moonbitlang/core/debug.Debug::{to_repr}

///|
/// The calling gateway key's own limit status
/// (`GET /v1/magpie/limit`); a key is told its own and no other's.
#derive(Eq, Debug)
pub(all) struct MagpieKeyLimit {
  key : String?
  limited : Bool
}

///|
pub extend MagpieKeyLimit with Eq::{not_equal, equal}

///|
pub extend MagpieKeyLimit with @moonbitlang/core/debug.Debug::{to_repr}

///|
/// Usage period selector (`GET /v1/magpie/usage?period=…`).
#derive(Eq, Debug)
pub(all) enum MagpieUsagePeriod {
  Today
  Week
  Month
  All
}

///|
pub extend MagpieUsagePeriod with Eq::{not_equal, equal}

///|
pub extend MagpieUsagePeriod with @moonbitlang/core/debug.Debug::{to_repr}

///|
pub impl Show for MagpieUsagePeriod with fn to_string(self : MagpieUsagePeriod) -> String {
  match self {
    Today => "today"
    Week => "week"
    Month => "month"
    All => "all"
  }
}

///|
pub extend MagpieUsagePeriod with Show::{to_string, output}

///|
/// The usage summary: window totals, the gateway's own series, and the
/// per-session rows it reports. Dimensions the gateway does not return stay
/// `None`/empty — never fabricated.
#derive(Eq, Debug)
pub(all) struct MagpieUsageSummary {
  period : String?
  since : String?
  calls : Int32?
  errors : Int32?
  input_tokens : Int32?
  output_tokens : Int32?
  cache_read_tokens : Int32?
  cache_write_tokens : Int32?
  /// The portion of cache writes retained for one hour, when reported.
  cache_write_1h_tokens : Int32?
  reasoning_tokens : Int32?
  /// The gateway's actual reported cost (USD). Authoritative when present.
  cost : Double?
  /// Calls the gateway could not price.
  unpriced : Int32?
  session_count : Int32?
  /// Per-session rows exactly as the gateway reports them.
  sessions : Array[Json]
}

///|
pub extend MagpieUsageSummary with Eq::{not_equal, equal}

///|
pub extend MagpieUsageSummary with @moonbitlang/core/debug.Debug::{to_repr}

///|
/// One request-history row: the usage facts the gateway logged for a single
/// call. Presentation-only fields are not carried.
#derive(Eq, Debug)
pub(all) struct MagpieUsageRequestRow {
  t : String?
  agent : String?
  provider : String?
  model : String?
  /// The upstream that actually served, when the gateway names it.
  served : String?
  session : String?
  input_tokens : Int32?
  output_tokens : Int32?
  cache_read_tokens : Int32?
  cache_write_tokens : Int32?
  /// The 1h portion of writes; total writes minus this value are 5m writes.
  cache_write_1h_tokens : Int32?
  reasoning_tokens : Int32?
  /// The gateway's actual billed cost (USD), authoritative when present.
  cost : Double?
  priced : Bool?
  status : Int32?
  duration_ms : Int32?
}

///|
pub extend MagpieUsageRequestRow with Eq::{not_equal, equal}

///|
pub extend MagpieUsageRequestRow with @moonbitlang/core/debug.Debug::{to_repr}

///|
/// One page of request history (`GET /v1/magpie/usage/requests`).
#derive(Eq, Debug)
pub(all) struct MagpieUsageRequestsPage {
  rows : Array[MagpieUsageRequestRow]
  offset : Int32?
  total : Int32?
}

///|
pub extend MagpieUsageRequestsPage with Eq::{not_equal, equal}

///|
pub extend MagpieUsageRequestsPage with @moonbitlang/core/debug.Debug::{to_repr}

///|
/// What is in flight right now (`GET /v1/magpie/concurrency`). The in-flight
/// request rows are the gateway's own records, retained verbatim — their
/// shape is not documented, so nothing is projected away and nothing is
/// invented.
#derive(Eq, Debug)
pub(all) struct MagpieConcurrencySnapshot {
  requests : Array[Json]
  waiting : Int32?
  /// Claude-Code-style turns waiting on their caller's tool results.
  tools : Int32?
  /// Per limited key/account in-flight counts.
  data : Array[(String, Int32)]
}

///|
pub extend MagpieConcurrencySnapshot with Eq::{not_equal, equal}

///|
pub extend MagpieConcurrencySnapshot with @moonbitlang/core/debug.Debug::{
  to_repr,
}

///|
/// One account or key reported by `GET /v1/magpie/accounts`.
#derive(Eq, Debug)
pub(all) struct MagpieAccount {
  provider : String
  provider_name : String?
  id : String
  pin : String
  kind : String
  label : String?
  user : String?
  plan : String?
  on : Bool
  models : Array[String]?
}

///|
pub extend MagpieAccount with Eq::{not_equal, equal}

///|
pub extend MagpieAccount with @moonbitlang/core/debug.Debug::{to_repr}

///|
/// Snapshot of `GET /v1/magpie/accounts`.
#derive(Eq, Debug)
pub(all) struct MagpieAccountsSnapshot {
  accounts : Array[MagpieAccount]
}

///|
pub extend MagpieAccountsSnapshot with Eq::{not_equal, equal}

///|
pub extend MagpieAccountsSnapshot with @moonbitlang/core/debug.Debug::{to_repr}

///|
/// One nested sub-group inside a routing group plan (`GET /v1/magpie/plan`).
#derive(Eq, Debug)
pub(all) struct MagpieGroupPlanSub {
  id : String
  name : String
  routing : String
  in_group : String
}

///|
pub extend MagpieGroupPlanSub with Eq::{not_equal, equal}

///|
pub extend MagpieGroupPlanSub with @moonbitlang/core/debug.Debug::{to_repr}

///|
/// One resolved routing member inside a group plan (`GET /v1/magpie/plan`).
#derive(Eq, Debug)
pub(all) struct MagpieGroupPlanMember {
  provider : String
  name : String
  icon : String?
  preset : String?
  model : String
  fixed : String?
  kind : String
  fallback : Bool
  via : Array[String]
  n : Int32
  ready : Int32
}

///|
pub extend MagpieGroupPlanMember with Eq::{not_equal, equal}

///|
pub extend MagpieGroupPlanMember with @moonbitlang/core/debug.Debug::{to_repr}

///|
/// Routing plan for a Magpie routing group (`GET /v1/magpie/plan?model=...`).
#derive(Eq, Debug)
pub(all) struct MagpieGroupPlan {
  id : String
  ref_id : String
  name : String
  routing : String
  subs : Array[MagpieGroupPlanSub]
  members : Array[MagpieGroupPlanMember]
}

///|
pub extend MagpieGroupPlan with Eq::{not_equal, equal}

///|
pub extend MagpieGroupPlan with @moonbitlang/core/debug.Debug::{to_repr}

///|
/// One quota card resolved as backing a selected Magpie model or routing group.
#derive(Eq, Debug)
pub(all) struct MagpieResolvedQuotaCard {
  card : MagpieQuotaCard
  /// True when this card is only reached through fallback members of a group.
  fallback : Bool
  /// Matched member model specs in plan order (e.g. `"codex/gpt-5.5"`).
  members : Array[String]
}

///|
pub extend MagpieResolvedQuotaCard with Eq::{not_equal, equal}

///|
pub extend MagpieResolvedQuotaCard with @moonbitlang/core/debug.Debug::{to_repr}

///|
/// Authoritative quota resolution for a selected Magpie model or routing group.
#derive(Eq, Debug)
pub(all) struct MagpieModelQuotaResolution {
  model_id : String
  is_group : Bool
  group_name : String?
  routing : String?
  members : Array[MagpieGroupPlanMember]
  cards : Array[MagpieResolvedQuotaCard]
  kept : Bool
  note : String?
}

///|
pub extend MagpieModelQuotaResolution with Eq::{not_equal, equal}

///|
pub extend MagpieModelQuotaResolution with @moonbitlang/core/debug.Debug::{
  to_repr,
}
