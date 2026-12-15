//! Pure-Rust MMC-5 Command Descriptor Block (CDB) builders and response parsers.
//!
//! Bit-exact parity with Swift `HoloDiscCore/MMCCDB.swift` for BD-R SRM (`0x0041`),
//! DVD-R Sequential (`0x0011`), and DVD+R (`0x001B`) optical drives.

use serde::{Deserialize, Serialize};

pub const BYTES_PER_SECTOR: usize = 2048;
pub const SECTORS_PER_CLUSTER: usize = 32;
pub const PAYLOAD_BYTES_PER_CLUSTER: usize = BYTES_PER_SECTOR * SECTORS_PER_CLUSTER; // 65,536 B

pub const PROFILE_CD_R: u16 = 0x0009;
pub const PROFILE_CD_RW: u16 = 0x000A;
pub const PROFILE_DVD_R_SEQ: u16 = 0x0011;
pub const PROFILE_DVD_RW_RO: u16 = 0x0013;
pub const PROFILE_DVD_RW_SEQ: u16 = 0x0014;
pub const PROFILE_DVD_PLUS_RW: u16 = 0x001A;
pub const PROFILE_DVD_PLUS_R: u16 = 0x001B;
pub const PROFILE_BD_R_SRM: u16 = 0x0041;
pub const PROFILE_BD_R_RRM: u16 = 0x0042;
pub const PROFILE_BD_RE: u16 = 0x0043;

pub const FEATURE_REAL_TIME_STREAMING: u16 = 0x0107;

pub const BD_ONE_X_KBS: u32 = 4_495;
pub const DVD_ONE_X_KBS: u32 = 1_385;
pub const CD_ONE_X_KBS: f64 = 176.4;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum DiscFormat {
    Bdr,
    Dvdr,
    Cdr700,
}

impl DiscFormat {
    pub fn from_stream_name(name: &str) -> Option<Self> {
        match name.to_ascii_lowercase().as_str() {
            "bdr" => Some(Self::Bdr),
            "dvdr" => Some(Self::Dvdr),
            "cdr700" => Some(Self::Cdr700),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u8)]
pub enum Opcode {
    TestUnitReady = 0x00,
    RequestSense = 0x03,
    Inquiry = 0x12,
    StartStopUnit = 0x1B,
    PreventAllowMediumRemoval = 0x1E,
    ReadFormatCapacities = 0x23,
    Write10 = 0x2A,
    SynchronizeCache = 0x35,
    ReadToc = 0x43,
    GetConfiguration = 0x46,
    ReadDiscInformation = 0x51,
    ReadTrackInformation = 0x52,
    SendOpcInformation = 0x54,
    ModeSelect10 = 0x55,
    ModeSense10 = 0x5A,
    CloseTrackSession = 0x5B,
    Write12 = 0xAA,
    GetPerformance = 0xAC,
    ReadDiscStructure = 0xAD,
    SetStreaming = 0xB6,
    SetCdSpeed = 0xBB,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u8)]
pub enum CloseFunction {
    CloseTrack = 0x01,
    CloseSession = 0x02,
    Finalize = 0x06,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum BurnSpeed {
    X2,
    X4,
    X6,
    X8,
    Max,
}

impl BurnSpeed {
    pub fn kilobytes_per_second(self, format: DiscFormat) -> u32 {
        let one_x = match format {
            DiscFormat::Bdr => f64::from(BD_ONE_X_KBS),
            DiscFormat::Dvdr => f64::from(DVD_ONE_X_KBS),
            DiscFormat::Cdr700 => CD_ONE_X_KBS,
        };
        let multiplier = match self {
            BurnSpeed::X2 => 2.0,
            BurnSpeed::X4 => 4.0,
            BurnSpeed::X6 => 6.0,
            BurnSpeed::X8 => 8.0,
            BurnSpeed::Max => return u32::MAX,
        };
        (one_x * multiplier).round() as u32
    }
}

#[inline]
fn put16(buf: &mut [u8], off: usize, val: u16) {
    buf[off] = (val >> 8) as u8;
    buf[off + 1] = (val & 0xFF) as u8;
}

#[inline]
fn put32(buf: &mut [u8], off: usize, val: u32) {
    buf[off] = (val >> 24) as u8;
    buf[off + 1] = ((val >> 16) & 0xFF) as u8;
    buf[off + 2] = ((val >> 8) & 0xFF) as u8;
    buf[off + 3] = (val & 0xFF) as u8;
}

#[inline]
pub fn be16(buf: &[u8], off: usize) -> u16 {
    if off + 1 < buf.len() {
        ((buf[off] as u16) << 8) | (buf[off + 1] as u16)
    } else {
        0
    }
}

#[inline]
pub fn be32(buf: &[u8], off: usize) -> u32 {
    if off + 3 < buf.len() {
        ((buf[off] as u32) << 24)
            | ((buf[off + 1] as u32) << 16)
            | ((buf[off + 2] as u32) << 8)
            | (buf[off + 3] as u32)
    } else {
        0
    }
}

pub fn test_unit_ready() -> Vec<u8> {
    vec![0u8; 6]
}

pub fn request_sense(allocation: u8) -> Vec<u8> {
    vec![Opcode::RequestSense as u8, 0, 0, 0, allocation, 0]
}

pub fn inquiry(allocation: u8) -> Vec<u8> {
    vec![Opcode::Inquiry as u8, 0, 0, 0, allocation, 0]
}

pub fn get_configuration(request_type: u8, starting_feature: u16, allocation: u16) -> Vec<u8> {
    let mut c = vec![0u8; 10];
    c[0] = Opcode::GetConfiguration as u8;
    c[1] = request_type & 0x03;
    put16(&mut c, 2, starting_feature);
    put16(&mut c, 7, allocation);
    c
}

pub fn read_disc_information(allocation: u16) -> Vec<u8> {
    let mut c = vec![0u8; 10];
    c[0] = Opcode::ReadDiscInformation as u8;
    put16(&mut c, 7, allocation);
    c
}

pub fn read_track_information(track: u32, allocation: u16) -> Vec<u8> {
    let mut c = vec![0u8; 10];
    c[0] = Opcode::ReadTrackInformation as u8;
    c[1] = 0x01;
    put32(&mut c, 2, track);
    put16(&mut c, 7, allocation);
    c
}

pub fn read_format_capacities(allocation: u16) -> Vec<u8> {
    let mut c = vec![0u8; 10];
    c[0] = Opcode::ReadFormatCapacities as u8;
    put16(&mut c, 7, allocation);
    c
}

/// READ DISC STRUCTURE (0xAD), Media Type 0x01 (BD), Format 0x00 (General Disc Information / DI).
/// Returns a 4-byte header followed by 112-byte DI units carrying manufacturer & media-type IDs.
pub fn read_bd_disc_information(allocation: u16) -> Vec<u8> {
    let mut c = vec![0u8; 12];
    c[0] = Opcode::ReadDiscStructure as u8;
    c[1] = 0x01; // Blu-ray Disc media type
    c[7] = 0x00; // Format 00h: Disc Information (DI)
    put16(&mut c, 8, allocation);
    c
}

pub fn get_performance_write_speeds(max_descriptors: u16) -> Vec<u8> {
    let mut c = vec![0u8; 12];
    c[0] = Opcode::GetPerformance as u8;
    put16(&mut c, 8, max_descriptors);
    c[10] = 0x03;
    c
}

/// Type 0 nominal write performance, distinct from the type 3 speed list.
pub fn nominal_write_performance() -> [u8; 12] {
    [0xac, 0x14, 0, 0, 0, 0, 0, 0, 0, 64, 0, 0]
}

/// The first and last reported rates describe a profile, not measured throughput.
/// Reject a partial list so the end of one zone never masquerades as the disc end.
pub fn nominal_write_rates(data: &[u8]) -> Option<(u32, u32)> {
    let len = (be32(data, 0) as usize).checked_add(4)?;
    if len < 24 || len > data.len() || (len - 8) % 16 != 0 || data[4] & 3 != 2 {
        return None;
    }
    let start = be32(data, 12);
    let end = be32(data, len - 4);
    (start > 0 && end > 0 && start != u32::MAX && end != u32::MAX).then_some((start, end))
}

pub fn set_streaming(parameter_length: u16) -> Vec<u8> {
    let mut c = vec![0u8; 12];
    c[0] = Opcode::SetStreaming as u8;
    put16(&mut c, 9, parameter_length);
    c
}

pub fn performance_descriptor(
    start_lba: u32,
    end_lba: u32,
    read_kbs: u32,
    write_kbs: u32,
    restore_defaults: bool,
) -> Vec<u8> {
    let mut d = vec![0u8; 28];
    // Exact = 0 lets the drive settle on the nearest supported write speed instead of failing with 5/26.
    d[0] = if restore_defaults { 0x04 } else { 0x00 };
    put32(&mut d, 4, start_lba);
    put32(&mut d, 8, end_lba);
    put32(&mut d, 12, read_kbs);
    put32(&mut d, 16, 1000);
    put32(&mut d, 20, write_kbs);
    put32(&mut d, 24, 1000);
    d
}

pub fn prevent_allow_medium_removal(prevent: bool) -> Vec<u8> {
    vec![
        Opcode::PreventAllowMediumRemoval as u8,
        0,
        0,
        0,
        if prevent { 1 } else { 0 },
        0,
    ]
}

pub fn start_stop_unit(eject: bool, load: bool, immediate: bool) -> Vec<u8> {
    let lo_ej_start: u8 = if eject {
        0x02
    } else if load {
        0x03
    } else {
        0x00
    };
    vec![
        Opcode::StartStopUnit as u8,
        if immediate { 0x01 } else { 0x00 },
        0,
        0,
        lo_ej_start,
        0,
    ]
}

pub fn send_opc_information(do_opc: bool) -> Vec<u8> {
    let mut c = vec![0u8; 10];
    c[0] = Opcode::SendOpcInformation as u8;
    c[1] = if do_opc { 0x01 } else { 0x00 };
    c
}

pub fn write12(lba: u32, blocks: u32, streaming: bool) -> Vec<u8> {
    let mut c = vec![0u8; 12];
    c[0] = Opcode::Write12 as u8;
    put32(&mut c, 2, lba);
    put32(&mut c, 6, blocks);
    c[10] = if streaming { 0x80 } else { 0x00 };
    c
}

pub fn write10(lba: u32, blocks: u16) -> Vec<u8> {
    let mut c = vec![0u8; 10];
    c[0] = Opcode::Write10 as u8;
    put32(&mut c, 2, lba);
    put16(&mut c, 7, blocks);
    c
}

pub fn synchronize_cache(immediate: bool) -> Vec<u8> {
    let mut c = vec![0u8; 10];
    c[0] = Opcode::SynchronizeCache as u8;
    c[1] = if immediate { 0x02 } else { 0x00 };
    c
}

pub fn close_track_session(func: CloseFunction, track: u16, immediate: bool) -> Vec<u8> {
    let mut c = vec![0u8; 10];
    c[0] = Opcode::CloseTrackSession as u8;
    c[1] = if immediate { 0x01 } else { 0x00 };
    c[2] = (func as u8) & 0x07;
    put16(&mut c, 4, track);
    c
}

// MARK: Parsers

/// READ TOC/PMA/ATIP format 4, with the binary MSF lead-out in bytes 12–14.
pub fn read_atip(allocation: u16) -> Vec<u8> {
    let mut c = vec![0; 10];
    c[0] = Opcode::ReadToc as u8;
    c[1] = 0x02; // MSF
    c[2] = 4;
    put16(&mut c, 7, allocation);
    c
}

pub fn parse_atip(response: &[u8]) -> Option<(u16, u32)> {
    if response.len() < 16 || be16(response, 0) < 14 || response[6] & 0x80 == 0 {
        return None;
    }
    let profile = if response[6] & 0x40 != 0 { PROFILE_CD_RW } else { PROFILE_CD_R };
    let (m, s, f) = (u32::from(response[12]), u32::from(response[13]), u32::from(response[14]));
    if m > 79 || s >= 60 || f >= 75 {
        return None;
    }
    let sectors = ((m * 60 + s) * 75 + f).checked_sub(150)?;
    (sectors > 0).then_some((profile, sectors))
}

pub fn set_cd_speed(write_kbs: u32) -> Vec<u8> {
    let mut c = vec![0; 12];
    c[0] = Opcode::SetCdSpeed as u8;
    put16(&mut c, 2, u16::MAX);
    put16(&mut c, 4, write_kbs.min(u16::MAX as u32) as u16);
    c
}

pub fn mode_sense_write_parameters(allocation: u16) -> Vec<u8> {
    let mut c = vec![Opcode::ModeSense10 as u8, 0x08, 0x05, 0, 0, 0, 0, 0, 0, 0];
    put16(&mut c, 7, allocation);
    c
}

pub fn mode_select_write_parameters(length: u16) -> Vec<u8> {
    let mut c = vec![Opcode::ModeSelect10 as u8, 0x10, 0, 0, 0, 0, 0, 0, 0, 0];
    put16(&mut c, 7, length);
    c
}

/// Prepare Write Parameters mode page 05h for a closed, single-session Mode 1 TAO CD.
pub fn cd_mode1_parameters(response: &[u8]) -> Option<Vec<u8>> {
    let response = response.get(..usize::from(be16(response, 0)) + 2)?;
    let start = 8 + usize::from(be16(response, 6));
    let page = response.get(start..)?;
    let len = usize::from(*page.get(1)?) + 2;
    if page[0] & 0x7f != 0x05 || len < 10 {
        return None;
    }
    let mut parameters = vec![0; 8];
    parameters.extend_from_slice(page.get(..len)?);
    let page = &mut parameters[8..];
    page[0] = 0x05;
    page[2] = (page[2] & 0x40) | 0x01; // Preserve BUFE, select track-at-once.
    page[3] = 0x04; // Data track, close session and disc.
    page[4] = 0x08; // Mode 1, 2048-byte host blocks.
    page[8] = 0x00; // CD-ROM session format.
    Some(parameters)
}

pub fn current_profile(response: &[u8]) -> u16 {
    be16(response, 6)
}

pub fn profile_name(profile: u16) -> &'static str {
    match profile {
        0x0000 => "No Disc",
        0x0008 => "CD-ROM",
        0x0009 => "CD-R",
        0x000A => "CD-RW",
        0x0010 => "DVD-ROM",
        PROFILE_DVD_R_SEQ => "DVD-R Sequential",
        PROFILE_DVD_RW_RO => "DVD-RW Restricted Overwrite",
        PROFILE_DVD_RW_SEQ => "DVD-RW Sequential",
        PROFILE_DVD_PLUS_RW => "DVD+RW",
        PROFILE_DVD_PLUS_R => "DVD+R",
        0x0040 => "BD-ROM",
        PROFILE_BD_R_SRM => "BD-R SRM",
        PROFILE_BD_R_RRM => "BD-R RRM",
        PROFILE_BD_RE => "BD-RE",
        _ => "Unknown Optical Profile",
    }
}

pub fn is_cd_profile(profile: u16) -> bool {
    matches!(profile, PROFILE_CD_R | PROFILE_CD_RW)
}

pub fn is_dvdr_profile(profile: u16) -> bool {
    profile == PROFILE_DVD_R_SEQ || profile == PROFILE_DVD_PLUS_R
}

pub fn is_bdr_srm_profile(profile: u16) -> bool {
    profile == PROFILE_BD_R_SRM
}

/// MMC commands that only read drive or disc state: TEST UNIT READY, REQUEST SENSE, INQUIRY,
/// READ FORMAT CAPACITIES, READ CAPACITY, READ TOC/PMA/ATIP, GET CONFIGURATION,
/// GET EVENT STATUS NOTIFICATION, READ DISC INFORMATION, READ TRACK INFORMATION, MODE SENSE(10),
/// READ BUFFER CAPACITY, GET PERFORMANCE, READ DISC STRUCTURE and MECHANISM STATUS.
const READ_ONLY_QUERY_OPCODES: [u8; 15] = [
    0x00, 0x03, 0x12, 0x23, 0x25, 0x43, 0x46, 0x4A, 0x51, 0x52, 0x5A, 0x5C, 0xAC, 0xAD, 0xBD,
];

/// True for an opcode that only reads drive or disc state. A drive handle opened without
/// exclusive access (the Linux read-only fallback for an auto-mounted disc) may send only these:
/// anything that writes, closes, calibrates, sets speed, locks or moves the medium needs an
/// exclusive handle.
pub fn is_read_only_query(opcode: u8) -> bool {
    READ_ONLY_QUERY_OPCODES.contains(&opcode)
}

pub fn detected_format_for_profile(profile: u16) -> Option<DiscFormat> {
    if is_bdr_srm_profile(profile) {
        Some(DiscFormat::Bdr)
    } else if is_dvdr_profile(profile) {
        Some(DiscFormat::Dvdr)
    } else if is_cd_profile(profile) {
        Some(DiscFormat::Cdr700)
    } else {
        None
    }
}

pub fn has_real_time_streaming_feature(config_response: &[u8]) -> bool {
    if config_response.len() < 16 || be16(config_response, 8) != FEATURE_REAL_TIME_STREAMING {
        return false;
    }
    let current = (config_response[10] & 0x01) != 0;
    let stream_writing = (config_response[12] & 0x01) != 0;
    current && stream_writing
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct InquiryInfo {
    pub vendor: String,
    pub product: String,
    pub revision: String,
}

pub fn parse_inquiry(response: &[u8]) -> InquiryInfo {
    let slice = |start: usize, end: usize| -> String {
        if response.len() >= end {
            String::from_utf8_lossy(&response[start..end])
                .trim()
                .to_string()
        } else {
            String::new()
        }
    };
    InquiryInfo {
        vendor: slice(8, 16),
        product: slice(16, 32),
        revision: slice(32, 36),
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DiscInfo {
    /// 0 = empty, 1 = incomplete, 2 = finalized/complete, 3 = random access
    pub disc_status: u8,
    pub erasable: bool,
    pub last_session_status: u8,
}

pub fn parse_disc_information(response: &[u8]) -> DiscInfo {
    if response.len() < 3 {
        return DiscInfo {
            disc_status: 0xFF,
            erasable: false,
            last_session_status: 0xFF,
        };
    }
    let flags = response[2];
    DiscInfo {
        disc_status: flags & 0x03,
        last_session_status: (flags >> 2) & 0x03,
        erasable: (flags & 0x10) != 0,
    }
}

/// Parsed response from MMC `READ TRACK INFORMATION` (`0x52`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TrackInformation {
    pub track_number: u8,
    pub track_start_lba: u32,
    /// `NWA_V` (byte 7 bit 0): the drive vouches for `next_writable_address`.
    pub nwa_valid: bool,
    /// Next Writable Address (bytes 12..16); meaningless unless `nwa_valid`.
    pub next_writable_address: u32,
    pub free_blocks: u32,
    pub track_size: u32,
    pub is_blank: bool,
}

pub fn parse_track_information(response: &[u8]) -> TrackInformation {
    TrackInformation {
        track_number: if response.len() > 2 { response[2] } else { 0 },
        track_start_lba: be32(response, 8),
        nwa_valid: response.len() >= 16 && (response[7] & 0x01) != 0,
        next_writable_address: be32(response, 12),
        free_blocks: be32(response, 16),
        track_size: be32(response, 24),
        is_blank: response.len() > 6 && (response[6] & 0x40) != 0,
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum BdPolarity {
    Htl,
    Lth,
}

/// READ DISC STRUCTURE, BD format 00h. In a single-layer BD-R DI unit,
/// byte 15 bit 0 is the recorded-mark polarity (byte 14 is push-pull).
/// Ignore incomplete, conflicting or unfamiliar units. Never infer from MID.
pub fn parse_bd_polarity(response: &[u8]) -> Option<BdPolarity> {
    let declared = usize::from(u16::from_be_bytes(response.get(..2)?.try_into().ok()?)) + 2;
    let mut polarity = None;
    for unit in response.get(4..declared.min(response.len()))?.chunks_exact(112) {
        if &unit[..2] != b"DI" || &unit[8..11] != b"BDR" || unit[12] != 0x12 {
            continue;
        }
        let value = match unit[15] {
            0 => BdPolarity::Htl,
            1 => BdPolarity::Lth,
            _ => return None,
        };
        if polarity.is_some_and(|previous| previous != value) {
            return None;
        }
        polarity = Some(value);
    }
    polarity
}

/// Parses the BD-R/BD-RE manufacturer + media-type ID (e.g. `"CMCMAG BA5"`, `"VERBAT IMf"`, `"RITEK BR3"`)
/// from a `READ DISC STRUCTURE` (`0xAD`, Media Type `0x01`, Format `0x00`) response.
pub fn parse_bd_disc_media_id(response: &[u8]) -> Option<String> {
    if response.len() < 116 {
        return None;
    }
    let clean_ascii = |slice: &[u8]| -> String {
        let mut s = String::new();
        for &b in slice {
            if b == 0 {
                break;
            }
            if (0x20..=0x7E).contains(&b) {
                s.push(b as char);
            }
        }
        s.trim().to_string()
    };
    let mut offset = 4usize;
    while offset + 112 <= response.len() {
        if response[offset] == 0x44
            && response[offset + 1] == 0x49
            && response[offset + 8] == 0x42
            && response[offset + 9] == 0x44
        {
            let mfr = clean_ascii(&response[offset + 100..offset + 106]);
            let media_type = clean_ascii(&response[offset + 106..offset + 109]);
            if !mfr.is_empty() {
                return if media_type.is_empty() {
                    Some(mfr)
                } else {
                    Some(format!("{mfr} {media_type}"))
                };
            }
        }
        offset += 112;
    }
    None
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct FormatCapacity {
    pub blocks: u32,
    pub descriptor_type: u8,
}

impl FormatCapacity {
    pub fn is_unformatted(self) -> bool {
        self.descriptor_type == 0x01
    }
    pub fn is_formatted(self) -> bool {
        self.descriptor_type == 0x02
    }
}

pub fn parse_format_capacities(response: &[u8]) -> Option<FormatCapacity> {
    if response.len() < 12 || response[3] < 8 {
        return None;
    }
    let blocks = be32(response, 4);
    let descriptor_type = response[8] & 0x03;
    Some(FormatCapacity {
        blocks,
        descriptor_type,
    })
}

/// Retain the individual Type 03 descriptors. An advertised 6× maximum
/// does not prove that the loaded media also supports a 4× strategy.
pub fn write_speeds_kbs(response: &[u8]) -> Vec<u32> {
    if response.len() < 24 { return vec![]; }
    let Some(end) = (be32(response, 0) as usize).checked_add(4) else { return vec![]; };
    if end < 24 || end > response.len() || (end - 8) % 16 != 0 { return vec![]; }
    let mut speeds = response[8..end].chunks_exact(16).map(|d| be32(d, 12))
        .filter(|&v| v != 0 && v != u32::MAX).collect::<Vec<_>>();
    speeds.sort_unstable();
    speeds.dedup();
    speeds
}

// Different firmware rounds the BD base rate differently (e.g. 8,992 vs 8,990).
pub fn matches_bd_rate(reported: u32, requested: u32) -> bool {
    reported.abs_diff(requested) <= requested / 50
}

#[cfg(test)]
#[test]
fn advertised_speeds_do_not_fill_gaps_or_accept_short_lists() {
    let mut data = [0u8; 40];
    data[..4].copy_from_slice(&36u32.to_be_bytes());
    data[20..24].copy_from_slice(&8992u32.to_be_bytes());
    data[36..40].copy_from_slice(&26970u32.to_be_bytes());
    assert_eq!(write_speeds_kbs(&data), [8992, 26970]);
    assert!(write_speeds_kbs(&data[..39]).is_empty());
    assert!(matches_bd_rate(8992, 8990));
    assert!(!matches_bd_rate(8992, 17980));
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct SenseCode {
    pub key: u8,
    pub asc: u8,
    pub ascq: u8,
}

impl SenseCode {
    pub fn from_sense_buffer(sense: &[u8]) -> Option<Self> {
        if sense.len() < 14 {
            return None;
        }
        let code = sense[0] & 0x7F;
        if code == 0x70 || code == 0x71 {
            let key = sense[2] & 0x0F;
            let asc = sense[12];
            let ascq = sense[13];
            if key == 0 && asc == 0 && ascq == 0 {
                return None;
            }
            Some(Self { key, asc, ascq })
        } else if code == 0x72 || code == 0x73 {
            let key = sense[1] & 0x0F;
            let asc = sense[2];
            let ascq = sense[3];
            if key == 0 && asc == 0 && ascq == 0 {
                return None;
            }
            Some(Self { key, asc, ascq })
        } else {
            None
        }
    }

    /// NOT READY 04h with "becoming ready" (01h), "format in progress" (04h), "operation in
    /// progress" (07h) or "long write in progress" (08h): the drive is busy, not failing.
    /// Parity with Swift `SenseCode.isBecomingReady`.
    pub fn is_becoming_ready(self) -> bool {
        self.key == 0x02 && self.asc == 0x04 && matches!(self.ascq, 0x01 | 0x04 | 0x07 | 0x08)
    }

    pub fn is_unit_attention(self) -> bool {
        self.key == 0x06
    }

    /// ILLEGAL REQUEST (sense key 5h) of any kind.
    pub fn is_illegal_request(self) -> bool {
        self.key == 0x05
    }

    /// ILLEGAL REQUEST with INVALID COMMAND OPERATION CODE (20h) or INVALID FIELD IN CDB (24h):
    /// the drive does not implement this command or CDB option. Parity with Swift
    /// `SenseCode.isUnsupportedCommand`.
    pub fn is_unsupported_command(self) -> bool {
        self.key == 0x05 && matches!(self.asc, 0x20 | 0x24)
    }

    pub fn is_no_medium(self) -> bool {
        self.key == 0x02 && self.asc == 0x3A
    }

    pub fn message(self) -> String {
        let code = format!("SCSI sense {:X}/{:02X}/{:02X}", self.key, self.asc, self.ascq);
        let reason = match (self.key, self.asc, self.ascq) {
            (0x02, 0x3A, _) => "No disc in drive",
            (0x02, 0x04, 0x01) => "Drive is becoming ready",
            (0x02, 0x04, 0x08) => "Long write operation in progress",
            (_, 0x72, 0x03) => "The drive reported an incomplete track in the session",
            (0x03, 0x73, 0x03) => "Power calibration area error",
            (0x05, 0x21, 0x02) => "Invalid address for write",
            (0x05, 0x24, 0x00) => "Invalid field in CDB",
            (0x05, 0x30, 0x05) => "Cannot write medium — incompatible format",
            (0x06, 0x28, 0x00) => "Medium changed (Unit Attention)",
            _ => return code,
        };
        format!("{reason} ({code})")
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn nominal_rates_distinguish_inner_and_outer_zones() {
        let mut data = [0; 40];
        put32(&mut data, 0, 20);
        data[4] = 2;
        put32(&mut data, 12, 8992);
        put32(&mut data, 20, 17980);
        assert_eq!(nominal_write_rates(&data), Some((8992, 17980)));
        put32(&mut data, 0, 36);
        assert_eq!(nominal_write_rates(&data[..24]), None);
        assert_eq!(nominal_write_rates(&data), None);
        put32(&mut data, 36, 26970);
        assert_eq!(nominal_write_rates(&data), Some((8992, 26970)));
        for flags in [0, 1, 3] {
            data[4] = flags;
            assert_eq!(nominal_write_rates(&data), None);
        }
    }

    #[test]
    fn cd_mode_page_requires_a_complete_declared_reply() {
        let mut response = [0; 24];
        response[1] = 20; // 22 bytes, including the header and page.
        response[7] = 4; // Skip a four-byte block descriptor.
        response[12] = 0x85;
        response[13] = 8;
        response[14] = 0x40;

        let parameters = cd_mode1_parameters(&response).unwrap();
        assert_eq!(parameters.len(), 18);
        assert_eq!(&parameters[8..13], [0x05, 8, 0x41, 0x04, 0x08]);
        assert!(cd_mode1_parameters(&response[..21]).is_none());

        response[1] = 19; // The declared reply ends before the page does.
        assert!(cd_mode1_parameters(&response).is_none());
    }

    #[test]
    fn atip_detects_blank_cd_media_and_capacity() {
        assert_eq!(read_atip(32), [0x43, 0x02, 4, 0, 0, 0, 0, 0, 32, 0]);
        let mut atip = [0; 32];
        atip[1] = 30;
        atip[6] = 0x80;
        atip[12..15].copy_from_slice(&[79, 59, 74]);
        assert_eq!(parse_atip(&atip), Some((PROFILE_CD_R, 359_849)));
        atip[6] |= 0x40;
        assert_eq!(parse_atip(&atip), Some((PROFILE_CD_RW, 359_849)));
        assert_eq!(parse_atip(&atip[..14]), None);
        atip[13] = 60;
        assert_eq!(parse_atip(&atip), None);
    }

    #[test]
    fn cdb_layouts_match_mmc5_and_swift_core() {
        assert_eq!(test_unit_ready(), vec![0, 0, 0, 0, 0, 0]);
        assert_eq!(inquiry(96), vec![0x12, 0, 0, 0, 96, 0]);
        assert_eq!(
            get_configuration(2, 0x0041, 8),
            vec![0x46, 0x02, 0x00, 0x41, 0, 0, 0, 0x00, 0x08, 0]
        );
        assert_eq!(
            read_disc_information(34),
            vec![0x51, 0, 0, 0, 0, 0, 0, 0x00, 0x22, 0]
        );
        assert_eq!(
            read_track_information(1, 48),
            vec![0x52, 0x01, 0, 0, 0, 1, 0, 0x00, 0x30, 0]
        );
        assert_eq!(
            read_format_capacities(252),
            vec![0x23, 0, 0, 0, 0, 0, 0, 0x00, 0xFC, 0]
        );
        assert_eq!(
            set_streaming(28),
            vec![0xB6, 0, 0, 0, 0, 0, 0, 0, 0x00, 0x00, 0x1C, 0]
        );
        assert_eq!(
            send_opc_information(true),
            vec![0x54, 0x01, 0, 0, 0, 0, 0, 0, 0, 0]
        );
        assert_eq!(
            write12(0x0001_0020, 32, true),
            vec![0xAA, 0, 0x00, 0x01, 0x00, 0x20, 0, 0, 0, 0x20, 0x80, 0]
        );
        assert_eq!(write12(5, 32, false)[10], 0);
        assert_eq!(
            write10(0x1234_5678, 32),
            vec![0x2A, 0, 0x12, 0x34, 0x56, 0x78, 0, 0x00, 0x20, 0]
        );
        assert_eq!(
            synchronize_cache(false),
            vec![0x35, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        );
        assert_eq!(synchronize_cache(true)[1], 0x02);
        assert_eq!(
            close_track_session(CloseFunction::CloseTrack, 1, false),
            vec![0x5B, 0, 0x01, 0, 0x00, 0x01, 0, 0, 0, 0]
        );
        assert_eq!(
            close_track_session(CloseFunction::Finalize, 0, false),
            vec![0x5B, 0, 0x06, 0, 0, 0, 0, 0, 0, 0]
        );
        assert_eq!(
            start_stop_unit(true, false, false),
            vec![0x1B, 0, 0, 0, 0x02, 0]
        );
        assert_eq!(
            prevent_allow_medium_removal(false),
            vec![0x1E, 0, 0, 0, 0, 0]
        );
        let perf = performance_descriptor(0, 2047, 8990, 8990, false);
        assert_eq!(perf.len(), 28);
        assert_eq!(perf[0], 0x00);
        assert_eq!(&perf[8..12], &[0, 0, 0x07, 0xFF]);
        assert_eq!(&perf[20..24], &[0, 0, 0x23, 0x1E]);
    }

    #[test]
    fn profile_and_speed_parsers() {
        assert_eq!(profile_name(PROFILE_BD_R_SRM), "BD-R SRM");
        assert_eq!(profile_name(PROFILE_DVD_R_SEQ), "DVD-R Sequential");
        assert_eq!(profile_name(PROFILE_DVD_PLUS_R), "DVD+R");
        assert_eq!(profile_name(0x001A), "DVD+RW");
        for profile in [PROFILE_DVD_RW_RO, PROFILE_DVD_RW_SEQ, PROFILE_DVD_PLUS_RW] {
            assert_eq!(detected_format_for_profile(profile), None);
        }
        assert_eq!(
            detected_format_for_profile(PROFILE_BD_R_SRM),
            Some(DiscFormat::Bdr)
        );
        assert_eq!(
            detected_format_for_profile(PROFILE_DVD_R_SEQ),
            Some(DiscFormat::Dvdr)
        );
        assert_eq!(
            detected_format_for_profile(PROFILE_DVD_PLUS_R),
            Some(DiscFormat::Dvdr)
        );
        assert_eq!(BurnSpeed::X4.kilobytes_per_second(DiscFormat::Bdr), 17_980);
        assert_eq!(BurnSpeed::X4.kilobytes_per_second(DiscFormat::Dvdr), 5_540);
    }

    #[test]
    fn bd_recorded_mark_polarity_requires_a_complete_single_layer_bdr_unit() {
        let mut reply = [0u8; 228];
        reply[..2].copy_from_slice(&226u16.to_be_bytes());
        // First 16 bytes of VERBAT IMe (HTL) and IMw (LTH) DI units.
        // https://www.videohelp.com/dvdmedia/verbatim-non-lth-bd-r-verbatime-6/4916
        // https://www.videohelp.com/dvdmedia/verbatim-bd-r-verbatimw-2/4908
        reply[4..20].copy_from_slice(&[
            0x44, 0x49, 1, 0x28, 0, 0, 0x62, 0, 0x42, 0x44, 0x52, 1, 0x12, 1, 0, 0,
        ]);
        assert_eq!(parse_bd_polarity(&reply), Some(BdPolarity::Htl));
        reply[18] = 1; // Push-pull polarity is independent.
        assert_eq!(parse_bd_polarity(&reply), Some(BdPolarity::Htl));
        reply[7] = 0x10;
        reply[19] = 1;
        assert_eq!(parse_bd_polarity(&reply), Some(BdPolarity::Lth));
        assert_eq!(parse_bd_polarity(&reply[..115]), None);
        reply.copy_within(4..116, 116);
        reply[131] = 0;
        assert_eq!(parse_bd_polarity(&reply), None);
        reply[..2].copy_from_slice(&113u16.to_be_bytes());
        assert_eq!(parse_bd_polarity(&reply), None);
        reply[..2].copy_from_slice(&114u16.to_be_bytes());
        for (byte, value) in [(4, 0), (14, b'W'), (16, 0x22), (19, 3)] {
            let mut invalid = reply;
            invalid[byte] = value;
            assert_eq!(parse_bd_polarity(&invalid), None);
        }
    }

    #[test]
    fn parses_track_information_and_bd_disc_media_id() {
        assert_eq!(
            read_bd_disc_information(256),
            vec![0xAD, 0x01, 0, 0, 0, 0, 0, 0x00, 0x01, 0x00, 0, 0]
        );

        let mut ti = vec![0u8; 48];
        ti[2] = 1;
        ti[6] = 0x40;
        ti[7] = 0x01;
        put32(&mut ti, 8, 0);
        put32(&mut ti, 12, 0);
        put32(&mut ti, 16, 12_219_392);
        put32(&mut ti, 24, 12_219_392);
        let parsed = parse_track_information(&ti);
        assert_eq!(parsed.track_number, 1);
        assert_eq!(parsed.track_start_lba, 0);
        assert!(parsed.nwa_valid);
        assert_eq!(parsed.next_writable_address, 0);
        assert_eq!(parsed.free_blocks, 12_219_392);
        assert!(parsed.is_blank);

        // Truncated buffer before byte 16 must NOT claim nwa_valid
        let mut short_ti = vec![0u8; 12];
        short_ti[7] = 0x01;
        assert!(!parse_track_information(&short_ti).nwa_valid);

        let mut di = vec![0u8; 116];
        di[4] = b'D';
        di[5] = b'I';
        di[12] = b'B';
        di[13] = b'D';
        di[14] = b'R';
        di[104..110].copy_from_slice(b"VERBAT");
        di[110..113].copy_from_slice(b"IMf");
        assert_eq!(parse_bd_disc_media_id(&di).as_deref(), Some("VERBAT IMf"));
    }

    #[test]
    fn sense_classifiers_match_swift_core() {
        let sense = |key, asc, ascq| SenseCode { key, asc, ascq };

        assert!(sense(0x05, 0x20, 0x00).is_unsupported_command());
        assert!(sense(0x05, 0x24, 0x00).is_unsupported_command());
        assert!(!sense(0x05, 0x21, 0x02).is_unsupported_command());
        assert!(!sense(0x05, 0x2C, 0x00).is_unsupported_command());
        assert!(!sense(0x03, 0x73, 0x03).is_unsupported_command());
        assert!(!sense(0x02, 0x3A, 0x00).is_unsupported_command());

        assert!(sense(0x05, 0x2C, 0x00).is_illegal_request());
        assert!(!sense(0x03, 0x0C, 0x00).is_illegal_request());

        for ascq in [0x01, 0x04, 0x07, 0x08] {
            assert!(sense(0x02, 0x04, ascq).is_becoming_ready());
        }
        assert!(!sense(0x02, 0x04, 0x02).is_becoming_ready());
        assert!(!sense(0x02, 0x3A, 0x00).is_becoming_ready());
    }

    #[test]
    fn read_only_query_opcodes_exclude_every_state_changing_command() {
        for cdb in [
            test_unit_ready(),
            request_sense(18),
            inquiry(96),
            get_configuration(2, FEATURE_REAL_TIME_STREAMING, 16),
            read_disc_information(34),
            read_track_information(1, 48),
            read_format_capacities(252),
            read_bd_disc_information(256),
            get_performance_write_speeds(16),
            read_atip(32),
            mode_sense_write_parameters(64),
        ] {
            assert!(is_read_only_query(cdb[0]), "opcode 0x{:02X} should be a query", cdb[0]);
        }
        for cdb in [
            write10(0, 32),
            write12(0, 32, true),
            set_streaming(28),
            set_cd_speed(706),
            mode_select_write_parameters(60),
            send_opc_information(true),
            synchronize_cache(false),
            close_track_session(CloseFunction::CloseTrack, 1, false),
            close_track_session(CloseFunction::Finalize, 0, false),
            start_stop_unit(true, false, false),
            prevent_allow_medium_removal(false),
        ] {
            assert!(!is_read_only_query(cdb[0]), "opcode 0x{:02X} changes state", cdb[0]);
        }
    }
}
