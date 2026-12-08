///|
/// Canonical provider-reported quota reading type from `colmugx/posoco`.
/// Re-exported here so existing devkit/provider callers keep their import path
/// while sharing one single type with `@posoco.QuotaPort`.
pub using @posoco {type QuotaReading}

///|
/// A source of authoritative provider quota readings. Implementations live
/// in provider adapter extensions, where the credentials and base URLs the
/// probe needs already reside; consumers (rate-limit guards, status bars)
/// depend only on this trait. `read` returning `Err` means the reading is
/// unavailable — never a fallback estimate. Window labels are provider-owned
/// opaque strings (examples seen: "5h", "weekly", "balance"); devkit defines
/// no label vocabulary and never interprets labels.
pub(open) trait QuotaSource {
  async fn read(Self) -> Result[Array[QuotaReading], String]
}

///|
priv struct QuotaPortAdapter {
  port : &@posoco.QuotaPort
}

///|
impl QuotaSource for QuotaPortAdapter with fn read(self : QuotaPortAdapter) -> Result[
  Array[QuotaReading],
  String,
] {
  self.port.read_quota()
}

///|
/// Adapt a `@posoco.QuotaPort` implementation into a `QuotaSource` so provider
/// extensions can implement the core port directly without duplicating adapter
/// glue.
pub fn quota_source_from_port(port : &@posoco.QuotaPort) -> &QuotaSource {
  QuotaPortAdapter::{ port, }
}

///|
/// Process-wide registry of named quota sources. Provider adapter extensions
/// register their source under their provider id on every factory
/// `build`/`refresh` that yields a configured provider, so each registration
/// is the latest credential snapshot (last write wins). Pull-style consumers
/// such as the `/status` command look the currently active provider id up at
/// command time and read the source live. There is deliberately no
/// unregistration on `Unconfigured` builds: a stale entry is never read
/// because consumers only query the active provider id.
let quota_registry_cell : Ref[Map[String, &QuotaSource]] = Ref::{
  val: Map::from_array([]),
}

///|
/// Register `source` under `id`, replacing any previous registration for
/// that id (last write wins).
pub fn quota_registry_register(id : String, source : &QuotaSource) -> Unit {
  quota_registry_cell.val[id] = source
}

///|
/// Register a `@posoco.QuotaPort` under `id`, replacing any previous
/// registration for that id (last write wins).
pub fn quota_registry_register_port(
  id : String,
  port : &@posoco.QuotaPort,
) -> Unit {
  quota_registry_register(id, quota_source_from_port(port))
}

///|
/// The source registered under `id`, or `None` when nothing is registered.
pub fn quota_registry_lookup(id : String) -> &QuotaSource? {
  quota_registry_cell.val.get(id)
}

///|
/// Drop the registration under `id`; a no-op for unknown ids.
pub fn quota_registry_unregister(id : String) -> Unit {
  quota_registry_cell.val.remove(id)
}
