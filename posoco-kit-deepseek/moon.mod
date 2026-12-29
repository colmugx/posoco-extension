name = "colmugx/posoco-kit-deepseek"

version = "0.1.0"

readme = "README.mbt.md"

repository = "https://github.com/colmugx/posoco-extension"

license = "Apache-2.0"

keywords = [ "posoco", "deepseek", "reasoning", "prefix-cache", "kit" ]

description = "Posoco DeepSeek kit — the client-side half of DeepSeek's serving contract: prefix-stable tool order and tail guidance, reasoning budget and collapse guards, bounded nonstream recovery, V4.1 effort mapping, two-tier KV-cache compaction, and ModelProfile integration"

source = "src"

import {
  "colmugx/posoco@0.28.5",
  "posoco/devkit@0.4.2",
  "colmugx/posoco-kit-model-profile@0.1.0",
  "colmugx/posoco-kit-compact-evict@0.1.0",
}
