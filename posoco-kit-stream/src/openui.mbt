///|
/// OpenUI Lang v1 streaming line parser and compact AST wire codec.
///
/// Grammar (line-oriented, forward-reference friendly):
///   $var = Expr                    -> StateInit(name, expr)
///   id   = Component(arg1, ...)    -> NodeDef(id, component, args)
///   Expr := literal | $var | ident | [Expr, ...] | {k: Expr, ...}
///         | Component(args...) | @Action(args...)
///         | unary/binary/ternary arithmetic & comparison expressions
///
/// Streaming safety invariant:
///   Incomplete lines stay in the staging line buffer and are NEVER exposed to
///   the renderer. Only newline-terminated statements commit atomically.

///|
#derive(Eq, Debug)
pub(all) enum OpenUIExpr {
  ENull
  EBool(Bool)
  ENumber(Double)
  EString(String)
  EVar(String)
  EIdent(String)
  EArray(Array[OpenUIExpr])
  EObject(Map[String, OpenUIExpr])
  ECall(String, Array[OpenUIExpr])
  EAction(String, Array[OpenUIExpr])
  EUnary(String, OpenUIExpr)
  EBinary(String, OpenUIExpr, OpenUIExpr)
  ETernary(OpenUIExpr, OpenUIExpr, OpenUIExpr)
}

///|
pub extend OpenUIExpr with Eq::{equal, not_equal}

///|
pub extend OpenUIExpr with Debug::{to_repr}

///|
#derive(Eq, Debug)
pub(all) enum OpenUIStmt {
  StateInit(name~ : String, value~ : OpenUIExpr)
  NodeDef(id~ : String, component~ : String, args~ : Array[OpenUIExpr])
}

///|
pub extend OpenUIStmt with Eq::{equal, not_equal}

///|
pub extend OpenUIStmt with Debug::{to_repr}

///|
pub fn OpenUIExpr::to_json(self : OpenUIExpr) -> Json {
  match self {
    ENull => Json::object(Map::from_array([("k", Json::string("null"))]))
    EBool(b) =>
      Json::object(
        Map::from_array([("k", Json::string("bool")), ("v", Json::boolean(b))]),
      )
    ENumber(n) =>
      Json::object(
        Map::from_array([("k", Json::string("num")), ("v", Json::number(n))]),
      )
    EString(s) =>
      Json::object(
        Map::from_array([("k", Json::string("str")), ("v", Json::string(s))]),
      )
    EVar(name) =>
      Json::object(
        Map::from_array([
          ("k", Json::string("var")),
          ("name", Json::string(name)),
        ]),
      )
    EIdent(name) =>
      Json::object(
        Map::from_array([
          ("k", Json::string("ref")),
          ("name", Json::string(name)),
        ]),
      )
    EArray(items) =>
      Json::object(
        Map::from_array([
          ("k", Json::string("arr")),
          ("items", Json::array(items.map(fn(x) { x.to_json() }))),
        ]),
      )
    EObject(fields) => {
      let obj : Map[String, Json] = Map::from_array([])
      for k, v in fields {
        obj[k] = v.to_json()
      }
      Json::object(
        Map::from_array([
          ("k", Json::string("obj")),
          ("fields", Json::object(obj)),
        ]),
      )
    }
    ECall(name, args) =>
      Json::object(
        Map::from_array([
          ("k", Json::string("call")),
          ("name", Json::string(name)),
          ("args", Json::array(args.map(fn(x) { x.to_json() }))),
        ]),
      )
    EAction(name, args) =>
      Json::object(
        Map::from_array([
          ("k", Json::string("action")),
          ("name", Json::string(name)),
          ("args", Json::array(args.map(fn(x) { x.to_json() }))),
        ]),
      )
    EUnary(op, rhs) =>
      Json::object(
        Map::from_array([
          ("k", Json::string("unary")),
          ("op", Json::string(op)),
          ("rhs", rhs.to_json()),
        ]),
      )
    EBinary(op, lhs, rhs) =>
      Json::object(
        Map::from_array([
          ("k", Json::string("bin")),
          ("op", Json::string(op)),
          ("lhs", lhs.to_json()),
          ("rhs", rhs.to_json()),
        ]),
      )
    ETernary(cond, t_expr, f_expr) =>
      Json::object(
        Map::from_array([
          ("k", Json::string("tern")),
          ("cond", cond.to_json()),
          ("t", t_expr.to_json()),
          ("f", f_expr.to_json()),
        ]),
      )
  }
}

///|
pub fn OpenUIStmt::to_json(self : OpenUIStmt) -> Json {
  match self {
    StateInit(name~, value~) =>
      Json::object(
        Map::from_array([
          ("kind", Json::string("state")),
          ("name", Json::string(name)),
          ("value", value.to_json()),
        ]),
      )
    NodeDef(id~, component~, args~) =>
      Json::object(
        Map::from_array([
          ("kind", Json::string("node")),
          ("id", Json::string(id)),
          ("component", Json::string(component)),
          ("args", Json::array(args.map(fn(x) { x.to_json() }))),
        ]),
      )
  }
}

///|
priv enum Tok {
  TIdent(String)
  TVar(String)
  TAction(String)
  TString(String)
  TNumber(Double)
  TLParen
  TRParen
  TLBracket
  TRBracket
  TLBrace
  TRBrace
  TComma
  TColon
  TQuestion
  TEq
  TOp(String)
  TEof
}

///|
fn is_ident_start(ch : Int32) -> Bool {
  (ch >= 'a'.to_int() && ch <= 'z'.to_int()) ||
  (ch >= 'A'.to_int() && ch <= 'Z'.to_int()) ||
  ch == '_'.to_int()
}

///|
fn is_ident_cont(ch : Int32) -> Bool {
  is_ident_start(ch) ||
  (ch >= '0'.to_int() && ch <= '9'.to_int()) ||
  ch == '-'.to_int()
}

///|
fn is_digit(ch : Int32) -> Bool {
  ch >= '0'.to_int() && ch <= '9'.to_int()
}

///|
fn parse_number_str(s : String) -> Double {
  let mut i = 0
  let len = s.length()
  let mut int_part = 0.0
  while i < len && is_digit(s.code_unit_at(i).to_int()) {
    int_part = int_part * 10.0 +
      (s.code_unit_at(i).to_int() - '0'.to_int()).to_double()
    i += 1
  }
  let mut frac = 0.0
  let mut scale = 0.1
  if i < len && s.code_unit_at(i).to_int() == '.'.to_int() {
    i += 1
    while i < len && is_digit(s.code_unit_at(i).to_int()) {
      frac += (s.code_unit_at(i).to_int() - '0'.to_int()).to_double() * scale
      scale *= 0.1
      i += 1
    }
  }
  int_part + frac
}

///|
fn tokenize_openui(src : String) -> Array[Tok] {
  let toks : Array[Tok] = []
  let len = src.length()
  let mut i = 0
  while i < len {
    let ch = src.code_unit_at(i).to_int()
    if ch == ' '.to_int() ||
      ch == '\t'.to_int() ||
      ch == '\r'.to_int() ||
      ch == '\n'.to_int() {
      i += 1
      continue
    }
    // Line comment `// ...` or `# ...`: skip to end of line (not whole statement)
    if (
        ch == '/'.to_int() &&
        i + 1 < len &&
        src.code_unit_at(i + 1).to_int() == '/'.to_int()
      ) ||
      ch == '#'.to_int() {
      while i < len && src.code_unit_at(i).to_int() != '\n'.to_int() {
        i += 1
      }
      continue
    }
    if ch == '('.to_int() {
      toks.push(TLParen)
      i += 1
    } else if ch == ')'.to_int() {
      toks.push(TRParen)
      i += 1
    } else if ch == '['.to_int() {
      toks.push(TLBracket)
      i += 1
    } else if ch == ']'.to_int() {
      toks.push(TRBracket)
      i += 1
    } else if ch == '{'.to_int() {
      toks.push(TLBrace)
      i += 1
    } else if ch == '}'.to_int() {
      toks.push(TRBrace)
      i += 1
    } else if ch == ','.to_int() {
      toks.push(TComma)
      i += 1
    } else if ch == ':'.to_int() {
      toks.push(TColon)
      i += 1
    } else if ch == '?'.to_int() {
      toks.push(TQuestion)
      i += 1
    } else if ch == '"'.to_int() || ch == '\''.to_int() {
      let quote = ch
      i += 1
      let buf = StringBuilder()
      while i < len {
        let c = src.code_unit_at(i).to_int()
        if c == '\\'.to_int() && i + 1 < len {
          let nxt = src.code_unit_at(i + 1).to_int()
          match nxt {
            110 => buf.write_char('\n') // 'n'
            116 => buf.write_char('\t') // 't'
            114 => buf.write_char('\r') // 'r'
            _ => buf.write_string(src[i + 1:i + 2].to_owned())
          }
          i += 2
          continue
        }
        if c == quote {
          i += 1
          break
        }
        buf.write_string(src[i:i + 1].to_owned())
        i += 1
      }
      toks.push(TString(buf.to_string()))
    } else if ch == '$'.to_int() {
      i += 1
      let start = i
      while i < len && is_ident_cont(src.code_unit_at(i).to_int()) {
        i += 1
      }
      toks.push(TVar(src[start:i].to_owned()))
    } else if ch == '@'.to_int() {
      i += 1
      let start = i
      while i < len && is_ident_cont(src.code_unit_at(i).to_int()) {
        i += 1
      }
      toks.push(TAction(src[start:i].to_owned()))
    } else if is_digit(ch) {
      let start = i
      while i < len && is_digit(src.code_unit_at(i).to_int()) {
        i += 1
      }
      if i < len &&
        src.code_unit_at(i).to_int() == '.'.to_int() &&
        i + 1 < len &&
        is_digit(src.code_unit_at(i + 1).to_int()) {
        i += 1
        while i < len && is_digit(src.code_unit_at(i).to_int()) {
          i += 1
        }
      }
      toks.push(TNumber(parse_number_str(src[start:i].to_owned())))
    } else if is_ident_start(ch) {
      let start = i
      while i < len && is_ident_cont(src.code_unit_at(i).to_int()) {
        i += 1
      }
      toks.push(TIdent(src[start:i].to_owned()))
    } else if ch == '='.to_int() {
      if i + 1 < len && src.code_unit_at(i + 1).to_int() == '='.to_int() {
        toks.push(TOp("=="))
        i += 2
      } else {
        toks.push(TEq)
        i += 1
      }
    } else if ch == '!'.to_int() {
      if i + 1 < len && src.code_unit_at(i + 1).to_int() == '='.to_int() {
        toks.push(TOp("!="))
        i += 2
      } else {
        toks.push(TOp("!"))
        i += 1
      }
    } else if ch == '<'.to_int() || ch == '>'.to_int() {
      if i + 1 < len && src.code_unit_at(i + 1).to_int() == '='.to_int() {
        toks.push(TOp(src[i:i + 2].to_owned()))
        i += 2
      } else {
        toks.push(TOp(src[i:i + 1].to_owned()))
        i += 1
      }
    } else if ch == '&'.to_int() &&
      i + 1 < len &&
      src.code_unit_at(i + 1).to_int() == '&'.to_int() {
      toks.push(TOp("&&"))
      i += 2
    } else if ch == '|'.to_int() &&
      i + 1 < len &&
      src.code_unit_at(i + 1).to_int() == '|'.to_int() {
      toks.push(TOp("||"))
      i += 2
    } else if ch == '+'.to_int() ||
      ch == '-'.to_int() ||
      ch == '*'.to_int() ||
      ch == '/'.to_int() {
      toks.push(TOp(src[i:i + 1].to_owned()))
      i += 1
    } else {
      i += 1
    }
  }
  toks.push(TEof)
  toks
}

///|
priv struct ExprParser {
  toks : Array[Tok]
  mut pos : Int32
}

///|
fn ExprParser::peek(self : ExprParser) -> Tok {
  if self.pos < self.toks.length() {
    self.toks[self.pos]
  } else {
    TEof
  }
}

///|
fn ExprParser::next(self : ExprParser) -> Tok {
  let t = self.peek()
  if self.pos < self.toks.length() {
    self.pos += 1
  }
  t
}

///|
fn ExprParser::parse_expr(self : ExprParser) -> OpenUIExpr? {
  self.parse_ternary()
}

///|
fn ExprParser::parse_ternary(self : ExprParser) -> OpenUIExpr? {
  let cond = match self.parse_or() {
    Some(e) => e
    None => return None
  }
  match self.peek() {
    TQuestion => {
      ignore(self.next())
      let t_expr = match self.parse_expr() {
        Some(e) => e
        None => return None
      }
      match self.peek() {
        TColon => {
          ignore(self.next())
          let f_expr = match self.parse_expr() {
            Some(e) => e
            None => return None
          }
          Some(ETernary(cond, t_expr, f_expr))
        }
        _ => None
      }
    }
    _ => Some(cond)
  }
}

///|
fn ExprParser::parse_or(self : ExprParser) -> OpenUIExpr? {
  let mut left = match self.parse_and() {
    Some(e) => e
    None => return None
  }
  while true {
    match self.peek() {
      TOp("||") => {
        ignore(self.next())
        match self.parse_and() {
          Some(rhs) => left = EBinary("||", left, rhs)
          None => return None
        }
      }
      _ => break
    }
  }
  Some(left)
}

///|
fn ExprParser::parse_and(self : ExprParser) -> OpenUIExpr? {
  let mut left = match self.parse_cmp() {
    Some(e) => e
    None => return None
  }
  while true {
    match self.peek() {
      TOp("&&") => {
        ignore(self.next())
        match self.parse_cmp() {
          Some(rhs) => left = EBinary("&&", left, rhs)
          None => return None
        }
      }
      _ => break
    }
  }
  Some(left)
}

///|
fn ExprParser::parse_cmp(self : ExprParser) -> OpenUIExpr? {
  let mut left = match self.parse_add() {
    Some(e) => e
    None => return None
  }
  while true {
    match self.peek() {
      TOp("==") | TOp("!=") | TOp("<") | TOp("<=") | TOp(">") | TOp(">=") => {
        let op = match self.next() {
          TOp(s) => s
          _ => ""
        }
        match self.parse_add() {
          Some(rhs) => left = EBinary(op, left, rhs)
          None => return None
        }
      }
      _ => break
    }
  }
  Some(left)
}

///|
fn ExprParser::parse_add(self : ExprParser) -> OpenUIExpr? {
  let mut left = match self.parse_mul() {
    Some(e) => e
    None => return None
  }
  while true {
    match self.peek() {
      TOp("+") | TOp("-") => {
        let op = match self.next() {
          TOp(s) => s
          _ => ""
        }
        match self.parse_mul() {
          Some(rhs) => left = EBinary(op, left, rhs)
          None => return None
        }
      }
      _ => break
    }
  }
  Some(left)
}

///|
fn ExprParser::parse_mul(self : ExprParser) -> OpenUIExpr? {
  let mut left = match self.parse_unary() {
    Some(e) => e
    None => return None
  }
  while true {
    match self.peek() {
      TOp("*") | TOp("/") => {
        let op = match self.next() {
          TOp(s) => s
          _ => ""
        }
        match self.parse_unary() {
          Some(rhs) => left = EBinary(op, left, rhs)
          None => return None
        }
      }
      _ => break
    }
  }
  Some(left)
}

///|
fn ExprParser::parse_unary(self : ExprParser) -> OpenUIExpr? {
  match self.peek() {
    TOp("-") => {
      ignore(self.next())
      match self.parse_unary() {
        Some(rhs) => Some(EUnary("-", rhs))
        None => None
      }
    }
    TOp("!") => {
      ignore(self.next())
      match self.parse_unary() {
        Some(rhs) => Some(EUnary("!", rhs))
        None => None
      }
    }
    _ => self.parse_primary()
  }
}

///|
fn ExprParser::parse_arg_list(self : ExprParser) -> Array[OpenUIExpr]? {
  let args : Array[OpenUIExpr] = []
  match self.peek() {
    TRParen => {
      ignore(self.next())
      return Some(args)
    }
    _ => ()
  }
  while true {
    match self.parse_expr() {
      Some(arg) => args.push(arg)
      None => return None
    }
    match self.peek() {
      TComma => {
        ignore(self.next())
        if self.peek() is TRParen {
          ignore(self.next())
          return Some(args)
        }
      }
      TRParen => {
        ignore(self.next())
        return Some(args)
      }
      _ => return None
    }
  }
  Some(args)
}

///|
fn ExprParser::parse_primary(self : ExprParser) -> OpenUIExpr? {
  match self.next() {
    TNumber(n) => Some(ENumber(n))
    TString(s) => Some(EString(s))
    TVar(name) => Some(EVar(name))
    TAction(name) =>
      match self.peek() {
        TLParen => {
          ignore(self.next())
          match self.parse_arg_list() {
            Some(args) => Some(EAction(name, args))
            None => None
          }
        }
        _ => Some(EAction(name, []))
      }
    TIdent(name) =>
      if name == "true" {
        Some(EBool(true))
      } else if name == "false" {
        Some(EBool(false))
      } else if name == "null" {
        Some(ENull)
      } else {
        match self.peek() {
          TLParen => {
            ignore(self.next())
            match self.parse_arg_list() {
              Some(args) => Some(ECall(name, args))
              None => None
            }
          }
          _ => Some(EIdent(name))
        }
      }
    TLParen => {
      let inner = self.parse_expr()
      match self.peek() {
        TRParen => {
          ignore(self.next())
          inner
        }
        _ => None
      }
    }
    TLBracket => {
      let items : Array[OpenUIExpr] = []
      if self.peek() is TRBracket {
        ignore(self.next())
        return Some(EArray(items))
      }
      while true {
        match self.parse_expr() {
          Some(item) => items.push(item)
          None => return None
        }
        match self.peek() {
          TComma => {
            ignore(self.next())
            if self.peek() is TRBracket {
              ignore(self.next())
              return Some(EArray(items))
            }
          }
          TRBracket => {
            ignore(self.next())
            return Some(EArray(items))
          }
          _ => return None
        }
      }
      Some(EArray(items))
    }
    TLBrace => {
      let fields : Map[String, OpenUIExpr] = Map::from_array([])
      if self.peek() is TRBrace {
        ignore(self.next())
        return Some(EObject(fields))
      }
      while true {
        let key = match self.next() {
          TIdent(k) | TString(k) => k
          _ => return None
        }
        match self.peek() {
          TColon => ignore(self.next())
          _ => return None
        }
        match self.parse_expr() {
          Some(val) => fields[key] = val
          None => return None
        }
        match self.peek() {
          TComma => {
            ignore(self.next())
            if self.peek() is TRBrace {
              ignore(self.next())
              return Some(EObject(fields))
            }
          }
          TRBrace => {
            ignore(self.next())
            return Some(EObject(fields))
          }
          _ => return None
        }
      }
      Some(EObject(fields))
    }
    _ => None
  }
}

///|
/// Parse one complete OpenUI Lang statement line.
pub fn parse_openui_line(line : String) -> OpenUIStmt? {
  let trimmed = line.trim().to_owned()
  if trimmed.is_empty() || trimmed.has_prefix("//") || trimmed.has_prefix("#") {
    return None
  }
  let toks = tokenize_openui(trimmed)
  if toks.length() < 4 {
    return None
  }
  let p : ExprParser = { toks, pos: 0, }
  match p.next() {
    TVar(name) => {
      if name.is_empty() {
        return None
      }
      match p.next() {
        TEq =>
          match p.parse_expr() {
            Some(val) => Some(StateInit(name~, value=val))
            None => None
          }
        _ => None
      }
    }
    TIdent(id) =>
      match p.next() {
        TEq =>
          match p.parse_expr() {
            Some(ECall(component, args)) =>
              Some(NodeDef(id~, component~, args~))
            _ => None
          }
        _ => None
      }
    _ => None
  }
}

///|
/// Split a buffered OpenUI source string into complete statements at `\n`
/// boundaries where delimiter depth (`()`, `[]`, `{}`) is 0 outside quoted
/// strings and line comments. Returns `(complete_stmts, remaining_buffer)`.
fn split_openui_statements(buf : String) -> (Array[String], String) {
  let out : Array[String] = []
  let len = buf.length()
  let mut start = 0
  let mut i = 0
  let mut depth = 0
  let mut in_quote = 0
  let mut in_comment = false
  while i < len {
    let ch = buf.code_unit_at(i).to_int()
    if in_comment {
      if ch == '\n'.to_int() {
        in_comment = false
        if depth == 0 {
          let stmt = buf[start:i].to_owned()
          if !stmt.trim().is_empty() {
            out.push(stmt)
          }
          start = i + 1
        }
      }
      i += 1
      continue
    }
    if in_quote != 0 {
      if ch == '\\'.to_int() && i + 1 < len {
        i += 2
        continue
      }
      if ch == in_quote {
        in_quote = 0
      }
      i += 1
      continue
    }
    if ch == '"'.to_int() || ch == '\''.to_int() {
      in_quote = ch
      i += 1
      continue
    }
    if (
        ch == '/'.to_int() &&
        i + 1 < len &&
        buf.code_unit_at(i + 1).to_int() == '/'.to_int()
      ) ||
      ch == '#'.to_int() {
      in_comment = true
      i += 1
      continue
    }
    if ch == '('.to_int() || ch == '['.to_int() || ch == '{'.to_int() {
      depth += 1
    } else if ch == ')'.to_int() || ch == ']'.to_int() || ch == '}'.to_int() {
      if depth > 0 {
        depth -= 1
      }
    } else if ch == '\n'.to_int() && depth == 0 {
      let stmt = buf[start:i].to_owned()
      if !stmt.trim().is_empty() {
        out.push(stmt)
      }
      start = i + 1
    }
    i += 1
  }
  let rem = if start < len { buf[start:len].to_owned() } else { "" }
  (out, rem)
}

///|
/// Incremental statement parser for an active ```` ```openui ```` block.
struct OpenUIStreamParser {
  mut pending_line : String
  stmts : Array[OpenUIStmt]
}

///|
pub fn OpenUIStreamParser::new() -> OpenUIStreamParser {
  { pending_line: "", stmts: [], }
}

///|
/// Feed streamed characters; statements commit atomically when a newline
/// closes them at delimiter depth 0 (supporting multi-line calls/arrays).
pub fn OpenUIStreamParser::push(
  self : OpenUIStreamParser,
  delta : String,
) -> Array[OpenUIStmt] {
  if delta.is_empty() {
    return []
  }
  self.pending_line = self.pending_line + delta
  let (raw_stmts, rem) = split_openui_statements(self.pending_line)
  self.pending_line = rem
  let committed : Array[OpenUIStmt] = []
  for raw in raw_stmts {
    match parse_openui_line(raw) {
      Some(stmt) => {
        self.stmts.push(stmt)
        committed.push(stmt)
      }
      None => ()
    }
  }
  committed
}

///|
/// Flush any remaining trailing statement when the openui fence closes.
pub fn OpenUIStreamParser::finish(
  self : OpenUIStreamParser,
) -> Array[OpenUIStmt] {
  if self.pending_line.trim().is_empty() {
    self.pending_line = ""
    return []
  }
  let line = self.pending_line
  self.pending_line = ""
  match parse_openui_line(line) {
    Some(stmt) => {
      self.stmts.push(stmt)
      [stmt]
    }
    None => []
  }
}

///|
pub fn OpenUIStreamParser::statements(
  self : OpenUIStreamParser,
) -> Array[OpenUIStmt] {
  self.stmts.copy()
}
