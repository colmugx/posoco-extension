///|
/// image_gen.mbt — Magpie Gateway image generation (`/v1/images/generations`).

///|
pub(all) struct MagpieImageGenRequest {
  prompt : String
  model : String?
  size : String?
  quality : String?
  background : String?
  n : Int32?
  output_format : String?
}

///|
pub(all) struct MagpieGeneratedImage {
  media_type : String
  b64_data : String
  revised_prompt : String?
}

///|
fn image_mime_for_output_format(fmt : String?) -> String {
  match fmt {
    Some(raw) =>
      match raw.trim().to_lower() {
        "jpeg" | "jpg" => "image/jpeg"
        "webp" => "image/webp"
        _ => "image/png"
      }
    None => "image/png"
  }
}

///|
/// Returns all catalog model IDs that advertise image generation capability.
pub fn MagpieRuntime::list_image_models(self : MagpieRuntime) -> Array[String] {
  let out : Array[String] = []
  for info in self.manager.list_models() {
    match self.manager.catalog_entry(info.model_id) {
      Some(entry) if entry.meta.supports_image_output() =>
        out.push(info.model_id)
      _ => ()
    }
  }
  out
}

///|
/// Calls Magpie Gateway's `/v1/images/generations` endpoint using the active
/// gateway configuration and transport.
pub async fn MagpieRuntime::generate_image(
  self : MagpieRuntime,
  req : MagpieImageGenRequest,
) -> Result[Array[MagpieGeneratedImage], String] noraise {
  if !self.manager.config.enabled {
    return Err("Magpie gateway is disabled")
  }
  let token = match effective_token(self.manager.config) {
    Some(tok) => tok
    None => return Err("Magpie remote gateway requires a gateway key")
  }
  let prompt = req.prompt.trim().to_owned()
  if prompt.is_empty() {
    return Err("prompt must not be empty")
  }
  let model = match req.model {
    Some(m) if !m.trim().is_empty() => m.trim().to_owned()
    _ => {
      let candidates = self.list_image_models()
      if !candidates.is_empty() {
        candidates[0]
      } else {
        "gpt-image-1"
      }
    }
  }
  let body_fields : Map[String, Json] = Map::from_array([
    ("model", Json::string(model)),
    ("prompt", Json::string(prompt)),
  ])
  match req.size {
    Some(v) if !v.trim().is_empty() =>
      body_fields["size"] = Json::string(v.trim().to_owned())
    _ => ()
  }
  match req.quality {
    Some(v) if !v.trim().is_empty() =>
      body_fields["quality"] = Json::string(v.trim().to_owned())
    _ => ()
  }
  match req.background {
    Some(v) if !v.trim().is_empty() =>
      body_fields["background"] = Json::string(v.trim().to_owned())
    _ => ()
  }
  match req.n {
    Some(v) if v > 0 => body_fields["n"] = Json::number(v.to_double())
    _ => ()
  }
  match req.output_format {
    Some(v) if !v.trim().is_empty() =>
      body_fields["output_format"] = Json::string(v.trim().to_owned())
    _ => ()
  }
  let headers = gateway_headers_for_config(self.manager.config, token)
  headers["Content-Type"] = "application/json"
  headers["Accept"] = "application/json"
  let endpoint = gateway_url(self.manager.config, "/v1/images/generations")
  let (code, text) = self.manager.transport.post(
    endpoint,
    headers~,
    body=Json::object(body_fields).stringify(),
  ) catch {
    err => return Err("magpie image generation failed: " + err.to_string())
  }
  if code < 200 || code >= 300 {
    return Err(
      "magpie /v1/images/generations failed (status=\{code}, body_chars=\{text.length()})",
    )
  }
  let parsed = @json.parse(text) catch {
    _ => return Err("magpie /v1/images/generations returned invalid JSON")
  }
  let data_arr = match parsed {
    Json::Object(root) =>
      match root.get("data") {
        Some(Json::Array(arr)) => arr
        _ =>
          return Err(
            "magpie /v1/images/generations response missing data array",
          )
      }
    _ =>
      return Err("magpie /v1/images/generations response must be a JSON object")
  }
  let default_mime = image_mime_for_output_format(req.output_format)
  let images : Array[MagpieGeneratedImage] = []
  for item in data_arr {
    guard item is Json::Object(fields) else { continue }
    let revised = match fields.get("revised_prompt") {
      Some(Json::String(s)) if !s.trim().is_empty() => Some(s)
      _ => None
    }
    match fields.get("b64_json") {
      Some(Json::String(b64)) if !b64.trim().is_empty() =>
        images.push({
          media_type: default_mime,
          b64_data: b64.trim().to_owned(),
          revised_prompt: revised,
        })
      _ =>
        match fields.get("url") {
          Some(Json::String(img_url)) if !img_url.trim().is_empty() => {
            let fetched : Result[(String, String), String] = Ok(
              fetch_magpie_image_url(img_url.trim().to_owned(), default_mime),
            ) catch {
              err => Err(err.to_string())
            }
            match fetched {
              Ok((mime, b64)) =>
                images.push({
                  media_type: mime,
                  b64_data: b64,
                  revised_prompt: revised,
                })
              Err(_) => ()
            }
          }
          _ => ()
        }
    }
  }
  if images.is_empty() {
    return Err("magpie /v1/images/generations returned no image payloads")
  }
  Ok(images)
}

///|
async fn fetch_magpie_image_url(
  url : String,
  fallback_mime : String,
) -> (String, String) {
  let (resp, body) = @http.get(url)
  if resp.code < 200 || resp.code >= 300 {
    fail("image download failed with status " + resp.code.to_string())
  }
  let bytes = body.binary()
  let mime = match
    resp.headers.get(@http.CaseInsensitiveString("content-type")) {
    Some(ct) if ct.has_prefix("image/") =>
      match ct.find(";") {
        Some(idx) => ct[:idx].trim().to_owned()
        None => ct.trim().to_owned()
      }
    _ => fallback_mime
  }
  (mime, @base64.encode(bytes[:]))
}
