///|
pub(all) struct RecordingUiPort {
  mut rendered : Array[@port.UiRender]
  mut scripted_responses : Array[@port.UiResponse]
  mut unsupported_mode : Bool
  mut descriptor : @port.UiDescriptor
}

///|
pub fn RecordingUiPort::RecordingUiPort(
  responses~ : Array[@port.UiResponse] = [],
) -> RecordingUiPort {
  {
    rendered: [],
    scripted_responses: responses.copy(),
    unsupported_mode: false,
    descriptor: @port.UiDescriptor::empty(),
  }
}

///|
pub fn RecordingUiPort::rendered_intents(
  self : RecordingUiPort,
) -> Array[@port.UiRender] {
  self.rendered.copy()
}

///|
pub impl @port.UiPort for RecordingUiPort with fn ui_descriptor(self) -> @port.UiDescriptor {
  self.descriptor
}

///|
pub impl @port.UiPort for RecordingUiPort with fn render(
  self,
  intent : @port.UiRender,
) -> Unit {
  self.rendered.push(intent)
}

///|
pub impl @port.UiPort for RecordingUiPort with fn request(
  self,
  _req : @port.UiRequest,
) -> @port.UiResponse {
  if self.unsupported_mode {
    raise Unsupported(detail="RecordingUiPort is in unsupported_mode")
  }
  if self.scripted_responses.length() == 0 {
    raise Unsupported(
      detail="RecordingUiPort script exhausted; no response for request",
    )
  }
  self.scripted_responses.remove(0)
}

///|
pub extend RecordingUiPort with @port.UiPort::{ui_descriptor, render, request}
