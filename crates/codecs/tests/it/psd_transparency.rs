//! Which PSD merged images are read with transparency: the flat reader agrees with the document reader
//! ([`lcc_psd::PsdFile::merged_has_alpha`]) on the files the app writes and on the other places the flag can sit.

use lcc_psd::resources::ImageResource;
use lcc_psd::tagged::TaggedBlock;
use lcc_psd::{LayerSpec, PixelData, PsdBuilder, PsdFile, Version};

/// A 4 × 2 RGB document, left half covered, right half transparent.
fn pixels(depth: u16, alpha_right: bool) -> PixelData {
    let px = |x: usize| if x >= 2 && alpha_right { [0u8; 4] } else { [200, 100, 50, 255] };
    let v: Vec<u8> = (0..8).flat_map(|i| px(i % 4)).collect();
    if depth == 16 { PixelData::Rgba16(v.into_iter().map(|b| u16::from(b) * 257).collect()) } else { PixelData::Rgba8(v) }
}

fn builder(depth: u16, version: Version, layer: bool, transparent: bool) -> PsdBuilder {
    let mut b = PsdBuilder::new(4, 2).depth(depth).version(version);
    if layer {
        b.push_layer(LayerSpec::new("a", 0, 0, 4, 2, pixels(depth, transparent)));
    }
    b.composite(pixels(depth, transparent));
    b
}

/// The two readers' answers for `bytes`: the alpha the flat decode gives (first row), and the document reader's flag.
fn read(bytes: &[u8]) -> (Option<Vec<f32>>, bool) {
    let d = lcc_codecs::decode(bytes, Default::default()).unwrap();
    let alpha = d.alpha.map(|a| a.data[..4].to_vec());
    (alpha, PsdFile::from_bytes(bytes).unwrap().merged_has_alpha())
}

const HALF: [f32; 4] = [1.0, 1.0, 0.0, 0.0];

#[test]
fn the_apps_files_keep_their_transparency_at_both_depths_layered_or_flat() {
    for depth in [16u16, 8] {
        for version in [Version::Psd, Version::Psb] {
            for layer in [true, false] {
                let case = format!("{depth}-bit {version:?}, layers: {layer}");
                let bytes = builder(depth, version, layer, true).to_bytes().unwrap();
                assert_eq!(read(&bytes), (Some(HALF.to_vec()), true), "{case}");
                // nothing transparent: no extra channel, no alpha
                let bytes = builder(depth, version, layer, false).to_bytes().unwrap();
                assert_eq!(read(&bytes), (None, false), "opaque, {case}");
            }
        }
    }
}

#[test]
fn a_saving_merged_transparency_block_marks_alpha_and_a_named_channel_alone_does_not() {
    // a positive layer count, as 32-bit Photoshop writes, with and without the marker block
    for marker in [None, Some(*b"Mtrn"), Some(*b"Mt16")] {
        let mut f = builder(8, Version::Psd, true, true).build().unwrap();
        f.layer_info.as_mut().unwrap().merged_alpha = false;
        f.global_blocks.extend(marker.map(|key| TaggedBlock::new(key, Vec::new())));
        let want = marker.map(|_| HALF.to_vec());
        assert_eq!(read(&f.to_bytes().unwrap()), (want, marker.is_some()), "{marker:?}");
    }
    // a flat document's extra channel that has a name is a saved selection
    for id in [1006u16, 1045, 1053] {
        let mut f = builder(8, Version::Psd, false, true).build().unwrap();
        f.resources.push(ImageResource::new(id, vec![0, 0, 0, 2]));
        assert_eq!(read(&f.to_bytes().unwrap()), (None, false), "resource {id}");
    }
}

#[test]
fn a_cut_or_damaged_layer_section_is_an_error_or_a_picture_never_a_panic() {
    let bytes = builder(16, Version::Psd, true, true).to_bytes().unwrap();
    for end in 0..bytes.len() {
        let _ = lcc_codecs::decode(&bytes[..end], Default::default());
    }
    for at in 26..bytes.len() {
        for v in [0, 0x7F, 0xFF] {
            let mut b = bytes.clone();
            b[at] = v;
            let _ = lcc_codecs::decode(&b, Default::default());
        }
    }
}
