//! Portable HDB1 artwork and flipbook frames. Disk packages store relative references.
//! IPC and standalone JSON carry the bytes so Save As never reads from the destination.

use super::{base64_decode, base64_encode, read_asset, write_file_synced, HoloDiscProject};
use serde::{Deserialize, Serialize};
use std::path::Path;

const MAX_SIDE: u32 = 16_384;
// The webview also needs the base64 copy, decoded planes and canvas memory.
const MAX_BITMAP_BYTES: u64 = 12 + 2 * 4096 * 4096;
const MAX_FRAMES: usize = 16;
// Cap decoded image storage across the whole document, including repeated references.
const MAX_IMAGE_BYTES: usize = 128 * 1024 * 1024;

fn charge(budget: &mut usize, bytes: usize) -> Result<(), String> {
    *budget = budget.checked_sub(bytes)
        .ok_or("There are too many large images in this project. Use smaller images and try again.")?;
    Ok(())
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Relief {
    threshold: f64,
    invert: bool,
    relief_height: f64,
    base_thickness: f64,
    resolution: i64,
    softness: f64,
}

#[derive(Debug, Default, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ImageArtwork {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    bitmap: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    bitmap_data: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    relief: Option<Relief>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    image_threshold: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    image_invert: Option<bool>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    image_relief_height_mm: Option<f64>,
    // Desktop photo-to-model controls remain editable alongside the portable, baked mesh.
    #[serde(rename = "image3DMode", default, skip_serializing_if = "Option::is_none")]
    image_3d_mode: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    extrude_thickness: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    extrude_bevel: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    cutout_data_url: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    cutout_backend: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ProjectAnimation {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    flipbook: Option<Flipbook>,
    #[serde(flatten)]
    settings: serde_json::Map<String, serde_json::Value>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct Flipbook {
    name: String,
    #[serde(rename = "layerID")]
    layer_id: String,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    frames: Vec<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    frame_data: Vec<String>,
}

impl HoloDiscProject {
    fn has_orphaned_flipbook(&self) -> bool {
        self.animation.as_ref().and_then(|a| a.flipbook.as_ref()).is_some_and(|book| {
            !self.layers.iter().any(|l| l.id == book.layer_id
                && matches!(l.kind.as_str(), "design2D" | "reliefImage"))
        })
    }

    /// Explicit removal is the only time an edit can discard an imported animation.
    pub(crate) fn detach_missing_flipbook(&mut self) {
        if self.has_orphaned_flipbook() {
            self.animation = None;
        }
    }

    fn validate_artwork(&self) -> Result<(), String> {
        if self.has_orphaned_flipbook() {
            return Err("This animation needs a 2D image layer. Restore the original project and try again.".into());
        }
        for layer in &self.layers {
            let art = &layer.image;
            if layer.mesh_space.as_deref().is_some_and(|v| !matches!(v, "project" | "source"))
                || art.image_3d_mode.as_deref().is_some_and(|v| !matches!(v, "extrude3D" | "photoDepth"))
                || art.extrude_thickness.is_some_and(|v| !(0.08..=0.65).contains(&v))
                || art.extrude_bevel.is_some_and(|v| !(0.0..=0.14).contains(&v))
                || art.cutout_backend.as_deref().is_some_and(|v|
                    !matches!(v, "nativeAlpha" | "solidBackdrop" | "biRefNetLite"))
                || [&layer.image_data_url, &art.cutout_data_url].into_iter().flatten()
                    .any(|url| !url.get(..11).is_some_and(|p| p.eq_ignore_ascii_case("data:image/")))
            {
                return Err(format!("HoloDisc could not load the 3D settings for “{}”. Restore the original project and try again.", layer.name));
            }
        }
        Ok(())
    }
}

fn image_error(name: &str) -> String {
    format!("HoloDisc couldn’t read the image for “{name}”. Restore the original image and try again.")
}

fn validate_bitmap(bytes: &[u8], name: &str) -> Result<(), String> {
    if bytes.len() < 12 || !bytes.starts_with(b"HDB1") {
        return Err(image_error(name));
    }
    let width = u32::from_le_bytes(bytes[4..8].try_into().unwrap());
    let height = u32::from_le_bytes(bytes[8..12].try_into().unwrap());
    if !(1..=MAX_SIDE).contains(&width) || !(1..=MAX_SIDE).contains(&height)
        || 12 + 2 * u64::from(width) * u64::from(height) != bytes.len() as u64
        || bytes.len() as u64 > MAX_BITMAP_BYTES
    {
        return Err(image_error(name));
    }
    Ok(())
}

fn read_bitmap(package: &Path, relative: &str, name: &str, budget: &mut usize) -> Result<String, String> {
    let bytes = read_asset(package, relative, MAX_BITMAP_BYTES).map_err(|_| image_error(name))?;
    validate_bitmap(&bytes, name)?;
    charge(budget, bytes.len())?;
    Ok(base64_encode(&bytes))
}

fn inline_bitmap(data: &str, name: &str, budget: &mut usize) -> Result<Vec<u8>, String> {
    if data.len() as u64 > MAX_BITMAP_BYTES.div_ceil(3) * 4 {
        return Err(image_error(name));
    }
    let bytes = base64_decode(data).map_err(|_| image_error(name))?;
    validate_bitmap(&bytes, name)?;
    charge(budget, bytes.len())?;
    Ok(bytes)
}

pub(super) fn load_images(project: &mut HoloDiscProject, package: &Path) -> Result<(), String> {
    project.validate_artwork()?;
    let mut budget = MAX_IMAGE_BYTES;
    for layer in &mut project.layers {
        let art = &mut layer.image;
        if let Some(relative) = &art.bitmap {
            if art.bitmap_data.is_some() || art.relief.is_none() {
                return Err(image_error(&layer.name));
            }
            art.bitmap_data = Some(read_bitmap(package, relative, &layer.name, &mut budget)?);
        } else if let Some(data) = &art.bitmap_data {
            inline_bitmap(data, &layer.name, &mut budget)?;
        } else if matches!(layer.kind.as_str(), "design2D" | "reliefImage")
            && layer.image_data_url.as_deref().unwrap_or("").is_empty()
        {
            return Err(image_error(&layer.name));
        }
    }
    if let Some(book) = project.animation.as_mut().and_then(|a| a.flipbook.as_mut()) {
        if !book.frames.is_empty() {
            if !book.frame_data.is_empty() || book.frames.len() > MAX_FRAMES {
                return Err(image_error(&book.name));
            }
            for frame in &book.frames {
                book.frame_data.push(read_bitmap(package, frame, &book.name, &mut budget)?);
            }
        } else {
            if book.frame_data.is_empty() || book.frame_data.len() > MAX_FRAMES {
                return Err(image_error(&book.name));
            }
            for data in &book.frame_data {
                inline_bitmap(data, &book.name, &mut budget)?;
            }
        }
    }
    Ok(())
}

pub(super) fn save_images(project: &mut HoloDiscProject, staging: Option<&Path>) -> Result<(), String> {
    project.validate_artwork()?;
    let mut budget = MAX_IMAGE_BYTES;
    for (index, layer) in project.layers.iter_mut().enumerate() {
        let art = &mut layer.image;
        if let Some(data) = &art.bitmap_data {
            if art.relief.is_none() {
                return Err(image_error(&layer.name));
            }
            let bytes = inline_bitmap(data, &layer.name, &mut budget)?;
            if let Some(dir) = staging {
                let relative = format!("assets/bitmap-{index}.bin");
                write_file_synced(&dir.join(&relative), &bytes)?;
                art.bitmap = Some(relative);
                art.bitmap_data = None;
            } else {
                art.bitmap = None;
            }
        } else if art.bitmap.is_some()
            || (matches!(layer.kind.as_str(), "design2D" | "reliefImage")
                && layer.image_data_url.as_deref().unwrap_or("").is_empty())
        {
            return Err(image_error(&layer.name));
        }
    }
    if let Some(book) = project.animation.as_mut().and_then(|a| a.flipbook.as_mut()) {
        if book.frame_data.is_empty() || book.frame_data.len() > MAX_FRAMES {
            return Err(image_error(&book.name));
        }
        book.frames.clear();
        for (index, data) in book.frame_data.iter().enumerate() {
            let bytes = inline_bitmap(data, &book.name, &mut budget)?;
            if let Some(dir) = staging {
                let relative = format!("assets/flipbook-{index}.bin");
                write_file_synced(&dir.join(&relative), &bytes)?;
                book.frames.push(relative);
            }
        }
        if staging.is_some() {
            book.frame_data.clear();
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use super::super::{duplicate_saved_project_at, load_project, rename_saved_project_at, save_project};
    use serde_json::{json, Value};
    use std::fs;

    // Same 3×2 pixels as macOS ProjectStoreCodecTests, including transparent luma.
    const HDB1: &[u8] = b"HDB1\x03\0\0\0\x02\0\0\0\x01\x02\x03\x04\x05\x06\x07\x08\x09\x0a\x0b\x0c";

    fn image_document() -> HoloDiscProject {
        let mut second = HDB1.to_vec();
        second[12] = 80;
        serde_json::from_value(json!({
            "title":"Gallery",
            "layers":[{
                "id":"a", "kind":"design2D", "name":"Map", "bitmapData":base64_encode(HDB1),
                "imageThreshold":0.07, "imageInvert":true, "imageReliefHeightMm":3.1,
                "relief":{"threshold":0.07, "invert":false, "reliefHeight":0.31,
                          "baseThickness":0.05, "resolution":133, "softness":0.14}
            }],
            "animation":{"mode":"tiltFlipbook","frameCount":2,"preset":null,"illuminant":"whiteFlashlight",
                "flipbook":{"name":"Orbit","layerID":"a","frameData":[base64_encode(HDB1),base64_encode(&second)]}}
        })).unwrap()
    }

    fn assert_bundle(path: &Path) {
        let json: Value = serde_json::from_slice(&fs::read(path.join("project.json")).unwrap()).unwrap();
        let layer = &json["layers"][0];
        assert!(layer.get("bitmapData").is_none());
        assert_eq!(fs::read(path.join(layer["bitmap"].as_str().unwrap())).unwrap(), HDB1);
        assert_eq!(layer["relief"], serde_json::to_value(image_document()).unwrap()["layers"][0]["relief"]);
        assert_eq!(layer["imageThreshold"], 0.07);
        assert_eq!(layer["imageInvert"], true);
        assert_eq!(layer["imageReliefHeightMm"], 3.1);
        let book = &json["animation"]["flipbook"];
        assert!(book.get("frameData").is_none());
        assert_eq!(book["layerID"], "a");
        assert_eq!(fs::read(path.join(book["frames"][0].as_str().unwrap())).unwrap(), HDB1);
        assert_eq!(fs::read(path.join(book["frames"][1].as_str().unwrap())).unwrap()[12], 80);
        let expanded = serde_json::to_value(load_project(path).unwrap()).unwrap();
        assert_eq!(expanded["layers"][0]["bitmapData"], base64_encode(HDB1));
        assert_eq!(expanded["animation"]["flipbook"]["frameData"],
            serde_json::to_value(image_document()).unwrap()["animation"]["flipbook"]["frameData"]);
    }

    #[test]
    fn pixels_relief_and_frames_survive_save_as_json_rename_and_duplicate() {
        let root = tempfile::tempdir().unwrap();
        let path = root.path().join("Gallery.holodisc");
        save_project(&path, &image_document()).unwrap();
        assert_bundle(&path);
        let dup = duplicate_saved_project_at(&path, None).unwrap();
        assert_bundle(Path::new(&dup.path));
        let renamed = rename_saved_project_at(&path, "Orbit").unwrap();
        assert_bundle(Path::new(&renamed.path));
        let single = root.path().join("Alone.json");
        save_project(&single, &load_project(Path::new(&renamed.path)).unwrap()).unwrap();
        let single_json: Value = serde_json::from_slice(&fs::read(&single).unwrap()).unwrap();
        assert!(single_json["layers"][0].get("bitmap").is_none());
        assert!(single_json["animation"]["flipbook"].get("frames").is_none());
        let copy = root.path().join("Copy.holodisc");
        save_project(&copy, &load_project(&single).unwrap()).unwrap();
        assert_bundle(&copy);
    }

    #[test]
    fn rejects_orphaned_or_mistyped_flipbook_bindings_and_limits_aggregate_size() {
        let root = tempfile::tempdir().unwrap();
        let path = root.path().join("Orbit.holodisc");
        let mut project = image_document();
        project.layers[0].kind = "model3D".into();
        project.layers[0].model_id = Some("cube".into());
        assert!(save_project(&path, &project).is_err());
        assert!(!path.exists());
        save_project(&path, &image_document()).unwrap();
        let manifest = path.join("project.json");
        let mut file: Value = serde_json::from_slice(&fs::read(&manifest).unwrap()).unwrap();
        file["animation"]["flipbook"]["layerID"] = json!("absent");
        fs::write(&manifest, file.to_string()).unwrap();
        assert!(load_project(&path).is_err());
        let mut budget = HDB1.len();
        let data = base64_encode(HDB1);
        inline_bitmap(&data, "Orbit", &mut budget).unwrap();
        assert!(inline_bitmap(&data, "Orbit", &mut budget).is_err());
    }

    #[test]
    fn corrupt_images_or_frames_fail_before_any_replacement() {
        let root = tempfile::tempdir().unwrap();
        let path = root.path().join("Gallery.holodisc");
        save_project(&path, &image_document()).unwrap();
        let original = fs::read(path.join("project.json")).unwrap();
        let mut invalid = image_document();
        invalid.layers[0].image.bitmap_data = None;
        assert!(save_project(&path, &invalid).is_err());
        let mut bad_frame = image_document();
        bad_frame.animation.as_mut().unwrap().flipbook.as_mut().unwrap().frame_data[1] = "not-base64".into();
        assert!(save_project(&path, &bad_frame).is_err());
        assert_eq!(fs::read(path.join("project.json")).unwrap(), original);
        assert_bundle(&path);
        let frame = path.join("assets/flipbook-1.bin");
        fs::remove_file(&frame).unwrap();
        assert!(load_project(&path).is_err());
        fs::write(&frame, HDB1).unwrap();
        let bitmap = path.join("assets/bitmap-0.bin");
        for bad in [HDB1[1..].to_vec(), HDB1[..23].to_vec(), [HDB1, &[1]].concat(),
                    [b"HDM1".as_slice(), &HDB1[4..]].concat(),
                    [b"HDB1\xff\xff\xff\xff".as_slice(), &HDB1[8..]].concat()] {
            fs::write(&bitmap, bad).unwrap();
            assert!(load_project(&path).unwrap_err().contains("Map"));
        }
        fs::remove_file(&bitmap).unwrap();
        assert!(duplicate_saved_project_at(&path, None).is_err());
        assert!(rename_saved_project_at(&path, "other").is_err());
        assert_eq!(fs::read(path.join("project.json")).unwrap(), original);
        assert_eq!(fs::read_dir(root.path()).unwrap().count(), 1);
    }
}
