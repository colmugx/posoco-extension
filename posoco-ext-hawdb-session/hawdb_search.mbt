///|
/// Native HawDB session search & range-read helpers backing Posoco 0.27.0's
/// `SessionPort::list`, `SessionPort::search`, and `SessionPort::read_range`.

///|
fn hawdb_extract_message_text(message : @posoco.Message) -> String {
  let buf = StringBuilder()
  let push_part = fn(part : String) {
    let trimmed = part.trim()
    if !trimmed.is_empty() {
      if !buf.is_empty() {
        buf.write_char('\n')
      }
      buf.write_string(trimmed.to_owned())
    }
  }
  match message {
    @posoco.Message::SystemMessage(content~)
    | @posoco.Message::UserMessage(content~) =>
      for item in content {
        match item {
          @posoco.Content::Text(t) => push_part(t)
          _ => ()
        }
      }
    @posoco.Message::AssistantMessage(content~, tool_calls~, reasoning~, ..) => {
      for item in content {
        match item {
          @posoco.Content::Text(t) => push_part(t)
          _ => ()
        }
      }
      match reasoning {
        Some(r) => push_part(r.content)
        None => ()
      }
      for call in tool_calls {
        push_part(call.name.to_string() + " " + call.arguments.stringify())
      }
    }
    @posoco.Message::ToolMessage(outcome~, ..) =>
      match outcome {
        @posoco.ToolOutcome::Success(content~, ..)
        | @posoco.ToolOutcome::SuccessWithAttachments(content~, ..)
        | @posoco.ToolOutcome::ToolReportedError(content~, ..) =>
          push_part(content)
        @posoco.ToolOutcome::RuntimeFailure(message~, ..) => push_part(message)
        @posoco.ToolOutcome::NotExecuted(..) => ()
      }
  }
  buf.to_string()
}

///|
fn hawdb_query_terms(query : String) -> Array[String] {
  let lowered = query.to_lower()
  let terms : Array[String] = []
  let cur = StringBuilder()
  let flush = fn() {
    let token = cur.to_string()
    cur.reset()
    if token.length() >= 2 && !terms.contains(token) {
      terms.push(token)
    }
  }
  for ch in lowered {
    let code = ch.to_int()
    let is_sep = code <= 0x20 ||
      ch == ',' ||
      ch == '.' ||
      ch == ';' ||
      ch == ':' ||
      ch == '?' ||
      ch == '!' ||
      ch == '"' ||
      ch == '\'' ||
      ch == '(' ||
      ch == ')' ||
      ch == '[' ||
      ch == ']' ||
      ch == '{' ||
      ch == '}'
    if is_sep {
      flush()
    } else {
      cur.write_char(ch)
    }
  }
  flush()
  if terms.is_empty() {
    let trimmed = lowered.trim().to_owned()
    if !trimmed.is_empty() {
      terms.push(trimmed)
    }
  }
  terms
}

///|
fn hawdb_score_text(
  haystack_lower : String,
  phrase_lower : String,
  terms : Array[String],
) -> Int32 {
  if haystack_lower.is_empty() || terms.is_empty() {
    return 0
  }
  let mut score = 0
  if !phrase_lower.is_empty() && haystack_lower.contains(phrase_lower) {
    score = score + 10
  }
  let mut matched = 0
  for term in terms {
    if haystack_lower.contains(term) {
      matched = matched + 1
      score = score + 3
    }
  }
  if matched == 0 {
    return 0
  }
  if matched == terms.length() && terms.length() > 1 {
    score = score + 5
  }
  score
}

///|
fn hawdb_excerpt(text : String, max_chars : Int32) -> String {
  let clean = text.replace_all(old="\r", new="").replace_all(old="\n", new=" ")
  let buf = StringBuilder()
  let mut count = 0
  let mut truncated = false
  for ch in clean {
    if count >= max_chars {
      truncated = true
      break
    }
    buf.write_char(ch)
    count = count + 1
  }
  if truncated {
    buf.to_string() + "…"
  } else {
    buf.to_string()
  }
}

///|
fn hawdb_read_slice(
  tx : @hawdb.Transaction,
  id : String,
  from_index : Int32,
  limit : Int32,
  cwd : String?,
) -> Result[@posoco.SessionSlice, String] {
  let head = match read_session_head(tx, id) {
    Ok(value) => value
    Err(reason) => return Err(reason)
  }
  let total = match head {
    Some((count, metadata, _)) => {
      match check_session_cwd(metadata, cwd) {
        Ok(_) => ()
        Err(reason) => return Err(reason)
      }
      count.to_int()
    }
    None => return Ok({ total_messages: 0, from_index: 0, messages: [], })
  }
  let start = if from_index < 0 {
    0
  } else if from_index > total {
    total
  } else {
    from_index
  }
  let clamped_limit = if limit < 0 { 0 } else { limit }
  let remaining = total - start
  let count = if clamped_limit > remaining { remaining } else { clamped_limit }
  if count <= 0 {
    return Ok({ total_messages: total, from_index: start, messages: [], })
  }
  let end_seq = (start + count).to_int64()
  let rows = match
    tx.query_sql(
      "SELECT seq, document FROM posoco_hawdb_messages WHERE id = $1 AND seq >= $2 AND seq < $3 ORDER BY seq",
      [
        @hawdb.Value::Text(id),
        @hawdb.Value::Int(start.to_int64()),
        @hawdb.Value::Int(end_seq),
      ],
    ) {
    Ok(value) => value
    Err(error) => return Err(error.describe())
  }
  let messages : Array[@posoco.Message] = []
  for i in 0..<rows.rows.length() {
    match rows.get(i, "document") {
      Some(@hawdb.Value::Text(data)) =>
        match hawdb_decode_message(data) {
          Ok(message) => messages.push(message)
          Err(reason) => return Err(reason)
        }
      _ => return Err("invalid session message content")
    }
  }
  Ok({ total_messages: total, from_index: start, messages, })
}
