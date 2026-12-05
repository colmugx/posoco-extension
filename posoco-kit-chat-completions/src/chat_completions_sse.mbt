///|
/// Shared SSE streaming parser for OpenAI Chat Completions–style providers.

///|
pub fn process_chat_completions_sse(
  provider~ : String,
  usage_fields_required~ : Bool = false,
  data : String,
  acc : @posoco.StreamAccumulator,
  on_chunk : (@posoco.StreamChunk) -> Unit,
) -> Bool raise @posoco.ModelError {
  if data == "[DONE]" {
    let chunk = @posoco.StreamChunk::Finish(reason="stop")
    on_chunk(chunk)
    acc.push(chunk)
    return true
  }
  let event_json : Json = @json.parse(data) catch {
    _ =>
      raise @posoco.ModelError::ResponseParse(
        "\{provider} SSE parse failure (stage=json, payload_chars=\{data.length()})",
      )
  }
  guard event_json is Object(root) else {
    raise @posoco.ModelError::ResponseParse(
      "\{provider} SSE parse failure (stage=event, category=not_object)",
    )
  }
  match root.get("error") {
    Some(Object(err)) =>
      raise @posoco.ModelError::Transport(
        "\{provider} SSE stream failure (stage=error, category=provider_error\{extract_error_labels(err)})",
      )
    Some(_) =>
      raise @posoco.ModelError::ResponseParse(
        "\{provider} SSE parse failure (stage=error, category=wrong_type)",
      )
    None => ()
  }
  let choices = match root.get("choices") {
    Some(Array(choices)) => choices
    Some(_) =>
      raise @posoco.ModelError::ResponseParse(
        "\{provider} SSE parse failure (stage=choices, category=wrong_type)",
      )
    None => {
      match root.get("usage") {
        Some(Object(_)) => {
          let usage = extract_stream_usage(
            provider,
            root,
            usage_fields_required~,
          )
          let chunk = @posoco.StreamChunk::Usage(
            input_tokens=usage.input_tokens.unwrap_or(0),
            output_tokens=usage.output_tokens.unwrap_or(0),
            total_tokens=usage.total_tokens.unwrap_or(0),
            cached_input_tokens=usage.cached_input_tokens,
            uncached_input_tokens=usage.uncached_input_tokens,
          )
          on_chunk(chunk)
          acc.push(chunk)
        }
        Some(Null) | None => ()
        Some(_) =>
          raise @posoco.ModelError::ResponseParse(
            "\{provider} SSE parse failure (stage=usage, category=wrong_type)",
          )
      }
      return false
    }
  }
  if choices.length() == 0 {
    match root.get("usage") {
      Some(Object(_)) => {
        let usage = extract_stream_usage(provider, root, usage_fields_required~)
        let usage_chunk = @posoco.StreamChunk::Usage(
          input_tokens=usage.input_tokens.unwrap_or(0),
          output_tokens=usage.output_tokens.unwrap_or(0),
          total_tokens=usage.total_tokens.unwrap_or(0),
          cached_input_tokens=usage.cached_input_tokens,
          uncached_input_tokens=usage.uncached_input_tokens,
        )
        on_chunk(usage_chunk)
        acc.push(usage_chunk)
      }
      Some(Null) | None => ()
      Some(_) =>
        raise @posoco.ModelError::ResponseParse(
          "\{provider} SSE parse failure (stage=usage, category=wrong_type)",
        )
    }
    return false
  }
  guard choices[0] is Object(choice) else {
    raise @posoco.ModelError::ResponseParse(
      "\{provider} SSE parse failure (stage=choice, category=not_object)",
    )
  }
  match choice.get("delta") {
    Some(Object(delta)) => {
      match delta.get("content") {
        Some(String(token)) =>
          if token.length() > 0 {
            let chunk = @posoco.StreamChunk::TextDelta(token~)
            on_chunk(chunk)
            acc.push(chunk)
          }
        Some(Null) | None => ()
        Some(_) =>
          raise @posoco.ModelError::ResponseParse(
            "\{provider} SSE parse failure (stage=delta.content, category=wrong_type)",
          )
      }
      match delta.get("reasoning_content") {
        Some(String(token)) =>
          if token.length() > 0 {
            let chunk = @posoco.StreamChunk::ReasoningDelta(token~)
            on_chunk(chunk)
            acc.push(chunk)
          }
        Some(Null) | None => ()
        Some(_) =>
          raise @posoco.ModelError::ResponseParse(
            "\{provider} SSE parse failure (stage=delta.reasoning_content, category=wrong_type)",
          )
      }
      match delta.get("tool_calls") {
        Some(Array(tcs)) =>
          for tc in tcs {
            match tc {
              Object(o) => {
                let idx = match o.get("index") {
                  Some(Number(n, ..)) =>
                    if n < 0.0 {
                      raise @posoco.ModelError::ResponseParse(
                        "\{provider} SSE parse failure (stage=tool.index, category=negative)",
                      )
                    } else {
                      let i = n.to_int()
                      if i >= 0 && i.to_double() == n {
                        i
                      } else {
                        raise @posoco.ModelError::ResponseParse(
                          "\{provider} SSE parse failure (stage=tool.index, category=wrong_type)",
                        )
                      }
                    }
                  Some(_) =>
                    raise @posoco.ModelError::ResponseParse(
                      "\{provider} SSE parse failure (stage=tool.index, category=wrong_type)",
                    )
                  None =>
                    raise @posoco.ModelError::ResponseParse(
                      "\{provider} SSE parse failure (stage=tool.index, category=missing)",
                    )
                }
                let id : String? = match o.get("id") {
                  Some(String(s)) if s != "" => Some(s)
                  Some(Null) | Some(String(_)) | None => None
                  Some(_) =>
                    raise @posoco.ModelError::ResponseParse(
                      "\{provider} SSE parse failure (stage=tool.id, category=wrong_type)",
                    )
                }
                let (name, args_delta) : (String?, String?) = match
                  o.get("function") {
                  Some(Object(f)) => {
                    let n : String? = match f.get("name") {
                      Some(String(s)) if s != "" => Some(s)
                      Some(Null) | Some(String(_)) | None => None
                      Some(_) =>
                        raise @posoco.ModelError::ResponseParse(
                          "\{provider} SSE parse failure (stage=tool.name, category=wrong_type)",
                        )
                    }
                    let a : String? = match f.get("arguments") {
                      Some(String(s)) => Some(s)
                      Some(Null) | None => None
                      Some(_) =>
                        raise @posoco.ModelError::ResponseParse(
                          "\{provider} SSE parse failure (stage=tool.arguments, category=wrong_type)",
                        )
                    }
                    (n, a)
                  }
                  Some(Null) | None => (None, None)
                  Some(_) =>
                    raise @posoco.ModelError::ResponseParse(
                      "\{provider} SSE parse failure (stage=tool.function, category=wrong_type)",
                    )
                }
                if id is None && name is None && args_delta is None {
                  continue
                }
                let chunk = @posoco.StreamChunk::ToolCallDelta(
                  index=idx,
                  id~,
                  name~,
                  arguments_delta=args_delta,
                )
                on_chunk(chunk)
                acc.push(chunk)
              }
              _ =>
                raise @posoco.ModelError::ResponseParse(
                  "\{provider} SSE parse failure (stage=tool, category=not_object)",
                )
            }
          }
        Some(Null) | None => ()
        Some(_) =>
          raise @posoco.ModelError::ResponseParse(
            "\{provider} SSE parse failure (stage=delta.tool_calls, category=wrong_type)",
          )
      }
    }
    Some(Null) | None => ()
    Some(_) =>
      raise @posoco.ModelError::ResponseParse(
        "\{provider} SSE parse failure (stage=delta, category=wrong_type)",
      )
  }
  match choice.get("finish_reason") {
    Some(String(reason)) =>
      if reason != "" {
        match root.get("usage") {
          Some(Object(_)) => {
            let usage = extract_stream_usage(
              provider,
              root,
              usage_fields_required~,
            )
            let usage_chunk = @posoco.StreamChunk::Usage(
              input_tokens=usage.input_tokens.unwrap_or(0),
              output_tokens=usage.output_tokens.unwrap_or(0),
              total_tokens=usage.total_tokens.unwrap_or(0),
              cached_input_tokens=usage.cached_input_tokens,
              uncached_input_tokens=usage.uncached_input_tokens,
            )
            on_chunk(usage_chunk)
            acc.push(usage_chunk)
          }
          Some(Null) | None => ()
          Some(_) =>
            raise @posoco.ModelError::ResponseParse(
              "\{provider} SSE parse failure (stage=usage, category=wrong_type)",
            )
        }
        let chunk = @posoco.StreamChunk::Finish(reason~)
        on_chunk(chunk)
        acc.push(chunk)
        return true
      } else {
        raise @posoco.ModelError::ResponseParse(
          "\{provider} SSE parse failure (stage=finish_reason, category=empty)",
        )
      }
    Some(Null) | None => ()
    Some(_) =>
      raise @posoco.ModelError::ResponseParse(
        "\{provider} SSE parse failure (stage=finish_reason, category=wrong_type)",
      )
  }

  false
}

///|
pub fn uncached_input_tokens_from_usage(usage : Map[String, Json]) -> Int32? {
  match usage.get("prompt_cache_miss_tokens") {
    Some(Json::Number(n, ..)) => Some(n.to_int())
    _ => None
  }
}

///|
pub fn cached_input_tokens_from_usage(usage : Map[String, Json]) -> Int32? {
  let spelling = match usage.get("prompt_tokens_details") {
    Some(Json::Object(details)) => details.get("cached_tokens")
    _ => None
  }
  let spelling = match spelling {
    Some(_) => spelling
    None => usage.get("prompt_cache_hit_tokens")
  }
  let spelling = match spelling {
    Some(_) => spelling
    None => usage.get("cached_tokens")
  }
  let spelling = match spelling {
    Some(_) => spelling
    None => usage.get("cache_read_input_tokens")
  }
  match spelling {
    Some(Json::Number(n, ..)) => Some(n.to_int())
    _ => None
  }
}

///|
fn extract_stream_usage(
  provider : String,
  root : Map[String, Json],
  usage_fields_required~ : Bool,
) -> @posoco.Usage raise @posoco.ModelError {
  match root.get("usage") {
    Some(Object(u)) => {
      let prompt = match u.get("prompt_tokens") {
        Some(Number(n, ..)) => Some(n.to_int())
        Some(_) =>
          raise @posoco.ModelError::ResponseParse(
            "\{provider} SSE parse failure (stage=usage.prompt_tokens, category=wrong_type)",
          )
        None =>
          if usage_fields_required {
            raise @posoco.ModelError::ResponseParse(
              "\{provider} SSE parse failure (stage=usage.prompt_tokens, category=missing)",
            )
          } else {
            None
          }
      }
      let completion = match u.get("completion_tokens") {
        Some(Number(n, ..)) => Some(n.to_int())
        Some(_) =>
          raise @posoco.ModelError::ResponseParse(
            "\{provider} SSE parse failure (stage=usage.completion_tokens, category=wrong_type)",
          )
        None =>
          if usage_fields_required {
            raise @posoco.ModelError::ResponseParse(
              "\{provider} SSE parse failure (stage=usage.completion_tokens, category=missing)",
            )
          } else {
            None
          }
      }
      let total = match u.get("total_tokens") {
        Some(Number(n, ..)) => Some(n.to_int())
        Some(_) =>
          raise @posoco.ModelError::ResponseParse(
            "\{provider} SSE parse failure (stage=usage.total_tokens, category=wrong_type)",
          )
        None =>
          if usage_fields_required {
            raise @posoco.ModelError::ResponseParse(
              "\{provider} SSE parse failure (stage=usage.total_tokens, category=missing)",
            )
          } else {
            None
          }
      }
      {
        input_tokens: prompt,
        output_tokens: completion,
        total_tokens: total,
        cached_input_tokens: cached_input_tokens_from_usage(u),
        uncached_input_tokens: uncached_input_tokens_from_usage(u),
      }
    }
    Some(_) =>
      raise @posoco.ModelError::ResponseParse(
        "\{provider} SSE parse failure (stage=usage, category=wrong_type)",
      )
    None =>
      raise @posoco.ModelError::ResponseParse(
        "\{provider} SSE parse failure (stage=usage, category=missing)",
      )
  }
}

///|
fn extract_error_labels(err : Map[String, Json]) -> String {
  let buf = StringBuilder()
  match err.get("type") {
    Some(String(t)) =>
      match sanitize_error_label(t) {
        Some(label) => {
          buf.write_string(", error_type=")
          buf.write_string(label)
        }
        None => ()
      }
    _ => ()
  }
  match err.get("code") {
    Some(String(c)) =>
      match sanitize_error_label(c) {
        Some(label) => {
          buf.write_string(", error_code=")
          buf.write_string(label)
        }
        None => ()
      }
    Some(Number(n, ..)) => {
      buf.write_string(", error_code=")
      buf.write_string(n.to_int().to_string())
    }
    _ => ()
  }
  buf.to_string()
}

///|
fn sanitize_error_label(value : String) -> String? {
  if value.length() == 0 || value.length() > 64 {
    return None
  }
  for c in value {
    let ok = (c >= 'a' && c <= 'z') ||
      (c >= 'A' && c <= 'Z') ||
      (c >= '0' && c <= '9') ||
      c == '_' ||
      c == '-' ||
      c == '.' ||
      c == '/'
    if !ok {
      return None
    }
  }
  Some(value)
}
