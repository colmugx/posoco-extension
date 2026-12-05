name = "colmugx/posoco-ext-agileteam"

version = "0.1.0"

import {
  "colmugx/posoco@0.28.1",
  "colmugx/posoco-ext-board@0.2.0",
  "colmugx/posoco-ext-team@0.1.0",
  "colmugx/posoco-ext-askquestion@0.1.0",
  "colmugx/fuwaroid@0.4.0",
  "posoco/devkit@0.4.2",
  "moonbitlang/x@0.5.9",
}

readme = "README.mbt.md"

license = "Apache-2.0"

repository = "https://github.com/colmugx/posoco-extension"

keywords = [ "posoco", "agileteam", "board", "orchestration", "realtime" ]

description = "Agile team orchestration preset built over posoco-ext-board and posoco-ext-team for Cetas"

source = "src"

preferred_target = "native"

supported_targets = "+native+js"
