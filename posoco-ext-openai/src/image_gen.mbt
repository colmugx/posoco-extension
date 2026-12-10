///|
/// image_gen.mbt — OpenAI Images API (`/images/generations`, gpt-image-1 / dall-e-3).

///|
pub(all) struct OpenAIImageGenRequest {
  prompt : String
  model : String?
  size : String?
  quality : String?
  background : String?
  n : Int32?
  output_format : String?
}

///|
pub(all) struct OpenAIGeneratedImage {
  media_type : String
  b64_data : String
  revised_prompt : String?
}

///|
fn openai_image_mime(fmt : String?) -> String {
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
/// Generate one or more images through OpenAI's `/images/generations` endpoint
/// (`gpt-image-1`, `gpt-image-1.5`, `dall-e-3`, or compatible relays).
pub async fn generate_openai_image(
  api_key~ : String,
  base_url~ : String = "https://api.openai.com/v1",
  req : OpenAIImageGenRequest,
) -> Result[Array[OpenAIGeneratedImage], String] noraise {
  let key = api_key.trim().to_owned()
  if key.is_empty() {
    return Err("OpenAI API key is required for image generation")
  }
  let prompt = req.prompt.trim().to_owned()
  if prompt.is_empty() {
    return Err("prompt must not be empty")
  }
  let model = match req.model {
    Some(m) if !m.trim().is_empty() => m.trim().to_owned()
    _ => "gpt-image-1"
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
  let clean_base = base_url.trim().trim_end(chars="/").to_owned()
  let endpoint = if clean_base.is_empty() {
    "https://api.openai.com/v1/images/generations"
  } else {
    clean_base + "/images/generations"
  }
  let headers : @http.Headers = Map::from_array([
    (@http.CaseInsensitiveString("Authorization"), "Bearer " + key),
    (@http.CaseInsensitiveString("Content-Type"), "application/json"),
    (@http.CaseInsensitiveString("Accept"), "application/json"),
  ])
  let outcome : Result[(Int32, String), String] = Ok(
    @async.with_timeout(120000, () => {
      let (resp, body) = @http.post_text(
        endpoint,
        Json::object(body_fields).stringify(),
        headers~,
      )
      let text = body.text()
      (resp.code, text)
    }),
  ) catch {
    err => Err("OpenAI image generation request failed: " + err.to_string())
  }
  let (code, text) = match outcome {
    Ok(pair) => pair
    Err(e) => return Err(e)
  }
  if code < 200 || code >= 300 {
    return Err(
      "OpenAI /images/generations failed (status=\{code}, body_chars=\{text.length()})",
    )
  }
  let parsed = @json.parse(text) catch {
    _ => return Err("OpenAI /images/generations returned invalid JSON")
  }
  let data_arr = match parsed {
    Json::Object(root) =>
      match root.get("data") {
        Some(Json::Array(arr)) => arr
        _ =>
          return Err("OpenAI /images/generations response missing data array")
      }
    _ => return Err("OpenAI /images/generations response must be a JSON object")
  }
  let default_mime = openai_image_mime(req.output_format)
  let images : Array[OpenAIGeneratedImage] = []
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
              fetch_openai_image_url(img_url.trim().to_owned(), default_mime),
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
    return Err("OpenAI /images/generations returned no image payloads")
  }
  Ok(images)
}

///|
async fn fetch_openai_image_url(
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
  (mime, @std_base64.encode(bytes[:]))
}
