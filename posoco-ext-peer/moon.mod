name = "colmugx/posoco-ext-peer"

version = "0.1.0"

readme = "README.mbt.md"

preferred_target = "native"

license = "Apache-2.0"

repository = "https://github.com/colmugx/posoco-extension"

keywords = [ "posoco", "peer", "m7", "protocol", "ipc" ]

description = "Host-neutral Cetas M7 contract: versioned descriptor, message/ack/reply frames, tool definitions, strict validation, and a 1 MiB bound"

import {
  "colmugx/posoco@0.27.0",
}

source = "src"

supported_targets = "+native +js"
