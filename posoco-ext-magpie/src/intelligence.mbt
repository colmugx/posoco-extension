///|
/// intelligence.mbt — the typed gateway intelligence client.
///
/// A read-only client over Magpie's documented control and observability
/// endpoints. It never touches model execution: availability is recorded
/// per service and kept independent from the inference connection, so one
/// forbidden or missing monitoring endpoint never marks the manager
/// offline. Response shapes follow the gateway's documented behavior and
/// observed responses; fields are never invented, and diagnostics quote
/// statuses and documented codes — never bodies, credentials, or session
/// identifiers.

///|
/// Query parameters for one route poll.
#derive(Eq, Debug)
pub(all) struct MagpieRouteQuery {
  session : String
  /// Hold the answer until the route changes past this sequence number.
  after : Int32?
  /// Long-poll wait in seconds; the gateway allows up to 60.
  wait : Int32?
}

///|
pub extend MagpieRouteQuery with Eq::{not_equal, equal}

///|
pub extend MagpieRouteQuery with @moonbitlang/core/debug.Debug::{to_repr}

///|
/// Read-only, typed access to Magpie's gateway intelligence. Share the
/// manager's configuration and transport; keep no global state.
struct MagpieGatewayIntelligence {
  config : MagpieConfig
  transport : &MagpieTransport
  availability : Map[String, MagpieServiceAvailability]
}

///|
pub fn MagpieGatewayIntelligence::MagpieGatewayIntelligence(
  config~ : MagpieConfig,
  transport~ : &MagpieTransport = HttpMagpieTransport::HttpMagpieTransport(),
) -> MagpieGatewayIntelligence {
  { config, transport, availability: Map::from_array([]), }
}

///|
/// Builds an intelligence client over a manager's configuration.
pub fn MagpieGatewayIntelligence::for_manager(
  manager : MagpieManager,
) -> MagpieGatewayIntelligence {
  {
    config: manager.config,
    transport: manager.transport,
    availability: Map::from_array([]),
  }
}

///|
/// The last recorded availability of a service; `Unknown` before the first
/// probe.
pub fn MagpieGatewayIntelligence::service_availability(
  self : MagpieGatewayIntelligence,
  service~ : MagpieService,
) -> MagpieServiceAvailability {
  match self.availability.get(service.to_string()) {
    Some(state) => state
    None => Unknown
  }
}

///|
fn MagpieGatewayIntelligence::record(
  self : MagpieGatewayIntelligence,
  service~ : MagpieService,
  state~ : MagpieServiceAvailability,
) -> Unit {
  self.availability[service.to_string()] = state
}

///|
fn hex_digit(d : Int32) -> String {
  if d < 10 {
    "\{d}"
  } else {
    ["A", "B", "C", "D", "E", "F"][d - 10]
  }
}

///|
/// Percent-encodes one query value: UTF-8 bytes, uppercase hex. Unreserved
/// characters pass through; everything else is escaped, so session ids and
/// filter values stay inert.
fn query_encode(value : String) -> String {
  let keep = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
  let out = StringBuilder()
  fn write_byte(byte : Int32) -> Unit {
    out.write_string("%\{hex_digit((byte >> 4) & 0xF)}\{hex_digit(byte & 0xF)}")
  }

  fn write_utf8(cp : Int32) -> Unit {
    if cp < 0x80 {
      write_byte(cp)
    } else if cp < 0x800 {
      write_byte(0xC0 | (cp >> 6))
      write_byte(0x80 | (cp & 0x3F))
    } else if cp < 0x10000 {
      write_byte(0xE0 | (cp >> 12))
      write_byte(0x80 | ((cp >> 6) & 0x3F))
      write_byte(0x80 | (cp & 0x3F))
    } else {
      write_byte(0xF0 | (cp >> 18))
      write_byte(0x80 | ((cp >> 12) & 0x3F))
      write_byte(0x80 | ((cp >> 6) & 0x3F))
      write_byte(0x80 | (cp & 0x3F))
    }
  }

  for ch in value {
    let text = ch.to_string()
    if keep.contains(text) {
      out.write_string(text)
    } else {
      write_utf8(ch.to_int())
    }
  }
  out.to_string()
}

///|
/// Assembles `path?query` from ordered pairs, skipping empty values.
fn build_query(path : String, pairs : Array[(String, String)]) -> String {
  let parts : Array[String] = []
  for pair in pairs {
    let (key, value) = pair
    if value != "" {
      parts.push("\{key}=\{query_encode(value)}")
    }
  }
  if parts.is_empty() {
    path
  } else {
    path + "?" + parts.join("&")
  }
}

///|
/// One intelligence GET: sends the configured credential, classifies the
/// status into the service-availability model, records it, and raises the
/// matching Posoco error on anything but success. 200 returns the body.
async fn MagpieGatewayIntelligence::fetch(
  self : MagpieGatewayIntelligence,
  service~ : MagpieService,
  path~ : String,
) -> String raise @posoco.ModelError {
  let token = match effective_token(self.config) {
    Some(token) => token
    None => {
      self.record(service~, state=Forbidden)
      raise @posoco.ModelError::RequestBuild(
        "magpie intelligence request build failure (stage=\{service}): remote gateway requires an explicitly configured credential",
      )
    }
  }
  let headers = gateway_headers_for_config(self.config, token)
  let (code, body) = self.transport.get(gateway_url(self.config, path), headers) catch {
    error => {
      self.record(service~, state=TemporarilyUnavailable)
      raise @posoco.ModelError::Transport(
        "magpie intelligence transport failure (stage=\{service}): \{error.to_string()}",
      )
    }
  }
  if is_http_success(code) {
    self.record(service~, state=Accessible)
    return body
  }
  // The documented denial shape is {"code":"gateway_key_held"}; the code is
  // quoted, the body never is.
  let held = body.contains("gateway_key_held")
  let state = if code == 401 || code == 403 {
    Forbidden
  } else if code == 404 {
    NotSupported
  } else {
    TemporarilyUnavailable
  }
  self.record(service~, state~)
  let reason = if code == 401 {
    "unauthenticated"
  } else if code == 403 {
    if held {
      "forbidden (gateway_key_held)"
    } else {
      "forbidden"
    }
  } else if code == 404 {
    "not supported by this gateway version"
  } else if code == 429 {
    "rate limited"
  } else {
    "gateway error"
  }
  raise @posoco.ModelError::Transport(
    "magpie intelligence failure (stage=\{service}, status=\{code}, \{reason})",
  )
}

///|
/// Strict field decoders. Known fields with wrong shapes are malformed;
/// unknown fields are ignored, and optional fields stay optional.
fn intel_error(stage : String, category : String) -> @posoco.ModelError {
  @posoco.ModelError::ResponseParse(
    "magpie intelligence parse failure (stage=\{stage}, category=\{category})",
  )
}

///|
fn intel_object(
  body : String,
  stage : String,
) -> Map[String, Json] raise @posoco.ModelError {
  let value = @json.parse(body) catch {
    _ => raise intel_error(stage, "invalid_json")
  }
  guard value is Json::Object(fields) else {
    raise intel_error(stage, "not_object")
  }
  fields
}

///|
fn intel_str(
  fields : Map[String, Json],
  key : String,
  stage : String,
) -> String? raise @posoco.ModelError {
  match fields.get(key) {
    None => None
    Some(Json::Null) => None
    Some(Json::String(text)) => Some(text)
    Some(_) => raise intel_error("\{stage}.\{key}", "wrong_type")
  }
}

///|
fn intel_int(
  fields : Map[String, Json],
  key : String,
  stage : String,
) -> Int32? raise @posoco.ModelError {
  match fields.get(key) {
    None => None
    Some(Json::Null) => None
    Some(Json::Number(value, ..)) if value >= 0.0 &&
      value <= 2147483647.0 &&
      value == value.floor() => Some(value.to_int())
    Some(Json::Number(_, ..)) =>
      raise intel_error("\{stage}.\{key}", "out_of_range_or_fractional")
    Some(_) => raise intel_error("\{stage}.\{key}", "wrong_type")
  }
}

///|
fn intel_double(
  fields : Map[String, Json],
  key : String,
  stage : String,
) -> Double? raise @posoco.ModelError {
  match fields.get(key) {
    None => None
    Some(Json::Null) => None
    Some(Json::Number(value, ..)) => Some(value)
    Some(_) => raise intel_error("\{stage}.\{key}", "wrong_type")
  }
}

///|
fn intel_bool(
  fields : Map[String, Json],
  key : String,
  stage : String,
) -> Bool? raise @posoco.ModelError {
  match fields.get(key) {
    None => None
    Some(Json::Null) => None
    Some(Json::True) => Some(true)
    Some(Json::False) => Some(false)
    Some(_) => raise intel_error("\{stage}.\{key}", "wrong_type")
  }
}

///|
/// The session's latest routing state.
pub async fn MagpieGatewayIntelligence::route_snapshot(
  self : MagpieGatewayIntelligence,
  query~ : MagpieRouteQuery,
) -> MagpieRouteSnapshot raise @posoco.ModelError {
  if query.session == "" ||
    (query.after is Some(n) && n < 0) ||
    (query.wait is Some(seconds) && (seconds < 0 || seconds > 60)) {
    raise @posoco.ModelError::RequestBuild(
      "magpie intelligence request build failure (stage=route): wait is limited to 60 seconds",
    )
  }
  let pairs : Array[(String, String)] = [("session", query.session)]
  match query.after {
    Some(after) => pairs.push(("after", after.to_string()))
    None => ()
  }
  match query.wait {
    Some(seconds) => pairs.push(("wait", seconds.to_string()))
    None => ()
  }
  let body = self.fetch(
    service=Route,
    path=build_query("/v1/magpie/route", pairs),
  )
  let fields = intel_object(body, "route")
  let route = match fields.get("route") {
    Some(Json::Null) | None => None
    Some(Json::Object(route_fields)) => {
      let tries : Array[MagpieRouteTry]? = match route_fields.get("tries") {
        None => None
        Some(Json::Array(rows)) => {
          let typed : Array[MagpieRouteTry] = []
          for row in rows {
            guard row is Json::Object(row_fields) else {
              raise intel_error("route.tries", "wrong_type")
            }
            typed.push({
              model: intel_str(row_fields, "model", "route.tries") catch {
                _ => raise intel_error("route.tries.model", "wrong_type")
              },
              effort: intel_str(row_fields, "effort", "route.tries") catch {
                _ => raise intel_error("route.tries.effort", "wrong_type")
              },
              fail: intel_str(row_fields, "fail", "route.tries") catch {
                _ => raise intel_error("route.tries.fail", "wrong_type")
              },
            })
          }
          Some(typed)
        }
        Some(_) => raise intel_error("route.tries", "wrong_type")
      }
      let rule_pick = match route_fields.get("rule") {
        Some(Json::Object(rule_fields)) =>
          match rule_fields.get("pick") {
            Some(Json::String(pick)) => Some(pick)
            _ => None
          }
        _ => None
      }
      Some({
        asked: intel_str(route_fields, "asked", "route") catch {
          _ => raise intel_error("route.asked", "wrong_type")
        },
        group: intel_str(route_fields, "group", "route") catch {
          _ => raise intel_error("route.group", "wrong_type")
        },
        rule: route_fields.get("rule"),
        rule_pick,
        model: intel_str(route_fields, "model", "route") catch {
          _ => raise intel_error("route.model", "wrong_type")
        },
        effort: intel_str(route_fields, "effort", "route") catch {
          _ => raise intel_error("route.effort", "wrong_type")
        },
        served: intel_str(route_fields, "served", "route") catch {
          _ => raise intel_error("route.served", "wrong_type")
        },
        done: intel_bool(route_fields, "done", "route") catch {
          _ => raise intel_error("route.done", "wrong_type")
        },
        status: route_fields.get("status"),
        tries,
      })
    }
    Some(_) => raise intel_error("route", "wrong_type")
  }
  {
    session: match fields.get("session") {
      Some(Json::String(session)) => session
      _ => query.session
    },
    seq: intel_int(fields, "seq", "route") catch {
      _ => raise intel_error("route.seq", "wrong_type")
    },
    route,
  }
}

///|
/// Decodes one quota card.
fn intel_quota_card(item : Json) -> MagpieQuotaCard raise @posoco.ModelError {
  guard item is Json::Object(fields) else {
    raise intel_error("quotas.card", "not_object")
  }
  let provider = match fields.get("provider") {
    Some(Json::String(provider)) => provider
    _ => raise intel_error("quotas.card.provider", "missing_or_wrong_type")
  }
  let windows : Array[MagpieQuotaWindow]? = match fields.get("windows") {
    None => None
    Some(Json::Array(rows)) => {
      let typed : Array[MagpieQuotaWindow] = []
      for row in rows {
        guard row is Json::Object(window) else {
          raise intel_error("quotas.window", "not_object")
        }
        let name = match window.get("name") {
          Some(Json::String(name)) => name
          _ => raise intel_error("quotas.window.name", "missing_or_wrong_type")
        }
        typed.push({
          name,
          pool: intel_str(window, "pool", "quotas.window") catch {
            _ => raise intel_error("quotas.window.pool", "wrong_type")
          },
          unlimited: intel_bool(window, "unlimited", "quotas.window") catch {
            _ => raise intel_error("quotas.window.unlimited", "wrong_type")
          },
          used: intel_double(window, "used", "quotas.window") catch {
            _ => raise intel_error("quotas.window.used", "wrong_type")
          },
          remaining: intel_double(window, "remaining", "quotas.window") catch {
            _ => raise intel_error("quotas.window.remaining", "wrong_type")
          },
          resets_at: intel_str(window, "resetsAt", "quotas.window") catch {
            _ => raise intel_error("quotas.window.resetsAt", "wrong_type")
          },
          reset_secs: intel_int(window, "resetSecs", "quotas.window") catch {
            _ => raise intel_error("quotas.window.resetSecs", "wrong_type")
          },
          not_read_since: intel_str(window, "notReadSince", "quotas.window") catch {
            _ => raise intel_error("quotas.window.notReadSince", "wrong_type")
          },
          display: intel_str(window, "display", "quotas.window") catch {
            _ => raise intel_error("quotas.window.display", "wrong_type")
          },
          text: intel_bool(window, "text", "quotas.window") catch {
            _ => raise intel_error("quotas.window.text", "wrong_type")
          },
          lane: intel_str(window, "lane", "quotas.window") catch {
            _ => raise intel_error("quotas.window.lane", "wrong_type")
          },
          aside: intel_bool(window, "aside", "quotas.window") catch {
            _ => raise intel_error("quotas.window.aside", "wrong_type")
          },
          amount: intel_double(window, "amount", "quotas.window") catch {
            _ => raise intel_error("quotas.window.amount", "wrong_type")
          },
          limit: intel_double(window, "limit", "quotas.window") catch {
            _ => raise intel_error("quotas.window.limit", "wrong_type")
          },
          unit: intel_str(window, "unit", "quotas.window") catch {
            _ => raise intel_error("quotas.window.unit", "wrong_type")
          },
          balance: intel_double(window, "balance", "quotas.window") catch {
            _ => raise intel_error("quotas.window.balance", "wrong_type")
          },
          balance_text: intel_str(window, "balanceText", "quotas.window") catch {
            _ => raise intel_error("quotas.window.balanceText", "wrong_type")
          },
          runs_out_at: intel_str(window, "runsOutAt", "quotas.window") catch {
            _ => raise intel_error("quotas.window.runsOutAt", "wrong_type")
          },
          runs_out: intel_double(window, "runsOut", "quotas.window") catch {
            _ => raise intel_error("quotas.window.runsOut", "wrong_type")
          },
          free: intel_bool(window, "free", "quotas.window") catch {
            _ => raise intel_error("quotas.window.free", "wrong_type")
          },
        })
      }
      Some(typed)
    }
    Some(_) => raise intel_error("quotas.windows", "wrong_type")
  }
  let resets_each : Array[String]? = match fields.get("resets") {
    Some(Json::Object(resets)) =>
      match resets.get("each") {
        Some(Json::Array(each)) => {
          let untils : Array[String] = []
          for entry in each {
            guard entry is Json::Object(entry_fields) else {
              raise intel_error("quotas.resets.each", "not_object")
            }
            match entry_fields.get("until") {
              Some(Json::String(until)) => untils.push(until)
              _ => ()
            }
          }
          Some(untils)
        }
        _ => None
      }
    _ => None
  }
  {
    provider,
    name: intel_str(fields, "name", "quotas.card") catch {
      _ => raise intel_error("quotas.card.name", "wrong_type")
    },
    kind: intel_str(fields, "kind", "quotas.card") catch {
      _ => raise intel_error("quotas.card.kind", "wrong_type")
    },
    plan: intel_str(fields, "plan", "quotas.card") catch {
      _ => raise intel_error("quotas.card.plan", "wrong_type")
    },
    user: intel_str(fields, "user", "quotas.card") catch {
      _ => raise intel_error("quotas.card.user", "wrong_type")
    },
    account_alias: intel_str(fields, "alias", "quotas.card") catch {
      _ => raise intel_error("quotas.card.alias", "wrong_type")
    },
    seat: intel_str(fields, "seat", "quotas.card") catch {
      _ => raise intel_error("quotas.card.seat", "wrong_type")
    },
    pin: intel_str(fields, "pin", "quotas.card") catch {
      _ => raise intel_error("quotas.card.pin", "wrong_type")
    },
    last_served_at: intel_str(fields, "lastServedAt", "quotas.card") catch {
      _ => raise intel_error("quotas.card.lastServedAt", "wrong_type")
    },
    last: intel_bool(fields, "last", "quotas.card") catch {
      _ => raise intel_error("quotas.card.last", "wrong_type")
    },
    as_of: intel_str(fields, "asOf", "quotas.card") catch {
      _ => raise intel_error("quotas.card.asOf", "wrong_type")
    },
    read_deferred: intel_bool(fields, "readDeferred", "quotas.card") catch {
      _ => raise intel_error("quotas.card.readDeferred", "wrong_type")
    },
    read_when_asked: intel_bool(fields, "readWhenAsked", "quotas.card") catch {
      _ => raise intel_error("quotas.card.readWhenAsked", "wrong_type")
    },
    read_error: intel_str(fields, "readError", "quotas.card") catch {
      _ => raise intel_error("quotas.card.readError", "wrong_type")
    },
    from: intel_str(fields, "from", "quotas.card") catch {
      _ => raise intel_error("quotas.card.from", "wrong_type")
    },
    balance: intel_str(fields, "balance", "quotas.card") catch {
      _ => raise intel_error("quotas.card.balance", "wrong_type")
    },
    windows,
    read_at: intel_str(fields, "readAt", "quotas.card") catch {
      _ => raise intel_error("quotas.card.readAt", "wrong_type")
    },
    error: intel_str(fields, "error", "quotas.card") catch {
      _ => raise intel_error("quotas.card.error", "wrong_type")
    },
    until: intel_str(fields, "until", "quotas.card") catch {
      _ => raise intel_error("quotas.card.until", "wrong_type")
    },
    renew: intel_str(fields, "renew", "quotas.card") catch {
      _ => raise intel_error("quotas.card.renew", "wrong_type")
    },
    resets_count: match fields.get("resets") {
      Some(Json::Object(resets)) =>
        intel_int(resets, "count", "quotas.resets") catch {
          _ => raise intel_error("quotas.resets.count", "wrong_type")
        }
      _ => None
    },
    resets_until: match fields.get("resets") {
      Some(Json::Object(resets)) =>
        intel_str(resets, "until", "quotas.resets") catch {
          _ => raise intel_error("quotas.resets.until", "wrong_type")
        }
      _ => None
    },
    resets_each_until: resets_each,
  }
}

///|
fn intel_quota_list(
  body : String,
  stage : String,
) -> Array[MagpieQuotaCard] raise @posoco.ModelError {
  let fields = intel_object(body, stage)
  guard fields.get("data") is Some(Json::Array(items)) else {
    raise intel_error("\{stage}.data", "missing_or_wrong_type")
  }
  let cards : Array[MagpieQuotaCard] = []
  for item in items {
    cards.push(intel_quota_card(item))
  }
  cards
}

///|
/// The quota card list. `kept=1` answers from what the gateway last read,
/// asking no vendor; the snapshot marks it.
pub async fn MagpieGatewayIntelligence::quota_snapshot(
  self : MagpieGatewayIntelligence,
  kept~ : Bool = false,
) -> MagpieQuotaSnapshot raise @posoco.ModelError {
  let path = if kept { "/v1/magpie/quotas?kept=1" } else { "/v1/magpie/quotas" }
  let body = self.fetch(service=Quotas, path~)
  { cards: intel_quota_list(body, "quotas"), kept, }
}

///|
/// Asks the gateway to re-read one vendor's quota card and answers with the
/// refreshed list. Officially rate-limited by the gateway itself (at most
/// once per 30 seconds per card).
pub async fn MagpieGatewayIntelligence::refresh_quota_cards(
  self : MagpieGatewayIntelligence,
) -> MagpieQuotaSnapshot raise @posoco.ModelError {
  let token = match effective_token(self.config) {
    Some(token) => token
    None =>
      raise @posoco.ModelError::RequestBuild(
        "magpie intelligence request build failure (stage=quotas.refresh): remote gateway requires an explicitly configured credential",
      )
  }
  let headers = gateway_headers_for_config(self.config, token)
  headers["Content-Type"] = "application/json"
  let (code, body) = self.transport.post(
    gateway_url(self.config, "/v1/magpie/quotas/refresh"),
    headers~,
    body="{}",
  ) catch {
    error =>
      raise @posoco.ModelError::Transport(
        "magpie intelligence transport failure (stage=quotas.refresh): \{error.to_string()}",
      )
  }
  if !is_http_success(code) {
    self.record(service=Quotas, state=TemporarilyUnavailable)
    raise @posoco.ModelError::Transport(
      "magpie intelligence failure (stage=quotas.refresh, status=\{code})",
    )
  }
  self.record(service=Quotas, state=Accessible)
  { cards: intel_quota_list(body, "quotas.refresh"), kept: false, }
}

///|
/// The calling gateway key's own limit status.
pub async fn MagpieGatewayIntelligence::key_limit(
  self : MagpieGatewayIntelligence,
) -> MagpieKeyLimit raise @posoco.ModelError {
  let body = self.fetch(service=Limit, path="/v1/magpie/limit")
  let fields = intel_object(body, "limit")
  let limited = intel_bool(fields, "limited", "limit") catch {
    _ => raise intel_error("limit.limited", "wrong_type")
  }
  if limited is None {
    raise intel_error("limit.limited", "missing")
  }
  {
    key: intel_str(fields, "key", "limit") catch {
      _ => raise intel_error("limit.key", "wrong_type")
    },
    limited: limited.unwrap_or(false),
  }
}

///|
/// Decodes the usage summary's numeric core and session rows.
fn intel_usage_summary(
  body : String,
) -> MagpieUsageSummary raise @posoco.ModelError {
  let fields = intel_object(body, "usage")
  let sessions : Array[Json] = match fields.get("sessions") {
    Some(Json::Array(rows)) => rows
    None => []
    Some(_) => raise intel_error("usage.sessions", "wrong_type")
  }
  {
    period: intel_str(fields, "period", "usage") catch {
      _ => raise intel_error("usage.period", "wrong_type")
    },
    since: intel_str(fields, "since", "usage") catch {
      _ => raise intel_error("usage.since", "wrong_type")
    },
    calls: intel_int(fields, "calls", "usage") catch {
      _ => raise intel_error("usage.calls", "wrong_type")
    },
    errors: intel_int(fields, "errors", "usage") catch {
      _ => raise intel_error("usage.errors", "wrong_type")
    },
    input_tokens: intel_int(fields, "input", "usage") catch {
      _ => raise intel_error("usage.input", "wrong_type")
    },
    output_tokens: intel_int(fields, "output", "usage") catch {
      _ => raise intel_error("usage.output", "wrong_type")
    },
    cache_read_tokens: intel_int(fields, "cache_read", "usage") catch {
      _ => raise intel_error("usage.cache_read", "wrong_type")
    },
    cache_write_tokens: intel_int(fields, "cache_write", "usage") catch {
      _ => raise intel_error("usage.cache_write", "wrong_type")
    },
    cache_write_1h_tokens: intel_int(fields, "cache_write_1h", "usage") catch {
      _ => raise intel_error("usage.cache_write_1h", "wrong_type")
    },
    reasoning_tokens: intel_int(fields, "reasoning", "usage") catch {
      _ => raise intel_error("usage.reasoning", "wrong_type")
    },
    cost: intel_double(fields, "cost", "usage") catch {
      _ => raise intel_error("usage.cost", "wrong_type")
    },
    unpriced: intel_int(fields, "unpriced", "usage") catch {
      _ => raise intel_error("usage.unpriced", "wrong_type")
    },
    session_count: intel_int(fields, "sessionCount", "usage") catch {
      _ => raise intel_error("usage.sessionCount", "wrong_type")
    },
    sessions,
  }
}

///|
/// The usage summary for a period.
pub async fn MagpieGatewayIntelligence::usage_summary(
  self : MagpieGatewayIntelligence,
  period~ : MagpieUsagePeriod = Today,
) -> MagpieUsageSummary raise @posoco.ModelError {
  let body = self.fetch(
    service=Usage,
    path=build_query("/v1/magpie/usage", [("period", period.to_string())]),
  )
  intel_usage_summary(body)
}

///|
/// Decodes one request-history row.
fn intel_usage_row(
  item : Json,
) -> MagpieUsageRequestRow raise @posoco.ModelError {
  guard item is Json::Object(fields) else {
    raise intel_error("usage.requests.row", "not_object")
  }
  {
    t: intel_str(fields, "t", "usage.requests") catch {
      _ => raise intel_error("usage.requests.t", "wrong_type")
    },
    agent: intel_str(fields, "agent", "usage.requests") catch {
      _ => raise intel_error("usage.requests.agent", "wrong_type")
    },
    provider: intel_str(fields, "provider", "usage.requests") catch {
      _ => raise intel_error("usage.requests.provider", "wrong_type")
    },
    model: intel_str(fields, "model", "usage.requests") catch {
      _ => raise intel_error("usage.requests.model", "wrong_type")
    },
    served: intel_str(fields, "served", "usage.requests") catch {
      _ => raise intel_error("usage.requests.served", "wrong_type")
    },
    session: intel_str(fields, "session", "usage.requests") catch {
      _ => raise intel_error("usage.requests.session", "wrong_type")
    },
    input_tokens: intel_int(fields, "in", "usage.requests") catch {
      _ => raise intel_error("usage.requests.in", "wrong_type")
    },
    output_tokens: intel_int(fields, "out", "usage.requests") catch {
      _ => raise intel_error("usage.requests.out", "wrong_type")
    },
    cache_read_tokens: intel_int(fields, "cache_read", "usage.requests") catch {
      _ => raise intel_error("usage.requests.cache_read", "wrong_type")
    },
    cache_write_tokens: intel_int(fields, "cache_write", "usage.requests") catch {
      _ => raise intel_error("usage.requests.cache_write", "wrong_type")
    },
    cache_write_1h_tokens: intel_int(fields, "cache_write_1h", "usage.requests") catch {
      _ => raise intel_error("usage.requests.cache_write_1h", "wrong_type")
    },
    reasoning_tokens: intel_int(fields, "reasoning", "usage.requests") catch {
      _ => raise intel_error("usage.requests.reasoning", "wrong_type")
    },
    cost: intel_double(fields, "cost", "usage.requests") catch {
      _ => raise intel_error("usage.requests.cost", "wrong_type")
    },
    priced: intel_bool(fields, "priced", "usage.requests") catch {
      _ => raise intel_error("usage.requests.priced", "wrong_type")
    },
    status: intel_int(fields, "status", "usage.requests") catch {
      _ => raise intel_error("usage.requests.status", "wrong_type")
    },
    duration_ms: intel_int(fields, "ms", "usage.requests") catch {
      _ => raise intel_error("usage.requests.ms", "wrong_type")
    },
  }
}

///|
/// One page of request history. `limit` follows the gateway's own ceiling
/// (500); `offset` pages forward from 0.
pub async fn MagpieGatewayIntelligence::usage_requests(
  self : MagpieGatewayIntelligence,
  offset~ : Int32 = 0,
  limit~ : Int32 = 100,
  period~ : MagpieUsagePeriod? = Some(Today),
) -> MagpieUsageRequestsPage raise @posoco.ModelError {
  if limit < 1 || limit > 500 || offset < 0 {
    raise @posoco.ModelError::RequestBuild(
      "magpie intelligence request build failure (stage=usage.requests): limit is limited to 500",
    )
  }
  let pairs : Array[(String, String)] = [
    ("offset", offset.to_string()),
    ("limit", limit.to_string()),
  ]
  match period {
    Some(period) => pairs.push(("period", period.to_string()))
    None => ()
  }
  let body = self.fetch(
    service=UsageRequests,
    path=build_query("/v1/magpie/usage/requests", pairs),
  )
  let fields = intel_object(body, "usage.requests")
  let rows : Array[MagpieUsageRequestRow] = match fields.get("rows") {
    Some(Json::Array(items)) => {
      let typed : Array[MagpieUsageRequestRow] = []
      for item in items {
        typed.push(intel_usage_row(item))
      }
      typed
    }
    None => []
    Some(_) => raise intel_error("usage.requests.rows", "wrong_type")
  }
  {
    rows,
    offset: intel_int(fields, "offset", "usage.requests") catch {
      _ => raise intel_error("usage.requests.offset", "wrong_type")
    },
    total: intel_int(fields, "total", "usage.requests") catch {
      _ => raise intel_error("usage.requests.total", "wrong_type")
    },
  }
}

///|
/// What is in flight right now.
pub async fn MagpieGatewayIntelligence::concurrency_snapshot(
  self : MagpieGatewayIntelligence,
) -> MagpieConcurrencySnapshot raise @posoco.ModelError {
  let body = self.fetch(service=Concurrency, path="/v1/magpie/concurrency")
  let fields = intel_object(body, "concurrency")
  let requests : Array[Json] = match fields.get("requests") {
    Some(Json::Array(rows)) => rows
    None => []
    Some(_) => raise intel_error("concurrency.requests", "wrong_type")
  }
  let data : Array[(String, Int32)] = match fields.get("data") {
    Some(Json::Object(map)) => {
      let pairs : Array[(String, Int32)] = []
      for key, value in map {
        match value {
          Json::Number(count, ..) => pairs.push((key, count.to_int()))
          _ => ()
        }
      }
      pairs.sort_by(fn(a, b) { a.0.compare(b.0) })
      pairs
    }
    None => []
    Some(_) => raise intel_error("concurrency.data", "wrong_type")
  }
  {
    requests,
    waiting: intel_int(fields, "waiting", "concurrency") catch {
      _ => raise intel_error("concurrency.waiting", "wrong_type")
    },
    tools: intel_int(fields, "tools", "concurrency") catch {
      _ => raise intel_error("concurrency.tools", "wrong_type")
    },
    data,
  }
}

///|
/// Protocol-local cache economics through the messages kit: the caller
/// supplies the rate card, the row supplies the native numbers, and the
/// kit computes the economics. `None` when the row reports no cache
/// activity at all.
pub fn MagpieUsageRequestRow::cache_economics(
  self : MagpieUsageRequestRow,
  rates~ : @messages.MessagesCacheRates,
) -> @messages.MessagesCacheEconomics? raise @posoco.ModelError {
  guard self.cache_read_tokens is Some(_) || self.cache_write_tokens is Some(_) else {
    return None
  }
  // Magpie's cache_write is the total number of created cache tokens.
  // cache_write_1h is the 1h subset, not additional tokens. Without a
  // 1h breakdown, the TTL distribution is unknown and no exact write
  // pricing may be inferred from the aggregate.
  let creation : @messages.MessagesCacheCreation = match
    (self.cache_write_tokens, self.cache_write_1h_tokens) {
    (Some(total), Some(hour)) if hour >= 0 && total >= hour =>
      {
        ephemeral_5m_input_tokens: Some(total - hour),
        ephemeral_1h_input_tokens: Some(hour),
      }
    (Some(_), Some(_)) =>
      raise @posoco.ModelError::ResponseParse(
        "magpie cache accounting invalid (stage=economics, category=one_hour_exceeds_total)",
      )
    _ => { ephemeral_5m_input_tokens: None, ephemeral_1h_input_tokens: None, }
  }
  let usage = @messages.MessagesUsage::{
    input_tokens: self.input_tokens.unwrap_or(0),
    output_tokens: self.output_tokens.unwrap_or(0),
    cache_read_input_tokens: self.cache_read_tokens,
    cache_creation_input_tokens: self.cache_write_tokens,
  }
  Some(@messages.analyze_messages_cache_economics(usage, creation, rates))
}

///|
fn intel_string_array(
  fields : Map[String, Json],
  key : String,
  stage : String,
) -> Array[String]? raise @posoco.ModelError {
  match fields.get(key) {
    None => None
    Some(Json::Null) => None
    Some(Json::Array(items)) => {
      let out : Array[String] = []
      for item in items {
        guard item is Json::String(text) else {
          raise intel_error("\{stage}.\{key}", "wrong_type")
        }
        out.push(text)
      }
      Some(out)
    }
    Some(_) => raise intel_error("\{stage}.\{key}", "wrong_type")
  }
}

///|
/// Decodes one account/key row from `GET /v1/magpie/accounts`.
fn intel_account(item : Json) -> MagpieAccount raise @posoco.ModelError {
  guard item is Json::Object(fields) else {
    raise intel_error("accounts.item", "not_object")
  }
  let provider = match fields.get("provider") {
    Some(Json::String(v)) => v
    _ => raise intel_error("accounts.item.provider", "missing_or_wrong_type")
  }
  let id = match fields.get("id") {
    Some(Json::String(v)) => v
    _ => raise intel_error("accounts.item.id", "missing_or_wrong_type")
  }
  let pin = match fields.get("pin") {
    Some(Json::String(v)) => v
    _ => raise intel_error("accounts.item.pin", "missing_or_wrong_type")
  }
  let kind = match fields.get("kind") {
    Some(Json::String(v)) => v
    _ => raise intel_error("accounts.item.kind", "missing_or_wrong_type")
  }
  let on = match
    (intel_bool(fields, "on", "accounts.item") catch {
      _ => raise intel_error("accounts.item.on", "wrong_type")
    }) {
    Some(flag) => flag
    None => raise intel_error("accounts.item.on", "missing")
  }
  let models : Array[String]? = match fields.get("models") {
    None | Some(Json::Null) => None
    Some(Json::Array(items)) => {
      let ids : Array[String] = []
      for m in items {
        match m {
          Json::String(s) => ids.push(s)
          Json::Object(obj) =>
            match obj.get("id") {
              Some(Json::String(s)) => ids.push(s)
              _ => raise intel_error("accounts.item.models", "wrong_type")
            }
          _ => raise intel_error("accounts.item.models", "wrong_type")
        }
      }
      Some(ids)
    }
    Some(_) => raise intel_error("accounts.item.models", "wrong_type")
  }
  {
    provider,
    provider_name: intel_str(fields, "providerName", "accounts.item") catch {
      _ => raise intel_error("accounts.item.providerName", "wrong_type")
    },
    id,
    pin,
    kind,
    label: intel_str(fields, "label", "accounts.item") catch {
      _ => raise intel_error("accounts.item.label", "wrong_type")
    },
    user: intel_str(fields, "user", "accounts.item") catch {
      _ => raise intel_error("accounts.item.user", "wrong_type")
    },
    plan: intel_str(fields, "plan", "accounts.item") catch {
      _ => raise intel_error("accounts.item.plan", "wrong_type")
    },
    on,
    models,
  }
}

///|
/// Accounts and keys configured in Magpie (`GET /v1/magpie/accounts`), with
/// optional `?models=1` so clients can map a model to its serving account pins.
pub async fn MagpieGatewayIntelligence::accounts_snapshot(
  self : MagpieGatewayIntelligence,
  with_models~ : Bool = true,
  provider~ : String? = None,
) -> MagpieAccountsSnapshot raise @posoco.ModelError {
  let pairs : Array[(String, String)] = []
  if with_models {
    pairs.push(("models", "1"))
  }
  match provider {
    Some(p) if !p.trim().is_empty() =>
      pairs.push(("provider", p.trim().to_owned()))
    _ => ()
  }
  let body = self.fetch(
    service=Accounts,
    path=build_query("/v1/magpie/accounts", pairs),
  )
  let fields = intel_object(body, "accounts")
  guard fields.get("data") is Some(Json::Array(items)) else {
    raise intel_error("accounts.data", "missing_or_wrong_type")
  }
  let accounts : Array[MagpieAccount] = []
  for item in items {
    accounts.push(intel_account(item))
  }
  { accounts, }
}

///|
/// Routing plan for one routing group (`GET /v1/magpie/plan?model=<group>`).
/// Returns the group's flattened members in routing order, with `fallback`,
/// `via`, total (`n`), and currently ready (`ready`) counts.
pub async fn MagpieGatewayIntelligence::group_plan(
  self : MagpieGatewayIntelligence,
  model~ : String,
) -> MagpieGroupPlan raise @posoco.ModelError {
  let trimmed = model.trim().to_owned()
  if trimmed.is_empty() {
    raise @posoco.ModelError::RequestBuild(
      "magpie intelligence request build failure (stage=plan): model must be non-empty",
    )
  }
  let body = self.fetch(
    service=Plan,
    path=build_query("/v1/magpie/plan", [("model", trimmed)]),
  )
  let fields = intel_object(body, "plan")
  let id = match fields.get("id") {
    Some(Json::String(v)) => v
    _ => raise intel_error("plan.id", "missing_or_wrong_type")
  }
  let name = match fields.get("name") {
    Some(Json::String(v)) => v
    _ => raise intel_error("plan.name", "missing_or_wrong_type")
  }
  let routing = match fields.get("routing") {
    Some(Json::String(v)) => v
    _ => ""
  }
  let ref_id = match fields.get("ref") {
    Some(Json::String(v)) if !v.is_empty() => v
    _ => "group/" + id
  }
  let subs : Array[MagpieGroupPlanSub] = match fields.get("subs") {
    None | Some(Json::Null) => []
    Some(Json::Array(items)) => {
      let out : Array[MagpieGroupPlanSub] = []
      for item in items {
        guard item is Json::Object(sf) else {
          raise intel_error("plan.subs", "not_object")
        }
        out.push({
          id: intel_str(sf, "id", "plan.subs").unwrap_or(""),
          name: intel_str(sf, "name", "plan.subs").unwrap_or(""),
          routing: intel_str(sf, "routing", "plan.subs").unwrap_or(""),
          in_group: intel_str(sf, "in", "plan.subs").unwrap_or(""),
        })
      }
      out
    }
    Some(_) => raise intel_error("plan.subs", "wrong_type")
  }
  guard fields.get("members") is Some(Json::Array(member_items)) else {
    raise intel_error("plan.members", "missing_or_wrong_type")
  }
  let members : Array[MagpieGroupPlanMember] = []
  for item in member_items {
    guard item is Json::Object(mf) else {
      raise intel_error("plan.members", "not_object")
    }
    let m_provider = match mf.get("provider") {
      Some(Json::String(v)) => v
      _ => raise intel_error("plan.members.provider", "missing_or_wrong_type")
    }
    let m_model = match mf.get("model") {
      Some(Json::String(v)) => v
      _ => raise intel_error("plan.members.model", "missing_or_wrong_type")
    }
    members.push({
      provider: m_provider,
      name: intel_str(mf, "name", "plan.members").unwrap_or(m_provider),
      icon: intel_str(mf, "icon", "plan.members"),
      preset: intel_str(mf, "preset", "plan.members"),
      model: m_model,
      fixed: intel_str(mf, "fixed", "plan.members"),
      kind: intel_str(mf, "kind", "plan.members").unwrap_or("provider"),
      fallback: intel_bool(mf, "fallback", "plan.members").unwrap_or(false),
      via: intel_string_array(mf, "via", "plan.members").unwrap_or([]),
      n: intel_int(mf, "n", "plan.members").unwrap_or(0),
      ready: intel_int(mf, "ready", "plan.members").unwrap_or(0),
    })
  }
  { id, ref_id, name, routing, subs, members, }
}

///|
/// Windows on `card` that actually stop the account when exhausted, following
/// Magpie's `stopping()` semantics: ignore `text: true` rows and `aside: true`
/// sub-windows (unless the window names a shared `pool`) whenever at least one
/// stopping window reports a share or limit; fall back to all non-text windows
/// otherwise.
pub fn stopping_windows(card : MagpieQuotaCard) -> Array[MagpieQuotaWindow] {
  let raw = match card.windows {
    Some(ws) => ws
    None => return []
  }
  let non_text : Array[MagpieQuotaWindow] = []
  let stopping : Array[MagpieQuotaWindow] = []
  let mut has_stopping_measure = false
  for w in raw {
    if w.text == Some(true) {
      continue
    }
    non_text.push(w)
    let is_aside = w.aside == Some(true) && w.pool is None
    if !is_aside {
      stopping.push(w)
      if w.unlimited != Some(true) &&
        (
          w.used is Some(_) ||
          w.remaining is Some(_) ||
          (match w.limit {
            Some(lim) => lim > 0.0
            None => false
          })
        ) {
        has_stopping_measure = true
      }
    }
  }
  if has_stopping_measure || !stopping.is_empty() {
    stopping
  } else {
    non_text
  }
}

///|
fn split_first_slash(id : String) -> (String, String)? {
  match id.find("/") {
    Some(idx) if idx > 0 && idx + 1 < id.length() =>
      Some((id[:idx].to_owned(), id[idx + 1:].to_owned()))
    _ => None
  }
}

///|
fn strip_last_slash(path : String) -> String? {
  let mut last : Int32 = -1
  let mut i = 0
  for ch in path {
    if ch == '/' {
      last = i
    }
    i += 1
  }
  if last <= 0 {
    None
  } else {
    Some(path[:last].to_owned())
  }
}

///|
/// Matches a quota card's `provider` field against a `(provider, model)`
/// target, handling both local providers (`"codex"` == `"codex"`) and remote
/// Magpie card paths (`"office/codex"` for member `provider="office"`,
/// `model="codex/gpt-5.5"`).
fn card_matches_provider_path(
  card_provider : String,
  target_provider : String,
  target_model : String,
) -> Bool {
  let cp = card_provider.trim().to_owned().to_lower()
  let tp = target_provider.trim().to_owned().to_lower()
  if cp.is_empty() || tp.is_empty() {
    return false
  }
  if cp == tp {
    return true
  }
  // Remote Magpie member: model is "<remote_provider>/.../<leaf>" while card
  // provider is "<target_provider>/<remote_provider>..." or a parent prefix.
  match strip_last_slash(target_model.trim().to_owned().to_lower()) {
    Some(sub_path) => {
      let mut candidate = tp + "/" + sub_path
      while true {
        if cp == candidate {
          return true
        }
        match strip_last_slash(candidate) {
          Some(parent) if parent != tp => candidate = parent
          _ => break
        }
      }
      false
    }
    None => false
  }
}

///|
fn account_serves_model(
  account : MagpieAccount,
  provider : String,
  model : String,
) -> Bool {
  if !account.on {
    return false
  }
  if account.provider.trim().to_owned().to_lower() !=
    provider.trim().to_owned().to_lower() {
    return false
  }
  let target = model.trim().to_owned()
  if target.is_empty() {
    return true
  }
  match account.models {
    None => true
    Some(models) => {
      let target_lower = target.to_lower()
      let full_lower = (provider.trim().to_owned() + "/" + target).to_lower()
      for m in models {
        let ml = m.to_lower()
        if ml == target_lower || ml == full_lower {
          return true
        }
      }
      false
    }
  }
}

///|
/// Finds indices into `quotas.cards` that serve `(provider, model)` using
/// Magpie's documented `pin` join when `/v1/magpie/accounts` is available,
/// falling back to unpinned provider/remote-path matching when a card carries
/// no `pin` (e.g. remote Magpie cards or older gateways).
fn match_card_indices(
  provider : String,
  model : String,
  quotas : MagpieQuotaSnapshot,
  accounts : MagpieAccountsSnapshot?,
) -> Array[Int32] {
  let matched : Array[Int32] = []
  let seen : Map[Int32, Bool] = Map::from_array([])
  match accounts {
    Some(accts) => {
      let pins : Map[String, Bool] = Map::from_array([])
      let mut matched_any_account = false
      for acct in accts.accounts {
        if account_serves_model(acct, provider, model) {
          matched_any_account = true
          if !acct.pin.is_empty() {
            pins[acct.pin.to_lower()] = true
          }
        }
      }
      if !pins.is_empty() {
        for i, card in quotas.cards {
          match card.pin {
            Some(pin) if !pin.is_empty() && pins.contains(pin.to_lower()) =>
              if !seen.contains(i) {
                seen[i] = true
                matched.push(i)
              }
            _ => ()
          }
        }
      }
      // Cards without a `pin` (remote magpie cards or older gateway builds)
      // still match by provider/remote path when the provider has an active
      // serving account (or for remote card paths when `provider` is a remote).
      if matched.is_empty() {
        for i, card in quotas.cards {
          if card.pin is None &&
            card_matches_provider_path(card.provider, provider, model) {
            if matched_any_account || card.provider.contains("/") {
              if !seen.contains(i) {
                seen[i] = true
                matched.push(i)
              }
            }
          }
        }
      }
    }
    None =>
      for i, card in quotas.cards {
        if card_matches_provider_path(card.provider, provider, model) {
          if !seen.contains(i) {
            seen[i] = true
            matched.push(i)
          }
        }
      }
  }
  matched
}

///|
/// Pure quota resolver for a selected Magpie model or routing group over
/// already-fetched gateway snapshots. Never invents readings or mixes
/// unrelated accounts into a group.
pub fn resolve_model_quotas_from_snapshots(
  model_id~ : String,
  is_group~ : Bool,
  quotas~ : MagpieQuotaSnapshot,
  accounts~ : MagpieAccountsSnapshot? = None,
  plan~ : MagpieGroupPlan? = None,
  route~ : MagpieRouteSnapshot? = None,
) -> MagpieModelQuotaResolution {
  let trimmed = model_id.trim().to_owned()
  match plan {
    Some(group_plan) => {
      // Preserve plan order: primary members first, fallbacks after.
      let order : Array[Int32] = []
      let card_fallback : Map[Int32, Bool] = Map::from_array([])
      let card_members : Map[Int32, Array[String]] = Map::from_array([])
      fn record_member(m : MagpieGroupPlanMember) -> Unit {
        let spec = if m.model.is_empty() {
          m.provider
        } else {
          m.provider + "/" + m.model
        }
        let idxs = match_card_indices(m.provider, m.model, quotas, accounts)
        for idx in idxs {
          match card_members.get(idx) {
            Some(list) => {
              if !list.contains(spec) {
                list.push(spec)
              }
              if !m.fallback {
                card_fallback[idx] = false
              }
            }
            None => {
              order.push(idx)
              card_fallback[idx] = m.fallback
              card_members[idx] = [spec]
            }
          }
        }
      }
      for m in group_plan.members {
        if !m.fallback {
          record_member(m)
        }
      }
      for m in group_plan.members {
        if m.fallback {
          record_member(m)
        }
      }
      let resolved : Array[MagpieResolvedQuotaCard] = []
      for idx in order {
        resolved.push({
          card: quotas.cards[idx],
          fallback: card_fallback.get(idx).unwrap_or(false),
          members: card_members.get(idx).unwrap_or([]),
        })
      }
      {
        model_id: trimmed,
        is_group: true,
        group_name: Some(group_plan.name),
        routing: if group_plan.routing.is_empty() {
          None
        } else {
          Some(group_plan.routing)
        },
        members: group_plan.members,
        cards: resolved,
        kept: quotas.kept,
        note: None,
      }
    }
    None =>
      if is_group || trimmed.has_prefix("group/") || trimmed.has_prefix("auto/") {
        // Fallback when /v1/magpie/plan is unavailable (e.g. held/read-only key
        // or older Magpie): only attribute to the session's observed routed
        // provider if known; never dump unrelated cards.
        let routed_model : String? = match route {
          Some(snap) =>
            match snap.route {
              Some(dec) =>
                match dec.served {
                  Some(s) if !s.is_empty() => Some(s)
                  _ =>
                    match dec.model {
                      Some(m) if !m.is_empty() => Some(m)
                      _ => None
                    }
                }
              None => None
            }
          None => None
        }
        match routed_model.bind(split_first_slash) {
          Some((prov, rest)) => {
            let idxs = match_card_indices(prov, rest, quotas, accounts)
            let resolved = idxs.map(fn(idx) {
              MagpieResolvedQuotaCard::{
                card: quotas.cards[idx],
                fallback: false,
                members: [prov + "/" + rest],
              }
            })
            {
              model_id: trimmed,
              is_group: true,
              group_name: None,
              routing: None,
              members: [],
              cards: resolved,
              kept: quotas.kept,
              note: Some("group plan unavailable; showing last routed provider"),
            }
          }
          None =>
            {
              model_id: trimmed,
              is_group: true,
              group_name: None,
              routing: None,
              members: [],
              cards: [],
              kept: quotas.kept,
              note: Some("group plan unavailable"),
            }
        }
      } else {
        match split_first_slash(trimmed) {
          Some((prov, rest)) => {
            let idxs = match_card_indices(prov, rest, quotas, accounts)
            let resolved = idxs.map(fn(idx) {
              MagpieResolvedQuotaCard::{
                card: quotas.cards[idx],
                fallback: false,
                members: [trimmed],
              }
            })
            {
              model_id: trimmed,
              is_group: false,
              group_name: None,
              routing: None,
              members: [],
              cards: resolved,
              kept: quotas.kept,
              note: None,
            }
          }
          None =>
            {
              model_id: trimmed,
              is_group: false,
              group_name: None,
              routing: None,
              members: [],
              cards: [],
              kept: quotas.kept,
              note: None,
            }
        }
      }
  }
}

///|
/// Resolves the authoritative quota cards backing `model_id` (whether a
/// routing group `group/...`/`auto/...` or a direct `<provider>/<model>`).
/// Reuses `quotas` when supplied so callers like observability snapshots avoid
/// duplicate `/v1/magpie/quotas` requests. Degrades cleanly when `/v1/magpie/accounts`
/// or `/v1/magpie/plan` is forbidden or unsupported on older gateways.
pub async fn MagpieGatewayIntelligence::model_quota_resolution(
  self : MagpieGatewayIntelligence,
  model_id~ : String,
  is_group~ : Bool = false,
  kept~ : Bool = true,
  quotas~ : MagpieQuotaSnapshot? = None,
  session_id~ : String? = None,
) -> MagpieModelQuotaResolution raise @posoco.ModelError {
  let trimmed = model_id.trim().to_owned()
  let quota_snap = match quotas {
    Some(q) => q
    None => self.quota_snapshot(kept~)
  }
  let accounts : MagpieAccountsSnapshot? = Some(
    self.accounts_snapshot(with_models=true),
  ) catch {
    _ => None
  }
  let looks_like_group = is_group ||
    trimmed.has_prefix("group/") ||
    trimmed.has_prefix("auto/") ||
    (!trimmed.is_empty() && !trimmed.contains("/"))
  let plan : MagpieGroupPlan? = if looks_like_group && !trimmed.is_empty() {
    Some(self.group_plan(model=trimmed)) catch {
      _ => None
    }
  } else {
    None
  }
  let route : MagpieRouteSnapshot? = if looks_like_group && plan is None {
    match session_id {
      Some(sid) if !sid.trim().is_empty() =>
        Some(
          self.route_snapshot(query={
            session: sid.trim().to_owned(),
            after: None,
            wait: None,
          }),
        ) catch {
          _ => None
        }
      _ => None
    }
  } else {
    None
  }
  resolve_model_quotas_from_snapshots(
    model_id=trimmed,
    is_group=looks_like_group,
    quotas=quota_snap,
    accounts~,
    plan~,
    route~,
  )
}
