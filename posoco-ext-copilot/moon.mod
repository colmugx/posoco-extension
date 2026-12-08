name = "colmugx/posoco-ext-copilot"

version = "0.1.0"

import {
  "colmugx/posoco@0.28.2",
  "posoco/devkit@0.4.1",
  "colmugx/posoco-kit-rate-limit@0.1.0",
  "posoco/ext-llm@0.2.0",
  "posoco/ext-oauth@0.1.0",
  "colmugx/posoco-ext-custom@0.1.0",
}

readme = "README.mbt.md"

repository = "https://github.com/colmugx/posoco-extension"

license = "Apache-2.0"

keywords = [
  "posoco",
  "copilot",
  "oauth",
  "subscription",
  "quota",
  "model-port",
  "provider-factory",
]

description = "Experimental GitHub Copilot subscription provider with device OAuth, account catalog discovery, quota reporting, and typed rate-limit recovery"

source = "src"
