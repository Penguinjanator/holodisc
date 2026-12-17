//! MMC-5 optical burning state machine for BD-R (25 GB) and DVD-R / DVD+R (4.7 GB).

use serde::{Deserialize, Serialize};
use std::fs::File;
use std::io::Read;
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::thread;
use std::time::{Duration, Instant};

use crate::mmc::{
    cd_mode1_parameters, close_track_session, current_profile, detected_format_for_profile, get_configuration,
    get_performance_write_speeds, has_real_time_streaming_feature, inquiry, is_bdr_srm_profile,
    is_cd_profile, is_dvdr_profile, mode_select_write_parameters, mode_sense_write_parameters, parse_atip, parse_bd_disc_media_id,
    parse_bd_polarity, BdPolarity, parse_disc_information, parse_format_capacities,
    parse_inquiry, write_speeds_kbs, matches_bd_rate, parse_track_information, performance_descriptor,
    prevent_allow_medium_removal, profile_name, read_atip, read_bd_disc_information, read_disc_information,
    read_format_capacities, read_track_information, send_opc_information, set_cd_speed, set_streaming,
    start_stop_unit, synchronize_cache, test_unit_ready, write10, write12, BurnSpeed,
    CloseFunction, DiscFormat, FormatCapacity, Opcode, SenseCode, TrackInformation, BD_ONE_X_KBS,
    BYTES_PER_SECTOR, CD_ONE_X_KBS, DVD_ONE_X_KBS, FEATURE_REAL_TIME_STREAMING,
    PAYLOAD_BYTES_PER_CLUSTER, PROFILE_DVD_PLUS_R, SECTORS_PER_CLUSTER,
};
use crate::transport::{MmcTransport, ScsiResult, TransferDirection};

/// GET CONFIGURATION feature header: data length (4 bytes), reserved (2), current profile (2).
const CONFIG_HEADER_BYTES: usize = 8;
/// Bytes a READ DISC INFORMATION reply must carry before its disc status is trusted
/// (parity with OpticalBurner.swift `read(minimumLength: 34)`).
const DISC_INFO_MIN_BYTES: usize = 34;
/// Bytes a READ TRACK INFORMATION reply must carry before track start, NWA and free blocks are
/// trusted (parity with OpticalBurner.swift `readTrackInformation(minimumLength: 36)`).
const TRACK_INFO_MIN_BYTES: usize = 36;

/// SET STREAMING (B6h), SET CD SPEED (BBh) and SEND OPC INFORMATION (54h) are optional burn-setup
/// commands: a drive that does not implement them still burns, at its own speed and write power.
/// They are the only commands whose failure a burn may skip, and only when the drive reports the
/// command itself as unsupported (`SenseCode::is_unsupported_command`). Every other command error
/// propagates (parity with OpticalBurner.swift `skipIf: { $0.isUnsupportedCommand }`).
fn may_ignore_unsupported_command(opcode: u8) -> bool {
    opcode == Opcode::SetStreaming as u8
        || opcode == Opcode::SetCdSpeed as u8
        || opcode == Opcode::SendOpcInformation as u8
}

/// True when the rejection `sense` of `cdb` may be skipped (see `may_ignore_unsupported_command`).
fn is_skippable_optional_failure(cdb: &[u8], sense: Option<SenseCode>) -> bool {
    cdb.first().is_some_and(|&op| may_ignore_unsupported_command(op))
        && sense.is_some_and(SenseCode::is_unsupported_command)
}

/// BD-R zero-spare-area verdict from READ FORMAT CAPACITIES: only an explicit "unformatted media"
/// descriptor proves the disc has no spare areas. A failed or unrecognised reply proves nothing,
/// so it reads as "has spare areas" and blocks the burn (parity with OpticalBurner.swift
/// `format?.isUnformatted ?? false`).
fn bdr_has_zero_spare_areas(capacity: Option<FormatCapacity>) -> bool {
    capacity.is_some_and(|c| c.is_unformatted())
}

/// Check made before a write at `lba` is replayed (smaller batch) or re-issued with another command
/// (WRITE(12) -> WRITE(10)): the drive must vouch for a Next Writable Address equal to `lba`.
fn nwa_permits_write_at(nwa_valid: bool, next_writable_address: u32, lba: u32) -> Result<(), String> {
    if !nwa_valid {
        return Err("the drive reports no valid next writable address (NWA)".to_string());
    }
    if next_writable_address != lba {
        return Err(format!(
            "next writable address is LBA {next_writable_address}, not LBA {lba}"
        ));
    }
    Ok(())
}

/// Readable reason a SCSI command did not succeed.
fn describe_failure(res: &ScsiResult) -> String {
    if let Some(sense) = res.sense {
        sense.message()
    } else if let Some(err) = &res.transport_error {
        err.clone()
    } else {
        format!("SCSI status 0x{:02X}", res.scsi_status)
    }
}

fn with_close_history(message: String, earlier: &[String]) -> String {
    if earlier.is_empty() {
        message
    } else {
        format!("{message} Earlier: {}.", earlier.join(". "))
    }
}

/// A command sent by `BurnSession::run_once_and_poll_ready` that did not complete.
#[derive(Debug, Clone)]
struct CommandFailure {
    /// Sense data of the command's own rejection. `None` for a transport error, or when the drive
    /// took the command but then failed the TEST UNIT READY poll.
    rejected_with: Option<SenseCode>,
    message: String,
}

impl From<CommandFailure> for String {
    fn from(failure: CommandFailure) -> String {
        failure.message
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DiscProbe {
    pub ready: bool,
    pub profile: u16,
    pub profile_name: String,
    pub detected_format: Option<DiscFormat>,
    pub disc_status: u8,
    pub is_blank: bool,
    pub zero_spare_areas: bool,
    pub supports_streaming_write12: bool,
    pub max_write_speed_kbs: Option<u32>,
    pub max_write_speed_x: Option<u32>,
    pub advertised_bd_speeds: Vec<BurnSpeed>,
    pub capacity_blocks: Option<u32>,
    pub media_id: Option<String>,
    #[serde(default)]
    pub bd_polarity: Option<BdPolarity>,
    pub track_start_lba: Option<u32>,
    pub nwa_valid: Option<bool>,
    pub next_writable_address: Option<u32>,
    pub free_blocks: Option<u32>,
    pub vendor: String,
    pub product: String,
    pub revision: String,
    pub warning: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum BurnStage {
    Probing,
    SettingSpeed,
    Calibrating,
    Writing,
    Synchronizing,
    ClosingTrack,
    Finalizing,
    Ejecting,
    Completed,
    Cancelled,
    Failed,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct BurnProgress {
    pub stage: BurnStage,
    /// True only when the drive acknowledged ejection after a successful burn.
    #[serde(default)]
    pub ejected: bool,
    /// Full-image staging runs before the drive is opened. Written counts stay zero.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub preparation_percent: Option<u8>,
    pub clusters_written: u64,
    pub total_clusters: u64,
    pub bytes_written: u64,
    pub total_bytes: u64,
    pub radius_mm: f64,
    pub speed_mb_s: f64,
    pub requested_kbs: Option<u32>,
    pub drive_start_kbs: Option<u32>,
    pub drive_end_kbs: Option<u32>,
    pub elapsed_secs: f64,
    pub used_write10_fallback: bool,
    pub message: String,
}

/// Matches the tuple passed by the drive profile database.
pub type ExpectedDrive = (String, String, String, String, BurnSpeed);

impl DiscProbe {
    // Independent of the optional BD-R calibration profile. A drive letter or
    // device node can be reused while a full image is being staged.
    pub(crate) fn identifies_writer(&self) -> bool {
        !self.product.trim_matches(|c: char| c.is_whitespace() || c == '\0').is_empty()
    }

    fn matches_selection(&self, selected: &Self) -> bool {
        selected.ready && selected.is_blank && selected.identifies_writer()
            && self.vendor == selected.vendor && self.product == selected.product
            && self.revision == selected.revision && self.profile == selected.profile
            && self.media_id == selected.media_id && self.bd_polarity == selected.bd_polarity
            && self.free_blocks == selected.free_blocks
    }

    fn matches_drive(&self, expected: &ExpectedDrive, speed: BurnSpeed) -> bool {
        let normalize = |text: &str| text.trim().to_ascii_uppercase();
        self.ready && self.is_blank && self.profile == crate::mmc::PROFILE_BD_R_SRM
            && speed != BurnSpeed::Max && speed == expected.4
            && normalize(&self.vendor) == expected.0
            && normalize(&self.product) == expected.1
            && normalize(&self.revision) == expected.2
            && self.media_id.as_deref().is_some_and(|id| normalize(id) == expected.3)
    }
}

pub struct BurnSession<'a> {
    transport: &'a mut dyn MmcTransport,
    poll_interval: Duration,
    expected_format: Option<DiscFormat>,
    expected_drive: Option<ExpectedDrive>,
    selected_disc: Option<DiscProbe>,
}

impl<'a> BurnSession<'a> {
    pub fn new(transport: &'a mut dyn MmcTransport) -> Self {
        Self {
            transport,
            poll_interval: Duration::from_millis(250),
            expected_format: None,
            expected_drive: None,
            selected_disc: None,
        }
    }

    pub fn with_expected_format(mut self, format: DiscFormat) -> Self {
        self.expected_format = Some(format);
        self
    }

    pub fn with_expected_drive(mut self, expected: Option<ExpectedDrive>) -> Self {
        self.expected_drive = expected;
        self
    }

    pub(crate) fn with_selected_disc(mut self, selected: Option<DiscProbe>) -> Self {
        self.selected_disc = selected;
        self
    }

    pub fn with_poll_interval(mut self, interval: Duration) -> Self {
        self.poll_interval = interval;
        self
    }

    fn exec_write_retry(
        &mut self,
        cdb: &[u8],
        buf: &mut [u8],
        timeout_ms: u32,
        cancelled: impl Fn() -> bool,
    ) -> Option<ScsiResult> {
        let retry_sleep = self.poll_interval.min(Duration::from_millis(25));
        for attempt in 0..800 {
            // A read or a busy-drive retry can take seconds. Never send the
            // next buffer if Cancel arrived while waiting.
            if cancelled() { return None; }
            let res = self.transport.execute(
                cdb,
                TransferDirection::Write,
                Some(buf),
                timeout_ms,
            );
            if res.ok {
                return Some(res);
            }
            if let Some(sense) = res.sense {
                if sense.is_becoming_ready() && attempt < 799 {
                    thread::sleep(retry_sleep);
                    continue;
                }
            }
            return Some(res);
        }
        Some(ScsiResult::transport_err("Drive stayed busy during write past retry window"))
    }

    /// Send `cdb` exactly once, then poll TEST UNIT READY while the drive reports "becoming
    /// ready". For commands that change the disc or the drive's write state (SET STREAMING,
    /// SEND OPC, SYNCHRONIZE CACHE, CLOSE TRACK/SESSION, FINALIZE), which must never be issued
    /// twice. The only re-send is for a UNIT ATTENTION on the first try, which the drive reports
    /// instead of executing the command.
    fn run_once_and_poll_ready(
        &mut self,
        name: &str,
        cdb: &[u8],
        dir: TransferDirection,
        mut buf: Option<&mut [u8]>,
        timeout_ms: u32,
        poll_deadline_secs: u64,
    ) -> Result<(), CommandFailure> {
        let mut res = self.transport.execute(cdb, dir, buf.as_deref_mut(), timeout_ms);
        if !res.ok && res.sense.is_some_and(SenseCode::is_unit_attention) {
            res = self.transport.execute(cdb, dir, buf.as_deref_mut(), timeout_ms);
        }
        if !res.ok && !res.sense.is_some_and(SenseCode::is_becoming_ready) {
            return Err(CommandFailure {
                rejected_with: res.sense,
                message: format!("{name} failed: {}", describe_failure(&res)),
            });
        }
        let deadline = Instant::now() + Duration::from_secs(poll_deadline_secs);
        let mut unit_attentions = 0u8;
        loop {
            let tur = self.transport.execute(&test_unit_ready(), TransferDirection::None, None, 10_000);
            if tur.ok {
                return Ok(());
            }
            match tur.sense {
                Some(sense) if sense.is_unit_attention() && unit_attentions < 3 => {
                    unit_attentions += 1;
                }
                Some(sense) if sense.is_becoming_ready() => {}
                _ => {
                    return Err(CommandFailure {
                        rejected_with: None,
                        message: format!(
                            "{name}: drive did not become ready ({})",
                            describe_failure(&tur)
                        ),
                    });
                }
            }
            if Instant::now() >= deadline {
                return Err(CommandFailure {
                    rejected_with: None,
                    message: format!("{name}: drive stayed busy after {poll_deadline_secs}s"),
                });
            }
            thread::sleep(self.poll_interval);
        }
    }

    /// Optional burn-setup command (SET STREAMING, SET CD SPEED, SEND OPC INFORMATION) sent once.
    /// A drive that reports the command unsupported is skipped (`Ok(false)`); every other failure
    /// propagates, before anything is written to the disc.
    fn run_optional(
        &mut self,
        name: &str,
        cdb: &[u8],
        dir: TransferDirection,
        buf: Option<&mut [u8]>,
        timeout_ms: u32,
        poll_deadline_secs: u64,
    ) -> Result<bool, String> {
        match self.run_once_and_poll_ready(name, cdb, dir, buf, timeout_ms, poll_deadline_secs) {
            Ok(()) => Ok(true),
            Err(failure) if is_skippable_optional_failure(cdb, failure.rejected_with) => Ok(false),
            Err(failure) => Err(failure.message),
        }
    }

    /// CLOSE TRACK (and DVD+R FINALIZE after CLOSE SESSION). A drive that already closed the
    /// track or disc rejects the command as ILLEGAL REQUEST: that rejection does not decide the
    /// burn, the strict final READ DISC INFORMATION check does (parity with OpticalBurner.swift).
    /// The rejection is returned so a failed final check can report it. Every other failure
    /// propagates.
    fn run_close_deferring_illegal_request(
        &mut self,
        name: &str,
        cdb: &[u8],
    ) -> Result<Option<String>, String> {
        match self.run_once_and_poll_ready(name, cdb, TransferDirection::None, None, 300_000, 600) {
            Ok(()) => Ok(None),
            Err(failure) if failure.rejected_with.is_some_and(SenseCode::is_illegal_request) => {
                Ok(Some(failure.message))
            }
            Err(failure) => Err(failure.message),
        }
    }

    /// Data-in command (retried like `exec_retry`) that must return at least `min_len` bytes, so
    /// a truncated reply is an error instead of zeros that read as "blank disc" or "NWA = LBA 0".
    /// Returns the number of valid bytes at the start of `buf`.
    fn exec_read(
        &mut self,
        name: &str,
        cdb: &[u8],
        buf: &mut [u8],
        timeout_ms: u32,
        min_len: usize,
    ) -> Result<usize, String> {
        let res = self
            .exec_retry(cdb, TransferDirection::Read, Some(&mut *buf), timeout_ms)
            .map_err(|e| format!("{name} failed: {e}"))?;
        let got = res.bytes_transferred.min(buf.len());
        let need = min_len.min(buf.len());
        if got < need {
            return Err(format!(
                "{name} returned a truncated response ({got} of {need} bytes)"
            ));
        }
        Ok(got)
    }

    fn sector_matches(
        &mut self,
        lba: u32,
        expected: &[u8; BYTES_PER_SECTOR],
        force_media: bool,
    ) -> Result<bool, String> {
        // READ(10) uses the same address and block count as WRITE(10).
        let mut cdb = write10(lba, 1);
        cdb[0] = 0x28;
        if force_media {
            cdb[1] = 0x08; // Force Unit Access
        }
        // A transport that reports success without copying data must fail,
        // even for an all-zero sector or after a successful previous read.
        let mut data = expected.map(|byte| !byte);
        self.exec_read(
            &format!("READ(10) LBA {lba}"),
            &cdb,
            &mut data,
            30_000,
            BYTES_PER_SECTOR,
        )?;
        Ok(&data == expected)
    }

    /// Re-reads track 1 before a write at `lba` is replayed (smaller batch) or re-issued with
    /// another command (WRITE(12) -> WRITE(10)), and requires a valid Next Writable Address equal
    /// to `lba`. Any doubt aborts: a disc whose NWA moved was already (partly) written, and
    /// writing again would misalign the hologram spiral.
    fn verify_nwa_before_rewrite(
        &mut self,
        lba: u32,
        accept_legacy_cd: bool,
        what: &str,
    ) -> Result<(), String> {
        let ti = self
            .read_track(1, accept_legacy_cd)
            .map_err(|e| {
                format!("{what}: could not re-check the next writable address ({e}); aborting to protect the disc.")
            })?
            .ok_or_else(|| {
                format!("{what}: truncated READ TRACK INFORMATION reply; aborting to protect the disc.")
            })?;
        nwa_permits_write_at(ti.nwa_valid, ti.next_writable_address, lba).map_err(|e| {
            format!("{what}: {e}; retry requires a valid next writable address at LBA {lba} (aborting to prevent a misaligned burn).")
        })
    }

    fn exec_retry(
        &mut self,
        cdb: &[u8],
        dir: TransferDirection,
        mut buf: Option<&mut [u8]>,
        timeout_ms: u32,
    ) -> Result<ScsiResult, String> {
        for attempt in 0..40 {
            let res = self.transport.execute(
                cdb,
                dir,
                buf.as_deref_mut(),
                timeout_ms,
            );
            if res.ok {
                return Ok(res);
            }
            if let Some(sense) = res.sense {
                if sense.is_unit_attention() && attempt < 4 {
                    continue;
                }
                if sense.is_becoming_ready() && attempt < 39 {
                    thread::sleep(self.poll_interval);
                    continue;
                }
                return Err(sense.message());
            }
            if let Some(err) = res.transport_error {
                return Err(err);
            }
            return Err(format!("SCSI status 0x{:02X}", res.scsi_status));
        }
        Err("Drive stayed busy past retry window".to_string())
    }

    fn read_track(
        &mut self,
        number: u32,
        accept_legacy_cd: bool,
    ) -> Result<Option<TrackInformation>, String> {
        let mut buffer = [0; 48];
        let response = self.exec_retry(
            &read_track_information(number, buffer.len() as u16),
            TransferDirection::Read,
            Some(&mut buffer),
            10_000,
        )?;
        let declared_len = usize::from(u16::from_be_bytes([buffer[0], buffer[1]])) + 2;
        if declared_len > response.bytes_transferred.min(buffer.len()) {
            return Ok(None);
        }
        let minimum_len = if number == 0xff { 28 } else { TRACK_INFO_MIN_BYTES };
        let bytes = &buffer[..declared_len];
        if bytes.len() >= minimum_len {
            return Ok(Some(parse_track_information(bytes)));
        }
        // MMC (ANSI X3.304-1997, Table 142) ends after the track size at byte 27.
        if accept_legacy_cd && bytes.len() == 28 {
            let track = parse_track_information(bytes);
            if track.track_start_lba == 0
                && track.nwa_valid
                && track.next_writable_address == 0
            {
                return Ok(Some(track));
            }
        }
        Ok(None)
    }

    pub fn probe(&mut self) -> Result<DiscProbe, String> {
        // Test Unit Ready (best-effort wait for spin-up)
        let _ = self.exec_retry(&test_unit_ready(), TransferDirection::None, None, 10_000);

        let mut inq_buf = vec![0u8; 96];
        let inq_res = self.transport.execute(
            &inquiry(96),
            TransferDirection::Read,
            Some(&mut inq_buf),
            5_000,
        );
        let inq = if inq_res.ok {
            parse_inquiry(&inq_buf)
        } else {
            crate::mmc::InquiryInfo {
                vendor: String::new(),
                product: String::new(),
                revision: String::new(),
            }
        };

        // Current profile from the GET CONFIGURATION feature header. A failed query leaves the
        // profile unknown (0x0000), which no burn accepts.
        let mut header_buf = vec![0u8; CONFIG_HEADER_BYTES];
        let (mut profile, config_error) = match self.exec_retry(
            &get_configuration(0x02, 0x0000, CONFIG_HEADER_BYTES as u16),
            TransferDirection::Read,
            Some(&mut header_buf),
            10_000,
        ) {
            Ok(_) => (current_profile(&header_buf), None),
            Err(e) => (0x0000, Some(format!("GET CONFIGURATION failed: {e}"))),
        };
        // ATIP identifies recordable CD media. It refines a CD profile, or a drive that reports no
        // current profile (0x0000) or CD-ROM (0x0008) for a blank CD-R/RW. A failed GET
        // CONFIGURATION is no report at all: the profile stays unknown and no burn accepts it
        // (OpticalBurner.swift fails the probe there).
        let mut atip_buf = [0; 32];
        let atip = if config_error.is_none()
            && (is_cd_profile(profile) || matches!(profile, 0x0000 | 0x0008))
        {
            self.exec_retry(&read_atip(32), TransferDirection::Read, Some(&mut atip_buf), 10_000)
                .ok()
                .and_then(|res| parse_atip(&atip_buf[..res.bytes_transferred.min(atip_buf.len())]))
        } else {
            None
        };
        if let Some((atip_profile, _)) = atip {
            if matches!(profile, 0x0000 | 0x0008) {
                profile = atip_profile;
            }
        }
        // Real-Time Streaming (feature 0107h with Stream Writing) enables WRITE(12) streaming. A
        // drive without it answers with the header alone or rejects the query: plain WRITE(10).
        // With the profile unknown or CD-R/CD-RW, streaming is disabled.
        let supports_streaming = config_error.is_none() && !is_cd_profile(profile) && {
            let mut cfg_buf = vec![0u8; 16];
            self.exec_retry(
                &get_configuration(0x02, FEATURE_REAL_TIME_STREAMING, 16),
                TransferDirection::Read,
                Some(&mut cfg_buf),
                10_000,
            )
            .is_ok_and(|res| {
                has_real_time_streaming_feature(&cfg_buf[..res.bytes_transferred.min(cfg_buf.len())])
            })
        };
        let detected_format = detected_format_for_profile(profile);

        // Disc status. A failed or truncated reply is "unknown" (0xFF), never "blank".
        let mut di_buf = vec![0u8; 34];
        let (di, disc_info_error) = match self.exec_read(
            "READ DISC INFORMATION",
            &read_disc_information(34),
            &mut di_buf,
            10_000,
            DISC_INFO_MIN_BYTES,
        ) {
            Ok(got) => (parse_disc_information(&di_buf[..got]), None),
            Err(e) => (
                crate::mmc::DiscInfo {
                    disc_status: 0xFF,
                    erasable: false,
                    last_session_status: 0xFF,
                },
                Some(e),
            ),
        };

        let mut fc_buf = vec![0u8; 252];
        let fc = self
            .exec_retry(
                &read_format_capacities(252),
                TransferDirection::Read,
                Some(&mut fc_buf),
                10_000,
            )
            .ok()
            .and_then(|_| parse_format_capacities(&fc_buf));

        let mut perf_buf = vec![0u8; 8 + 64 * 16];
        let speeds = self.exec_read("GET PERFORMANCE", &get_performance_write_speeds(64),
            &mut perf_buf, 10_000, 24)
            .map(|n| write_speeds_kbs(&perf_buf[..n])).unwrap_or_default();
        let max_kbs = speeds.last().copied();
        let advertised_bd_speeds = [BurnSpeed::X2, BurnSpeed::X4, BurnSpeed::X6, BurnSpeed::X8]
            .into_iter().filter(|speed| detected_format == Some(DiscFormat::Bdr)
                && speeds.iter().any(|&v| matches_bd_rate(v, speed.kilobytes_per_second(DiscFormat::Bdr))))
            .collect();

        // Track 1 (start LBA, NWA, free blocks). Unknown track state is never "ready".
        let track_reply = if is_cd_profile(profile) && di.disc_status == 0 {
            match self.read_track(0xff, false) {
                Ok(Some(track)) => Ok(Some(track)),
                _ => self.read_track(1, true),
            }
        } else {
            self.read_track(1, false)
        };
        let short_track_reply = matches!(track_reply, Ok(None));
        let (track_info, track_error) = match track_reply {
            Ok(Some(ti)) => (Some(ti), None),
            Ok(None) => (None, Some("READ TRACK INFORMATION returned a truncated reply".to_string())),
            Err(e) => (None, Some(e)),
        };

        let (media_id, bd_polarity) = if is_bdr_srm_profile(profile) {
            let mut di_struct_buf = vec![0u8; 256];
            self.exec_retry(
                &read_bd_disc_information(256),
                TransferDirection::Read,
                Some(&mut di_struct_buf),
                10_000,
            )
            .ok()
            .map(|result| {
                let reply = &di_struct_buf[..result.bytes_transferred.min(di_struct_buf.len())];
                (parse_bd_disc_media_id(reply), parse_bd_polarity(reply))
            })
            .unwrap_or_default()
        } else {
            (None, None)
        };

        let is_blank = di.disc_status == 0;
        // Fail closed: a BD-R counts as zero-spare only on an explicit "unformatted" descriptor.
        let zero_spare_areas = match detected_format {
            Some(DiscFormat::Bdr) => bdr_has_zero_spare_areas(fc),
            Some(DiscFormat::Dvdr | DiscFormat::Cdr700) => true,
            None => false,
        };

        let track_start_lba = track_info.map(|t| t.track_start_lba);
        let nwa_valid = if short_track_reply {
            Some(false)
        } else {
            track_info.map(|t| t.nwa_valid)
        };
        let next_writable_address = track_info.map(|t| t.next_writable_address);
        let track_free_blocks = track_info.map(|t| t.free_blocks);
        // ATIP can supply capacity, while the track reply still owns the NWA.
        let free_blocks = if is_blank && is_cd_profile(profile) && track_free_blocks.unwrap_or(0) == 0 {
            atip.map(|(_, sectors)| sectors).or(track_free_blocks)
        } else {
            track_free_blocks
        };

        // Without a READ TRACK INFORMATION reply none of the track checks pass.
        let is_single_layer_capacity = match (detected_format, free_blocks) {
            (Some(DiscFormat::Cdr700), Some(fb)) => fb > 0 && fb <= 360_000,
            (Some(DiscFormat::Dvdr), Some(fb)) => fb > 0 && fb <= 2_400_000,
            (Some(DiscFormat::Bdr), Some(fb)) => fb > 0 && fb <= 13_000_000,
            _ => false,
        };
        let track_starts_at_zero = track_start_lba == Some(0);
        let writable_from_zero = nwa_valid == Some(true) && next_writable_address == Some(0);
        // Burns and eject need an exclusive handle; a shared read-only one (the Linux probe of a
        // mounted disc) can only report. A drive another program holds fails to open instead.
        let exclusive_access = !self.transport.is_shared_read_only();

        let max_write_speed_x = max_kbs.map(|kbs| {
            let one_x = match detected_format {
                Some(DiscFormat::Cdr700) => CD_ONE_X_KBS,
                Some(DiscFormat::Dvdr) => f64::from(DVD_ONE_X_KBS),
                _ => f64::from(BD_ONE_X_KBS),
            };
            ((kbs as f64) / one_x).round().max(1.0) as u32
        });

        let warning = if let Some(err) = config_error.as_deref() {
            Some(format!(
                "Could not read the current disc profile ({err}). Insert a blank BD-R, DVD-R, DVD+R, CD-R or CD-RW and select Refresh drives."
            ))
        } else if detected_format.is_none() {
            Some(format!(
                "Unsupported disc profile: {} (0x{:04X}). Insert a blank BD-R, DVD-R, DVD+R, CD-R or CD-RW.",
                profile_name(profile),
                profile
            ))
        } else if let Some(err) = disc_info_error.as_deref() {
            Some(format!(
                "Could not read the disc status ({err}). HoloDisc only burns a disc it can confirm is blank."
            ))
        } else if !is_blank {
            Some("Disc is not blank. Insert a blank disc.".to_string())
        } else if bd_polarity == Some(BdPolarity::Lth) {
            Some("LTH BD-R is not supported. Use a single-layer 25 GB HTL BD-R.".into())
        } else if !zero_spare_areas {
            Some(match fc {
                Some(c) if c.is_formatted() => {
                    "BD-R has formatted spare areas (defect management enabled), which breaks hologram alignment."
                        .to_string()
                }
                Some(c) => format!(
                    "BD-R reports an unrecognised format state (descriptor type {}). HoloDisc only burns unformatted BD-R without spare areas.",
                    c.descriptor_type
                ),
                None => "Could not confirm the BD-R has no spare areas (READ FORMAT CAPACITIES failed). HoloDisc only burns unformatted BD-R without spare areas."
                    .to_string(),
            })
        } else if let Some(err) = track_error.as_deref() {
            Some(format!(
                "Could not read track 1 information ({err}). The next writable address cannot be verified."
            ))
        } else if !track_starts_at_zero {
            Some(format!(
                "Track 1 starts at LBA {}, not 0.",
                track_start_lba.unwrap_or(0)
            ))
        } else if !writable_from_zero {
            if nwa_valid == Some(false) {
                Some("Drive reports no valid next writable address (NWA) for track 1.".to_string())
            } else {
                Some(format!(
                    "Disc is not writable from LBA 0 (next writable address is LBA {}).",
                    next_writable_address.unwrap_or(0)
                ))
            }
        } else if !is_single_layer_capacity {
            Some(match detected_format {
                Some(DiscFormat::Cdr700) => "Insert a standard, blank CD-R or CD-RW.".into(),
                Some(DiscFormat::Dvdr) => format!(
                    "Insert a single-layer 4.7 GB DVD-R / DVD+R (disc reports {} free sectors).",
                    free_blocks.unwrap_or(0)
                ),
                _ => format!(
                    "Insert a single-layer 25 GB BD-R (disc reports {} free sectors; spiral map is single-layer only).",
                    free_blocks.unwrap_or(0)
                ),
            })
        } else if !exclusive_access {
            Some(
                "The disc is mounted, so HoloDisc can only read the drive. Unmount the disc before burning."
                    .to_string(),
            )
        } else {
            None
        };

        let ready = detected_format.is_some()
            && is_blank
            && bd_polarity != Some(BdPolarity::Lth)
            && zero_spare_areas
            && track_starts_at_zero
            && writable_from_zero
            && is_single_layer_capacity
            && exclusive_access;

        Ok(DiscProbe {
            ready,
            profile,
            profile_name: profile_name(profile).to_string(),
            detected_format,
            disc_status: di.disc_status,
            is_blank,
            zero_spare_areas,
            supports_streaming_write12: supports_streaming,
            max_write_speed_kbs: max_kbs,
            max_write_speed_x,
            advertised_bd_speeds,
            capacity_blocks: fc.map(|c| c.blocks),
            media_id,
            bd_polarity,
            track_start_lba,
            nwa_valid,
            next_writable_address,
            free_blocks,
            vendor: inq.vendor,
            product: inq.product,
            revision: inq.revision,
            warning,
        })
    }

    pub fn eject(&mut self) -> Result<(), String> {
        let _ = self.transport.execute(
            &prevent_allow_medium_removal(false),
            TransferDirection::None,
            None,
            5_000,
        );
        self.exec_retry(
            &start_stop_unit(true, false, false),
            TransferDirection::None,
            None,
            15_000,
        )?;
        Ok(())
    }

    pub fn burn_iso_reader<R: Read, F: FnMut(BurnProgress)>(
        &mut self,
        reader: &mut R,
        total_bytes: u64,
        speed: BurnSpeed,
        eject_after: bool,
        cancel_flag: Option<&Arc<AtomicBool>>,
        mut on_progress: F,
    ) -> Result<BurnProgress, String> {
        if total_bytes == 0 || (total_bytes as usize) % PAYLOAD_BYTES_PER_CLUSTER != 0 {
            return Err(format!(
                "ISO size ({total_bytes} B) must be a positive multiple of 64 KiB clusters."
            ));
        }
        let total_clusters = total_bytes / (PAYLOAD_BYTES_PER_CLUSTER as u64);
        let total_sectors = (total_bytes / (BYTES_PER_SECTOR as u64)) as u32;
        let started = Instant::now();

        let requested = std::cell::Cell::new(None);
        let ejected = std::cell::Cell::new(false);
        let rates = std::cell::Cell::<Option<(u32, u32)>>::new(None);
        let writing_since = std::cell::Cell::<Option<Instant>>::new(None);
        let emit = |stage: BurnStage,
                    clusters_written: u64,
                    used_write10: bool,
                    format: DiscFormat,
                    msg: &str,
                    cb: &mut F| {
            let elapsed = started.elapsed().as_secs_f64();
            let bytes_written = clusters_written * (PAYLOAD_BYTES_PER_CLUSTER as u64);
            let write_secs = writing_since.get().map_or(0.0, |t| t.elapsed().as_secs_f64());
            let speed_mb_s = if write_secs > 0.05 {
                (bytes_written as f64) / 1_048_576.0 / write_secs
            } else {
                0.0
            };
            let radius_mm = estimate_radius_mm(clusters_written, format);
            let p = BurnProgress {
                stage,
                ejected: ejected.get(),
                preparation_percent: None,
                clusters_written,
                total_clusters,
                bytes_written,
                total_bytes,
                radius_mm,
                speed_mb_s,
                requested_kbs: requested.get(),
                drive_start_kbs: rates.get().map(|r| r.0),
                drive_end_kbs: rates.get().map(|r| r.1),
                elapsed_secs: elapsed,
                used_write10_fallback: used_write10,
                message: msg.to_string(),
            };
            cb(p.clone());
            p
        };

        let cancelled = || cancel_flag.is_some_and(|flag| flag.load(Ordering::Relaxed));
        let stop_before_write = |format, cb: &mut F| {
            emit(BurnStage::Cancelled, 0, false, format, "Cancelled before writing. The disc is unchanged.", cb)
        };
        emit(
            BurnStage::Probing,
            0,
            false,
            DiscFormat::Bdr,
            "Probing optical drive and blank media...",
            &mut on_progress,
        );
        if cancelled() {
            return Ok(stop_before_write(self.expected_format.unwrap_or(DiscFormat::Bdr), &mut on_progress));
        }
        let probe = self.probe()?;
        if cancelled() {
            return Ok(stop_before_write(probe.detected_format.unwrap_or(DiscFormat::Bdr), &mut on_progress));
        }
        // Staging can take minutes. Recheck the device and medium under the final
        // exclusive handle before configuring the writer or sending any data.
        if self.selected_disc.as_ref().is_some_and(|selected| !probe.matches_selection(selected))
            || self.expected_drive.as_ref().is_some_and(|expected| !probe.matches_drive(expected, speed)) {
            return Err("The drive or disc changed. Refresh the drive before burning.".into());
        }
        let format = probe.detected_format.ok_or_else(|| {
            probe
                .warning
                .clone()
                .unwrap_or_else(|| "Unsupported optical disc profile".to_string())
        })?;
        if self.expected_format.is_some_and(|expected| expected != format) {
            return Err(format!("The ISO encoding does not match the inserted {}.", probe.profile_name));
        }
        if format == DiscFormat::Cdr700 && (probe.nwa_valid != Some(true) || probe.free_blocks.is_none()) {
            return Err("The CD drive did not report a valid next writable address and capacity.".into());
        }
        // Unknown disc state never burns: a failed READ DISC INFORMATION leaves disc_status 0xFF
        // and the probe warning carries the reason.
        if !probe.is_blank {
            return Err(if probe.disc_status == 0xFF {
                probe
                    .warning
                    .clone()
                    .unwrap_or_else(|| "Could not read the disc status; refusing to burn.".to_string())
            } else {
                "Inserted disc is not blank.".to_string()
            });
        }
        if !probe.zero_spare_areas {
            // The probe warning tells "formatted" from "could not be confirmed".
            return Err(probe.warning.clone().unwrap_or_else(|| {
                "BD-R has formatted spare areas; HoloDisc requires unformatted BD-R without defect management."
                    .to_string()
            }));
        }
        // Every track check needs a READ TRACK INFORMATION reply; unknown track state never burns.
        let (Some(start_lba), Some(nwa_valid), Some(nwa), Some(free)) = (
            probe.track_start_lba,
            probe.nwa_valid,
            probe.next_writable_address,
            probe.free_blocks,
        ) else {
            return Err(probe.warning.clone().unwrap_or_else(|| {
                "Could not read track 1 information; the next writable address cannot be verified."
                    .to_string()
            }));
        };
        if start_lba != 0 {
            return Err(format!("Track 1 starts at LBA {start_lba}, not 0."));
        }
        if !nwa_valid {
            return Err(
                "Drive reports no valid next writable address (NWA) for track 1.".to_string(),
            );
        }
        if nwa != 0 {
            return Err(format!(
                "Disc is not writable from the start (next writable address is LBA {nwa}, not 0)."
            ));
        }
        let max_sl = match format {
            DiscFormat::Cdr700 => 360_000u32,
            DiscFormat::Dvdr => 2_400_000u32,
            DiscFormat::Bdr => 13_000_000u32,
        };
        if free == 0 || free > max_sl {
            return Err(format!(
                "Insert a single-layer disc (this disc reports {free} free sectors; spiral map is single-layer only)."
            ));
        }
        if free < total_sectors {
            return Err(format!(
                "Image needs {total_sectors} sectors but disc only has {free} free."
            ));
        }
        // Catch-all: never burn a disc the probe did not call ready (for example a drive that
        // could only be opened without exclusive access).
        if !probe.ready {
            return Err(probe
                .warning
                .clone()
                .unwrap_or_else(|| "The disc is not ready for burning.".to_string()));
        }

        if format == DiscFormat::Cdr700 {
            let mut response = [0; 64];
            let sense = self.exec_retry(
                &mode_sense_write_parameters(64), TransferDirection::Read, Some(&mut response), 10_000,
            )?;
            let mut parameters = cd_mode1_parameters(&response[..sense.bytes_transferred.min(response.len())])
                .ok_or("Drive did not return the CD Write Parameters page")?;
            let select = self.exec_retry(
                &mode_select_write_parameters(parameters.len() as u16),
                TransferDirection::Write, Some(&mut parameters), 10_000,
            )?;
            if select.bytes_transferred != parameters.len() {
                return Err(format!("MODE SELECT(10) short transfer: {} / {} bytes", select.bytes_transferred, parameters.len()));
            }
        }

        // A fixed high speed is an explicit choice, never inferred from Max.
        // Check the fresh probe before speed configuration and OPC.
        let verify = format == DiscFormat::Bdr && self.transport.verify_bdr_after_close();
        let require_rate = verify && matches!(speed, BurnSpeed::X4 | BurnSpeed::X6 | BurnSpeed::X8);
        if require_rate && !probe.advertised_bd_speeds.contains(&speed) {
            return Err("The drive does not advertise this speed for the loaded disc. Choose another speed.".into());
        }

        // SET STREAMING / SET CD SPEED (optional: only an "unsupported command" rejection is skipped)
        emit(
            BurnStage::SettingSpeed,
            0,
            false,
            format,
            "Configuring write speed...",
            &mut on_progress,
        );
        if cancelled() {
            return Ok(stop_before_write(format, &mut on_progress));
        }
        // Max resolves to the drive's GET PERFORMANCE maximum, else CD 12x / DVD 8x / BD 12x, so
        // the speed command never carries the u32::MAX "Max" sentinel (parity with
        // OpticalBurner.swift `resolvedKilobytesPerSecond`, where `.max` is 12).
        let write_kbs = match speed {
            BurnSpeed::Max => probe
                .max_write_speed_kbs
                .filter(|&kbs| kbs > 0)
                .unwrap_or(match format {
                    DiscFormat::Cdr700 => (CD_ONE_X_KBS * 12.0).round() as u32,
                    DiscFormat::Dvdr => DVD_ONE_X_KBS * 8,
                    DiscFormat::Bdr => BD_ONE_X_KBS * 12,
                }),
            fixed => fixed.kilobytes_per_second(format),
        };
        if format == DiscFormat::Cdr700 {
            self.run_optional(
                "SET CD SPEED",
                &set_cd_speed(write_kbs),
                TransferDirection::None,
                None,
                10_000,
                60,
            )?;
        } else {
            let mut perf_desc = performance_descriptor(
                0,
                total_sectors.saturating_sub(1),
                write_kbs,
                write_kbs,
                false,
            );
            let accepted = self.run_optional(
                "SET STREAMING",
                &set_streaming(perf_desc.len() as u16),
                TransferDirection::Write,
                Some(&mut perf_desc),
                10_000,
                60,
            )?;
            if require_rate && !accepted {
                return Err("The drive rejected the requested speed.".into());
            }
        }

        // SEND OPC INFORMATION (optional: only an "unsupported command" rejection is skipped)
        emit(
            BurnStage::Calibrating,
            0,
            false,
            format,
            "Calibrating laser write power (OPC)...",
            &mut on_progress,
        );
        if cancelled() {
            return Ok(stop_before_write(format, &mut on_progress));
        }
        self.run_optional(
            "SEND OPC INFORMATION",
            &send_opc_information(true),
            TransferDirection::None,
            None,
            120_000,
            120,
        )?;

        requested.set(Some(write_kbs));
        // The nominal write profile is mandatory for physical high-speed BD-R sessions.
        if format == DiscFormat::Bdr {
            let mut data = [0u8; 8 + 64 * 16];
            if let Ok(n) = self.exec_read(
                "GET PERFORMANCE",
                &crate::mmc::nominal_write_performance(),
                &mut data,
                10_000,
                24,
            ) {
                rates.set(crate::mmc::nominal_write_rates(&data[..n]));
            }
        }

        // A CAV strategy may start slower. Its nominal end must match the request.
        if require_rate && !rates.get().is_some_and(|(start, end)| {
            (start <= end || matches_bd_rate(start, write_kbs)) && matches_bd_rate(end, write_kbs)
        }) {
            return Err("The drive did not confirm the requested speed. Choose a lower speed.".into());
        }

        // Respect the OS/USB storage adapter's MaximumTransferLength (e.g. 64 KiB on Windows USBSTOR).
        // Fall back cleanly from multi-cluster to 1-cluster at LBA 0 if a bridge still rejects >64 KiB.
        const MAX_BATCH_CLUSTERS: usize = 4;
        let mut batch_clusters = self
            .transport
            .max_transfer_bytes()
            .map(|limit| (limit / PAYLOAD_BYTES_PER_CLUSTER).clamp(1, MAX_BATCH_CLUSTERS))
            .unwrap_or(MAX_BATCH_CLUSTERS);
        let mut batch_buf = vec![0u8; MAX_BATCH_CLUSTERS * PAYLOAD_BYTES_PER_CLUSTER];
        let mut use_write12 = is_bdr_srm_profile(probe.profile) && probe.supports_streaming_write12;
        let mut used_write10_fallback = !use_write12;
        let mut clusters_written: u64 = 0;
        let samples = [0, total_sectors / 2, total_sectors - 1];
        let mut expected = [[0u8; BYTES_PER_SECTOR]; 3];

        writing_since.set(Some(Instant::now()));
        emit(
            BurnStage::Writing,
            0,
            used_write10_fallback,
            format,
            "Writing optical hologram spiral...",
            &mut on_progress,
        );

        let emit_interval = if total_clusters > 256 {
            Duration::from_millis(80)
        } else {
            Duration::ZERO
        };
        let mut last_emit = Instant::now();

        'batches: while clusters_written < total_clusters && !cancelled() {
            let count = ((total_clusters - clusters_written) as usize).min(batch_clusters);
            let byte_len = count * PAYLOAD_BYTES_PER_CLUSTER;
            reader
                .read_exact(&mut batch_buf[..byte_len])
                .map_err(|e| format!("Failed reading ISO payload: {e}"))?;

            if verify {
                let first = (clusters_written * SECTORS_PER_CLUSTER as u64) as u32;
                for (&lba, sector) in samples.iter().zip(&mut expected) {
                    if let Some(index) = lba.checked_sub(first) {
                        if index < (count * SECTORS_PER_CLUSTER) as u32 {
                            let start = index as usize * BYTES_PER_SECTOR;
                            sector.copy_from_slice(&batch_buf[start..start + BYTES_PER_SECTOR]);
                        }
                    }
                }
            }

            let mut offset_clusters = 0usize;
            while offset_clusters < count {
                let chunk_clusters = (count - offset_clusters).min(batch_clusters);
                let byte_start = offset_clusters * PAYLOAD_BYTES_PER_CLUSTER;
                let chunk_bytes = chunk_clusters * PAYLOAD_BYTES_PER_CLUSTER;
                let sector_len = (chunk_clusters * SECTORS_PER_CLUSTER) as u32;
                let lba = ((clusters_written + offset_clusters as u64) * (SECTORS_PER_CLUSTER as u64)) as u32;

                let (command, cdb) = if use_write12 {
                    ("WRITE(12)", write12(lba, sector_len, true))
                } else {
                    ("WRITE(10)", write10(lba, sector_len as u16))
                };
                let Some(res) = self.exec_write_retry(
                    &cdb,
                    &mut batch_buf[byte_start..byte_start + chunk_bytes],
                    120_000,
                    cancelled,
                ) else {
                    clusters_written += offset_clusters as u64;
                    break 'batches;
                };
                if res.ok {
                    if res.bytes_transferred != chunk_bytes {
                        return Err(format!(
                            "{command} short transfer: {} / {chunk_bytes} bytes",
                            res.bytes_transferred,
                        ));
                    }
                    offset_clusters += chunk_clusters;
                    continue;
                }

                let can_reduce_batch = chunk_clusters > 1
                    && (res.transport_error.is_some()
                        || res.sense.is_none_or(|sense| sense.key == 0x05));
                let can_use_write10 = use_write12
                    && res.sense.is_some_and(SenseCode::is_unsupported_command);
                let error = format!("{command} failed at LBA {lba}: {}", describe_failure(&res));
                if res.write_interrupted || lba != 0 || !(can_reduce_batch || can_use_write10) {
                    return Err(error);
                }

                // A failed command can still write data. Check the drive again before replaying LBA 0.
                self.verify_nwa_before_rewrite(lba, is_cd_profile(probe.profile), &error)?;
                if can_reduce_batch {
                    batch_clusters = 1;
                } else {
                    use_write12 = false;
                    used_write10_fallback = true;
                }
            }

            clusters_written += count as u64;
            if clusters_written == total_clusters
                || emit_interval.is_zero()
                || last_emit.elapsed() >= emit_interval
            {
                last_emit = Instant::now();
                emit(
                    BurnStage::Writing,
                    clusters_written,
                    used_write10_fallback,
                    format,
                    "Writing optical hologram spiral...",
                    &mut on_progress,
                );
            }
        }

        if clusters_written < total_clusters {
            // Flush only the batches the drive actually accepted. Do not close
            // or eject a partial recording, even if flushing fails.
            let message = if clusters_written == 0 {
                "Cancelled before writing.".to_string()
            } else {
                match self.run_once_and_poll_ready(
                    "SYNCHRONIZE CACHE", &synchronize_cache(false),
                    TransferDirection::None, None, 120_000, 120,
                ) {
                    Ok(()) => "Burn cancelled; drive cache flushed.".to_string(),
                    Err(failure) => format!(
                        "Burn cancelled, but the drive cache flush did not complete ({}).",
                        failure.message
                    ),
                }
            };
            return Ok(emit(BurnStage::Cancelled, clusters_written, used_write10_fallback,
                format, &message, &mut on_progress));
        }

        // SYNCHRONIZE CACHE
        emit(
            BurnStage::Synchronizing,
            clusters_written,
            used_write10_fallback,
            format,
            "Flushing drive write buffer...",
            &mut on_progress,
        );
        self.run_once_and_poll_ready(
            "SYNCHRONIZE CACHE",
            &synchronize_cache(false),
            TransferDirection::None,
            None,
            180_000,
            300,
        )?;

        // Finalize per disc profile (CD-R TAO vs DVD-R / DVD+R vs BD-R SRM). An ILLEGAL REQUEST
        // on CLOSE TRACK or on DVD+R FINALIZE (track/disc already closed) is kept for the final
        // status check below.
        let mut close_history = Vec::new();
        if is_cd_profile(probe.profile) {
            emit(BurnStage::ClosingTrack, clusters_written, used_write10_fallback, format, "Closing CD track...", &mut on_progress);
            self.run_once_and_poll_ready(
                "CLOSE TRACK",
                &close_track_session(CloseFunction::CloseTrack, 1, false),
                TransferDirection::None, None, 300_000, 600,
            )?;
            emit(BurnStage::Finalizing, clusters_written, used_write10_fallback, format, "Closing CD session...", &mut on_progress);
            self.run_once_and_poll_ready(
                "CLOSE SESSION",
                &close_track_session(CloseFunction::CloseSession, 0, false),
                TransferDirection::None, None, 300_000, 600,
            )?;
        } else if is_dvdr_profile(probe.profile) {
            // Match macOS. Some writers reject CLOSE SESSION with 5/72/03
            // (incomplete track) unless track 1 has been explicitly closed.
            emit(
                BurnStage::ClosingTrack,
                clusters_written,
                used_write10_fallback,
                format,
                "Closing Track",
                &mut on_progress,
            );
            close_history.extend(self.run_close_deferring_illegal_request(
                "CLOSE TRACK",
                &close_track_session(CloseFunction::CloseTrack, 1, false),
            )?);
            emit(
                BurnStage::Finalizing,
                clusters_written,
                used_write10_fallback,
                format,
                "Closing DVD session...",
                &mut on_progress,
            );
            self.run_once_and_poll_ready(
                "CLOSE SESSION",
                &close_track_session(CloseFunction::CloseSession, 0, false),
                TransferDirection::None,
                None,
                300_000,
                600,
            ).map_err(|e| with_close_history(e.message, &close_history))?;
            if probe.profile == PROFILE_DVD_PLUS_R {
                let rejection = self.run_close_deferring_illegal_request(
                    "FINALIZE",
                    &close_track_session(CloseFunction::Finalize, 0, false),
                ).map_err(|e| with_close_history(e, &close_history))?;
                close_history.extend(rejection);
            }
        } else {
            emit(
                BurnStage::ClosingTrack,
                clusters_written,
                used_write10_fallback,
                format,
                "Closing BD-R track...",
                &mut on_progress,
            );
            close_history.extend(self.run_close_deferring_illegal_request(
                "CLOSE TRACK",
                &close_track_session(CloseFunction::CloseTrack, 1, false),
            )?);
            emit(
                BurnStage::Finalizing,
                clusters_written,
                used_write10_fallback,
                format,
                "Finalizing BD-R session...",
                &mut on_progress,
            );
            self.run_once_and_poll_ready(
                "FINALIZE",
                &close_track_session(CloseFunction::Finalize, 0, false),
                TransferDirection::None,
                None,
                300_000,
                600,
            ).map_err(|e| with_close_history(e.message, &close_history))?;
        }

        // Verdict: re-read disc info after finalization and require disc status 2 (Complete).
        // A failed or truncated read is an error, never a silent pass.
        let mut final_di = vec![0u8; 34];
        let got = self
            .exec_read(
                "READ DISC INFORMATION",
                &read_disc_information(34),
                &mut final_di,
                15_000,
                DISC_INFO_MIN_BYTES,
            )
            .map_err(|e| with_close_history(
                format!("Could not confirm the disc was finalized ({e})."), &close_history,
            ))?;
        let di = parse_disc_information(&final_di[..got]);
        if di.disc_status != 2 {
            let message = format!(
                "Disc finalization incomplete (disc_status={}; expected 2 = Complete).",
                di.disc_status
            );
            return Err(with_close_history(message, &close_history));
        }

        let mut rechecked = false;
        if verify {
            for (lba, sector) in samples.into_iter().zip(expected) {
                if self.sector_matches(lba, &sector, false)? {
                    continue;
                }

                // A stale drive cache can look like corruption. Require two complete
                // media reads (MMC READ(10) FUA) before accepting a disputed sector.
                // Never fall back to cached reads or retry a write on finalized media.
                let failure = format!(
                    "The disc was finalized but failed verification at sector {lba}. The drive will stay closed. Do not write to this disc again."
                );
                for _ in 0..2 {
                    thread::sleep(self.poll_interval);
                    if !self.sector_matches(lba, &sector, true)
                        .map_err(|error| format!("{failure} {error}"))?
                    {
                        return Err(failure);
                    }
                }
                rechecked = true;
            }
        }
        let mut completion_message = if rechecked {
            "The disc verified after two matching rechecks."
        } else {
            "Burn completed successfully."
        }.to_string();
        if eject_after {
            emit(
                BurnStage::Ejecting,
                clusters_written,
                used_write10_fallback,
                format,
                "Ejecting finished disc...",
                &mut on_progress,
            );
            if let Err(e) = self.eject() {
                completion_message.push_str(&format!(" The disc did not eject: {e}"));
            } else {
                ejected.set(true);
            }
        }

        Ok(emit(
            BurnStage::Completed,
            clusters_written,
            used_write10_fallback,
            format,
            completion_message.as_str(),
            &mut on_progress,
        ))
    }

    pub fn burn_iso_path<F: FnMut(BurnProgress)>(
        &mut self,
        iso_path: &Path,
        speed: BurnSpeed,
        eject_after: bool,
        cancel_flag: Option<&Arc<AtomicBool>>,
        on_progress: F,
    ) -> Result<BurnProgress, String> {
        let mut file = File::open(iso_path)
            .map_err(|e| format!("Could not open ISO '{}': {e}", iso_path.display()))?;
        let total_bytes = file
            .metadata()
            .map_err(|e| format!("Could not stat ISO: {e}"))?
            .len();
        self.burn_iso_reader(&mut file, total_bytes, speed, eject_after, cancel_flag, on_progress)
    }
}

fn estimate_radius_mm(clusters: u64, format: DiscFormat) -> f64 {
    let r0 = 24.0_f64;
    // BD-R: 962,136 channel bits/RUB * 74.5e-6 mm = 71.679132 mm per 64 KiB cluster
    // DVD-R: 2 ECC blocks (32 sectors) * 619,008 channel bits * 133.333333e-6 mm = 165.0688 mm
    let (pitch_mm, cluster_len_mm) = match format {
        DiscFormat::Cdr700 => return crate::cd_channel::radius_after_clusters(clusters),
        DiscFormat::Bdr => (0.00032, 71.679132),
        DiscFormat::Dvdr => (0.00074, 165.0688),
    };
    let arc = (clusters as f64) * cluster_len_mm;
    (r0 * r0 + (arc * pitch_mm) / std::f64::consts::PI).sqrt().min(58.0)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::mmc::{PROFILE_BD_R_SRM, PROFILE_DVD_PLUS_R, PROFILE_DVD_R_SEQ};
    use crate::transport::VirtualBurnerTransport;
    use std::io::Cursor;

    #[test]
    fn fast_bdr_needs_an_advertised_speed_and_matching_nominal_end_before_writing() {
        struct Drive(VirtualBurnerTransport, Option<u32>);
        impl MmcTransport for Drive {
            fn verify_bdr_after_close(&self) -> bool { true }

            fn execute(&mut self, cdb: &[u8], dir: TransferDirection,
                       buf: Option<&mut [u8]>, ms: u32) -> ScsiResult {
                if cdb == crate::mmc::nominal_write_performance() {
                    let Some(end) = self.1 else { return ScsiResult::success(0); };
                    let data = buf.unwrap();
                    data[..4].copy_from_slice(&20u32.to_be_bytes());
                    data[4] = 2;
                    data[12..16].copy_from_slice(&8992u32.to_be_bytes());
                    data[20..24].copy_from_slice(&end.to_be_bytes());
                    return ScsiResult::success(24);
                }
                if cdb[0] == 0x28 {
                    assert!(self.0.finalized);
                    buf.unwrap().fill(0);
                    return ScsiResult::success(BYTES_PER_SECTOR);
                }
                self.0.execute(cdb, dir, buf, ms)
            }
        }
        for (requested, advertised, end, success) in [
            (BurnSpeed::X4, 26970, Some(17980), false),
            (BurnSpeed::X4, 17980, None, false),
            (BurnSpeed::X6, 26970, Some(17980), false),
            (BurnSpeed::X6, 26970, Some(26970), true),
        ] {
            let mut drive = Drive(VirtualBurnerTransport::new(PROFILE_BD_R_SRM), end);
            drive.0.max_write_speed_kbs = advertised;
            let size = PAYLOAD_BYTES_PER_CLUSTER;
            let result = BurnSession::new(&mut drive).with_poll_interval(Duration::ZERO)
                .burn_iso_reader(&mut Cursor::new(vec![0u8; size]), size as u64,
                    requested, true, None, |_| {});
            assert_eq!(result.is_ok(), success, "{result:?}");
            assert_eq!(drive.0.bytes_written, if success { size as u64 } else { 0 });
            assert_eq!(drive.0.ejected, success);
        }
    }

    #[test]
    fn bdr_readback_checks_first_middle_and_last_before_eject() {
        #[derive(Clone, Copy, PartialEq, Eq)]
        enum Fault { Persistent, Stale, Unstable, Short, Unsupported, NoData }
        struct Drive {
            fault: Fault,
            inner: VirtualBurnerTransport,
            reads: Vec<u32>,
            corrupt: Option<u32>,
        }
        impl MmcTransport for Drive {
            fn verify_bdr_after_close(&self) -> bool {
                true
            }
            fn execute(
                &mut self,
                cdb: &[u8],
                dir: TransferDirection,
                buf: Option<&mut [u8]>,
                ms: u32,
            ) -> ScsiResult {
                if cdb == crate::mmc::nominal_write_performance() {
                    let data = buf.unwrap();
                    data[..4].copy_from_slice(&20u32.to_be_bytes());
                    data[4] = 2;
                    data[12..16].copy_from_slice(&8992u32.to_be_bytes());
                    data[20..24].copy_from_slice(&17980u32.to_be_bytes());
                    return ScsiResult::success(24);
                }
                if cdb[0] != 0x28 {
                    return self.inner.execute(cdb, dir, buf, ms);
                }
                assert!(self.inner.finalized && !self.inner.ejected);
                let lba = u32::from_be_bytes(cdb[2..6].try_into().unwrap());
                let attempt = self.reads.iter().filter(|&&previous| previous == lba).count();
                assert_eq!(cdb[1], if attempt == 0 { 0 } else { 0x08 });
                assert_eq!(&cdb[7..9], &[0, 1]);
                self.reads.push(lba);
                let data = buf.unwrap();
                if self.corrupt == Some(lba) && self.fault == Fault::NoData {
                    return ScsiResult::success(data.len());
                }
                data.fill(lba as u8);
                if self.corrupt == Some(lba) {
                    match (attempt, self.fault) {
                        (0, _) | (_, Fault::Persistent) | (2, Fault::Unstable) => data[0] ^= 1,
                        (_, Fault::Short) => return ScsiResult::success(data.len() - 1),
                        (_, Fault::Unsupported) => return ScsiResult::transport_err("FUA unsupported"),
                        _ => {}
                    }
                }
                ScsiResult::success(data.len())
            }
        }
        use Fault::*;
        for (corrupt, fault) in [
            (None, Persistent), (Some(0), NoData), (Some(80), Stale), (Some(80), Unstable),
            (Some(80), Short), (Some(80), Unsupported), (Some(0), Persistent),
            (Some(80), Persistent), (Some(159), Persistent),
        ] {
            let mut drive = Drive {
                inner: VirtualBurnerTransport::new(PROFILE_BD_R_SRM),
                reads: vec![],
                corrupt, fault,
            };
            drive.inner.max_write_speed_kbs = 17_980;
            let mut image = vec![0; 5 * PAYLOAD_BYTES_PER_CLUSTER];
            for (i, sector) in image.chunks_mut(BYTES_PER_SECTOR).enumerate() {
                sector.fill(i as u8);
            }
            let size = image.len() as u64;
            let result = BurnSession::new(&mut drive)
                .with_poll_interval(Duration::ZERO)
                .burn_iso_reader(
                    &mut Cursor::new(image),
                    size,
                    BurnSpeed::X4,
                    true,
                    None,
                    |p| {
                        if p.stage == BurnStage::Writing {
                            assert_eq!(p.requested_kbs, Some(17980));
                            assert_eq!(p.drive_start_kbs, Some(8992));
                            assert_eq!(p.drive_end_kbs, Some(17980));
                        }
                    },
                );
            assert_eq!(drive.inner.bytes_written, size);
            assert_eq!(drive.inner.ejected, corrupt.is_none() || fault == Stale);
            if fault == Stale {
                let complete = result.unwrap();
                assert_eq!(complete.stage, BurnStage::Completed);
                assert!(complete.message.contains("rechecks"));
                assert_eq!(drive.reads, [0, 80, 80, 80, 159]);
                continue;
            }
            if let Some(bad) = corrupt {
                let error = result.unwrap_err();
                assert!(error.contains(&format!("sector {bad}")), "{error}");
                assert_eq!(drive.reads.last(), Some(&bad));
                assert_eq!(drive.reads.iter().filter(|&&lba| lba == bad).count(),
                           if fault == Unstable { 3 } else { 2 });
            } else {
                assert_eq!(result.unwrap().stage, BurnStage::Completed);
                assert_eq!(drive.reads, [0, 80, 159]);
            }
        }
    }

    #[test]
    fn blank_cd_capacity_falls_back_to_atip_only_when_track_reports_zero() {
        use crate::mmc::{PROFILE_CD_R, PROFILE_CD_RW};
        for profile in [PROFILE_CD_R, PROFILE_CD_RW] {
            let mut transport = VirtualBurnerTransport::new(profile);
            transport.free_blocks_override = Some(0);
            let probe = BurnSession::new(&mut transport).probe().unwrap();
            assert!(probe.ready);
            assert_eq!(probe.free_blocks, Some(359_849));
            assert!(transport.recorded_log().iter().any(|cdb| cdb.starts_with(&[0x43, 0x02, 4])));

            transport.free_blocks_override = Some(120_000);
            let probe = BurnSession::new(&mut transport).probe().unwrap();
            assert_eq!(probe.free_blocks, Some(120_000));

            transport.free_blocks_override = Some(0);
            transport.next_writable_address = 1;
            let probe = BurnSession::new(&mut transport).probe().unwrap();
            assert!(!probe.ready);
            assert_eq!(probe.free_blocks, Some(0));
        }
    }

    #[test]
    fn cd_capacity_requires_a_disc_status_byte_before_using_atip() {
        struct ShortDiscInformation(VirtualBurnerTransport);

        impl MmcTransport for ShortDiscInformation {
            fn execute(
                &mut self,
                cdb: &[u8],
                direction: TransferDirection,
                buffer: Option<&mut [u8]>,
                timeout_ms: u32,
            ) -> ScsiResult {
                if cdb[0] == 0x51 {
                    return ScsiResult::success(2);
                }
                self.0.execute(cdb, direction, buffer, timeout_ms)
            }
        }

        let mut transport = ShortDiscInformation(VirtualBurnerTransport::new(crate::mmc::PROFILE_CD_RW));
        transport.0.free_blocks_override = Some(0);
        let probe = BurnSession::new(&mut transport).probe().unwrap();
        assert!(!probe.ready);
        assert_eq!(probe.free_blocks, Some(0));
    }

    struct ShortTrackInformation {
        inner: VirtualBurnerTransport,
        track_one_lengths: Option<(u8, usize)>,
        tracks: Vec<u8>,
        omit_atip: bool,
    }

    impl MmcTransport for ShortTrackInformation {
        fn execute(
            &mut self,
            cdb: &[u8],
            direction: TransferDirection,
            buffer: Option<&mut [u8]>,
            timeout_ms: u32,
        ) -> ScsiResult {
            if self.omit_atip && cdb[0] == 0x43 {
                return ScsiResult::success(0);
            }
            if cdb[0] == 0x52 {
                let track = cdb[5];
                self.tracks.push(track);
                let lengths = if track == 0xff { Some((6, 8)) } else { self.track_one_lengths };
                if let Some((declared, transferred)) = lengths {
                    let buffer = buffer.unwrap();
                    self.inner.execute(cdb, direction, Some(buffer), timeout_ms);
                    buffer[1] = declared;
                    return ScsiResult::success(transferred);
                }
            }
            self.inner.execute(cdb, direction, buffer, timeout_ms)
        }
    }

    #[test]
    fn short_track_information_retries_track_one_and_never_uses_padded_addresses() {
        let mut transport = ShortTrackInformation {
            inner: VirtualBurnerTransport::new(crate::mmc::PROFILE_CD_RW),
            track_one_lengths: None,
            tracks: Vec::new(),
            omit_atip: false,
        };
        let probe = BurnSession::new(&mut transport).probe().unwrap();
        assert_eq!(transport.tracks, [0xff, 1]);
        assert!(probe.ready);
        assert_eq!(probe.next_writable_address, Some(0));

        transport.track_one_lengths = Some((6, 8));
        transport.tracks.clear();
        let probe = BurnSession::new(&mut transport).probe().unwrap();
        assert_eq!(transport.tracks, [0xff, 1]);
        assert!(!probe.ready);
        assert_eq!(probe.nwa_valid, Some(false));
        assert_eq!(probe.next_writable_address, None);

        transport.inner = VirtualBurnerTransport::new(PROFILE_BD_R_SRM);
        transport.tracks.clear();
        let probe = BurnSession::new(&mut transport).probe().unwrap();
        assert_eq!(transport.tracks, [1]);
        assert!(!probe.ready);
        assert_eq!(probe.next_writable_address, None);
    }

    #[test]
    fn cd_track_one_accepts_a_complete_legacy_mmc_block() {
        let mut transport = ShortTrackInformation {
            inner: VirtualBurnerTransport::new(crate::mmc::PROFILE_CD_R),
            track_one_lengths: Some((26, 28)),
            tracks: Vec::new(),
            omit_atip: false,
        };
        transport.inner.free_blocks_override = Some(120_000);
        let probe = BurnSession::new(&mut transport).probe().unwrap();
        assert_eq!(transport.tracks, [0xff, 1]);
        assert!(probe.ready);
        assert_eq!(probe.nwa_valid, Some(true));
        assert_eq!(probe.next_writable_address, Some(0));
        assert_eq!(probe.free_blocks, Some(120_000));
    }

    #[test]
    fn cd_track_one_preserves_legacy_nwa_when_atip_supplies_capacity() {
        let mut transport = ShortTrackInformation {
            inner: VirtualBurnerTransport::new(crate::mmc::PROFILE_CD_R),
            track_one_lengths: Some((26, 28)),
            tracks: Vec::new(),
            omit_atip: false,
        };
        transport.inner.free_blocks_override = Some(0);
        for (omit_atip, free, ready) in [(false, 359_849, true), (true, 0, false)] {
            transport.omit_atip = omit_atip;
            transport.tracks.clear();
            let probe = BurnSession::new(&mut transport).probe().unwrap();
            assert_eq!(transport.tracks, [0xff, 1]);
            assert_eq!(probe.nwa_valid, Some(true));
            assert_eq!(probe.next_writable_address, Some(0));
            assert_eq!(probe.free_blocks, Some(free));
            assert_eq!(probe.ready, ready);
        }
    }

    #[test]
    fn cd_track_one_rejects_truncated_mmc_blocks() {
        for lengths in [(26, 27), (34, 28), (25, 28)] {
            let mut transport = ShortTrackInformation {
                inner: VirtualBurnerTransport::new(crate::mmc::PROFILE_CD_R),
                track_one_lengths: Some(lengths),
                tracks: Vec::new(),
                omit_atip: false,
            };
            let probe = BurnSession::new(&mut transport).probe().unwrap();
            assert_eq!(transport.tracks, [0xff, 1]);
            assert!(!probe.ready, "accepted declared/transferred lengths {lengths:?}");
            assert_eq!(probe.nwa_valid, Some(false));
            assert_eq!(probe.next_writable_address, None);
        }
    }

    struct FirstWriteResponse {
        inner: VirtualBurnerTransport,
        response: Option<ScsiResult>,
        next_writable_address: u32,
        commands: Vec<u8>,
    }

    impl MmcTransport for FirstWriteResponse {
        fn execute(
            &mut self,
            cdb: &[u8],
            direction: TransferDirection,
            buffer: Option<&mut [u8]>,
            timeout_ms: u32,
        ) -> ScsiResult {
            self.commands.push(cdb[0]);
            if matches!(cdb[0], 0x2a | 0xaa) {
                if let Some(response) = self.response.take() {
                    self.inner.next_writable_address = self.next_writable_address;
                    return response;
                }
            }
            self.inner.execute(cdb, direction, buffer, timeout_ms)
        }
    }

    #[test]
    fn short_successful_transfers_do_not_advance_the_burn() {
        for (profile, opcode) in [(crate::mmc::PROFILE_CD_R, 0x2a), (PROFILE_BD_R_SRM, 0xaa)] {
            for clusters in [1, 4] {
                let byte_count = clusters * PAYLOAD_BYTES_PER_CLUSTER;
                let mut transport = FirstWriteResponse {
                    inner: VirtualBurnerTransport::new(profile),
                    response: Some(ScsiResult::success(byte_count - BYTES_PER_SECTOR)),
                    next_writable_address: 0,
                    commands: Vec::new(),
                };
                let error = BurnSession::new(&mut transport).burn_iso_reader(
                    &mut Cursor::new(vec![0; byte_count]), byte_count as u64, BurnSpeed::X4,
                    false, None, |progress| assert_eq!(progress.clusters_written, 0),
                ).unwrap_err();
                assert!(error.contains("short transfer"), "{error}");
                assert_eq!(transport.commands.last(), Some(&opcode));
                assert_eq!(transport.commands.iter().filter(|&&c| c == opcode).count(), 1);
            }
        }
    }

    #[test]
    fn failed_multi_cluster_write10_never_replays_when_the_drive_advanced() {
        let mut transport = FirstWriteResponse {
            inner: VirtualBurnerTransport::new(crate::mmc::PROFILE_CD_R),
            response: Some(ScsiResult::transport_err("USB transfer failed")),
            next_writable_address: 32,
            commands: Vec::new(),
        };
        let byte_count = 4 * PAYLOAD_BYTES_PER_CLUSTER;
        let error = BurnSession::new(&mut transport).burn_iso_reader(
            &mut Cursor::new(vec![0; byte_count]), byte_count as u64, BurnSpeed::X4,
            false, None, |progress| assert_eq!(progress.clusters_written, 0),
        ).unwrap_err();
        assert!(error.contains("retry requires a valid next writable address at LBA 0"), "{error}");
        assert_eq!(transport.commands.iter().filter(|&&c| c == 0x2a).count(), 1);
        assert!(transport.commands.ends_with(&[0x2a, 0x52]));
    }

    #[test]
    fn interrupted_multi_cluster_write_stops_even_at_lba_zero() {
        for (profile, opcode) in [(crate::mmc::PROFILE_CD_R, 0x2a), (PROFILE_BD_R_SRM, 0xaa)] {
            let mut transport = FirstWriteResponse {
                inner: VirtualBurnerTransport::new(profile),
                response: Some(ScsiResult::interrupted_write()),
                next_writable_address: 0,
                commands: Vec::new(),
            };
            let byte_count = 4 * PAYLOAD_BYTES_PER_CLUSTER;
            let error = BurnSession::new(&mut transport).burn_iso_reader(
                &mut Cursor::new(vec![0; byte_count]), byte_count as u64, BurnSpeed::X4,
                false, None, |progress| assert_eq!(progress.clusters_written, 0),
            ).unwrap_err();
            assert!(error.contains("write outcome is unknown"), "{error}");
            assert_eq!(transport.commands.last(), Some(&opcode));
            assert_eq!(transport.commands.iter().filter(|&&c| c == opcode).count(), 1);
        }
    }

    #[test]
    fn incomplete_cd_mode_transfers_stop_before_writing() {
        struct ShortModeTransfer {
            inner: VirtualBurnerTransport,
            short_opcode: u8,
        }

        impl MmcTransport for ShortModeTransfer {
            fn execute(
                &mut self,
                cdb: &[u8],
                direction: TransferDirection,
                buffer: Option<&mut [u8]>,
                timeout_ms: u32,
            ) -> ScsiResult {
                let result = self.inner.execute(cdb, direction, buffer, timeout_ms);
                if cdb[0] == self.short_opcode {
                    return ScsiResult::success(result.bytes_transferred.saturating_sub(1));
                }
                result
            }
        }

        for (opcode, message) in [(0x5a, "Write Parameters page"), (0x55, "MODE SELECT(10) short transfer")] {
            let mut transport = ShortModeTransfer {
                inner: VirtualBurnerTransport::new(crate::mmc::PROFILE_CD_R),
                short_opcode: opcode,
            };
            let error = BurnSession::new(&mut transport).burn_iso_reader(
                &mut Cursor::new(vec![0; PAYLOAD_BYTES_PER_CLUSTER]), PAYLOAD_BYTES_PER_CLUSTER as u64,
                BurnSpeed::X4, false, None, |progress| assert_eq!(progress.clusters_written, 0),
            ).unwrap_err();
            assert!(error.contains(message), "{error}");
            let commands = transport.inner.recorded_log();
            assert_eq!(commands.last().unwrap()[0], opcode);
            assert!(!commands.iter().any(|cdb| matches!(cdb[0], 0x2a | 0xaa)));
        }
    }

    #[test]
    fn cdr_and_cdrw_probe_set_mode1_write10_and_close_session() {
        use crate::mmc::{Opcode, PROFILE_CD_R, PROFILE_CD_RW};
        for profile in [PROFILE_CD_R, PROFILE_CD_RW] {
            let mut transport = VirtualBurnerTransport::new(profile);
            let mut session = BurnSession::new(&mut transport).with_expected_format(DiscFormat::Cdr700);
            let probe = session.probe().unwrap();
            assert!(probe.ready);
            assert_eq!(probe.detected_format, Some(DiscFormat::Cdr700));
            assert!(!probe.supports_streaming_write12);

            let image = vec![0u8; 16 * PAYLOAD_BYTES_PER_CLUSTER];
            let bytes = image.len() as u64;
            let progress = session.burn_iso_reader(&mut Cursor::new(image), bytes, BurnSpeed::X4,
                                                   false, None, |_| {}).unwrap();
            assert_eq!(progress.stage, BurnStage::Completed);
            assert!(transport.finalized);
            assert_eq!(transport.bytes_written, bytes);
            let log = transport.recorded_log();
            let ops: Vec<_> = log.iter().map(|cmd| cmd[0]).collect();
            let mode = ops.iter().position(|&op| op == Opcode::ModeSelect10 as u8).unwrap();
            let write = ops.iter().position(|&op| op == Opcode::Write10 as u8).unwrap();
            assert!(mode < write);
            assert!(!ops.contains(&(Opcode::Write12 as u8)));
            let closes: Vec<_> = log.iter().filter(|cmd| cmd[0] == 0x5b).map(|cmd| cmd[2]).collect();
            assert_eq!(closes, [1, 2]);
        }
    }

    #[test]
    fn bdr_virtual_burn_uses_write12_streaming_and_finalizes() {
        let mut transport = VirtualBurnerTransport::new(PROFILE_BD_R_SRM);
        let iso = vec![0xAAu8; 64 * PAYLOAD_BYTES_PER_CLUSTER];
        let mut cursor = Cursor::new(iso);
        let mut stages = Vec::new();
        let final_p = BurnSession::new(&mut transport)
            .with_poll_interval(Duration::from_millis(1))
            .burn_iso_reader(
                &mut cursor,
                (64 * PAYLOAD_BYTES_PER_CLUSTER) as u64,
                BurnSpeed::X4,
                false,
                None,
                |p| {
                    if stages.last().copied() != Some(p.stage) {
                        stages.push(p.stage);
                    }
                },
            )
            .unwrap();

        assert_eq!(
            stages,
            vec![
                BurnStage::Probing,
                BurnStage::SettingSpeed,
                BurnStage::Calibrating,
                BurnStage::Writing,
                BurnStage::Synchronizing,
                BurnStage::ClosingTrack,
                BurnStage::Finalizing,
                BurnStage::Completed
            ]
        );
        assert_eq!(final_p.clusters_written, 64);
        assert!(!final_p.ejected);
        assert!(!final_p.used_write10_fallback);
        assert!(transport.finalized);
        assert_eq!(transport.bytes_written, (64 * PAYLOAD_BYTES_PER_CLUSTER) as u64);

        let log = transport.recorded_log();
        let write12s: Vec<_> = log.iter().filter(|c| c[0] == 0xAA).collect();
        assert_eq!(write12s.len(), 16);
        assert!(write12s.iter().all(|c| c[10] == 0x80));
        let closes: Vec<u8> = log.iter().filter(|c| c[0] == 0x5B).map(|c| c[2]).collect();
        assert_eq!(closes, vec![0x01, 0x06]);
    }

    #[test]
    fn bdr_falls_back_to_write10_when_streaming_unsupported() {
        let mut transport = VirtualBurnerTransport::new(PROFILE_BD_R_SRM);
        transport.supports_write12_streaming = false;
        let iso = vec![0x55u8; 32 * PAYLOAD_BYTES_PER_CLUSTER];
        let mut cursor = Cursor::new(iso);
        let final_p = BurnSession::new(&mut transport)
            .burn_iso_reader(
                &mut cursor,
                (32 * PAYLOAD_BYTES_PER_CLUSTER) as u64,
                BurnSpeed::X2,
                false,
                None,
                |_| {},
            )
            .unwrap();

        assert_eq!(final_p.stage, BurnStage::Completed);
        assert!(final_p.used_write10_fallback);
        assert_eq!(
            transport.recorded_log().iter().filter(|c| c[0] == 0x2A).count(),
            8
        );
    }

    #[test]
    fn dvd_drive_requires_track_one_closed_before_session() {
        struct StrictDvd(VirtualBurnerTransport, bool);
        impl MmcTransport for StrictDvd {
            fn execute(&mut self, cdb: &[u8], dir: TransferDirection,
                       buf: Option<&mut [u8]>, ms: u32) -> ScsiResult {
                if cdb == close_track_session(CloseFunction::CloseTrack, 1, false) {
                    self.1 = true;
                }
                if cdb.starts_with(&[0x5B, 0, 2]) && !self.1 {
                    return ScsiResult::check_condition(sense(5, 0x72, 3));
                }
                self.0.execute(cdb, dir, buf, ms)
            }
        }
        for profile in [PROFILE_DVD_R_SEQ, PROFILE_DVD_PLUS_R] {
            let mut drive = StrictDvd(VirtualBurnerTransport::new(profile), false);
            let bytes = 8 * PAYLOAD_BYTES_PER_CLUSTER as u64;
            let result = BurnSession::new(&mut drive)
                .with_poll_interval(Duration::from_millis(1))
                .burn_iso_reader(&mut std::io::repeat(0x33), bytes, BurnSpeed::X2, true, None, |_| {})
                .unwrap();
            assert!(result.ejected);
            assert_eq!(drive.0.bytes_written, bytes);
            let ops: Vec<_> = drive.0.recorded_log().iter().filter_map(|cmd| match cmd[0] {
                0x35 => Some(0), // SYNCHRONIZE CACHE
                0x5B => Some(cmd[2]),
                _ => None,
            }).collect();
            if profile == PROFILE_DVD_PLUS_R {
                assert_eq!(ops, [0, 1, 2, 6]);
            } else {
                assert_eq!(ops, [0, 1, 2]);
            }
        }
    }

    #[test]
    fn dvd_incomplete_after_successful_close_never_ejects_or_reports_completion() {
        // Issue #4: 100% data transfer alone cannot establish fixation.
        struct IncompleteDvd(VirtualBurnerTransport);
        impl MmcTransport for IncompleteDvd {
            fn execute(
                &mut self,
                cdb: &[u8],
                dir: TransferDirection,
                buf: Option<&mut [u8]>,
                ms: u32,
            ) -> ScsiResult {
                if cdb[0] == 0x51 && self.0.finalized {
                    let info = buf.unwrap();
                    info.fill(0);
                    info[2] = 1; // Disc still incomplete after CLOSE SESSION.
                    return ScsiResult::success(info.len());
                }
                self.0.execute(cdb, dir, buf, ms)
            }
        }
        let mut drive = IncompleteDvd(VirtualBurnerTransport::new(PROFILE_DVD_R_SEQ));
        let bytes = 8 * PAYLOAD_BYTES_PER_CLUSTER as u64;
        let err = BurnSession::new(&mut drive)
            .with_poll_interval(Duration::from_millis(1))
            .burn_iso_reader(
                &mut std::io::repeat(0x33),
                bytes,
                BurnSpeed::X2,
                true,
                None,
                |progress| assert_ne!(progress.stage, BurnStage::Completed),
            )
            .unwrap_err();
        assert_eq!(drive.0.bytes_written, bytes);
        assert!(err.contains("disc_status=1"), "{err}");
        assert!(!drive.0.ejected);
    }

    #[test]
    fn dvd_reports_both_the_deferred_track_error_and_the_session_failure() {
        for profile in [PROFILE_DVD_R_SEQ, PROFILE_DVD_PLUS_R] {
            let mut drive = VirtualBurnerTransport::new(profile);
            drive.forced_check_conditions.extend([
                (vec![0x5B, 0, 1], sense(5, 0x24, 0)),
                (vec![0x5B, 0, 2], sense(5, 0x72, 3)),
            ]);
            let error = burn_clusters(&mut drive, 8).unwrap_err();
            for detail in ["CLOSE TRACK", "5/24/00", "CLOSE SESSION", "5/72/03", "incomplete track"] {
                assert!(error.contains(detail), "{error}");
            }
            assert!(!drive.finalized && !drive.ejected);
        }
    }

    #[test]
    fn dvd_close_does_not_hide_session_or_medium_errors() {
        for profile in [PROFILE_DVD_R_SEQ, PROFILE_DVD_PLUS_R] {
            let mut closed = VirtualBurnerTransport::new(profile);
            closed.forced_check_conditions.push((vec![0x5B, 0, 1], sense(5, 0x2C, 0)));
            assert_eq!(burn_clusters(&mut closed, 8).unwrap().stage, BurnStage::Completed);
            for (function, error, command) in [
                (1, sense(3, 0x0C, 0), "CLOSE TRACK"),
                (2, sense(5, 0x72, 3), "CLOSE SESSION"),
            ] {
                let mut drive = VirtualBurnerTransport::new(profile);
                drive.forced_check_conditions.push((vec![0x5B, 0, function], error));
                let err = burn_clusters(&mut drive, 8).unwrap_err();
                assert!(err.contains(command), "{err}");
                assert!(!drive.finalized && !drive.ejected);
            }
        }
    }

    #[test]
    fn dvdr_and_dvdplusr_probe_burn_and_eject() {
        for profile in [PROFILE_DVD_R_SEQ, PROFILE_DVD_PLUS_R] {
            let mut transport = VirtualBurnerTransport::new(profile);
            let iso = vec![0x33u8; 16 * PAYLOAD_BYTES_PER_CLUSTER];
            let mut cursor = Cursor::new(iso);
            let final_p = BurnSession::new(&mut transport)
                .burn_iso_reader(
                    &mut cursor,
                    (16 * PAYLOAD_BYTES_PER_CLUSTER) as u64,
                    BurnSpeed::X4,
                    true,
                    None,
                    |_| {},
                )
                .unwrap();

            assert_eq!(final_p.stage, BurnStage::Completed);
            assert!(final_p.ejected);
            assert!(transport.finalized);
            assert!(transport.ejected);
            assert_eq!(
                transport.bytes_written,
                (16 * PAYLOAD_BYTES_PER_CLUSTER) as u64
            );
        }
    }

    #[test]
    fn rejects_formatted_spare_area_bdr() {
        let mut transport = VirtualBurnerTransport::new(PROFILE_BD_R_SRM);
        transport.formatted_spare_areas = true;
        let iso = vec![0u8; 8 * PAYLOAD_BYTES_PER_CLUSTER];
        let mut cursor = Cursor::new(iso);
        let err = BurnSession::new(&mut transport)
            .burn_iso_reader(
                &mut cursor,
                (8 * PAYLOAD_BYTES_PER_CLUSTER) as u64,
                BurnSpeed::X2,
                false,
                None,
                |_| {},
            )
            .unwrap_err();
        assert!(err.contains("spare areas"));
    }

    #[test]
    fn writer_or_media_swap_after_staging_blocks_uncalibrated_burns() {
        for profile in [PROFILE_BD_R_SRM, PROFILE_DVD_R_SEQ, PROFILE_DVD_PLUS_R,
                        crate::mmc::PROFILE_CD_R, crate::mmc::PROFILE_CD_RW] {
            let mut drive = VirtualBurnerTransport::new(profile);
            let checked = BurnSession::new(&mut drive).probe().unwrap();
            assert!(checked.ready, "{profile}: {:?}", checked.warning);
            assert!(checked.matches_selection(&checked));
            for change in 0..6 {
                let mut selected = checked.clone();
                match change {
                    0 => selected.product = "Different writer".into(),
                    1 => selected.vendor = "Another vendor".into(),
                    2 => selected.revision = "9.99".into(),
                    3 => selected.media_id = Some("Different stock".into()),
                    4 => selected.free_blocks = Some(1),
                    _ => selected.profile = 0,
                }
                let mut iso = Cursor::new(vec![0u8; PAYLOAD_BYTES_PER_CLUSTER]);
                let err = BurnSession::new(&mut drive).with_selected_disc(Some(selected))
                    .burn_iso_reader(&mut iso, PAYLOAD_BYTES_PER_CLUSTER as u64, BurnSpeed::Max,
                        true, None, |_| {}).unwrap_err();
                assert!(err.contains("drive or disc changed"));
                assert_eq!(iso.position(), 0);
            }
            assert_eq!(drive.bytes_written, 0);
            assert!(!drive.finalized && !drive.ejected);
            assert!(!drive.recorded_log().iter().any(|c| matches!(c[0], 0x54 | 0x2a | 0xaa | 0x5b)));
        }
    }

    #[test]
    fn cancel_during_first_read_never_sends_the_buffer_or_finalizes() {
        struct DelayedRead(Arc<AtomicBool>);
        impl Read for DelayedRead {
            fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
                buf.fill(0);
                self.0.store(true, Ordering::Relaxed);
                Ok(buf.len())
            }
        }
        let mut drive = VirtualBurnerTransport::new(PROFILE_BD_R_SRM);
        let cancel = Arc::new(AtomicBool::new(false));
        let mut reader = DelayedRead(cancel.clone());
        let result = BurnSession::new(&mut drive).burn_iso_reader(
            &mut reader, PAYLOAD_BYTES_PER_CLUSTER as u64, BurnSpeed::X2, true,
            Some(&cancel), |_| {},
        ).unwrap();
        assert_eq!(result.stage, BurnStage::Cancelled);
        assert_eq!(result.clusters_written, 0);
        assert_eq!(drive.bytes_written, 0);
        assert!(!drive.finalized && !drive.ejected);
        assert!(!drive.recorded_log().iter().any(|c| matches!(c[0], 0x2a | 0xaa | 0x35 | 0x5b)));
    }

    #[test]
    fn cancellation_before_opc_leaves_the_blank_disc_untouched() {
        for stage in [BurnStage::Probing, BurnStage::SettingSpeed, BurnStage::Calibrating] {
            let mut drive = VirtualBurnerTransport::new(PROFILE_BD_R_SRM);
            let mut iso = Cursor::new(vec![0u8; PAYLOAD_BYTES_PER_CLUSTER]);
            let cancel = Arc::new(AtomicBool::new(false));
            let result = BurnSession::new(&mut drive).burn_iso_reader(
                &mut iso, PAYLOAD_BYTES_PER_CLUSTER as u64, BurnSpeed::X2, true,
                Some(&cancel), |p| {
                    if p.stage == stage { cancel.store(true, Ordering::Relaxed); }
                },
            ).unwrap();
            assert_eq!(result.stage, BurnStage::Cancelled);
            assert_eq!(drive.bytes_written, 0);
            assert_eq!(iso.position(), 0);
            assert!(!drive.finalized && !drive.ejected);
            // No send OPC, write, cache flush or close track.
            assert!(!drive.recorded_log().iter().any(|c| matches!(c[0], 0x54 | 0x2a | 0xaa | 0x35 | 0x5b)));
        }
    }

    #[test]
    fn cancellation_flushes_cache_and_skips_close() {
        let mut transport = VirtualBurnerTransport::new(PROFILE_BD_R_SRM);
        let iso = vec![0u8; 32 * PAYLOAD_BYTES_PER_CLUSTER];
        let mut cursor = Cursor::new(iso);
        let cancel = Arc::new(AtomicBool::new(false));
        let cancel_clone = cancel.clone();

        let final_p = BurnSession::new(&mut transport)
            .burn_iso_reader(
                &mut cursor,
                (32 * PAYLOAD_BYTES_PER_CLUSTER) as u64,
                BurnSpeed::X2,
                false,
                Some(&cancel),
                move |p| {
                    if p.stage == BurnStage::Writing && p.clusters_written >= 8 {
                        cancel_clone.store(true, Ordering::Relaxed);
                    }
                },
            )
            .unwrap();

        assert_eq!(final_p.stage, BurnStage::Cancelled);
        assert!(!transport.finalized);
        let log = transport.recorded_log();
        assert!(log.iter().any(|c| c[0] == 0x35));
        assert!(!log.iter().any(|c| c[0] == 0x5B));
    }

    #[test]
    fn respects_adapter_64k_transfer_limit_for_usb_bridges() {
        let mut transport = VirtualBurnerTransport::new(PROFILE_BD_R_SRM);
        transport.reported_max_transfer_bytes = Some(PAYLOAD_BYTES_PER_CLUSTER);
        transport.reject_transfers_over_bytes = Some(PAYLOAD_BYTES_PER_CLUSTER);
        let iso = vec![0x77u8; 10 * PAYLOAD_BYTES_PER_CLUSTER];
        let mut cursor = Cursor::new(iso);

        let final_p = BurnSession::new(&mut transport)
            .with_poll_interval(Duration::from_millis(1))
            .burn_iso_reader(
                &mut cursor,
                (10 * PAYLOAD_BYTES_PER_CLUSTER) as u64,
                BurnSpeed::X4,
                false,
                None,
                |_| {},
            )
            .unwrap();

        assert_eq!(final_p.stage, BurnStage::Completed);
        assert_eq!(final_p.clusters_written, 10);
        let write12s: Vec<_> = transport
            .recorded_log()
            .into_iter()
            .filter(|c| c[0] == 0xAA)
            .collect();
        assert_eq!(write12s.len(), 10);
    }

    #[test]
    fn downgrades_to_single_cluster_at_lba0_on_win32_error_87() {
        let mut transport = VirtualBurnerTransport::new(PROFILE_BD_R_SRM);
        // Transport does not advertise limit, yet rejects >64 KiB with Win32 error 87.
        transport.reject_transfers_over_bytes = Some(PAYLOAD_BYTES_PER_CLUSTER);
        let iso = vec![0x99u8; 8 * PAYLOAD_BYTES_PER_CLUSTER];
        let mut cursor = Cursor::new(iso);

        let final_p = BurnSession::new(&mut transport)
            .with_poll_interval(Duration::from_millis(1))
            .burn_iso_reader(
                &mut cursor,
                (8 * PAYLOAD_BYTES_PER_CLUSTER) as u64,
                BurnSpeed::X4,
                false,
                None,
                |_| {},
            )
            .unwrap();

        assert_eq!(final_p.stage, BurnStage::Completed);
        assert_eq!(final_p.clusters_written, 8);
        assert_eq!(transport.bytes_written, (8 * PAYLOAD_BYTES_PER_CLUSTER) as u64);
    }

    #[test]
    fn retries_long_write_in_progress_sense_on_write12() {
        let mut transport = VirtualBurnerTransport::new(PROFILE_BD_R_SRM);
        transport.reported_max_transfer_bytes = Some(PAYLOAD_BYTES_PER_CLUSTER);
        transport.busy_write_responses_remaining = 5;
        let iso = vec![0x44u8; 4 * PAYLOAD_BYTES_PER_CLUSTER];
        let mut cursor = Cursor::new(iso);

        let final_p = BurnSession::new(&mut transport)
            .with_poll_interval(Duration::from_millis(1))
            .burn_iso_reader(
                &mut cursor,
                (4 * PAYLOAD_BYTES_PER_CLUSTER) as u64,
                BurnSpeed::X4,
                false,
                None,
                |_| {},
            )
            .unwrap();

        assert_eq!(final_p.stage, BurnStage::Completed);
        assert_eq!(final_p.clusters_written, 4);
    }

    #[test]
    fn estimate_radius_reaches_58mm_at_full_bdr_and_dvdr_capacity() {
        let bdr_full = estimate_radius_mm(381_856, DiscFormat::Bdr);
        assert!((57.0..=58.0).contains(&bdr_full), "BD-R full radius was {bdr_full}");
        let bdr_start = estimate_radius_mm(0, DiscFormat::Bdr);
        assert!((bdr_start - 24.0).abs() < 1e-6);
        let dvdr_full = estimate_radius_mm(71_722, DiscFormat::Dvdr);
        assert!((57.0..=58.0).contains(&dvdr_full), "DVD-R full radius was {dvdr_full}");
    }

    #[test]
    fn final_probe_rejects_a_profile_after_media_or_firmware_changes() {
        let mut transport = VirtualBurnerTransport::new(PROFILE_BD_R_SRM);
        transport.media_id = Some("RITEK BR3".to_string());
        let probe = BurnSession::new(&mut transport).probe().unwrap();
        let expected = (probe.vendor.trim().to_ascii_uppercase(), probe.product.trim().to_ascii_uppercase(),
            probe.revision.trim().to_ascii_uppercase(), "RITEK BR3".to_string(), BurnSpeed::X2);
        assert!(probe.matches_drive(&expected, BurnSpeed::X2));
        assert!(!probe.matches_drive(&expected, BurnSpeed::X4));
        let mut changed = probe.clone();
        changed.revision.push('X');
        assert!(!changed.matches_drive(&expected, BurnSpeed::X2));
        transport.media_id = Some("CMCMAG BA5".to_string());
        let size = 4 * PAYLOAD_BYTES_PER_CLUSTER;
        let err = BurnSession::new(&mut transport).with_expected_drive(Some(expected))
            .burn_iso_reader(&mut Cursor::new(vec![0u8; size]), size as u64, BurnSpeed::X2,
                false, None, |progress| assert_eq!(progress.stage, BurnStage::Probing))
            .unwrap_err();
        assert!(err.contains("drive or disc changed"));
    }

    #[test]
    fn blocks_detected_lth_before_writing_even_after_a_same_mid_swap() {
        let mut drive = VirtualBurnerTransport::new(PROFILE_BD_R_SRM);
        let selected = BurnSession::new(&mut drive).probe().unwrap();
        assert_eq!(selected.bd_polarity, Some(BdPolarity::Htl));
        drive.bd_mark_polarity = 1;
        let probe = BurnSession::new(&mut drive).probe().unwrap();
        assert_eq!(probe.bd_polarity, Some(BdPolarity::Lth));
        assert!(!probe.ready && !probe.matches_selection(&selected));
        assert_eq!(serde_json::to_value(&probe).unwrap()["bdPolarity"], "lth");
        let mut iso = Cursor::new(vec![0u8; PAYLOAD_BYTES_PER_CLUSTER]);
        let error = BurnSession::new(&mut drive).with_selected_disc(Some(selected))
            .burn_iso_reader(&mut iso, PAYLOAD_BYTES_PER_CLUSTER as u64, BurnSpeed::X2,
                true, None, |_| {}).unwrap_err();
        assert!(error.contains("drive or disc changed"));
        assert_eq!(iso.position(), 0);
        assert!(burn_clusters(&mut drive, 8).unwrap_err().contains("LTH BD-R"));
        assert_eq!(drive.bytes_written, 0);
        drive.media_id = None; // Unsupported DI command. Do not invent a stock type.
        let unknown = BurnSession::new(&mut drive).probe().unwrap();
        assert_eq!(unknown.bd_polarity, None);
        assert!(unknown.ready);
    }

    #[test]
    fn probe_reports_bdr_media_id_and_track_info_safety_checks() {
        let mut transport = VirtualBurnerTransport::new(PROFILE_BD_R_SRM);
        transport.media_id = Some("RITEK BR3".to_string());
        let probe = BurnSession::new(&mut transport).probe().unwrap();
        assert!(probe.ready);
        assert_eq!(probe.media_id.as_deref(), Some("RITEK BR3"));
        assert_eq!(probe.track_start_lba, Some(0));
        assert_eq!(probe.nwa_valid, Some(true));
        assert_eq!(probe.next_writable_address, Some(0));
        assert_eq!(probe.free_blocks, Some(12_219_392));

        // Non-zero track start LBA rejected
        let mut bad_start = VirtualBurnerTransport::new(PROFILE_BD_R_SRM);
        bad_start.track_start_lba = 32;
        let iso = vec![0u8; 4 * PAYLOAD_BYTES_PER_CLUSTER];
        let mut cur = Cursor::new(iso.clone());
        let err = BurnSession::new(&mut bad_start)
            .burn_iso_reader(&mut cur, iso.len() as u64, BurnSpeed::X2, false, None, |_| {})
            .unwrap_err();
        assert!(err.contains("Track 1 starts at LBA 32"));

        // Invalid NWA rejected
        let mut bad_nwa = VirtualBurnerTransport::new(PROFILE_BD_R_SRM);
        bad_nwa.nwa_valid = false;
        let mut cur = Cursor::new(iso.clone());
        let err = BurnSession::new(&mut bad_nwa)
            .burn_iso_reader(&mut cur, iso.len() as u64, BurnSpeed::X2, false, None, |_| {})
            .unwrap_err();
        assert!(err.contains("next writable address"));

        // Dual-layer BD-R (50 GB) rejected by single-layer guard
        let mut dual_layer = VirtualBurnerTransport::new(PROFILE_BD_R_SRM);
        dual_layer.free_blocks_override = Some(24_438_784);
        let mut cur = Cursor::new(iso.clone());
        let err = BurnSession::new(&mut dual_layer)
            .burn_iso_reader(&mut cur, iso.len() as u64, BurnSpeed::X2, false, None, |_| {})
            .unwrap_err();
        assert!(err.contains("single-layer"));

        // Insufficient free blocks rejected
        let mut tiny = VirtualBurnerTransport::new(PROFILE_BD_R_SRM);
        tiny.free_blocks_override = Some(64);
        let mut cur = Cursor::new(iso.clone());
        let err = BurnSession::new(&mut tiny)
            .burn_iso_reader(&mut cur, iso.len() as u64, BurnSpeed::X2, false, None, |_| {})
            .unwrap_err();
        assert!(err.contains("free"));
    }

    fn sense(key: u8, asc: u8, ascq: u8) -> SenseCode {
        SenseCode { key, asc, ascq }
    }

    /// Burns `clusters` 64 KiB clusters on `transport` at 4x without ejecting.
    fn burn_clusters(
        transport: &mut VirtualBurnerTransport,
        clusters: usize,
    ) -> Result<BurnProgress, String> {
        let iso = vec![0x5Au8; clusters * PAYLOAD_BYTES_PER_CLUSTER];
        let mut cursor = Cursor::new(iso);
        BurnSession::new(transport)
            .with_poll_interval(Duration::from_millis(1))
            .burn_iso_reader(
                &mut cursor,
                (clusters * PAYLOAD_BYTES_PER_CLUSTER) as u64,
                BurnSpeed::X4,
                false,
                None,
                |_| {},
            )
    }

    /// WRITE(10) and WRITE(12) CDBs the drive received.
    fn write_commands(transport: &VirtualBurnerTransport) -> usize {
        transport
            .recorded_log()
            .iter()
            .filter(|c| c[0] == 0xAA || c[0] == 0x2A)
            .count()
    }

    #[test]
    fn only_optional_setup_commands_may_skip_unsupported_command_errors() {
        let unsupported = sense(0x05, 0x20, 0x00);
        let invalid_field = sense(0x05, 0x24, 0x00);
        let calibration_error = sense(0x03, 0x73, 0x03);

        assert!(may_ignore_unsupported_command(Opcode::SetStreaming as u8));
        assert!(may_ignore_unsupported_command(Opcode::SetCdSpeed as u8));
        assert!(may_ignore_unsupported_command(Opcode::SendOpcInformation as u8));
        for op in [
            Opcode::Write10,
            Opcode::Write12,
            Opcode::SynchronizeCache,
            Opcode::CloseTrackSession,
            Opcode::ReadTrackInformation,
            Opcode::ReadDiscInformation,
            Opcode::GetConfiguration,
            Opcode::ModeSelect10,
            Opcode::StartStopUnit,
        ] {
            assert!(!may_ignore_unsupported_command(op as u8), "{op:?}");
        }

        let streaming = set_streaming(28);
        let opc = send_opc_information(true);
        assert!(is_skippable_optional_failure(&streaming, Some(unsupported)));
        assert!(is_skippable_optional_failure(&set_cd_speed(706), Some(unsupported)));
        assert!(!is_skippable_optional_failure(&set_cd_speed(706), Some(calibration_error)));
        assert!(is_skippable_optional_failure(&opc, Some(invalid_field)));
        assert!(!is_skippable_optional_failure(&opc, Some(calibration_error)));
        assert!(!is_skippable_optional_failure(&streaming, None));
        assert!(!is_skippable_optional_failure(&synchronize_cache(false), Some(unsupported)));
        assert!(!is_skippable_optional_failure(
            &close_track_session(CloseFunction::CloseTrack, 1, false),
            Some(unsupported)
        ));
        assert!(!is_skippable_optional_failure(&write12(0, 32, true), Some(unsupported)));
        assert!(!is_skippable_optional_failure(&[], Some(unsupported)));
    }

    #[test]
    fn bdr_zero_spare_areas_needs_an_explicit_unformatted_descriptor() {
        let capacity = |descriptor_type| FormatCapacity {
            blocks: 12_219_392,
            descriptor_type,
        };
        assert!(!bdr_has_zero_spare_areas(None));
        assert!(bdr_has_zero_spare_areas(Some(capacity(0x01))));
        assert!(!bdr_has_zero_spare_areas(Some(capacity(0x02))));
        assert!(!bdr_has_zero_spare_areas(Some(capacity(0x03))));
        assert!(!bdr_has_zero_spare_areas(Some(capacity(0x00))));
    }

    #[test]
    fn rewrite_needs_a_valid_nwa_equal_to_the_lba() {
        assert!(nwa_permits_write_at(true, 0, 0).is_ok());
        assert!(nwa_permits_write_at(true, 4_096, 4_096).is_ok());
        assert!(nwa_permits_write_at(false, 0, 0).is_err());
        assert!(nwa_permits_write_at(true, 32, 0).unwrap_err().contains("LBA 32"));
    }

    #[test]
    fn set_streaming_unsupported_is_skipped_but_other_errors_stop_before_writing() {
        let mut skipped = VirtualBurnerTransport::new(PROFILE_BD_R_SRM);
        skipped
            .forced_check_conditions
            .push((vec![0xB6], sense(0x05, 0x20, 0x00)));
        let done = burn_clusters(&mut skipped, 8).unwrap();
        assert_eq!(done.stage, BurnStage::Completed);
        assert!(skipped.finalized);

        let mut failing = VirtualBurnerTransport::new(PROFILE_BD_R_SRM);
        failing
            .forced_check_conditions
            .push((vec![0xB6], sense(0x02, 0x3A, 0x00)));
        let err = burn_clusters(&mut failing, 8).unwrap_err();
        assert!(err.contains("SET STREAMING"), "{err}");
        assert_eq!(write_commands(&failing), 0);
        assert!(!failing.finalized);
    }

    /// Virtual drive that keeps the SET STREAMING parameter list it receives.
    struct StreamingCapture {
        inner: VirtualBurnerTransport,
        param: Option<Vec<u8>>,
    }

    impl MmcTransport for StreamingCapture {
        fn execute(
            &mut self,
            cdb: &[u8],
            dir: TransferDirection,
            buffer: Option<&mut [u8]>,
            timeout_ms: u32,
        ) -> ScsiResult {
            if cdb.first() == Some(&(Opcode::SetStreaming as u8)) {
                self.param = buffer.as_deref().map(<[u8]>::to_vec);
            }
            self.inner.execute(cdb, dir, buffer, timeout_ms)
        }
    }

    #[test]
    fn max_speed_streams_the_drive_reported_maximum() {
        // (profile, GET PERFORMANCE maximum in kB/s with 0 = none reported, expected kB/s)
        for (profile, drive_max_kbs, expected_kbs) in [
            (PROFILE_BD_R_SRM, 35_960, 35_960),
            (PROFILE_BD_R_SRM, 0, BD_ONE_X_KBS * 12),
            (PROFILE_DVD_R_SEQ, 0, DVD_ONE_X_KBS * 8),
        ] {
            let mut inner = VirtualBurnerTransport::new(profile);
            inner.max_write_speed_kbs = drive_max_kbs;
            let mut transport = StreamingCapture { inner, param: None };
            let iso = vec![0x5Au8; 4 * PAYLOAD_BYTES_PER_CLUSTER];
            let total_bytes = iso.len() as u64;
            let done = BurnSession::new(&mut transport)
                .with_poll_interval(Duration::from_millis(1))
                .burn_iso_reader(
                    &mut Cursor::new(iso),
                    total_bytes,
                    BurnSpeed::Max,
                    false,
                    None,
                    |_| {},
                )
                .unwrap();
            assert_eq!(done.stage, BurnStage::Completed);
            let param = transport.param.expect("SET STREAMING parameter list sent");
            // Performance descriptor: Read Size at byte 12 and Write Size at byte 20, never the
            // 0xFFFFFFFF sentinel.
            assert_eq!(crate::mmc::be32(&param, 12), expected_kbs, "profile 0x{profile:04X}");
            assert_eq!(crate::mmc::be32(&param, 20), expected_kbs, "profile 0x{profile:04X}");
        }
    }

    #[test]
    fn send_opc_calibration_error_stops_before_any_write() {
        let mut transport = VirtualBurnerTransport::new(PROFILE_BD_R_SRM);
        transport
            .forced_check_conditions
            .push((vec![0x54], sense(0x03, 0x73, 0x03)));
        let err = burn_clusters(&mut transport, 8).unwrap_err();
        assert!(err.contains("SEND OPC INFORMATION"), "{err}");
        assert_eq!(write_commands(&transport), 0);
        assert!(!transport.finalized);
    }

    #[test]
    fn cd_speed_resolves_max_like_the_macos_burner() {
        // (GET PERFORMANCE maximum in kB/s with 0 = none reported, speed, expected SET CD SPEED
        // write speed in kB/s). Without a reported maximum, Max is 12x CD (176.4 kB/s x 12), never
        // the FFFFh value the u32::MAX sentinel clamps to (OpticalBurner.swift
        // `resolvedKilobytesPerSecond`).
        for (drive_max_kbs, speed, expected_kbs) in [
            (4_234, BurnSpeed::Max, 4_234),
            (0, BurnSpeed::Max, 2_117),
            (4_234, BurnSpeed::X4, 706),
        ] {
            let mut transport = VirtualBurnerTransport::new(crate::mmc::PROFILE_CD_R);
            transport.max_write_speed_kbs = drive_max_kbs;
            let done = BurnSession::new(&mut transport)
                .with_poll_interval(Duration::from_millis(1))
                .burn_iso_reader(
                    &mut Cursor::new(vec![0u8; PAYLOAD_BYTES_PER_CLUSTER]),
                    PAYLOAD_BYTES_PER_CLUSTER as u64,
                    speed,
                    false,
                    None,
                    |_| {},
                )
                .unwrap();
            assert_eq!(done.stage, BurnStage::Completed);
            let log = transport.recorded_log();
            let cdb = log
                .iter()
                .find(|c| c[0] == Opcode::SetCdSpeed as u8)
                .expect("SET CD SPEED sent");
            assert_eq!(u16::from_be_bytes([cdb[4], cdb[5]]), expected_kbs, "{speed:?}");
            assert!(!log.iter().any(|c| c[0] == Opcode::SetStreaming as u8));
        }

        // A CD drive that does not implement SET CD SPEED still burns, at its own speed.
        let mut unsupported = VirtualBurnerTransport::new(crate::mmc::PROFILE_CD_R);
        unsupported
            .forced_check_conditions
            .push((vec![Opcode::SetCdSpeed as u8], sense(0x05, 0x20, 0x00)));
        let done = burn_clusters(&mut unsupported, 1).unwrap();
        assert_eq!(done.stage, BurnStage::Completed);
        assert!(write_commands(&unsupported) > 0);

        // Any other SET CD SPEED rejection stops the burn before anything is written.
        let mut failing = VirtualBurnerTransport::new(crate::mmc::PROFILE_CD_R);
        failing
            .forced_check_conditions
            .push((vec![Opcode::SetCdSpeed as u8], sense(0x02, 0x3A, 0x00)));
        let err = burn_clusters(&mut failing, 1).unwrap_err();
        assert!(err.contains("SET CD SPEED"), "{err}");
        assert_eq!(write_commands(&failing), 0);
    }

    #[test]
    fn get_configuration_failure_means_unknown_profile_and_no_burn() {
        // CD drives also answer READ ATIP, which must not stand in for a failed GET CONFIGURATION.
        for profile in [PROFILE_BD_R_SRM, crate::mmc::PROFILE_CD_R, crate::mmc::PROFILE_CD_RW] {
            let mut transport = VirtualBurnerTransport::new(profile);
            transport
                .forced_check_conditions
                .push((vec![0x46], sense(0x05, 0x24, 0x00)));
            let probe = BurnSession::new(&mut transport).probe().unwrap();
            assert_eq!(probe.profile, 0x0000, "profile 0x{profile:04X}");
            assert_eq!(probe.detected_format, None, "profile 0x{profile:04X}");
            assert!(!probe.supports_streaming_write12);
            assert!(!probe.ready, "profile 0x{profile:04X}");
            assert!(probe
                .warning
                .as_deref()
                .unwrap_or_default()
                .contains("GET CONFIGURATION"));
            assert!(
                !transport.recorded_log().iter().any(|c| c[0] == 0x43),
                "READ ATIP sent after a failed GET CONFIGURATION (profile 0x{profile:04X})"
            );

            let err = burn_clusters(&mut transport, 8).unwrap_err();
            assert!(err.contains("GET CONFIGURATION"), "{err}");
            assert_eq!(write_commands(&transport), 0);
        }
    }

    #[test]
    fn failed_read_format_capacities_never_counts_as_zero_spare_areas() {
        let mut transport = VirtualBurnerTransport::new(PROFILE_BD_R_SRM);
        transport
            .forced_check_conditions
            .push((vec![0x23], sense(0x05, 0x20, 0x00)));
        let probe = BurnSession::new(&mut transport).probe().unwrap();
        assert!(!probe.zero_spare_areas);
        assert_eq!(probe.capacity_blocks, None);
        assert!(!probe.ready);

        let err = burn_clusters(&mut transport, 8).unwrap_err();
        assert!(err.contains("spare areas"), "{err}");
        assert_eq!(write_commands(&transport), 0);
    }

    #[test]
    fn failed_read_track_information_refuses_to_burn() {
        let mut transport = VirtualBurnerTransport::new(PROFILE_BD_R_SRM);
        transport
            .forced_check_conditions
            .push((vec![0x52], sense(0x05, 0x24, 0x00)));
        let probe = BurnSession::new(&mut transport).probe().unwrap();
        assert!(!probe.ready);
        assert_eq!(probe.next_writable_address, None);
        assert!(probe.warning.as_deref().unwrap_or_default().contains("track 1"));

        let err = burn_clusters(&mut transport, 8).unwrap_err();
        assert!(err.contains("next writable address"), "{err}");
        assert_eq!(write_commands(&transport), 0);
    }

    #[test]
    fn write12_rejected_as_unsupported_falls_back_to_write10_after_nwa_check() {
        let mut transport = VirtualBurnerTransport::new(PROFILE_BD_R_SRM);
        transport
            .forced_check_conditions
            .push((vec![0xAA], sense(0x05, 0x20, 0x00)));
        let done = burn_clusters(&mut transport, 8).unwrap();
        assert_eq!(done.stage, BurnStage::Completed);
        assert!(done.used_write10_fallback);
        assert_eq!(transport.bytes_written, (8 * PAYLOAD_BYTES_PER_CLUSTER) as u64);

        let log = transport.recorded_log();
        let first_write10 = log.iter().position(|c| c[0] == 0x2A).unwrap();
        // NWA was re-read (READ TRACK INFORMATION) right before WRITE(10) took over at LBA 0.
        assert_eq!(log[first_write10 - 1][0], 0x52);
        assert_eq!(&log[first_write10][2..6], &[0, 0, 0, 0]);
    }

    #[test]
    fn write12_rejected_after_lba0_is_an_error_not_a_fallback() {
        let mut transport = VirtualBurnerTransport::new(PROFILE_BD_R_SRM);
        // WRITE(12) at LBA 128 (cluster 4) only.
        transport
            .forced_check_conditions
            .push((vec![0xAA, 0x00, 0x00, 0x00, 0x00, 0x80], sense(0x05, 0x20, 0x00)));
        let err = burn_clusters(&mut transport, 8).unwrap_err();
        assert!(err.contains("LBA 128"), "{err}");
        assert!(!transport
            .recorded_log()
            .iter()
            .any(|c| c[0] == 0x2A));
        assert!(!transport.finalized);
    }

    #[test]
    fn close_track_illegal_request_defers_to_the_final_disc_check() {
        // CLOSE TRACK (5Bh, function 001b) rejected as ILLEGAL REQUEST: FINALIZE still runs and
        // the disc-status check decides.
        let mut transport = VirtualBurnerTransport::new(PROFILE_BD_R_SRM);
        transport
            .forced_check_conditions
            .push((vec![0x5B, 0x00, 0x01], sense(0x05, 0x2C, 0x00)));
        let done = burn_clusters(&mut transport, 8).unwrap();
        assert_eq!(done.stage, BurnStage::Completed);
        assert!(transport.finalized);

        // Any other CLOSE TRACK failure propagates and the disc is not finalized.
        let mut medium_error = VirtualBurnerTransport::new(PROFILE_BD_R_SRM);
        medium_error
            .forced_check_conditions
            .push((vec![0x5B, 0x00, 0x01], sense(0x03, 0x0C, 0x00)));
        let err = burn_clusters(&mut medium_error, 8).unwrap_err();
        assert!(err.contains("CLOSE TRACK"), "{err}");
        assert!(!medium_error.finalized);
    }

    #[test]
    fn eject_failure_after_a_verified_burn_is_reported_not_fatal() {
        let mut transport = VirtualBurnerTransport::new(PROFILE_BD_R_SRM);
        transport
            .forced_check_conditions
            .push((vec![0x1B], sense(0x05, 0x53, 0x02)));
        let iso = vec![0u8; 4 * PAYLOAD_BYTES_PER_CLUSTER];
        let mut cursor = Cursor::new(iso);
        let done = BurnSession::new(&mut transport)
            .with_poll_interval(Duration::from_millis(1))
            .burn_iso_reader(
                &mut cursor,
                (4 * PAYLOAD_BYTES_PER_CLUSTER) as u64,
                BurnSpeed::X4,
                true,
                None,
                |_| {},
            )
            .unwrap();
        assert_eq!(done.stage, BurnStage::Completed);
        assert!(done.message.contains("did not eject"), "{}", done.message);
        assert!(!done.ejected);
        assert!(transport.finalized);
        assert!(!transport.ejected);
    }

    #[test]
    fn shared_read_only_handle_probes_but_never_burns() {
        let mut transport = VirtualBurnerTransport::new(PROFILE_BD_R_SRM);
        transport.shared_read_only = true;
        let probe = BurnSession::new(&mut transport).probe().unwrap();
        assert!(!probe.ready);
        assert!(probe.is_blank);
        assert!(probe
            .warning
            .as_deref()
            .unwrap_or_default()
            .contains("Unmount the disc"));

        let err = burn_clusters(&mut transport, 8).unwrap_err();
        assert!(err.contains("Unmount the disc"), "{err}");
        assert_eq!(write_commands(&transport), 0);
    }
}
