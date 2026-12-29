name = "colmugx/posoco-kit-kimi"

version = "0.1.0"

license = "Apache-2.0"

keywords = [ "posoco", "kimi", "responses", "prompt-cache", "kit" ]

description = "Posoco Kimi kit — model-family rules for Kimi/Moonshot models: call_id sanitization, Responses wire hygiene, prompt_cache_key derivation and rejection learning, KimiXml compaction, and ModelProfile integration"

source = "src"

import {
  "colmugx/posoco@0.28.5",
  "posoco/devkit@0.4.2",
  "colmugx/posoco-kit-model-profile@0.1.0",
  "posoco/kit-chat-completions@0.1.0",
  "colmugx/posoco-kit-compact-summary@0.1.0",
}
