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

  let d2 = bt.push("```openui\n$n = 5\nroot = Row([Metric(\"Cost\", $n * 20)])\n```\n")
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
  hub.ingest("s1", "t1", "reasoning", "Analyzing architecture and checking dependencies carefully before replying.", 1000L)
  hub.ingest("s1", "t1", "assistant", "Done.\n\n```openui\n$x = 10\nroot = Metric(\"Value\", $x * 2)\n```\n", 1000L)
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
test "dual-stream reasoning finishing early keeps session active while openui flushes completely" {
  let hub = StreamHub::new()
  hub.ingest(
    "s-budget",
    "t1",
    "reasoning",
    "Short reasoning finishes long before the OpenUI card finishes flushing.",
    1000L,
  )
  let openui_msg = "```openui\n" +
    "$seats = 12\n" +
    "$annual = true\n" +
    "root = Column([hdr, kpis, ctrl, sav, acts])\n" +
    "hdr = Header(\"云服务预算计算器\", \"拖动人数、切换付款周期，实时查看总预算\", \"interactive\")\n" +
    "kpis = Row([Metric(\"团队人数\", $seats, \"integer\"), Metric(\"人均月费\", $annual ? 120 : 150, \"currency_cny\"), Metric(\"每月支出\", $seats * ($annual ? 120 : 150), \"currency_cny\", \"accent\"), Metric(\"年度总预算\", $seats * ($annual ? 120 : 150) * 12, \"currency_cny\", \"success\")])\n" +
    "ctrl = Column([Slider($seats, \"团队人数\", 8, 30, 1, \"人\"), Toggle($annual, \"按年付款（享 8 折）\")])\n" +
    "sav = Callout($annual ? \"success\" : \"running\", $annual ? \"已享年付 8 折优惠\" : \"当前为月付原价\", $annual ? \"相比月付，每年节省 ¥\" + ($seats * 150 * 0.2 * 12) : \"开启年付可享 8 折，每年省 ¥\" + ($seats * 150 * 0.2 * 12))\n" +
    "acts = Actions([Button(\"采用当前方案\", \"primary\", @ToAssistant(\"按 \" + $seats + \" 人、\" + ($annual ? \"年付 8 折\" : \"月付原价\") + \" 方案采购，年度总预算 ¥\" + ($seats * ($annual ? 120 : 150) * 12))), Button(\"重置\", \"secondary\", @Reset($seats, 12))])\n" +
    "```\n\n用法说明：拖动滑块即可实时计算。\n"
  hub.ingest("s-budget", "t1", "assistant", openui_msg, 1000L)
  hub.finish_turn("s-budget", "t1", 1040L)

  let mut t = 1056L
  let mut steps = 0
  let mut reasoning_idle_while_session_active = false
  let mut total_stmts = 0
  let mut openui_frozen = false
  while hub.has_active_for_session("s-budget") && steps < 600 {
    let frames = hub.tick(t)
    let still_active = hub.has_active_for_session("s-budget")
    for f in frames {
      if f.kind == "reasoning" && f.phase == Idle && still_active {
        reasoning_idle_while_session_active = true
      }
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
  assert_false(hub.has_active_for_session("s-budget"))
  assert_true(reasoning_idle_while_session_active)
  assert_true(openui_frozen)
  // 2 state vars + 6 nodes (root, hdr, kpis, ctrl, sav, acts) = 8 statements
  assert_eq(total_stmts, 8)
}

///|
test "block tracker preserves markdown tables across partial-line chunks ending before newline" {
  let bt = BlockTracker::new()
  let chunks = [
    "| 时段 | 电量 | 说明 |",
    "\n|---|---|---|",
    "\n| 12-01 17:19→17:51 | 80% → 80% | 32分钟不掉 |",
    "\n| 17:51→18:27 | 80% → 72% | 36分钟掉 8% |\n",
    "| 18:27→19:40 | 72% → 72% | 73分钟不掉 |",
    "\n\n",
    "**规律很清楚**",
  ]
  let blocks : Map[Int, StringBuilder] = Map([])
  let order : Array[Int] = []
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
  for chunk in chunks {
    collect(bt.push(chunk))
  }
  collect(bt.finish())
  // Entire table must remain ONE single block, followed by ONE summary paragraph.
  assert_eq(order.length(), 2)
  let table_text = blocks[order[0]].to_string()
  assert_true(table_text.contains("| 时段 | 电量 | 说明 |\n|---|---|---|\n| 12-01 17:19→17:51"))
  assert_true(table_text.contains("36分钟掉 8% |\n| 18:27→19:40"))
  assert_eq(blocks[order[1]].to_string(), "**规律很清楚**")
}
