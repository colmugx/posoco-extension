///|
/// Native backend codec: gzip via the pure-MoonBit
/// `moonbitlang/core/compress/gzip` codec. The Codex backend accepts
/// `Content-Encoding: gzip` on the streaming responses endpoint.
/// `@gzip.compress` defaults to the standard level-6 DEFLATE strategy and is
/// infallible; an oversized output is rejected by the shared strict-size gate
/// instead.
fn codex_compress_codec(raw : Bytes) -> (Bytes, String)? {
  Some((@gzip.compress(raw), "gzip"))
}
