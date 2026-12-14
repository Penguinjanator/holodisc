use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};

enum Operation {
    Command,
    Burn(Arc<AtomicBool>),
}

/// Hold the mutex only while changing ownership. The permit, not the lock,
/// follows a burn into the worker so cancellation never waits on the drive.
#[derive(Default)]
pub(crate) struct DriveAccess {
    active: Mutex<Option<Operation>>,
}

#[must_use]
pub(crate) struct DrivePermit(Arc<DriveAccess>);

impl DriveAccess {
    fn reserve(self: &Arc<Self>, operation: Operation) -> Result<DrivePermit, String> {
        let mut slot = self.active.lock().unwrap_or_else(|e| e.into_inner());
        match *slot {
            Some(Operation::Burn(_)) => {
                return Err(
                    "A burn is in progress. Wait for it to finish before starting another.".into(),
                )
            }
            Some(Operation::Command) => {
                return Err(
                    "The drive is busy. Wait for the current operation to finish and try again."
                        .into(),
                )
            }
            None => *slot = Some(operation),
        }
        Ok(DrivePermit(Arc::clone(self)))
    }

    pub(crate) fn command(self: &Arc<Self>) -> Result<DrivePermit, String> {
        self.reserve(Operation::Command)
    }

    pub(crate) fn begin_burn(self: &Arc<Self>) -> Result<(DrivePermit, Arc<AtomicBool>), String> {
        let cancel = Arc::new(AtomicBool::new(false));
        let permit = self.reserve(Operation::Burn(Arc::clone(&cancel)))?;
        Ok((permit, cancel))
    }

    pub(crate) fn cancel(&self) {
        if let Some(Operation::Burn(cancel)) =
            &*self.active.lock().unwrap_or_else(|e| e.into_inner())
        {
            cancel.store(true, Ordering::Relaxed);
        }
    }

    pub(crate) fn is_burning(&self) -> bool {
        matches!(
            *self.active.lock().unwrap_or_else(|e| e.into_inner()),
            Some(Operation::Burn(_))
        )
    }
}

impl Drop for DrivePermit {
    fn drop(&mut self) {
        *self.0.active.lock().unwrap_or_else(|e| e.into_inner()) = None;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reservation_protects_the_job_before_the_worker_starts() {
        let drive = Arc::new(DriveAccess::default());
        let (permit, cancel) = drive.begin_burn().unwrap();
        assert!(drive.is_burning());
        drive.cancel();
        assert!(drive.begin_burn().is_err());
        assert!(drive.command().is_err());
        assert!(cancel.load(Ordering::Relaxed));
        drop(permit);
        assert!(!drive.is_burning());
        drive.cancel();
        let (_next, next_cancel) = drive.begin_burn().unwrap();
        assert!(!next_cancel.load(Ordering::Relaxed));
        assert!(cancel.load(Ordering::Relaxed));
    }

    #[test]
    fn probe_and_eject_exclude_other_commands_and_burns() {
        let drive = Arc::new(DriveAccess::default());
        let command = drive.command().unwrap();
        assert!(!drive.is_burning());
        assert!(drive.command().is_err());
        assert!(drive.begin_burn().is_err());
        drop(command);
        assert!(drive.begin_burn().is_ok());
    }

    #[test]
    fn failed_worker_releases_the_drive_without_queueing_a_second_job() {
        let drive = Arc::new(DriveAccess::default());
        let (permit, _) = drive.begin_burn().unwrap();
        let (release, wait) = std::sync::mpsc::channel();
        let worker = std::thread::spawn(move || {
            let _guard = permit;
            wait.recv().unwrap();
            Err::<(), _>("probe failed")
        });
        assert!(drive.begin_burn().is_err());
        release.send(()).unwrap();
        assert_eq!(worker.join().unwrap(), Err("probe failed"));
        assert!(drive.command().is_ok());
    }
}
