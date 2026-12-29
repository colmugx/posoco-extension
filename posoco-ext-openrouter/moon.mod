name = "colmugx/posoco-ext-openrouter"

version = "0.1.0"

import {
  "colmugx/posoco@0.28.5",
  "posoco/devkit@0.4.1",
  "colmugx/posoco-kit-rate-limit@0.1.0",
  "posoco/kit-chat-completions@0.1.0",
  "colmugx/posoco-kit-compact-summary@0.1.0",
  "colmugx/posoco-kit-model-profile@0.1.0",
  "colmugx/posoco-kit-model-registry@0.1.0",
  "posoco/ext-llm@0.2.0",
  "posoco/ext-oauth@0.1.0",
}

readme = "README.mbt.md"

license = "Apache-2.0"

keywords = [
  "posoco",
  "openrouter",
  "chat-completions",
  "llm",
  "model-port",
  "streaming",
  "reasoning-details",
]

description = "Posoco OpenRouter Extension — dedicated /chat/completions ModelPort with reasoning_details acquisition and multi-turn replay"

source = "src"
