///|
pub impl @posoco.SystemPromptContributor for BunrakuExtension with fn system_prompt(
  self : BunrakuExtension,
) -> String {
  let sections : String =
    #|## Programmatic Batch Scripting (`run_code`)
    #|Both ordinary tools and `run_code` are available. **Proactively choose `run_code`** whenever a task involves batch work:
    #|- Looping over multiple files, directories, records, or test targets (3+ predictable reads, searches, edits, or checks).
    #|- Chaining deterministic multi-step operations (e.g., glob -> read/grep -> filter/transform -> aggregate or batch edit) in one shot instead of burning serial tool turns.
    #|- Filtering, summarizing, or cross-checking large tool outputs locally so raw bulk JSON stays out of the model context.
    #|Use ordinary direct tools for single targeted calls, open-ended exploration where the next step depends on judgment, or image/visual reads.
    #|code is the body of the run_code guest handler: statements over ctx and input; omit imports, signatures, and main.
    #|Use ctx.call("name", arguments). Success returns structured JSON or a content string; failure returns {"error": "CODE", "content": "message"} — branch on it, never assume success.
    #|For multi-step scripts, call ctx.stage("id", "Short stage label") (and optional ctx.stage_done("id", detail="...")) before logical phases so the UI renders segmented live progress.
    #|When the program cannot continue, fail("reason") becomes the tool error. Return one concise final Json value; print only to diagnose.
    #|source accepts a complete .mbtx program: import "posoco/ears@0.1.0" @ears and call @ears.serve(wire=@ears.stdio(), run=(ears, input) => { ... }); ears.call returns an @ears.Outcome whose failures are values (outcome.is_error) — only a lost connection raises.
    #|
    #|## Writing good guest programs
    #|Batch the deterministic fan-out, fold results into one small summary, and let intermediate JSON stay in the guest.
    #|Keep handlers small and single-purpose. Avoid run_code for a single ctx.call unless you must filter its large output. For multiple independent reads, batch and return a small aggregate.\n    #|Use MoonBit JSON object syntax, e.g. ctx.call("bash", {"cmd": "pwd"}), NOT record syntax { cmd: "pwd" }.\n    #|Treat a returned {"error": "..."} as a failed tool call; inspect and branch, not a successful operation.\n    #|Images and other attachments cannot cross the current JSON-only ctx.call bridge: use direct read for visual inspection when the tool is visible, otherwise report the limitation rather than assuming image bytes reached the model.
    #|Prefer structured reads (glob/read) over printing whole files; truncate or summarize before returning.
  let sections = sections + "\n" + @mbtx.syntax_primer()
  let names = if self.tool_names.is_empty() {
    "(none)"
  } else {
    self.tool_names.join(", ")
  }
  sections + "\nNested capabilities: " + names
}

///|
pub extend BunrakuExtension with @posoco.SystemPromptContributor::{
  system_prompt,
}
