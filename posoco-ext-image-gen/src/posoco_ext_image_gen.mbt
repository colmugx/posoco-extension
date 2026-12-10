///|
/// posoco-ext-image-gen — domain-agnostic image generation tool extension.
/// Hosts supply any `ImageGenBackend` (OpenAI, Magpie, Gemini, etc.) and mount
/// this extension as a deferred LazyTool so ordinary turns pay zero token tax.

///|
pub const EXTENSION_ID : String = "posoco_ext_image_gen"

///|
pub(all) struct ImageGenRequest {
  prompt : String
  model : String?
  size : String?
  quality : String?
  background : String?
  n : Int32?
  output_format : String?
}

///|
pub(all) struct GeneratedImage {
  media_type : String
  b64_data : String
  revised_prompt : String?
}

///|
pub(open) trait ImageGenBackend {
  fn backend_name(Self) -> String
  fn available_models(Self) -> Array[String]
  async fn generate(Self, ImageGenRequest) -> Result[
    Array[GeneratedImage],
    String,
  ] noraise
}

///|
pub struct ImageGenExtension {
  backend : &ImageGenBackend
}

///|
pub fn ImageGenExtension::new(backend : &ImageGenBackend) -> ImageGenExtension {
  { backend, }
}

///|
fn image_gen_opt_str(fields : Map[String, Json], key : String) -> String? {
  match fields.get(key) {
    Some(Json::String(s)) if !s.trim().is_empty() => Some(s.trim().to_owned())
    _ => None
  }
}

///|
fn image_gen_opt_int(fields : Map[String, Json], key : String) -> Int32? {
  match fields.get(key) {
    Some(Json::Number(n, ..)) => Some(n.to_int())
    _ => None
  }
}

///|
fn generate_image_tool_def(models : Array[String]) -> @posoco.ToolDef {
  let model_desc = if models.is_empty() {
    "Optional image model override (defaults to the active provider's image model, e.g. gpt-image-1)."
  } else {
    "Optional image model override. Available: " + models.join(", ")
  }
  let props : Map[String, Json] = Map::from_array([
    (
      "prompt",
      Json::object(
        Map::from_array([
          ("type", Json::string("string")),
          (
            "description",
            Json::string(
              "Detailed text prompt describing the image to generate.",
            ),
          ),
        ]),
      ),
    ),
    (
      "model",
      Json::object(
        Map::from_array([
          ("type", Json::string("string")),
          ("description", Json::string(model_desc)),
        ]),
      ),
    ),
    (
      "size",
      Json::object(
        Map::from_array([
          ("type", Json::string("string")),
          (
            "description",
            Json::string(
              "Optional image dimensions, e.g. 1024x1024, 1536x1024, 1024x1536, or auto.",
            ),
          ),
        ]),
      ),
    ),
    (
      "quality",
      Json::object(
        Map::from_array([
          ("type", Json::string("string")),
          (
            "description",
            Json::string("Optional quality tier: low, medium, high, or auto."),
          ),
        ]),
      ),
    ),
    (
      "background",
      Json::object(
        Map::from_array([
          ("type", Json::string("string")),
          (
            "description",
            Json::string(
              "Optional background mode: transparent, opaque, or auto.",
            ),
          ),
        ]),
      ),
    ),
    (
      "n",
      Json::object(
        Map::from_array([
          ("type", Json::string("integer")),
          ("description", Json::string("Number of images to generate (1-4).")),
        ]),
      ),
    ),
    (
      "output_format",
      Json::object(
        Map::from_array([
          ("type", Json::string("string")),
          (
            "description",
            Json::string("Optional image format: png, jpeg, or webp."),
          ),
        ]),
      ),
    ),
  ])
  let schema = Json::object(
    Map::from_array([
      ("type", Json::string("object")),
      ("properties", Json::object(props)),
      ("required", Json::array([Json::string("prompt")])),
    ]),
  )
  @posoco.ToolDef(
    name=@posoco.ToolName::unchecked("generate_image"),
    description="Generate one or more images from a text prompt using the configured image generation provider (OpenAI gpt-image or Magpie gateway). Returned images are attached directly for the user to view.",
    input_schema=schema,
    owner=@posoco.OwnerId::unchecked(EXTENSION_ID),
    policy=@posoco.ExecutionPolicy::Sequential,
    provenance=Some(EXTENSION_ID),
  )
}

///|
pub impl @posoco.ToolProvider for ImageGenExtension with fn list_tools(
  self : ImageGenExtension,
) -> Array[@posoco.ToolDef] {
  [generate_image_tool_def(self.backend.available_models())]
}

///|
pub impl @posoco.ToolProvider for ImageGenExtension with fn execute(
  self : ImageGenExtension,
  ctx : @posoco.ToolCallContext,
) -> @posoco.ToolOutcome raise @posoco.RuntimeError {
  if ctx.name.to_string() != "generate_image" {
    raise @posoco.RuntimeError::UnknownTool(ctx.name.to_string())
  }
  let fields = match ctx.arguments {
    Json::Object(f) => f
    _ =>
      return @posoco.ToolOutcome::ToolReportedError(
        content="generate_image requires a JSON object with a 'prompt' field",
        structured=None,
      )
  }
  let prompt = match image_gen_opt_str(fields, "prompt") {
    Some(p) => p
    None =>
      return @posoco.ToolOutcome::ToolReportedError(
        content="generate_image requires a non-empty 'prompt'",
        structured=None,
      )
  }
  let n = match image_gen_opt_int(fields, "n") {
    Some(v) if v >= 1 && v <= 4 => Some(v)
    Some(_) => Some(1)
    None => None
  }
  let req : ImageGenRequest = {
    prompt,
    model: image_gen_opt_str(fields, "model"),
    size: image_gen_opt_str(fields, "size"),
    quality: image_gen_opt_str(fields, "quality"),
    background: image_gen_opt_str(fields, "background"),
    n,
    output_format: image_gen_opt_str(fields, "output_format"),
  }
  match self.backend.generate(req) {
    Err(reason) =>
      @posoco.ToolOutcome::ToolReportedError(content=reason, structured=None)
    Ok(images) => {
      let attachments : Array[@posoco.Content] = []
      let revised_list : Array[Json] = []
      for img in images {
        attachments.push(
          @posoco.Content::Image(media_type=img.media_type, data=img.b64_data),
        )
        match img.revised_prompt {
          Some(rp) => revised_list.push(Json::string(rp))
          None => ()
        }
      }
      let summary = "Generated \{images.length()} image(s) via \{self.backend.backend_name()}."
      let meta = Json::object(
        Map::from_array([
          ("backend", Json::string(self.backend.backend_name())),
          ("count", Json::number(images.length().to_double())),
          ("revised_prompts", Json::array(revised_list)),
        ]),
      )
      @posoco.ToolOutcome::SuccessWithAttachments(
        content=summary,
        structured=Some(meta),
        attachments~,
      )
    }
  }
}

///|
pub impl @posoco.Extension for ImageGenExtension with fn extension_id(
  _self : ImageGenExtension,
) -> String {
  EXTENSION_ID
}

///|
pub impl @posoco.Extension for ImageGenExtension with fn manifest(
  self : ImageGenExtension,
) -> @posoco.ExtensionManifest {
  let m = @posoco.ExtensionManifest::default(id=EXTENSION_ID)
  { ..m, tools: [self as &@posoco.ToolProvider], }
}

///|
pub extend ImageGenExtension with @posoco.ToolProvider::{list_tools, execute}

///|
pub extend ImageGenExtension with @posoco.Extension::{extension_id, manifest}
