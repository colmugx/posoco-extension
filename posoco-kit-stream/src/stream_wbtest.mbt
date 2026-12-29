///|
test "jitter pacer buffers cold start, absorbs api stalls without render stall, and flushes gently" {
  let p = StreamPacer::new()
  // Cold start: small 20-char burst stays in Waiting phase.
  p.ingest("Hello world from LLM", 1000L)
  let r0 = p.tick(1016L)
  assert_eq(r0.phase, Waiting)
  assert_eq(r0.delta, "")

  // Enough characters arrive to clear initial buffer watermark.
  p.ingest(
    " — streaming smoothly across 120Hz DisplayLink without stuttering or render stalls!",
    1080L,
  )
  let emitted = StringBuilder()
  let mut t = 1096L
  // Advance 10 frames during healthy streaming.
  for _ in 0..<10 {
    let r = p.tick(t)
    emitted.write_string(r.delta)
    t += 16L
  }
  assert_true(emitted.to_string().length() > 0)
  assert_eq(p.render_stalls(), 0)

  // Simulate an 800ms API stall followed by a burst: pacer adapts safety factor.
  p.ingest(
    " After a network hiccup, more tokens arrive smoothly and fill the buffer again.",
    1900L,
  )
  assert_true(p.api_stalls() >= 1)

  // Mark stream finished -> enters Flushing (not dumped in 1 frame).
  p.finish(1920L)
  let rf = p.tick(1936L)
  assert_true(rf.phase == Flushing || rf.phase == Idle)
  emitted.write_string(rf.delta)

  // Drain remaining frames until Idle.
  let mut guard_steps = 0
  while p.phase() != Idle && guard_steps < 600 {
    t += 16L
    let r = p.tick(t)
    emitted.write_string(r.delta)
    guard_steps += 1
  }
  assert_eq(p.phase(), Idle)
  assert_eq(emitted.to_string(), p.target_text())
}

///|
test "align_slice_end never splits emoji UTF-16 surrogate pairs" {
  let s = "A🚀B"
  // "A" is 1 code unit, "🚀" is 2 code units (indices 1 and 2), "B" is index 3.
  assert_eq(align_slice_end(s, 2), 3)
  assert_eq(align_slice_end(s, 1), 1)
  assert_eq(align_slice_end(s, 3), 3)
}

///|
test "openui line parser commits statements atomically and supports expressions & actions" {
  let parser = OpenUIStreamParser::new()
  // Partial line stays staged -> 0 committed statements.
  let c0 = parser.push("$seats = ")
  assert_eq(c0.length(), 0)

  let c1 = parser.push(
    "12\n$annual = true\nroot = Column([kpis, calc, acts])\n",
  )
  assert_eq(c1.length(), 3)
  match c1[0] {
    StateInit(name~, value=ENumber(v)) => {
      assert_eq(name, "seats")
      assert_eq(v, 12.0)
    }
    _ => fail("expected StateInit for seats")
  }
  match c1[2] {
    NodeDef(id~, component~, args~) => {
      assert_eq(id, "root")
      assert_eq(component, "Column")
      assert_eq(args.length(), 1)
    }
    _ => fail("expected NodeDef for root")
  }

  let c2 = parser.push(
    "kpis = Row([Metric(\"Total\", $annual ? $seats * 120 : $seats * 150, \"currency_cny\")])\n" +
    "acts = Actions([Button(\"Confirm\", \"primary\", @ToAssistant(\"Approved\")), Button(\"Reset\", \"secondary\", @Reset($seats, 12))])\n",
  )
  assert_eq(c2.length(), 2)
  let json_out = c2[1].to_json().stringify()
  assert_true(json_out.contains("ToAssistant"))
  assert_true(json_out.contains("Reset"))
}

///|
test "block tracker freezes markdown paragraphs and parses streamed openui fenced block" {
  let bt = BlockTracker::new()
  let d1 = bt.push("Here is an interactive calculator.\n\n")
  assert_true(d1.length() >= 1)
  assert_eq(d1[0].kind, Markdown)
  assert_true(d1[0].frozen)

  let d2 = bt.push(
    "```openui\n$n = 5\nroot = Row([Metric(\"Cost\", $n * 20)])\n```\n",
  )
  let mut saw_openui = false
  let mut saw_frozen = false
  let mut stmt_count = 0
  for d in d2 {
    if d.kind == OpenUI {
      saw_openui = true
      stmt_count += d.openui_stmts.length()
      if d.frozen {
        saw_frozen = true
      }
    }
  }
  assert_true(saw_openui)
  assert_true(saw_frozen)
  assert_eq(stmt_count, 2)
}

///|
test "stream hub paces reasoning and assistant independently and emits json frames" {
  let hub = StreamHub::new()
  hub.ingest(
    "s1", "t1", "reasoning", "Analyzing architecture and checking dependencies carefully before replying.",
    1000L,
  )
  hub.ingest(
    "s1", "t1", "assistant", "Done.\n\n```openui\n$x = 10\nroot = Metric(\"Value\", $x * 2)\n```\n",
    1000L,
  )
  hub.finish_turn("s1", "t1", 1050L)

  let mut saw_openui_stmt = false
  let mut t = 1066L
  let mut steps = 0
  while hub.has_active() && steps < 400 {
    let frames = hub.tick(t)
    for f in frames {
      let j = f.to_json().stringify()
      if j.contains("openui_stmts") {
        saw_openui_stmt = true
      }
    }
    t += 16L
    steps += 1
  }
  assert_false(hub.has_active())
  assert_true(saw_openui_stmt)
}

///|
test "dual-stream keeps session active until both streams drain" {
  let hub = StreamHub::new()
  hub.ingest("s1", "t1", "reasoning", "short", 1000L)
  hub.ingest(
    "s1", "t1", "assistant", "```openui\n$a = 1\nroot = Metric(\"M\", $a)\n```\n\nSummary text after block.\n",
    1000L,
  )
  hub.finish_turn("s1", "t1", 1040L)

  let mut t = 1056L
  let mut steps = 0
  let mut total_stmts = 0
  let mut openui_frozen = false
  while hub.has_active_for_session("s1") && steps < 400 {
    for f in hub.tick(t) {
      if f.kind == "assistant" {
        for b in f.blocks {
          if b.kind == OpenUI {
            total_stmts += b.openui_stmts.length()
            if b.frozen {
              openui_frozen = true
            }
          }
        }
      }
    }
    t += 16L
    steps += 1
  }
  assert_false(hub.has_active_for_session("s1"))
  assert_true(openui_frozen)
  assert_eq(total_stmts, 2)
}

///|
test "block tracker keeps markdown table in one block across partial-line chunks" {
  let bt = BlockTracker::new()
  let blocks : Map[Int32, StringBuilder] = Map([])
  let order : Array[Int32] = []
  let collect = fn(deltas : Array[StreamBlockDelta]) {
    for d in deltas {
      let sb = match blocks.get(d.block_id) {
        Some(existing) => existing
        None => {
          let fresh = StringBuilder()
          blocks[d.block_id] = fresh
          order.push(d.block_id)
          fresh
        }
      }
      sb.write_string(d.append)
    }
  }
  for
    chunk in [
      "| A | B |", "\n|---|---|", "\n| 1 | 2 |\n", "| 3 | 4 |", "\n\n", "Tail",
    ] {
    collect(bt.push(chunk))
  }
  collect(bt.finish())
  assert_eq(order.length(), 2)
  assert_eq(
    blocks[order[0]].to_string(),
    "| A | B |\n|---|---|\n| 1 | 2 |\n| 3 | 4 |\n",
  )
  assert_eq(blocks[order[1]].to_string(), "Tail")
}

///|
test "openui stream parser supports multi-line Table/Column, comments, and chunk splits" {
  let parser = OpenUIStreamParser::new()
  // Partial multi-line table: depth > 0 must NOT commit yet.
  let c0 = parser.push(
    "hdr = Header(\"验证\", \"测试\")\ntbl = Table([\"项\", \"结果\"], [\n",
  )
  assert_eq(c0.length(), 1)
  match c0[0] {
    NodeDef(id~, component~, ..) => {
      assert_eq(id, "hdr")
      assert_eq(component, "Header")
    }
    _ => fail("expected hdr NodeDef")
  }

  let c1 = parser.push(
    "  // comment inside array\n  [\"多行 [括号]\", \"通过\"],\n  [\"第二行\", \"OK\"]\n",
  )
  assert_eq(c1.length(), 0)

  let c2 = parser.push("])\nroot = Column([\n  hdr,\n  tbl\n])\n")
  assert_eq(c2.length(), 2)
  match c2[0] {
    NodeDef(id~, component~, args~) => {
      assert_eq(id, "tbl")
      assert_eq(component, "Table")
      assert_eq(args.length(), 2)
      match args[1] {
        EArray(rows) => assert_eq(rows.length(), 2)
        _ => fail("expected 2 table rows")
      }
    }
    _ => fail("expected tbl NodeDef")
  }
  match c2[1] {
    NodeDef(id~, component~, ..) => {
      assert_eq(id, "root")
      assert_eq(component, "Column")
    }
    _ => fail("expected root NodeDef")
  }
}

///|
test "block tracker parses multi-line openui table fenced block" {
  let bt = BlockTracker::new()
  let d = bt.push(
    "```openui\nroot = Column([hdr, tbl])\nhdr = Header(\"标题\")\ntbl = Table([\"A\", \"B\"], [\n  [\"1\", \"2\"],\n  [\"3\", \"4\"]\n])\n```\n",
  )
  let mut stmt_count = 0
  let mut frozen = false
  for delta in d {
    if delta.kind == OpenUI {
      stmt_count += delta.openui_stmts.length()
      if delta.frozen {
        frozen = true
      }
    }
  }
  assert_true(frozen)
  assert_eq(stmt_count, 3)
}

///|
test "flush_stream_immediate drains only the target stream kind" {
  let hub = StreamHub::new()
  hub.ingest("s1", "t1", "reasoning", "Full thinking buffer text.", 1000L)
  hub.ingest("s1", "t1", "assistant", "Pending answer text.", 1000L)

  let flushed = hub.flush_stream_immediate("s1", "t1", "reasoning")
  assert_eq(flushed.length(), 1)
  assert_eq(flushed[0].kind, "reasoning")
  assert_eq(flushed[0].phase, Idle)
  assert_eq(flushed[0].backlog, 0)
  assert_eq(flushed[0].delta, "Full thinking buffer text.")
  assert_true(hub.has_active_for_session("s1"))

  let rest = hub.flush_stream_immediate("s1", "t1", "assistant")
  assert_eq(rest.length(), 1)
  assert_eq(rest[0].kind, "assistant")
  assert_eq(rest[0].phase, Idle)
  assert_eq(rest[0].delta, "Pending answer text.")
  assert_false(hub.has_active())
}

///|
test "flush_session_immediate drains only the target session" {
  let hub = StreamHub::new()
  hub.ingest("s1", "t1", "reasoning", "S1 thinking.", 1000L)
  hub.ingest("s1", "t2", "assistant", "S1 answer.", 1000L)
  hub.ingest("s2", "t1", "assistant", "S2 answer.", 1000L)

  let flushed = hub.flush_session_immediate("s1")
  assert_eq(flushed.length(), 2)
  assert_false(hub.has_active_for_session("s1"))
  assert_true(hub.has_active_for_session("s2"))

  let s2 = hub.flush_session_immediate("s2")
  assert_eq(s2.length(), 1)
  assert_eq(s2[0].session_id, "s2")
  assert_eq(s2[0].delta, "S2 answer.")
  assert_false(hub.has_active())
}
