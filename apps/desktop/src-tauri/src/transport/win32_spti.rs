//! Windows Win32 SCSI Pass-Through Interface (SPTI) transport.

use std::ffi::c_void;
use std::mem::{offset_of, size_of};
use std::ptr::null_mut;
use windows_sys::Win32::Foundation::{
    CloseHandle, GetLastError, HANDLE, INVALID_HANDLE_VALUE,
};
use windows_sys::Win32::Storage::FileSystem::{
    CreateFileW, GetDriveTypeW, GetLogicalDrives, FILE_SHARE_READ, FILE_SHARE_WRITE, OPEN_EXISTING,
};
use windows_sys::Win32::System::IO::DeviceIoControl;

use crate::mmc::{inquiry, parse_inquiry};
use super::{parse_scsi_sense, MmcTransport, OpticalDrive, ScsiResult, TransferDirection};

const DRIVE_CDROM: u32 = 5;
const GENERIC_READ: u32 = 0x8000_0000;
const GENERIC_WRITE: u32 = 0x4000_0000;
const IOCTL_SCSI_PASS_THROUGH_DIRECT: u32 = 0x0004_D014;
const IOCTL_STORAGE_QUERY_PROPERTY: u32 = 0x002D_1400;
const SCSI_IOCTL_DATA_OUT: u8 = 0;
const SCSI_IOCTL_DATA_IN: u8 = 1;
const SCSI_IOCTL_DATA_UNSPECIFIED: u8 = 2;

#[repr(C)]
struct ScsiPassThroughDirect {
    length: u16,
    scsi_status: u8,
    path_id: u8,
    target_id: u8,
    lun: u8,
    cdb_length: u8,
    sense_info_length: u8,
    data_in: u8,
    data_transfer_length: u32,
    time_out_value: u32,
    data_buffer: *mut c_void,
    sense_info_offset: u32,
    cdb: [u8; 16],
}

#[repr(C)]
struct ScsiPassThroughDirectWithBuffer {
    sptd: ScsiPassThroughDirect,
    filler: u32,
    sense: [u8; 32],
}

pub struct Win32SptiTransport {
    handle: HANDLE,
    max_transfer_bytes: Option<usize>,
}

// Win32 device HANDLE is safe to send to a single dedicated burn worker thread.
unsafe impl Send for Win32SptiTransport {}

fn query_adapter_max_transfer(handle: HANDLE) -> Option<usize> {
    // STORAGE_PROPERTY_QUERY: PropertyId = StorageAdapterProperty (1), QueryType = PropertyStandardQuery (0)
    let mut query = [0u8; 12];
    query[0] = 1;
    let mut out = [0u8; 64];
    let mut bytes_returned: u32 = 0;
    let ok = unsafe {
        DeviceIoControl(
            handle,
            IOCTL_STORAGE_QUERY_PROPERTY,
            query.as_mut_ptr() as *mut c_void,
            query.len() as u32,
            out.as_mut_ptr() as *mut c_void,
            out.len() as u32,
            &mut bytes_returned,
            null_mut(),
        )
    };
    if ok == 0 || (bytes_returned as usize) < 16 {
        // Safe conservative cap for Windows USBSTOR bridges when query is unsupported.
        return Some(65_536);
    }
    let max_len = u32::from_le_bytes([out[8], out[9], out[10], out[11]]) as usize;
    let max_pages = u32::from_le_bytes([out[12], out[13], out[14], out[15]]) as usize;
    let page_cap = if max_pages > 1 {
        (max_pages - 1).saturating_mul(4096)
    } else {
        usize::MAX
    };
    let effective = match (max_len, page_cap) {
        (0, usize::MAX) => 65_536,
        (0, p) => p,
        (l, p) => l.min(p),
    };
    Some(effective.max(65_536))
}

impl Win32SptiTransport {
    pub fn open(device_path: &str) -> Result<Self, String> {
        let wide: Vec<u16> = device_path.encode_utf16().chain(Some(0)).collect();
        let handle = unsafe {
            CreateFileW(
                wide.as_ptr(),
                GENERIC_READ | GENERIC_WRITE,
                FILE_SHARE_READ | FILE_SHARE_WRITE,
                null_mut(),
                OPEN_EXISTING,
                0,
                null_mut(),
            )
        };
        if handle == INVALID_HANDLE_VALUE {
            let err = unsafe { GetLastError() };
            return Err(format!(
                "Could not open optical drive {device_path} (Win32 error {err}). Run as Administrator or close Explorer/burners holding the drive."
            ));
        }
        let max_transfer_bytes = query_adapter_max_transfer(handle);
        Ok(Self {
            handle,
            max_transfer_bytes,
        })
    }
}

impl Drop for Win32SptiTransport {
    fn drop(&mut self) {
        if self.handle != INVALID_HANDLE_VALUE {
            unsafe {
                CloseHandle(self.handle);
            }
        }
    }
}

impl MmcTransport for Win32SptiTransport {
    fn verify_bdr_after_close(&self) -> bool { true }
    fn execute(
        &mut self,
        cdb: &[u8],
        direction: TransferDirection,
        buffer: Option<&mut [u8]>,
        timeout_ms: u32,
    ) -> ScsiResult {
        if cdb.len() > 16 {
            return ScsiResult::transport_err("CDB exceeds 16 bytes");
        }
        let (data_ptr, data_len) = match buffer {
            Some(b) => (b.as_mut_ptr() as *mut c_void, b.len() as u32),
            None => (null_mut(), 0),
        };
        let data_in = match direction {
            TransferDirection::Write => SCSI_IOCTL_DATA_OUT,
            TransferDirection::Read => SCSI_IOCTL_DATA_IN,
            TransferDirection::None => SCSI_IOCTL_DATA_UNSPECIFIED,
        };

        let mut cdb_arr = [0u8; 16];
        cdb_arr[..cdb.len()].copy_from_slice(cdb);

        let mut req = ScsiPassThroughDirectWithBuffer {
            sptd: ScsiPassThroughDirect {
                length: size_of::<ScsiPassThroughDirect>() as u16,
                scsi_status: 0,
                path_id: 0,
                target_id: 0,
                lun: 0,
                cdb_length: cdb.len() as u8,
                sense_info_length: 32,
                data_in,
                data_transfer_length: data_len,
                time_out_value: (timeout_ms / 1000).max(5),
                data_buffer: data_ptr,
                sense_info_offset: offset_of!(ScsiPassThroughDirectWithBuffer, sense) as u32,
                cdb: cdb_arr,
            },
            filler: 0,
            sense: [0u8; 32],
        };

        let mut bytes_returned: u32 = 0;
        let ok = unsafe {
            DeviceIoControl(
                self.handle,
                IOCTL_SCSI_PASS_THROUGH_DIRECT,
                &mut req as *mut _ as *mut c_void,
                size_of::<ScsiPassThroughDirectWithBuffer>() as u32,
                &mut req as *mut _ as *mut c_void,
                size_of::<ScsiPassThroughDirectWithBuffer>() as u32,
                &mut bytes_returned,
                null_mut(),
            )
        };

        if ok == 0 {
            let err = unsafe { GetLastError() };
            return ScsiResult::transport_err(format!(
                "IOCTL_SCSI_PASS_THROUGH_DIRECT failed (Win32 error {err})"
            ));
        }

        let sense = parse_scsi_sense(&req.sense);
        if req.sptd.scsi_status == 0 {
            ScsiResult::success(req.sptd.data_transfer_length as usize)
        } else {
            ScsiResult {
                ok: false,
                scsi_status: req.sptd.scsi_status,
                sense,
                bytes_transferred: req.sptd.data_transfer_length as usize,
                transport_error: None,
                write_interrupted: false,
            }
        }
    }

    fn max_transfer_bytes(&self) -> Option<usize> {
        self.max_transfer_bytes
    }
}

pub fn enumerate_physical_drives() -> Vec<OpticalDrive> {
    let mut drives = Vec::new();
    let mask = unsafe { GetLogicalDrives() };
    for i in 0..26u8 {
        if (mask & (1 << i)) == 0 {
            continue;
        }
        let letter = (b'A' + i) as char;
        let root = format!("{letter}:\\");
        let root_w: Vec<u16> = root.encode_utf16().chain(Some(0)).collect();
        let kind = unsafe { GetDriveTypeW(root_w.as_ptr()) };
        if kind != DRIVE_CDROM {
            continue;
        }
        let dev_path = format!(r"\\.\{letter}:");
        let mut vendor = "Optical".to_string();
        let mut product = format!("Drive ({letter}:)");
        let mut revision = String::new();

        if let Ok(mut transport) = Win32SptiTransport::open(&dev_path) {
            let mut buf = vec![0u8; 96];
            let res = transport.execute(&inquiry(96), TransferDirection::Read, Some(&mut buf), 5000);
            if res.ok {
                let info = parse_inquiry(&buf);
                if !info.vendor.is_empty() {
                    vendor = info.vendor;
                }
                if !info.product.is_empty() {
                    product = info.product;
                }
                revision = info.revision;
            }
        }

        let display_name = format!("{vendor} {product} ({letter}:)").trim().to_string();
        drives.push(OpticalDrive {
            id: dev_path,
            display_name,
            vendor,
            product,
            revision,
            is_virtual: false,
            virtual_profile: None,
        });
    }
    // Prefer real physical BD/DVD burners ahead of VM-emulated Virtual DVD-ROM drives.
    drives.sort_by_key(|d| {
        let p = d.product.to_ascii_uppercase();
        let v = d.vendor.to_ascii_uppercase();
        if p.contains("VIRTUAL") || v.contains("VIRTUAL") {
            2u8
        } else if p.contains("BD") {
            0u8
        } else {
            1u8
        }
    });
    drives
}

#[cfg(test)]
mod win32_tests {
    use super::*;
    use super::super::list_available_drives;

    #[test]
    fn sptd_struct_matches_ntddscsi_abi() {
        #[cfg(target_pointer_width = "64")]
        assert_eq!(size_of::<ScsiPassThroughDirect>(), 56);
        #[cfg(target_pointer_width = "32")]
        assert_eq!(size_of::<ScsiPassThroughDirect>(), 44);
        assert!(
            offset_of!(ScsiPassThroughDirectWithBuffer, sense)
                >= size_of::<ScsiPassThroughDirect>()
        );
    }

    #[test]
    fn win32_drive_enumeration_and_virtual_fallback_succeed() {
        let drives = list_available_drives();
        assert!(drives.iter().any(|d| d.id == "virtual://bdr"));
        assert!(drives.iter().any(|d| d.id == "virtual://dvdr"));
    }
}
