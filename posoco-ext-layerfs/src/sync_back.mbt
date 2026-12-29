///|
/// Safe Sync-Back workflow: diff a LayerFS branch against its baseline (or
/// initial import commit for `main`), filter VCS/build artifacts by default,
/// and apply selected added/modified/removed files back to a real host folder.

///|
fn is_ignored_segment(seg : String) -> Bool {
  seg == ".git" ||
  seg == "_build" ||
  seg == "node_modules" ||
  seg == "target" ||
  seg == "__pycache__" ||
  seg == ".mooncakes" ||
  seg == ".venv" ||
  seg == ".DS_Store"
}

///|
/// Return true when a virtual LayerFS path belongs to VCS metadata or build
/// caches that should not be synced back onto the host repository by default.
pub fn is_sync_back_ignored(vpath : String) -> Bool {
  for seg_view in vpath.split("/") {
    let seg = seg_view.to_owned()
    if seg.is_empty() {
      continue
    }
    if is_ignored_segment(seg) {
      return true
    }
  }
  false
}

///|
/// Normalize a virtual path to a safe relative path, rejecting empty paths and
/// `..` traversal segments.
pub fn validate_sync_rel_path(vpath : String) -> String? {
  let clean : Array[String] = []
  for seg_view in vpath.split("/") {
    let seg = seg_view.to_owned()
    if seg.is_empty() || seg == "." {
      continue
    }
    if seg == ".." {
      return None
    }
    clean.push(seg)
  }
  if clean.is_empty() {
    None
  } else {
    Some(clean.join("/"))
  }
}

///|
fn host_parent_dir(path : String) -> String {
  let trimmed = strip_trailing_slashes(path)
  match trimmed.rev_find("/") {
    Some(0) | None => "/"
    Some(idx) => trimmed[:idx].to_owned()
  }
}

///|
fn is_delete_change(kind : String) -> Bool {
  let lower = kind.trim().to_owned().to_lower()
  lower == "removed" || lower == "deleted" || lower == "delete"
}

///|
/// Resolve the effective diff base for sync-back. When syncing the published
/// branch (`main`) against itself or with no explicit base, fall back to its
/// oldest commit (the initial import commit) so changes published to `main`
/// still appear cleanly.
pub async fn resolve_sync_back_from_ref(
  backend : &LayerFsBackend,
  config : LayerFsConfig,
  branch : String,
  from_ref : String,
) -> String noraise {
  let clean_branch = branch.trim().to_owned()
  let clean_from = from_ref.trim().to_owned()
  if !clean_from.is_empty() && clean_from != clean_branch {
    return clean_from
  }
  match backend.list_commits(config, clean_branch, 200) {
    Ok((commits, _)) if !commits.is_empty() => {
      let oldest = commits[commits.length() - 1].commit_id.trim().to_owned()
      if !oldest.is_empty() {
        oldest
      } else {
        clean_from
      }
    }
    _ => clean_from
  }
}

///|
/// Compute the list of changed files that would be synced back from `branch`
/// (relative to `from_ref`) onto `destination`.
pub async fn preview_sync_back(
  backend : &LayerFsBackend,
  config : LayerFsConfig,
  branch : String,
  from_ref : String,
  destination : String,
) -> Result[LayerFsSyncBackPreview, String] noraise {
  let proj_ref = layerfs_project_ref(config)
  if proj_ref.is_empty() {
    return Err("sync back requires a selected LayerFS project")
  }
  let clean_branch = if branch.trim().is_empty() {
    config.base_branch
  } else {
    branch.trim().to_owned()
  }
  let eff_from = resolve_sync_back_from_ref(
    backend, config, clean_branch, from_ref,
  )
  let clean_dest = strip_trailing_slashes(destination)
  let dest_exists = !clean_dest.is_empty() &&
    (@fs.exists(clean_dest) catch { _ => false })
  let diff = match
    backend.detailed_diff(config, clean_branch, eff_from, "") {
    Ok(d) => d
    Err(err) => return Err(err)
  }
  let items : Array[LayerFsSyncBackFile] = []
  for it in diff.items {
    if it.kind.trim().to_owned().to_lower() == "mtime" {
      continue
    }
    items.push({
      path: it.path,
      kind: it.kind,
      insertions: it.insertions,
      deletions: it.deletions,
      ignored: is_sync_back_ignored(it.path),
    })
  }
  Ok({
    project: proj_ref,
    branch: clean_branch,
    from_ref: eff_from,
    destination: clean_dest,
    destination_exists: dest_exists,
    items,
  })
}

///|
/// Export `branch` to a temporary directory and selectively apply added,
/// modified, and removed files onto `destination`. Never writes outside
/// `destination` and always cleans up its temporary export directory.
pub async fn apply_sync_back(
  backend : &LayerFsBackend,
  config : LayerFsConfig,
  branch : String,
  from_ref : String,
  destination : String,
  selected_paths : Array[String],
  include_ignored~ : Bool = false,
) -> Result[LayerFsSyncBackResult, String] noraise {
  let clean_dest = strip_trailing_slashes(destination)
  if clean_dest.is_empty() || clean_dest == "/" {
    return Err("sync back requires a valid non-root destination folder")
  }
  let exists = @fs.exists(clean_dest) catch { _ => false }
  if !exists {
    return Err("destination folder does not exist: " + clean_dest)
  }
  let preview = match
    preview_sync_back(backend, config, branch, from_ref, clean_dest) {
    Ok(p) => p
    Err(err) => return Err(err)
  }
  let filter_set : Map[String, Bool] = Map::from_array([])
  for p in selected_paths {
    let clean = p.trim().to_owned()
    if !clean.is_empty() {
      filter_set[clean] = true
    }
  }
  let has_explicit = !filter_set.is_empty()
  let to_apply : Array[LayerFsSyncBackFile] = []
  let skipped_files : Array[String] = []
  for item in preview.items {
    let keep = if has_explicit {
      filter_set.contains(item.path)
    } else {
      include_ignored || !item.ignored
    }
    if keep {
      to_apply.push(item)
    } else {
      skipped_files.push(item.path)
    }
  }
  if to_apply.is_empty() {
    return Ok({
      project: preview.project,
      branch: preview.branch,
      from_ref: preview.from_ref,
      destination: clean_dest,
      synced_files: [],
      removed_files: [],
      skipped_files,
    })
  }
  // Do NOT pre-create staging_dir: `layerfs project export` expects an absent
  // or empty directory and creates it atomically at finalize.
  layerfs_tmp_seq.val += 1
  let staging_dir = "/tmp/posoco_lfs_sync_\{@async.now()}_\{layerfs_tmp_seq.val}"
  match
    backend.export_project(
      config,
      preview.project,
      preview.branch,
      staging_dir,
    ) {
    Ok(_) => ()
    Err(err) => {
      cleanup_staging_dir(staging_dir)
      return Err(err)
    }
  }
  let synced_files : Array[String] = []
  let removed_files : Array[String] = []
  let mut apply_err : String? = None
  for item in to_apply {
    let rel = match validate_sync_rel_path(item.path) {
      Some(r) => r
      None => {
        skipped_files.push(item.path)
        continue
      }
    }
    let dst_path = clean_dest + "/" + rel
    if is_delete_change(item.kind) {
      let dst_exists = @fs.exists(dst_path) catch { _ => false }
      if dst_exists {
        let rm_res = @process.run(
          "rm",
          ["-rf", dst_path],
          stdin=Empty,
          stdout=Collect,
          stderr=Collect,
          no_console_window=true,
        ) catch {
          err => {
            apply_err = Some(
              "failed to remove '\{item.path}': " + err.to_string(),
            )
            break
          }
        }
        if rm_res.exit_code != 0 {
          apply_err = Some("failed to remove '\{item.path}' at \{dst_path}")
          break
        }
        removed_files.push(item.path)
      } else {
        skipped_files.push(item.path)
      }
      continue
    }
    let src_path = staging_dir + "/" + rel
    let src_exists = @fs.exists(src_path) catch { _ => false }
    if !src_exists {
      skipped_files.push(item.path)
      continue
    }
    let parent = host_parent_dir(dst_path)
    let mk_res = @process.run(
      "mkdir",
      ["-p", parent],
      stdin=Empty,
      stdout=Collect,
      stderr=Collect,
      no_console_window=true,
    ) catch {
      err => {
        apply_err = Some(
          "failed to create directory '\{parent}': " + err.to_string(),
        )
        break
      }
    }
    if mk_res.exit_code != 0 {
      apply_err = Some("failed to create directory '\{parent}'")
      break
    }
    let cp_res = @process.run(
      "cp",
      ["-Rp", src_path, dst_path],
      stdin=Empty,
      stdout=Collect,
      stderr=Collect,
      no_console_window=true,
    ) catch {
      err => {
        apply_err = Some("failed to copy '\{item.path}': " + err.to_string())
        break
      }
    }
    if cp_res.exit_code != 0 {
      let stderr = cp_res.stderr_text() catch { _ => "" }
      apply_err = Some(
        if stderr.trim().is_empty() {
          "failed to copy '\{item.path}'"
        } else {
          "failed to copy '\{item.path}': " + stderr.trim().to_owned()
        },
      )
      break
    }
    synced_files.push(item.path)
  }
  cleanup_staging_dir(staging_dir)
  match apply_err {
    Some(err) => Err(err)
    None =>
      Ok({
        project: preview.project,
        branch: preview.branch,
        from_ref: preview.from_ref,
        destination: clean_dest,
        synced_files,
        removed_files,
        skipped_files,
      })
  }
}
