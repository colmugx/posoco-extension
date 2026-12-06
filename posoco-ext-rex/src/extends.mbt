///|
pub extend RexReporter with @posoco.Observer::{on_event}

///|
pub extend RexReporter with @posoco.Lifecycle::{on_shutdown}

///|
pub extend RexReporter with @posoco.SystemPromptContributor::{system_prompt}

///|
pub extend RexReporter with @posoco.Extension::{extension_id, manifest}
