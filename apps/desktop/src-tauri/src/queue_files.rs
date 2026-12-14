//! Session-only copies of file attachments. The editor may change or remove
//! its originals before a queued project reaches the front of the line.
use crate::iso_encoder::MixtapeDiskFile;
use serde::Serialize;
use std::collections::HashMap;
use std::fs::{self, File, OpenOptions};
use std::io::{self, Read};
use std::path::Path;
use std::sync::Mutex;
use tempfile::TempDir;

pub(crate) struct QueueFiles {
    // Removing the option on shutdown also rejects any late copy completion.
    jobs: Mutex<Option<HashMap<String, TempDir>>>,
}

impl Default for QueueFiles {
    fn default() -> Self {
        Self {
            jobs: Mutex::new(Some(HashMap::new())),
        }
    }
}

#[derive(Serialize)]
pub(crate) struct Snapshot {
    pub token: String,
    pub files: Vec<MixtapeDiskFile>,
}

// Open the entire batch before copying any bytes. An atomic replacement
// cannot redirect a pending file to the replacement path.
struct Source {
    input: File,
    original: fs::Metadata,
}

fn open_source(file: &MixtapeDiskFile) -> io::Result<Source> {
    // Check before opening, too, so selecting a pipe cannot block a worker.
    if !fs::metadata(&file.path)?.is_file() {
        return Err(io::Error::other("Choose a regular file."));
    }
    let input = File::open(&file.path)?;
    let before = input.metadata()?;
    before.modified()?;
    if !before.is_file() || before.len() != file.size_bytes {
        return Err(io::Error::other("The file changed. Add it again."));
    }
    Ok(Source {
        input,
        original: before,
    })
}

fn check_source(source: &Source, file: &MixtapeDiskFile) -> io::Result<()> {
    let path = fs::metadata(&file.path)?;
    let handle = source.input.metadata()?;
    let before = &source.original;
    for now in [&path, &handle] {
        if !now.is_file() || now.len() != before.len() || now.modified()? != before.modified()? {
            return Err(io::Error::other("The file changed. Add it again."));
        }
        #[cfg(unix)]
        {
            use std::os::unix::fs::MetadataExt;
            if now.dev() != before.dev()
                || now.ino() != before.ino()
                || now.ctime() != before.ctime()
                || now.ctime_nsec() != before.ctime_nsec()
            {
                return Err(io::Error::other("The file changed. Add it again."));
            }
        }
        #[cfg(windows)]
        if now.created()? != before.created()? {
            return Err(io::Error::other("The file changed. Add it again."));
        }
    }
    Ok(())
}

fn copy_checked(source: Source, file: &MixtapeDiskFile, dst: &Path) -> io::Result<()> {
    check_source(&source, file)?;
    let mut options = OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    let mut output = options.open(dst)?;
    let written = io::copy(
        &mut (&source.input).take(file.size_bytes.saturating_add(1)),
        &mut output,
    )?;
    check_source(&source, file)?;
    if written != file.size_bytes {
        return Err(io::Error::other("The file changed. Add it again."));
    }
    output.sync_all()
}

impl QueueFiles {
    fn reserve(&self, cache: &Path) -> Result<(String, std::path::PathBuf), String> {
        let prepare = || -> io::Result<TempDir> {
            fs::create_dir_all(cache)?;
            let mut builder = tempfile::Builder::new();
            builder.prefix("holodisc-queue-");
            #[cfg(unix)]
            {
                use std::os::unix::fs::PermissionsExt;
                builder.permissions(fs::Permissions::from_mode(0o700));
            }
            builder.tempdir_in(cache)
        };
        let dir = prepare().map_err(|e| format!("Could not prepare queued files: {e}"))?;
        let path = dir.path().to_owned();
        let token = uuid::Uuid::new_v4().to_string();
        let mut jobs = self.jobs.lock().map_err(|_| "The queue is unavailable.")?;
        jobs.as_mut()
            .ok_or("The queue is closed.")?
            .insert(token.clone(), dir);
        Ok((token, path))
    }

    pub fn snapshot(
        &self,
        cache: &Path,
        mut files: Vec<MixtapeDiskFile>,
    ) -> Result<Snapshot, String> {
        if files.is_empty() {
            return Err("No files to queue.".into());
        }
        // Register the directory before writing the first byte. Normal app
        // shutdown also removes in-flight copies, never the originals.
        let (token, dir) = self.reserve(cache)?;
        if let Err(error) = Self::stage(&dir, &mut files) {
            self.release(&token)?;
            return Err(error);
        }
        if self
            .jobs
            .lock()
            .map_err(|_| "The queue is unavailable.")?
            .is_none()
        {
            return Err("The queue is closed.".into());
        }
        Ok(Snapshot { token, files })
    }

    fn stage(dir: &Path, files: &mut [MixtapeDiskFile]) -> Result<(), String> {
        let sources = files
            .iter()
            .map(|file| {
                open_source(file).map_err(|e| format!("Could not queue {}: {e}", file.iso_name))
            })
            .collect::<Result<Vec<_>, _>>()?;
        for (index, (file, source)) in files.iter_mut().zip(sources).enumerate() {
            // Neither the source basename nor an ISO label is a local path.
            let dst = dir.join(index.to_string());
            copy_checked(source, file, &dst)
                .map_err(|e| format!("Could not queue {}: {e}", file.iso_name))?;
            file.path = dst
                .to_str()
                .ok_or("Could not read the cache path.")?
                .to_owned();
        }
        Ok(())
    }

    pub fn release(&self, token: &str) -> Result<(), String> {
        // Accept only an opaque handle issued by this process, never a path.
        let dir = self
            .jobs
            .lock()
            .map_err(|_| "The queue is unavailable.")?
            .as_mut()
            .and_then(|jobs| jobs.remove(token));
        if let Some(dir) = dir {
            dir.close()
                .map_err(|e| format!("Could not remove queued files: {e}"))?;
        }
        Ok(())
    }

    pub fn close(&self) {
        if let Ok(mut jobs) = self.jobs.lock() {
            jobs.take();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;

    fn attachment(path: &Path) -> MixtapeDiskFile {
        MixtapeDiskFile {
            path: path.to_str().unwrap().into(),
            iso_name: "../outside".into(),
            size_bytes: 5,
        }
    }

    #[test]
    fn queued_files_survive_edits_and_only_a_token_can_release_them() {
        let root = tempfile::tempdir().unwrap();
        let cache = root.path().join("cache");
        let src = root.path().join("original");
        fs::write(&src, b"first").unwrap();
        let store = QueueFiles::default();
        let a = store.snapshot(&cache, vec![attachment(&src)]).unwrap();
        fs::write(&src, b"later").unwrap();
        let b = store.snapshot(&cache, vec![attachment(&src)]).unwrap();
        let path = Path::new(&a.files[0].path);
        assert!(path.starts_with(&cache));
        assert_eq!(a.files[0].iso_name, "../outside");
        store.release(src.to_str().unwrap()).unwrap();
        store.release(path.to_str().unwrap()).unwrap();
        assert_eq!(fs::read(path).unwrap(), b"first");
        assert_eq!(fs::read(&b.files[0].path).unwrap(), b"later");
        store.release(&a.token).unwrap();
        store.release(&a.token).unwrap();
        assert!(!path.exists());
        assert!(Path::new(&b.files[0].path).exists());
        store.close();
        assert!(!Path::new(&b.files[0].path).exists());
        assert!(store.snapshot(&cache, vec![attachment(&src)]).is_err());
        assert_eq!(fs::read(&src).unwrap(), b"later");
    }

    #[test]
    fn equal_length_change_between_copies_is_rejected() {
        let root = tempfile::tempdir().unwrap();
        let path = root.path().join("second");
        let label = attachment(&path);
        fs::write(&path, b"first").unwrap();
        let source = open_source(&label).unwrap();
        let writer = File::create(&path).unwrap();
        (&writer).write_all(b"later").unwrap();
        writer
            .set_modified(std::time::SystemTime::UNIX_EPOCH + std::time::Duration::from_secs(10))
            .unwrap();
        drop(writer);
        let dst = root.path().join("snapshot");
        assert!(copy_checked(source, &label, &dst).is_err());
        assert!(!dst.exists());
    }

    #[test]
    fn closing_with_an_incomplete_job_removes_only_staged_bytes() {
        let root = tempfile::tempdir().unwrap();
        let src = root.path().join("original");
        fs::write(&src, b"first").unwrap();
        let store = QueueFiles::default();
        let (_, dir) = store.reserve(&root.path().join("cache")).unwrap();
        let mut partial = File::create(dir.join("0")).unwrap();
        partial.write_all(b"par").unwrap();
        store.close();
        drop(partial);
        assert!(!dir.exists());
        assert_eq!(fs::read(src).unwrap(), b"first");
    }

    #[test]
    fn invalid_attachment_rolls_back_the_entire_copy() {
        let root = tempfile::tempdir().unwrap();
        let cache = root.path().join("cache");
        let src = root.path().join("original");
        fs::write(&src, b"first").unwrap();
        let store = QueueFiles::default();
        let mut changed = attachment(&src);
        changed.size_bytes += 1;
        for invalid in [
            attachment(root.path()),
            attachment(&root.path().join("missing")),
            changed,
        ] {
            assert!(store
                .snapshot(&cache, vec![attachment(&src), invalid])
                .is_err());
            assert_eq!(fs::read_dir(&cache).unwrap().count(), 0);
        }
    }
}
