//! Calibration and registered BA5 images. Keep the validated file open through recording.
use std::fs::File;
use std::io::{Read, Seek, SeekFrom};
use std::path::Path;

pub const SIZE: u64 = 8_589_934_592;

const FULL_SIZE: u64 = 381_856 * 65_536;
const TARGET_SIZE: u64 = 8192 * 65_536;

pub fn requires_ba5(tag: &str) -> bool {
    matches!(tag, "HD_FP_EXPERIMENT" | "HD_FP_CAL")
        || (cfg!(feature = "nightly") && tag == "HD_FP_RADIAL")
}

fn validate(reader: &mut (impl Read + Seek), bytes: u64) -> Result<String, String> {
    let invalid = "Choose a complete HoloDisc drive test or full parallax ISO.";
    if !matches!(bytes, SIZE | FULL_SIZE | TARGET_SIZE) {
        return Err(invalid.into());
    }
    let mut pvd = [0u8; 889];
    reader.seek(SeekFrom::Start(16 * 2048))
        .and_then(|_| reader.read_exact(&mut pvd))
        .map_err(|e| e.to_string())?;
    if &pvd[..7] != b"\x01CD001\x01"
        || pvd[80..84] != ((bytes / 2048) as u32).to_le_bytes()
        || pvd[84..88] != ((bytes / 2048) as u32).to_be_bytes()
        || pvd[128..130] != 2048u16.to_le_bytes()
        || pvd[130..132] != 2048u16.to_be_bytes()
    {
        return Err(invalid.into());
    }
    let stock = std::str::from_utf8(&pvd[8..40]).map_err(|_| invalid)?.trim_end_matches(' ');
    let id = std::str::from_utf8(&pvd[40..72]).map_err(|_| invalid)?.trim_end_matches(' ');
    let preset = match (id, bytes, stock) {
        #[cfg(feature = "nightly")]
        ("HD_REF_LINES", FULL_SIZE, "HD_REF_BA5_V1") => "HD_REF_LINES",
        #[cfg(feature = "nightly")]
        ("HD_FP_RADIAL", FULL_SIZE, "HD_BA5_532NM_R0_Z530") => "HD_FP_RADIAL",
        ("HD_FP_EXPERIMENT", FULL_SIZE, "MACOS") => "HD_FP_EXPERIMENT",
        ("HD_FP_CAL", TARGET_SIZE, "MACOS") => "HD_FP_CAL",
        ("HD_DRIVE_TEST", SIZE, stock) => match stock {
            "HD_STOCK_STANDARD" => "sonyBD",
            "HD_STOCK_CMCMAGBA5" => "cmcmagBA5",
            "HD_STOCK_VERBATIMHTL" => "verbatimHTL",
            "HD_STOCK_VERBATIMEBX6A031" => "verbatIMeBX6A031",
            _ if stock.starts_with("HD_STK_") => {
                let pair = &stock[7..];
                crate::fast_optical::BluRayMediaPreset::custom(pair).ok_or(invalid)?;
                pair
            }
            "HD_STOCK_VERBATIMMKM" => "verbatimMKM",
            "HD_STOCK_RITEKHTL" => "ritekHTL",
            _ => return Err(invalid.into()),
        },
        _ => return Err(invalid.into()),
    };
    // ISO 9660 PVD Application Use. The opaque tag is checked again on the
    // file handle held for writing. A changed check value invalidates consent.
    let tag = if id == "HD_DRIVE_TEST" {
        match &pvd[883..889] {
            [0, 0, 0, 0, 0, 0] | [32, 32, 32, 32, 32, 32] => preset.to_owned(),
            [b'H', b'D', b'6', 1, v, inverse] if *v <= 120 && *inverse == !*v => {
                format!("{preset}#{}", i16::from(*v) - 60)
            }
            _ => return Err(invalid.into()),
        }
    } else {
        preset.to_owned()
    };
    reader.rewind().map_err(|e| e.to_string())?;
    Ok(tag)
}

pub fn open(path: &Path) -> Result<(File, String, u64), String> {
    if !path.is_file() {
        return Err("Select a regular ISO file.".into());
    }
    let mut file = File::open(path).map_err(|e| e.to_string())?;
    let metadata = file.metadata().map_err(|e| e.to_string())?;
    if !metadata.is_file() {
        return Err("Select a regular ISO file.".into());
    }
    let preset = validate(&mut file, metadata.len())?;
    Ok((file, preset, metadata.len()))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Cursor;

    #[test]
    fn only_a_complete_drive_test_image_is_accepted_and_rewound() {
        let mut bytes = vec![0u8; 17 * 2048];
        let pvd = &mut bytes[16 * 2048..];
        pvd[..7].copy_from_slice(b"\x01CD001\x01");
        pvd[8..72].fill(b' ');
        let stock = b"HD_STOCK_CMCMAGBA5";
        pvd[8..8 + stock.len()].copy_from_slice(stock);
        pvd[40..53].copy_from_slice(b"HD_DRIVE_TEST");
        pvd[80..84].copy_from_slice(&((SIZE / 2048) as u32).to_le_bytes());
        pvd[84..88].copy_from_slice(&((SIZE / 2048) as u32).to_be_bytes());
        pvd[128..130].copy_from_slice(&2048u16.to_le_bytes());
        pvd[130..132].copy_from_slice(&2048u16.to_be_bytes());
        let mut file = Cursor::new(bytes);
        assert!(validate(&mut file, SIZE - 2048).is_err());
        assert_eq!(validate(&mut file, SIZE).unwrap(), "cmcmagBA5");
        assert_eq!(file.position(), 0);
        let stock_range = 16 * 2048 + 8..16 * 2048 + 40;
        for (marker, expected) in [
            ("HD_STOCK_VERBATIMEBX6A031", Some("verbatIMeBX6A031")),
            ("HD_STK_23.985465000,57.972866000", Some("23.985465000,57.972866000")),
            ("HD_STK_23.8,58", None),
            ("HD_STK_24,58#2", None),
            ("HD_STOCK_CMCMAGBA5", Some("cmcmagBA5")),
        ] {
            let field = &mut file.get_mut()[stock_range.clone()];
            field.fill(b' ');
            field[..marker.len()].copy_from_slice(marker.as_bytes());
            assert_eq!(validate(&mut file, SIZE).ok().as_deref(), expected);
        }
        let start = 16 * 2048 + 883;
        for (v, trim) in [(0u8, -60), (4, -56), (60, 0), (120, 60)] {
            file.get_mut()[start..start + 6].copy_from_slice(&[72, 68, 54, 1, v, !v]);
            assert_eq!(validate(&mut file, SIZE).unwrap(), format!("cmcmagBA5#{trim}"));
            assert_eq!(file.position(), 0);
        }
        for marker in [[72, 68, 54, 1, 121, !121u8], [72, 68, 54, 1, 4, 0], [72, 68, 54, 2, 4, !4u8]] {
            file.get_mut()[start..start + 6].copy_from_slice(&marker);
            assert!(validate(&mut file, SIZE).is_err());
        }
        file.get_mut()[start..start + 6].fill(0);
        for at in [1, 8, 40, 53, 80, 128] {
            file.get_mut()[16 * 2048 + at] ^= 1;
            assert!(validate(&mut file, SIZE).is_err());
            file.get_mut()[16 * 2048 + at] ^= 1;
        }
    }

    #[test]
    fn parallax_ids_require_exact_lengths_and_cannot_be_drive_tests() {
        for (id, size) in [
            ("HD_FP_EXPERIMENT", FULL_SIZE),
            ("HD_FP_CAL", TARGET_SIZE),
            ("HD_FP_RADIAL", FULL_SIZE),
            ("HD_REF_LINES", FULL_SIZE),
        ] {
            let mut bytes = vec![0u8; 17 * 2048];
            let pvd = &mut bytes[16 * 2048..];
            pvd[..7].copy_from_slice(b"\x01CD001\x01");
            pvd[8..72].fill(b' ');
            pvd[8..13].copy_from_slice(b"MACOS");
            pvd[40..40+id.len()].copy_from_slice(id.as_bytes());
            pvd[80..84].copy_from_slice(&((size / 2048) as u32).to_le_bytes());
            pvd[84..88].copy_from_slice(&((size / 2048) as u32).to_be_bytes());
            pvd[128..130].copy_from_slice(&2048u16.to_le_bytes());
            pvd[130..132].copy_from_slice(&2048u16.to_be_bytes());
            let mut file = Cursor::new(bytes);
            assert!(validate(&mut file, SIZE).is_err());
            assert!(validate(&mut file, size - 2048).is_err());
            if id == "HD_FP_RADIAL" || id == "HD_REF_LINES" {
                // A normal project called "HD FP Radial" also has this volume ID.
                assert!(validate(&mut file, FULL_SIZE).is_err());
                let marker: &[u8] = if id == "HD_REF_LINES" { b"HD_REF_BA5_V1" } else { b"HD_BA5_532NM_R0_Z530" };
                let start = 16 * 2048 + 8;
                file.get_mut()[start..start + marker.len()].copy_from_slice(marker);
                if !cfg!(feature = "nightly") {
                    assert!(validate(&mut file, FULL_SIZE).is_err());
                    continue;
                }
            }
            let tag = validate(&mut file, size).unwrap();
            assert_eq!(tag, id);
            assert_eq!(requires_ba5(&tag), id != "HD_REF_LINES");
            assert_eq!(file.position(), 0);
            file.get_mut()[16 * 2048 + 8] = b'X';
            assert!(validate(&mut file, size).is_err());
        }
    }
}
