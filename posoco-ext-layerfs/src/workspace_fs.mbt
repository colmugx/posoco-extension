///|
/// `LayerFsWorkspaceFs` — Posoco `WorkspaceFs` adapter routing paths inside a
/// bound project root transparently through `layerfs file *` on the active
/// session branch (atomic commit on every write), while delegating external
/// paths (e.g. `~/.scena/...`, `/tmp/...`) to the fallback host `WorkspaceFs`.

///|
fn trim_trailing_slash(raw : String) -> String {
  let mut s = raw.trim().to_owned()
  while s.length() > 1 && s.has_suffix("/") {
    s = s[:s.length() - 1].to_owned()
  }
  s
}

///|
fn normalize_vpath_segments(raw : String) -> String? {
  let parts : Array[String] = []
  for seg in raw.split("/") {
    let s = seg.to_owned()
    if s.is_empty() || s == "." {
      continue
    }
    if s == ".." {
      if parts.is_empty() {
        return None
      }
      ignore(parts.pop())
      continue
    }
    parts.push(s)
  }
  if parts.is_empty() {
    Some("/")
  } else {
    Some("/" + parts.join("/"))
  }
}

///|
/// Map a host or relative path inside `workspace_root` to a LayerFS virtual
/// path starting with `/`. Returns `None` for paths outside `workspace_root`
/// (including sibling prefixes like `/repo-other` and `..` escapes).
pub fn map_host_path_to_layerfs(
  workspace_root : String,
  path : String,
) -> String? {
  let root = trim_trailing_slash(workspace_root)
  let clean = path.trim().to_owned()
  if root.is_empty() || clean.is_empty() {
    return None
  }
  if clean == "." {
    return Some("/")
  }
  if clean.has_prefix("/") {
    let norm = trim_trailing_slash(clean)
    if norm == root {
      return Some("/")
    }
    let prefix = if root == "/" { "/" } else { root + "/" }
    if norm.has_prefix(prefix) {
      let rel = norm[prefix.length():].to_owned()
      return normalize_vpath_segments(rel)
    }
    return None
  }
  normalize_vpath_segments(clean)
}

///|
fn vpath_to_host_path(workspace_root : String, vpath : String) -> String {
  let root = trim_trailing_slash(workspace_root)
  let clean = if vpath.has_prefix("/") { vpath[1:].to_owned() } else { vpath }
  if clean.is_empty() {
    root
  } else if root == "/" {
    "/" + clean
  } else {
    root + "/" + clean
  }
}

///|
fn vpath_parent(vpath : String) -> String {
  let trimmed = trim_trailing_slash(vpath)
  match trimmed.rev_find("/") {
    Some(0) | None => "/"
    Some(idx) => trimmed[:idx].to_owned()
  }
}

///|
fn layerfs_kind_to_workspace(raw : String) -> @workspace.WorkspaceFileKind {
  match raw.to_lower() {
    "dir" | "directory" => @workspace.WorkspaceFileKind::Dir
    "symlink" | "link" => @workspace.WorkspaceFileKind::Symlink
    "file" | "regular" => @workspace.WorkspaceFileKind::File
    _ => @workspace.WorkspaceFileKind::Other
  }
}

///|
fn ws_err(msg : String) -> @workspace.WorkspaceFsError {
  @workspace.WorkspaceFsError::WorkspaceFsError(msg)
}

///|
pub struct LayerFsWorkspaceFs {
  backend : &LayerFsBackend
  config : LayerFsConfig
  workspace_root : String
  branch_ref : Ref[String]
  fallback : &@workspace.WorkspaceFs
}

///|
pub fn LayerFsWorkspaceFs::new(
  backend : &LayerFsBackend,
  config : LayerFsConfig,
  workspace_root~ : String,
  branch_ref~ : Ref[String],
  fallback~ : &@workspace.WorkspaceFs,
) -> LayerFsWorkspaceFs {
  { backend, config, workspace_root, branch_ref, fallback, }
}

///|
pub impl @workspace.WorkspaceFs for LayerFsWorkspaceFs with fn exists(
  self : LayerFsWorkspaceFs,
  path : String,
) -> Bool {
  match map_host_path_to_layerfs(self.workspace_root, path) {
    None => self.fallback.exists(path)
    Some(vpath) =>
      match self.backend.file_stat(self.config, self.branch_ref.val, vpath) {
        Ok(Some(_)) => true
        Ok(None) => false
        Err(err) => raise ws_err(err)
      }
  }
}

///|
pub impl @workspace.WorkspaceFs for LayerFsWorkspaceFs with fn kind(
  self : LayerFsWorkspaceFs,
  path : String,
  follow_symlink~ : Bool,
) -> @workspace.WorkspaceFileKind {
  match map_host_path_to_layerfs(self.workspace_root, path) {
    None => self.fallback.kind(path, follow_symlink~)
    Some(vpath) =>
      match self.backend.file_stat(self.config, self.branch_ref.val, vpath) {
        Ok(Some(st)) => layerfs_kind_to_workspace(st.kind)
        Ok(None) => raise ws_err("not found: " + vpath)
        Err(err) => raise ws_err(err)
      }
  }
}

///|
pub impl @workspace.WorkspaceFs for LayerFsWorkspaceFs with fn read_file(
  self : LayerFsWorkspaceFs,
  path : String,
) -> String {
  match map_host_path_to_layerfs(self.workspace_root, path) {
    None => self.fallback.read_file(path)
    Some(vpath) =>
      match self.backend.file_read(self.config, self.branch_ref.val, vpath) {
        Ok(content) => content
        Err(err) => raise ws_err(err)
      }
  }
}

///|
pub impl @workspace.WorkspaceFs for LayerFsWorkspaceFs with fn write_file(
  self : LayerFsWorkspaceFs,
  path : String,
  content : String,
) -> Unit {
  match map_host_path_to_layerfs(self.workspace_root, path) {
    None => self.fallback.write_file(path, content)
    Some(vpath) => {
      let parent = vpath_parent(vpath)
      if parent != "/" {
        ignore(
          self.backend.file_mkdir(self.config, self.branch_ref.val, parent),
        )
      }
      match
        self.backend.file_write(
          self.config,
          self.branch_ref.val,
          vpath,
          content,
          "write " + vpath,
        ) {
        Ok(_) => ()
        Err(err) => raise ws_err(err)
      }
    }
  }
}

///|
pub impl @workspace.WorkspaceFs for LayerFsWorkspaceFs with fn write_file_atomic(
  self : LayerFsWorkspaceFs,
  path : String,
  content : String,
) -> Unit {
  match map_host_path_to_layerfs(self.workspace_root, path) {
    None => self.fallback.write_file_atomic(path, content)
    Some(_) =>
      // Every LayerFS `file write` is already an atomic commit.
      @workspace.WorkspaceFs::write_file(self, path, content)
  }
}

///|
pub impl @workspace.WorkspaceFs for LayerFsWorkspaceFs with fn remove(
  self : LayerFsWorkspaceFs,
  path : String,
) -> Unit {
  match map_host_path_to_layerfs(self.workspace_root, path) {
    None => self.fallback.remove(path)
    Some(vpath) =>
      match self.backend.file_rm(self.config, self.branch_ref.val, vpath) {
        Ok(_) => ()
        Err(err) => raise ws_err(err)
      }
  }
}

///|
pub impl @workspace.WorkspaceFs for LayerFsWorkspaceFs with fn rename(
  self : LayerFsWorkspaceFs,
  from : String,
  to_ : String,
  replace~ : Bool,
) -> Unit {
  match
    (
      map_host_path_to_layerfs(self.workspace_root, from),
      map_host_path_to_layerfs(self.workspace_root, to_),
    ) {
    (Some(vfrom), Some(vto)) => {
      if replace {
        match self.backend.file_stat(self.config, self.branch_ref.val, vto) {
          Ok(Some(_)) =>
            ignore(self.backend.file_rm(self.config, self.branch_ref.val, vto))
          _ => ()
        }
      }
      match self.backend.file_mv(self.config, self.branch_ref.val, vfrom, vto) {
        Ok(_) => ()
        Err(err) => raise ws_err(err)
      }
    }
    (None, None) => self.fallback.rename(from, to_, replace~)
    _ =>
      raise ws_err(
        "cannot rename across LayerFS workspace boundary: \{from} -> \{to_}",
      )
  }
}

///|
pub impl @workspace.WorkspaceFs for LayerFsWorkspaceFs with fn realpath(
  self : LayerFsWorkspaceFs,
  path : String,
) -> String {
  match map_host_path_to_layerfs(self.workspace_root, path) {
    None => self.fallback.realpath(path)
    Some(vpath) => vpath_to_host_path(self.workspace_root, vpath)
  }
}

///|
pub impl @workspace.WorkspaceFs for LayerFsWorkspaceFs with fn readdir(
  self : LayerFsWorkspaceFs,
  path : String,
  include_hidden~ : Bool,
) -> Array[String] {
  match map_host_path_to_layerfs(self.workspace_root, path) {
    None => self.fallback.readdir(path, include_hidden~)
    Some(vpath) =>
      match self.backend.file_list(self.config, self.branch_ref.val, vpath) {
        Ok(items) => {
          let names : Array[String] = []
          for item in items {
            if !include_hidden && item.name.has_prefix(".") {
              continue
            }
            names.push(item.name)
          }
          names
        }
        Err(err) => raise ws_err(err)
      }
  }
}

///|
pub impl @workspace.WorkspaceFs for LayerFsWorkspaceFs with fn walk(
  self : LayerFsWorkspaceFs,
  root : String,
  callback : async (String, Array[String]) -> Unit,
) -> Unit {
  match map_host_path_to_layerfs(self.workspace_root, root) {
    None => self.fallback.walk(root, callback)
    Some(start_vpath) => {
      let queue : Array[String] = [start_vpath]
      while !queue.is_empty() {
        let cur = queue.remove(0)
        let entries = match
          self.backend.file_list(self.config, self.branch_ref.val, cur) {
          Ok(list) => list
          Err(err) => raise ws_err(err)
        }
        let names : Array[String] = []
        let subdirs : Array[String] = []
        for entry in entries {
          names.push(entry.name)
          match layerfs_kind_to_workspace(entry.kind) {
            @workspace.WorkspaceFileKind::Dir => {
              let child = if cur == "/" {
                "/\{entry.name}"
              } else {
                "\{cur}/\{entry.name}"
              }
              subdirs.push(child)
            }
            _ => ()
          }
        }
        let host_dir = vpath_to_host_path(self.workspace_root, cur)
        callback(host_dir, names) catch {
          err => raise ws_err(err.to_string())
        }
        for sd in subdirs {
          queue.push(sd)
        }
      }
    }
  }
}

///|
pub impl @workspace.WorkspaceFs for LayerFsWorkspaceFs with fn mkdir(
  self : LayerFsWorkspaceFs,
  path : String,
  recursive~ : Bool,
) -> Unit {
  match map_host_path_to_layerfs(self.workspace_root, path) {
    None => self.fallback.mkdir(path, recursive~)
    Some(vpath) =>
      match self.backend.file_mkdir(self.config, self.branch_ref.val, vpath) {
        Ok(_) => ()
        Err(err) => raise ws_err(err)
      }
  }
}

///|
pub extend LayerFsWorkspaceFs with @workspace.WorkspaceFs::{
  exists,
  kind,
  read_file,
  write_file,
  write_file_atomic,
  remove,
  rename,
  realpath,
  readdir,
  walk,
  mkdir,
}
