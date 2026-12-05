///|
/// Regression suite for the shared chat-completions SSE parser.

///|
fn run_sse(
  data : String,
) -> (Bool, @posoco.StreamAccumulator, Array[@posoco.StreamChunk]) raise @posoco.ModelError {
  let acc = @posoco.StreamAccumulator::StreamAccumulator()
  let chunks : Array[@posoco.StreamChunk] = []
  let on_chunk = fn(chunk : @posoco.StreamChunk) -> Unit { chunks.push(chunk) }
  let done = process_chat_completions_sse(
    provider="testprov",
    data,
    acc,
    on_chunk,
  )
  (done, acc, chunks)
}

///|
test "standard SSE consumes final content and reasoning before finish" {
  let (done, acc, chunks) = run_sse(
    "{\"choices\":[{\"delta\":{\"content\":\"answer\",\"reasoning_content\":\"last thought\"},\"finish_reason\":\"stop\"}]}",
  )
  assert_true(done)
  assert_eq(chunks.length(), 3)
  let completion = acc.to_completion()
  match completion.message.content[0] {
    @posoco.Content::Text(text) => assert_eq(text, "answer")
    _ => fail("expected the final content delta")
  }
  match completion.message.reasoning {
    Some(r) => assert_eq(r.content, "last thought")
    None => fail("expected the final reasoning delta")
  }
}

///|
test "standard SSE ignores vendor-specific reasoning aliases" {
  let (done, acc, chunks) = run_sse(
    "{\"choices\":[{\"delta\":{\"reasoning\":\"vendor-private\",\"content\":\"ok\"},\"finish_reason\":\"stop\"}]}",
  )
  assert_true(done)
  assert_eq(chunks.length(), 2)
  let completion = acc.to_completion()
  assert_true(completion.message.reasoning is None)
  match completion.message.content[0] {
    @posoco.Content::Text(text) => assert_eq(text, "ok")
    _ => fail("standard content must survive")
  }
}

///|
test "[DONE] finishes the stream" {
  let (done, _, chunks) = run_sse("[DONE]")
  assert_true(done)
  assert_eq(chunks.length(), 1)
}

///|
test "text and reasoning deltas accumulate" {
  let acc = @posoco.StreamAccumulator::StreamAccumulator()
  let chunks : Array[@posoco.StreamChunk] = []
  let on_chunk = fn(chunk : @posoco.StreamChunk) -> Unit { chunks.push(chunk) }
  let d1 = process_chat_completions_sse(
    provider="testprov",
    "{\"choices\":[{\"delta\":{\"content\":\"he\",\"reasoning_content\":\"think\"},\"finish_reason\":null}]}",
    acc,
    on_chunk,
  )
  assert_false(d1)
  let d2 = process_chat_completions_sse(
    provider="testprov",
    "{\"choices\":[{\"delta\":{\"content\":\"llo\"},\"finish_reason\":null}]}",
    acc,
    on_chunk,
  )
  assert_false(d2)
  let d3 = process_chat_completions_sse(
    provider="testprov",
    "{\"choices\":[{\"delta\":{},\"finish_reason\":\"stop\"}]}",
    acc,
    on_chunk,
  )
  assert_true(d3)
  let completion = acc.to_completion()
  match completion.message.content[0] {
    @posoco.Content::Text(t) => assert_eq(t, "hello")
    _ => fail("expected text content")
  }
  match completion.message.reasoning {
    Some(r) => assert_eq(r.content, "think")
    None => fail("expected reasoning")
  }
}

///|
test "tool call assembles across deltas" {
  let acc = @posoco.StreamAccumulator::StreamAccumulator()
  let chunks : Array[@posoco.StreamChunk] = []
  let on_chunk = fn(chunk : @posoco.StreamChunk) -> Unit { chunks.push(chunk) }
  let first = "{\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"call_1\",\"type\":\"function\",\"function\":{\"name\":\"echo\",\"arguments\":\"\"}}]},\"finish_reason\":null}]}"
  assert_false(
    process_chat_completions_sse(provider="testprov", first, acc, on_chunk),
  )
  let cont = "{\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"function\":{\"arguments\":\"{\\\"text\\\":\\\"hi\\\"}\"}}]},\"finish_reason\":null}]}"
  assert_false(
    process_chat_completions_sse(provider="testprov", cont, acc, on_chunk),
  )
  let completion = acc.to_completion()
  assert_eq(completion.message.tool_calls.length(), 1)
  let tc = completion.message.tool_calls[0]
  assert_eq(tc.call_id.to_string(), "call_1")
  assert_eq(tc.name.to_string(), "echo")
  assert_eq(tc.arguments.stringify(), "{\"text\":\"hi\"}")
}

///|
test "explicit nulls in tool-call continuation chunks are treated as absent" {
  let acc = @posoco.StreamAccumulator::StreamAccumulator()
  let chunks : Array[@posoco.StreamChunk] = []
  let on_chunk = fn(chunk : @posoco.StreamChunk) -> Unit { chunks.push(chunk) }
  let first = "{\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"call_1\",\"type\":\"function\",\"function\":{\"name\":\"echo\",\"arguments\":null}}]},\"finish_reason\":null}]}"
  assert_false(
    process_chat_completions_sse(provider="testprov", first, acc, on_chunk),
  )
  let cont = "{\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":null,\"function\":{\"name\":null,\"arguments\":\"{\\\"text\\\":\\\"hi\\\"}\"}}]},\"finish_reason\":null}]}"
  assert_false(
    process_chat_completions_sse(provider="testprov", cont, acc, on_chunk),
  )
  let completion = acc.to_completion()
  assert_eq(completion.message.tool_calls.length(), 1)
  let tc = completion.message.tool_calls[0]
  assert_eq(tc.call_id.to_string(), "call_1")
  assert_eq(tc.name.to_string(), "echo")
  assert_eq(tc.arguments.stringify(), "{\"text\":\"hi\"}")
}

///|
test "empty-string tool-call fields carry no update" {
  let acc = @posoco.StreamAccumulator::StreamAccumulator()
  let chunks : Array[@posoco.StreamChunk] = []
  let on_chunk = fn(chunk : @posoco.StreamChunk) -> Unit { chunks.push(chunk) }
  let first = "{\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"call_1\",\"type\":\"function\",\"function\":{\"name\":\"echo\",\"arguments\":\"\"}}]},\"finish_reason\":null}]}"
  assert_false(
    process_chat_completions_sse(provider="testprov", first, acc, on_chunk),
  )
  let cont = "{\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"\",\"function\":{\"name\":\"\",\"arguments\":\"{\\\"text\\\":\\\"hi\\\"}\"}}]},\"finish_reason\":null}]}"
  assert_false(
    process_chat_completions_sse(provider="testprov", cont, acc, on_chunk),
  )
  let completion = acc.to_completion()
  assert_eq(completion.message.tool_calls.length(), 1)
  let tc = completion.message.tool_calls[0]
  assert_eq(tc.call_id.to_string(), "call_1")
  assert_eq(tc.name.to_string(), "echo")
  assert_eq(tc.arguments.stringify(), "{\"text\":\"hi\"}")
}

///|
test "a tool-call delta that carries no field emits no chunk" {
  let (_, _, chunks) = run_sse(
    "{\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"\",\"function\":{\"name\":\"\",\"arguments\":null}}]},\"finish_reason\":null}]}",
  )
  assert_eq(chunks.length(), 0)
}

///|
test "a tool call that never carries a name still fails at assembly" {
  let acc = @posoco.StreamAccumulator::StreamAccumulator()
  let chunks : Array[@posoco.StreamChunk] = []
  let on_chunk = fn(chunk : @posoco.StreamChunk) -> Unit { chunks.push(chunk) }
  let _ = process_chat_completions_sse(
    provider="testprov",
    "{\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"call_1\",\"function\":{\"name\":\"\",\"arguments\":\"{}\"}}]},\"finish_reason\":\"tool_calls\"}]}",
    acc,
    on_chunk,
  )
  let failed = try {
    let _ = acc.to_completion()
    false
  } catch {
    _ => true
  }
  assert_true(failed)
}

///|
test "content-free chunks are skipped without emitting chunks" {
  let (done1, _, chunks1) = run_sse(
    "{\"id\":\"chatcmpl-1\",\"object\":\"chat.completion.chunk\"}",
  )
  assert_false(done1)
  assert_eq(chunks1.length(), 0)
  let (done2, _, chunks2) = run_sse(
    "{\"choices\":[{\"index\":0,\"finish_reason\":null}]}",
  )
  assert_false(done2)
  assert_eq(chunks2.length(), 0)
  let (done3, _, chunks3) = run_sse(
    "{\"choices\":[{\"delta\":null,\"finish_reason\":null}]}",
  )
  assert_false(done3)
  assert_eq(chunks3.length(), 0)
  let (done4, _, chunks4) = run_sse(
    "{\"choices\":[{\"delta\":{\"content\":\"\",\"reasoning_content\":\"\"},\"finish_reason\":null}]}",
  )
  assert_false(done4)
  assert_eq(chunks4.length(), 0)
  let (done5, acc5, chunks5) = run_sse(
    "{\"choices\":[{\"delta\":{\"content\":\"\",\"reasoning_content\":\"think\"},\"finish_reason\":null}]}",
  )
  assert_false(done5)
  assert_eq(chunks5.length(), 1)
  match acc5.to_completion().message.reasoning {
    Some(r) => assert_eq(r.content, "think")
    None => fail("expected reasoning")
  }
}

///|
test "empty choices array carries usage when present" {
  let (done, acc, chunks) = run_sse(
    "{\"choices\":[],\"usage\":{\"prompt_tokens\":10,\"completion_tokens\":5,\"total_tokens\":15}}",
  )
  assert_false(done)
  assert_eq(chunks.length(), 1)
  let completion = acc.to_completion()
  match completion.usage {
    Some(u) => {
      assert_eq(u.input_tokens, Some(10))
      assert_eq(u.output_tokens, Some(5))
    }
    None => fail("expected usage")
  }
}

///|
test "usage-only chunk without choices is accepted" {
  let (done, _, chunks) = run_sse(
    "{\"usage\":{\"prompt_tokens\":1,\"completion_tokens\":2,\"total_tokens\":3}}",
  )
  assert_false(done)
  assert_eq(chunks.length(), 1)
}

///|
test "mid-stream error object is a provider failure, not a parse failure" {
  let acc = @posoco.StreamAccumulator::StreamAccumulator()
  let chunks : Array[@posoco.StreamChunk] = []
  let on_chunk = fn(chunk : @posoco.StreamChunk) -> Unit { chunks.push(chunk) }
  let result = Ok(
    process_chat_completions_sse(
      provider="testprov",
      "{\"error\":{\"message\":\"rate limited\",\"type\":\"rate_limit\"}}",
      acc,
      on_chunk,
    ),
  ) catch {
    err => Err(err)
  }
  match result {
    Err(@posoco.ModelError::Transport(msg)) => {
      assert_true(msg.contains("testprov SSE stream failure"))
      assert_true(msg.contains("stage=error"))
      assert_true(msg.contains("category=provider_error"))
      assert_true(!msg.contains("rate limited"))
    }
    _ => fail("expected Transport provider_error")
  }
}

///|
test "loud failures keep their stage labels" {
  let cases : Array[(String, String)] = [
    ("not json", "stage=json"),
    ("[]", "stage=event, category=not_object"),
    ("{\"choices\":{}}", "stage=choices, category=wrong_type"),
    ("{\"choices\":[[]]}", "stage=choice, category=not_object"),
    (
      "{\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":-1,\"function\":{\"name\":\"x\"}}]},\"finish_reason\":null}]}",
      "stage=tool.index, category=negative",
    ),
    (
      "{\"choices\":[{\"delta\":{\"tool_calls\":[{\"function\":{\"name\":\"x\"}}]},\"finish_reason\":null}]}",
      "stage=tool.index, category=missing",
    ),
    (
      "{\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":42,\"function\":{\"name\":\"x\"}}]},\"finish_reason\":null}]}",
      "stage=tool.id, category=wrong_type",
    ),
    (
      "{\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"c\",\"function\":\"x\"}]},\"finish_reason\":null}]}",
      "stage=tool.function, category=wrong_type",
    ),
    ("{\"usage\":42}", "stage=usage, category=wrong_type"),
    ("{\"choices\":[],\"usage\":42}", "stage=usage, category=wrong_type"),
    (
      "{\"choices\":[{\"delta\":{},\"finish_reason\":\"stop\"}],\"usage\":42}", "stage=usage, category=wrong_type",
    ),
    (
      "{\"choices\":[{\"delta\":{\"content\":42},\"finish_reason\":null}]}", "stage=delta.content, category=wrong_type",
    ),
    (
      "{\"choices\":[{\"finish_reason\":\"\"}]}", "stage=finish_reason, category=empty",
    ),
    ("{\"error\":\"boom\"}", "stage=error, category=wrong_type"),
  ]
  for case in cases {
    let (data, expected) = case
    let acc = @posoco.StreamAccumulator::StreamAccumulator()
    let chunks : Array[@posoco.StreamChunk] = []
    let on_chunk = fn(chunk : @posoco.StreamChunk) -> Unit {
      chunks.push(chunk)
    }
    let result = Ok(
      process_chat_completions_sse(provider="testprov", data, acc, on_chunk),
    ) catch {
      err => Err(err)
    }
    match result {
      Err(err) => {
        let msg = err.to_string()
        assert_true(msg.contains(expected))
        assert_true(msg.contains("testprov"))
      }
      Ok(_) => fail("expected failure for \{data}")
    }
  }
}

///|
test "explicit null usage is treated as absent on every branch" {
  let acc = @posoco.StreamAccumulator::StreamAccumulator()
  let chunks : Array[@posoco.StreamChunk] = []
  let on_chunk = fn(chunk : @posoco.StreamChunk) -> Unit { chunks.push(chunk) }
  let done = process_chat_completions_sse(
    provider="testprov",
    "{\"choices\":[{\"delta\":{},\"finish_reason\":\"stop\"}],\"usage\":null}",
    acc,
    on_chunk,
  )
  assert_true(done)
  assert_eq(chunks.length(), 1)
  assert_true(acc.to_completion().usage is None)
  let (done2, _, chunks2) = run_sse("{\"choices\":[],\"usage\":null}")
  assert_false(done2)
  assert_eq(chunks2.length(), 0)
  let (done3, _, chunks3) = run_sse("{\"usage\":null}")
  assert_false(done3)
  assert_eq(chunks3.length(), 0)
}

///|
test "provider error chunk surfaces bounded type/code labels only" {
  let acc = @posoco.StreamAccumulator::StreamAccumulator()
  let noop = fn(chunk : @posoco.StreamChunk) -> Unit { ignore(chunk) }
  let r1 = Ok(
    process_chat_completions_sse(
      provider="testprov",
      "{\"error\":{\"type\":\"CreditsError\",\"code\":\"402\",\"message\":\"Insufficient balance. Manage your billing here: https://x\"}}",
      acc,
      noop,
    ),
  ) catch {
    err => Err(err)
  }
  match r1 {
    Err(@posoco.ModelError::Transport(msg)) => {
      assert_true(msg.contains("category=provider_error"))
      assert_true(msg.contains("error_type=CreditsError"))
      assert_true(msg.contains("error_code=402"))
      assert_true(!msg.contains("Insufficient balance"))
    }
    _ => fail("expected Transport with bounded labels")
  }
  let r2 = Ok(
    process_chat_completions_sse(
      provider="testprov",
      "{\"error\":{\"type\":\"rate_limit_error\",\"code\":429}}",
      acc,
      noop,
    ),
  ) catch {
    err => Err(err)
  }
  match r2 {
    Err(@posoco.ModelError::Transport(msg)) => {
      assert_true(msg.contains("error_type=rate_limit_error"))
      assert_true(msg.contains("error_code=429"))
    }
    _ => fail("expected Transport with numeric code")
  }
  let long_type = String::make(65, 'a')
  let r3 = Ok(
    process_chat_completions_sse(
      provider="testprov",
      "{\"error\":{\"type\":\"insufficient balance for this request\",\"code\":\"\{long_type}\"}}",
      acc,
      noop,
    ),
  ) catch {
    err => Err(err)
  }
  match r3 {
    Err(@posoco.ModelError::Transport(msg)) => {
      assert_true(!msg.contains("error_type="))
      assert_true(!msg.contains("error_code="))
      assert_true(!msg.contains("insufficient balance"))
    }
    _ => fail("expected Transport without labels")
  }
}

///|
test "cached_input_tokens_from_usage accepts every known spelling" {
  let usage_of = fn(pairs : Array[(String, Json)]) -> Map[String, Json] {
    Map::from_array(pairs)
  }
  let openai = usage_of([
    (
      "prompt_tokens_details",
      Json::object(Map::from_array([("cached_tokens", Json::number(1000.0))])),
    ),
  ])
  assert_eq(cached_input_tokens_from_usage(openai), Some(1000))
  let deepseek = usage_of([("prompt_cache_hit_tokens", Json::number(700.0))])
  assert_eq(cached_input_tokens_from_usage(deepseek), Some(700))
  let moonshot = usage_of([("cached_tokens", Json::number(80.0))])
  assert_eq(cached_input_tokens_from_usage(moonshot), Some(80))
  let anthropic = usage_of([("cache_read_input_tokens", Json::number(90.0))])
  assert_eq(cached_input_tokens_from_usage(anthropic), Some(90))
  let deepseek_miss = usage_of([
    ("prompt_cache_miss_tokens", Json::number(200.0)),
  ])
  assert_eq(uncached_input_tokens_from_usage(deepseek_miss), Some(200))
  assert_true(uncached_input_tokens_from_usage(openai) is None)
  let none_reported = usage_of([("prompt_tokens", Json::number(10.0))])
  assert_true(cached_input_tokens_from_usage(none_reported) is None)
  let malformed = usage_of([("cached_tokens", Json::string("n/a"))])
  assert_true(cached_input_tokens_from_usage(malformed) is None)
}

///|
test "derive_prompt_cache_key prefixes the session id and is stable" {
  assert_eq(derive_prompt_cache_key("session_1"), "posoco-session_1")
  assert_eq(
    derive_prompt_cache_key("session_1"),
    derive_prompt_cache_key("session_1"),
  )
  assert_eq(
    derive_prompt_cache_key("sess_2026-09-04T10:00:00Z_abc123"),
    "posoco-sess_2026-09-04T10:00:00Z_abc123",
  )
  assert_eq(derive_prompt_cache_key(""), "posoco-")
}

///|
test "derive_prompt_cache_key hashes oversized ids without prefix collisions" {
  let long = String::make(70, 'a')
  let key = derive_prompt_cache_key(long)
  assert_eq(key.length(), 58)
  assert_eq(key, "posoco-v1-6bd5e5034855a11241f0dee8fc72850ffd9955b28347a864")
  assert_eq(key, derive_prompt_cache_key(long))
  let sibling = String::make(69, 'a') + "b"
  assert_true(derive_prompt_cache_key(sibling) != key)
  let edge = derive_prompt_cache_key(String::make(57, 'x'))
  assert_eq(edge.length(), 64)
  assert_eq(edge, "posoco-" + String::make(57, 'x'))
}

///|
test "is_prompt_cache_key_rejection matches only when both phrases appear" {
  assert_true(
    is_prompt_cache_key_rejection(
      "{\"error\":{\"message\":\"Unsupported parameter: prompt_cache_key\",\"type\":\"invalid_request_error\"}}",
    ),
  )
  assert_true(
    is_prompt_cache_key_rejection("UNSUPPORTED PARAMETER: PROMPT_CACHE_KEY"),
  )
  assert_true(
    is_prompt_cache_key_rejection("unsupported Parameter: Prompt_Cache_Key"),
  )
}

///|
test "is_prompt_cache_key_rejection stays false without both phrases" {
  let cases : Array[String] = [
    "", "Unsupported parameter: temperature", "\"prompt_cache_key\" is optional and ignored",
    "Invalid API key provided", "max_tokens must be at least 1", "Internal server error",
  ]
  for body in cases {
    assert_false(is_prompt_cache_key_rejection(body))
  }
}

///|
test "delta.tool_calls explicit null is a missing key" {
  let (done, acc, chunks) = run_sse(
    "{\"choices\":[{\"delta\":{\"content\":\"hi\",\"tool_calls\":null},\"finish_reason\":null}]}",
  )
  assert_false(done)
  assert_eq(chunks.length(), 1)
  assert_eq(acc.to_completion().message.content[0], @posoco.Content::Text("hi"))
}

///|
test "delta.tool_calls explicit null alone carries nothing" {
  let (done, acc, chunks) = run_sse(
    "{\"choices\":[{\"delta\":{\"tool_calls\":null},\"finish_reason\":\"stop\"}]}",
  )
  assert_true(done)
  assert_eq(chunks.length(), 1)
  assert_eq(acc.to_completion().message.content.length(), 0)
}

///|
test "delta.tool_calls non-array non-null still raises wrong_type" {
  try
    run_sse("{\"choices\":[{\"delta\":{\"tool_calls\":{\"index\":0}}}]}")
  catch {
    @posoco.ModelError::ResponseParse(msg) =>
      assert_true(
        msg.contains(
          "testprov SSE parse failure (stage=delta.tool_calls, category=wrong_type)",
        ),
      )
    _ => fail("expected ResponseParse")
  } noraise {
    _ => fail("expected to raise")
  }
}

///|
test "delta.tool_calls array parsing is unchanged by null tolerance" {
  let (done, acc, chunks) = run_sse(
    "{\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"call_1\",\"function\":{\"name\":\"read\",\"arguments\":\"{}\"}}]},\"finish_reason\":\"tool_calls\"}]}",
  )
  assert_true(done)
  assert_true(chunks.length() >= 1)
  assert_eq(acc.to_completion().message.tool_calls.length(), 1)
}

///|
test "process_chat_completions_sse rejects negative and fractional float tool.index (CE-4 regression)" {
  let acc = @posoco.StreamAccumulator::StreamAccumulator()
  let neg_res = Ok(
    process_chat_completions_sse(
      provider="test",
      "{\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":-0.5,\"id\":\"c1\"}]}}]}",
      acc,
      fn(_) { () },
    ),
  ) catch {
    err => Err(err.to_string())
  }
  guard neg_res is Err(neg_msg) else { fail("expected negative index error") }
  assert_true(neg_msg.contains("stage=tool.index, category=negative"))

  let frac_res = Ok(
    process_chat_completions_sse(
      provider="test",
      "{\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":1.5,\"id\":\"c1\"}]}}]}",
      acc,
      fn(_) { () },
    ),
  ) catch {
    err => Err(err.to_string())
  }
  guard frac_res is Err(frac_msg) else {
    fail("expected fractional index error")
  }
  assert_true(frac_msg.contains("stage=tool.index, category=wrong_type"))
}
