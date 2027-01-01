use image::{ImageError, ImageFormat, ImageReader, Limits};
use serde::Deserialize;
use serde_json::{Value, json};
use std::fs::File;
use std::io::{self, BufRead, BufReader, Cursor, Seek, SeekFrom};
use std::thread;
use zune_jpeg::{JpegDecoder, JpegScale, errors::DecodeErrors, zune_core::options::DecoderOptions};

pub fn run(request: &Value, bytes: &[u8]) -> Result<Value, String> {
    let Some(paths) = request.get("paths") else {
        return Ok(json!(verify(Cursor::new(bytes)).unwrap_or(Some(false))));
    };
    let paths = Vec::<&str>::deserialize(paths).map_err(|e| e.to_string())?;
    let mut results = vec![None; paths.len()];
    let check = |files: &[&str], output: &mut [Option<bool>]| {
        for (path, slot) in files.iter().zip(output) {
            *slot = File::open(path)
                .and_then(|file| verify(BufReader::new(file)))
                .unwrap_or(Some(false));
        }
    };
    // One helper at most. Each worker owns its decoder and its ordered result slice.
    if paths.len() > 1 {
        let mid = paths.len() / 2;
        let (left, right) = results.split_at_mut(mid);
        thread::scope(|s| {
            s.spawn(|| check(&paths[..mid], left));
            check(&paths[mid..], right);
        });
    } else {
        check(&paths, &mut results);
    }
    Ok(json!(results))
}

// None delegates a platform-specific format or a high-memory decode to Flutter.
fn verify(mut input: impl BufRead + Seek) -> io::Result<Option<bool>> {
    let mut head = [0; 12];
    input.read_exact(&mut head)?;
    let mut tail = [0; 12];
    let len = input.seek(SeekFrom::End(-12))? + 12;
    input.read_exact(&mut tail)?;
    input.rewind()?;

    let Ok(format) = image::guess_format(&head) else {
        return Ok(None);
    };
    if format == ImageFormat::Jpeg {
        let result = verify_jpeg(&mut input);
        if result == Some(false) || (result == Some(true) && tail.ends_with(&[0xff, 0xd9])) {
            return Ok(result);
        }
        input.rewind()?;
        return Ok(if jpeg_has_end(input)? {
            result
        } else {
            Some(false)
        });
    }
    let complete = match format {
        ImageFormat::Png => &tail == b"\0\0\0\0IEND\xaeB\x60\x82",
        ImageFormat::Gif => tail[11] == 0x3b,
        ImageFormat::WebP => u32::from_le_bytes(head[4..8].try_into().unwrap()) as u64 + 8 == len,
        ImageFormat::Bmp => u32::from_le_bytes(head[2..6].try_into().unwrap()) as u64 <= len,
        _ => return Ok(None),
    };
    if !complete {
        return Ok(Some(false));
    }
    Ok(match format {
        ImageFormat::Png => match verify_png(input) {
            Ok(()) => Some(true),
            Err(png::DecodingError::LimitsExceeded) => None,
            Err(_) => Some(false),
        },
        _ => {
            let mut reader = ImageReader::with_format(input, format);
            let mut limits = Limits::default();
            limits.max_alloc = Some(32 * 1024 * 1024);
            reader.limits(limits);
            match reader.decode() {
                Ok(frame) => Some(frame.width() > 0 && frame.height() > 0),
                Err(ImageError::Limits(_) | ImageError::Unsupported(_)) => None,
                Err(_) => Some(false),
            }
        }
    })
}

// Check JPEG structure before platform fallback or when data follows EOI. Skip metadata
// so a thumbnail inside EXIF cannot supply the missing end of the main image.
fn jpeg_has_end(mut input: impl BufRead + Seek) -> io::Result<bool> {
    let mut scan_start = false;
    let mut has_scan = false;
    loop {
        let count = input.skip_until(0xff)?;
        if count == 0 {
            return Ok(false);
        }
        let mut marker = [0xff];
        while marker[0] == 0xff {
            input.read_exact(&mut marker)?;
        }
        if scan_start {
            // Only FF 00 represents an entropy byte immediately after a scan header.
            if count == 1 && marker[0] != 0 {
                return Ok(false);
            }
            has_scan = true;
            scan_start = false;
        }
        match marker[0] {
            0xd9 => return Ok(has_scan),
            0x00 | 0x01 | 0xd0..=0xd8 => continue,
            0xda => scan_start = true,
            _ => {}
        }
        let mut length = [0; 2];
        input.read_exact(&mut length)?;
        let Some(payload) = u16::from_be_bytes(length).checked_sub(2) else {
            return Ok(false);
        };
        input.seek_relative(i64::from(payload))?;
    }
}

fn verify_jpeg(input: impl BufRead + Seek) -> Option<bool> {
    // Check every scan but use 1/8 IDCT output, not a full-resolution RGB buffer.
    let options = DecoderOptions::default()
        .set_strict_mode(true)
        .jpeg_set_scale(JpegScale::Eighth);
    let mut decoder = JpegDecoder::new_with_options(input, options);
    if let Err(error) = decoder.decode_headers() {
        return error.is_recoverable_eof().then_some(false);
    }
    let (width, height) = decoder.dimensions()?;
    // Progressive images can still keep full-resolution coefficient planes.
    if height == 0 || width * height > 12 * 1024 * 1024 {
        return None;
    }
    // Reduced IDCT and strict marker handling reject some renderable images.
    // Entropy errors and premature EOF still indicate a damaged scan.
    match decoder.decode() {
        Ok(_) => Some(true),
        Err(DecodeErrors::HuffmanDecode(_) | DecodeErrors::ArithmeticDecode(_)) => Some(false),
        Err(error) => error.is_recoverable_eof().then_some(false),
    }
}

fn verify_png(input: impl BufRead + Seek) -> Result<(), png::DecodingError> {
    let mut decoder = png::Decoder::new(input);
    decoder.set_limits(png::Limits {
        bytes: 16 * 1024 * 1024,
    });
    let mut reader = decoder.read_info()?;
    while reader.next_row()?.is_some() {}
    reader.finish()
}

#[test]
fn jpeg_checks_the_scan_even_with_a_trailer() {
    // One baseline block, unit quantization, DC zero and AC end-of-block.
    let mut image = vec![0xff, 0xd8, 0xff, 0xdb, 0, 67, 0];
    image.extend([1; 64]);
    image.extend([0xff, 0xc0, 0, 11, 8, 0, 1, 0, 1, 1, 1, 17, 0]);
    for table in [0, 16] {
        image.extend([0xff, 0xc4, 0, 20, table, 1]);
        image.extend([0; 16]);
    }
    image.extend([0xff, 0xda, 0, 8, 1, 1, 0, 0, 63, 0]);
    let scan = image.len();
    image.extend([0x3f, 0xff, 0xd9]);
    assert_eq!(run(&json!({}), &image).unwrap(), true);
    image.extend([0, 0]);
    assert_eq!(run(&json!({}), &image).unwrap(), true);
    image.remove(scan);
    assert_eq!(run(&json!({}), &image).unwrap(), false);
}

#[test]
fn lossless_jpeg_falls_back_only_with_an_end_marker() {
    // One grayscale pixel, SOF3 and a single DC code.
    let mut image = vec![
        0xff, 0xd8, 0xff, 0xc3, 0, 11, 8, 0, 1, 0, 1, 1, 1, 17, 0, 0xff, 0xc4, 0, 20, 0, 1,
    ];
    image.extend([0; 16]);
    image.extend([0xff, 0xda, 0, 8, 1, 1, 0, 1, 0, 0, 127]);
    let before_end = image.len();
    assert_eq!(run(&json!({}), &image).unwrap(), false);
    image.extend([0xff, 0xd9]);
    assert_eq!(run(&json!({}), &image).unwrap(), Value::Null);
    image.extend([0; 16]);
    assert_eq!(run(&json!({}), &image).unwrap(), Value::Null);
    image.truncate(before_end);
    image.splice(2..2, [0xff, 0xe1, 0, 4, 0xff, 0xd9]);
    assert_eq!(run(&json!({}), &image).unwrap(), false);
}
