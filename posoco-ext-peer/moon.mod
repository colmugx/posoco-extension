name = "colmugx/posoco-ext-peer"

version = "0.1.0"

readme = "README.mbt.md"

preferred_target = "native"

license = "Apache-2.0"

repository = "https://github.com/colmugx/posoco-extension"

keywords = [ "posoco", "peer", "m7", "protocol", "ipc" ]

description = "Host-neutral Cetas M7 protocol, tool definitions, and peer turn policy"

import {
  "colmugx/posoco@0.28.2",
  "posoco/devkit@0.4.2",
}

source = "src"

supported_targets = "+native +js"
