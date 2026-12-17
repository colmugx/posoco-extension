///|
/// The permission gate's own read-only shell command policy for inspection
/// auto-approve. This table may diverge from other extensions' copies.

///|
let read_only_commands : Array[String] = [
  // POSIX / Unix inspection commands
  "ls", "cat", "head", "tail", "pwd", "cd", "echo", "printf", "wc", "file", "stat",
  "du", "df", "tree", "find", "fd", "grep", "rg", "ag", "which", "where", "whereis",
  "type", "whoami", "id", "groups", "uname", "arch", "hostname", "date", "uptime",
  "env", "printenv", "ps", "w", "who", "seq", "basename", "dirname", "realpath",
  "readlink", "md5", "md5sum", "shasum", "sha256sum", "cksum", "diff", "cmp", "jq",
  // PowerShell read-only cmdlets & aliases (matched case-insensitively)
  "get-childitem", "gci", "dir", "get-content", "gc", "get-location", "gl",
  "get-item", "gi", "get-itemproperty", "gp", "test-path", "resolve-path",
  "split-path", "join-path", "select-string", "sls", "select-object", "select",
  "where-object", "where", "measure-object", "measure", "sort-object", "sort",
  "group-object", "group", "format-table", "ft", "format-list", "fl",
  "format-wide", "fw", "out-string", "write-output", "write-host",
  "get-command", "gcm", "get-help", "get-alias", "gal", "get-process", "gps",
  "get-service", "gsv", "get-date", "get-filehash", "compare-object",
  "get-variable", "gv", "get-module", "gmo", "get-host", "get-culture",
  "convertto-json", "convertfrom-json",
]

///|
/// No `config`/`stash`/`worktree`: their write forms are indistinguishable
/// without flag analysis.
let git_read_only_subcommands : Array[String] = [
  "status", "diff", "log", "show", "blame", "branch", "tag", "remote", "describe",
  "shortlog", "grep", "ls-files", "rev-parse", "cat-file", "reflog", "annotate",
]

///|
fn is_shell_separator(c : Char) -> Bool {
  c == ';' || c == '|' || c == '&' || c == '\n'
}

///|
fn split_shell_segments(cmd : String) -> Array[String] {
  let segments : Array[String] = []
  let mut sb = StringBuilder()
  for c in cmd {
    if is_shell_separator(c) {
      let text = sb.to_string()
      if text.trim().length() > 0 {
        segments.push(text)
      }
      sb = StringBuilder()
      continue
    }
    sb.write_char(c)
  }
  let tail = sb.to_string()
  if tail.trim().length() > 0 {
    segments.push(tail)
  }
  segments
}

///|
fn first_two_words(text : String) -> (String, String?) {
  let words : Array[String] = []
  let mut sb = StringBuilder()
  let mut word_len = 0
  for c in text {
    if c == ' ' || c == '\t' || c == '\r' {
      if word_len > 0 {
        words.push(sb.to_string())
        sb = StringBuilder()
        word_len = 0
        if words.length() == 2 {
          break
        }
      }
      continue
    }
    sb.write_char(c)
    word_len += 1
  }
  if word_len > 0 && words.length() < 2 {
    words.push(sb.to_string())
  }
  match words.length() {
    0 => ("", None)
    1 => (words[0], None)
    _ => (words[0], Some(words[1]))
  }
}

///|
/// Read-only iff every segment (split on `&&`/`||`/`;`/`|`/`&`/newlines)
/// starts with an allowlisted command — `git` additionally requires a
/// read-only subcommand — and the raw text contains no `>` redirection or
/// `$(…)`/backtick substitution. Empty or unparseable input classifies as
/// mutating.
///
/// NOT a security boundary: flags and quotes are not analyzed, unknown
/// commands classify as mutating. Enforce with a permission layer.
///|
/// Strip benign stderr-to-null redirections (`2>$null`, `2>/dev/null`) before
/// checking for file-writing `>` operators so idiomatic PowerShell/POSIX
/// error suppression does not trigger false mutating prompts.
fn strip_benign_stderr_null_redirections(cmd : String) -> String {
  cmd
  .to_lower()
  .replace_all(old="2>$null", new="")
  .replace_all(old="2> $null", new="")
  .replace_all(old="2>/dev/null", new="")
  .replace_all(old="2> /dev/null", new="")
}

///|
fn shell_command_is_read_only(cmd : String) -> Bool {
  if cmd.trim().length() == 0 {
    return false
  }
  // Raw disqualifiers the segment scan cannot see.
  if strip_benign_stderr_null_redirections(cmd).contains(">") {
    return false
  }
  if cmd.contains("$(") || cmd.contains("`") {
    return false
  }
  for segment in split_shell_segments(cmd) {
    let (first, second) = first_two_words(segment)
    if first.length() == 0 {
      return false
    }
    let first_lower = first.to_lower()
    if first_lower == "git" {
      match second {
        Some(sub) =>
          if !git_read_only_subcommands.contains(sub.to_lower()) {
            return false
          }
        // Bare `git` prints usage; harmless.
        None => ()
      }
      continue
    }
    if !read_only_commands.contains(first_lower) {
      return false
    }
  }
  true
}
