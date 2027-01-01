use regex::Regex;
use serde::Deserialize;
use serde_json::{Value, json};
use std::{
    collections::HashMap,
    error::Error,
    fs::{self, File},
    io::{self, BufReader, BufWriter, Read, Write},
    path::Path,
    sync::LazyLock,
};
use zip::{
    CompressionMethod, HasZipMetadata, ZipArchive, ZipWriter, result::ZipError,
    write::SimpleFileOptions,
};

type ArchiveResult<T> = Result<T, Box<dyn Error>>;
type Progress<'a> = dyn FnMut(usize, usize) -> Result<(), String> + 'a;
type Archive = ZipArchive<BufReader<File>>;

#[derive(Deserialize)]
struct Chapter<'a> {
    title: &'a str,
    files: Vec<&'a str>,
}

#[derive(Deserialize)]
struct Request<'a> {
    op: &'a str,
    path: &'a str,
    extensions: Vec<&'a str>,
    #[serde(default)]
    output: &'a str,
    #[serde(default, borrow)]
    chapters: Vec<Chapter<'a>>,
}

pub fn run(request: &Value, progress: &mut Progress<'_>) -> Result<Value, String> {
    let request = Request::deserialize(request).map_err(|e| e.to_string())?;
    match execute(&request, progress) {
        Ok(value) => Ok(value),
        Err(e) if e.is::<io::Error>() => Ok(json!({"ioError": e.to_string()})),
        Err(e) => Err(e.to_string()),
    }
}

fn execute(request: &Request<'_>, progress: &mut Progress<'_>) -> ArchiveResult<Value> {
    if request.op == "inspect" {
        return inspect(request);
    }
    let total = request.chapters.iter().map(|c| c.files.len()).sum();
    progress(0, total)?;
    let mut completed = 0;
    let mut tick = || {
        completed += 1;
        progress(completed, total)
    };
    match request.op {
        "extract" => extract(request, &mut tick),
        "encode" => encode(request, &mut tick),
        _ => Err("未知的归档操作".into()),
    }
}

// ZIP reports truncated data and failed CRC checks through the same wrapper as disk errors.
fn zip_error(error: impl Into<ZipError>, message: &'static str) -> Box<dyn Error> {
    let ZipError::Io(error) = error.into() else {
        return message.into();
    };
    match error.kind() {
        io::ErrorKind::InvalidData | io::ErrorKind::UnexpectedEof => message.into(),
        _ => error.into(),
    }
}

fn open(path: &str) -> ArchiveResult<Archive> {
    let source = BufReader::new(File::open(path)?);
    ZipArchive::new(source).map_err(|e| zip_error(e, "不是有效的 ZIP 或 CBZ 文件"))
}

fn extension(path: &str, allowed: &[&str]) -> Option<String> {
    let leaf = path.rsplit(['/', '\\']).next()?;
    let ext = leaf.rsplit_once('.')?.1.to_ascii_lowercase();
    allowed.contains(&ext.as_str()).then_some(ext)
}

fn number(index: usize, total: usize) -> String {
    let width = total.to_string().len().max(3);
    format!("{:0width$}", index + 1)
}

// Use the same case-insensitive, decimal-aware order as the library view.
fn sort_names(names: &mut [String]) {
    if names.len() < 2 {
        return;
    }
    static PARTS: LazyLock<Regex> =
        LazyLock::new(|| Regex::new(r"[0-9]+(?:\.[0-9]+)?|[^0-9]+").unwrap());
    let keys: HashMap<_, _> = names
        .iter()
        .map(|name| {
            let parts = PARTS
                .find_iter(&name.to_lowercase())
                .map(|m| {
                    let text = m.as_str();
                    let number = text.as_bytes()[0]
                        .is_ascii_digit()
                        .then(|| text.parse::<f64>().unwrap());
                    (text.to_owned(), number)
                })
                .collect::<Vec<_>>();
            (name.clone(), parts)
        })
        .collect();
    names.sort_unstable_by(|a, b| {
        let (left, right) = (&keys[a], &keys[b]);
        for ((s, x), (t, y)) in left.iter().zip(right) {
            let order = match (x, y) {
                (Some(x), Some(y)) => x.total_cmp(y),
                _ => s.cmp(t),
            };
            if !order.is_eq() {
                return order;
            }
        }
        left.len().cmp(&right.len()).then_with(|| a.cmp(b))
    });
}

fn image_type<R: Read>(
    entry: &zip::read::ZipFile<'_, R>,
    allowed: &[&str],
) -> ArchiveResult<Option<String>> {
    let mode = entry.get_metadata().external_attributes >> 16 & 0xf000;
    if mode == 0xa000 {
        return Err("压缩包不能包含符号链接".into());
    }
    let name = entry.name();
    if entry.is_dir()
        || mode == 0x4000
        || entry.unix_mode().is_some_and(|m| m & 0xf000 == 0x4000)
        || name
            .split(['/', '\\'])
            .any(|p| p.eq_ignore_ascii_case("__MACOSX"))
        || name
            .rsplit(['/', '\\'])
            .next()
            .is_some_and(|p| p.starts_with("._"))
    {
        return Ok(None);
    }
    let ext = extension(name, allowed);
    if ext.is_some() && entry.encrypted() {
        return Err("不支持加密压缩包".into());
    }
    Ok(ext)
}

fn inspect(request: &Request<'_>) -> ArchiveResult<Value> {
    let mut archive = open(request.path)?;
    let mut groups: HashMap<String, Vec<String>> = HashMap::new();
    for index in 0..archive.len() {
        // No payload decompression or CRC pass until the selected images are extracted.
        let entry = archive
            .by_index_raw(index)
            .map_err(|e| zip_error(e, "压缩包目录损坏"))?;
        if image_type(&entry, &request.extensions)?.is_none() {
            continue;
        }
        let path = entry.name().replace('\\', "/");
        let directory = path.rsplit_once('/').map_or("", |(dir, _)| dir);
        groups
            .entry(directory.to_owned())
            .or_default()
            .push(entry.name().to_owned());
    }
    if groups.is_empty() {
        return Err("压缩包中没有可用图片".into());
    }
    let mut folders = groups.keys().cloned().collect::<Vec<_>>();
    sort_names(&mut folders);
    let mut shared = folders[0].split_terminator('/').count();
    for folder in &folders[1..] {
        let matching = folders[0]
            .split('/')
            .zip(folder.split('/'))
            .take_while(|(a, b)| a == b);
        shared = shared.min(matching.count());
    }
    if folders.len() == 1 {
        shared = shared.saturating_sub(1);
    }
    let titles = folders
        .iter()
        .map(|f| f.split('/').skip(shared).collect::<Vec<_>>().join("/"))
        .collect::<Vec<_>>();
    let numbered = titles.iter().enumerate().all(|(i, title)| {
        !title.contains('/')
            && title
                .strip_prefix(&format!("{} ", number(i, folders.len())))
                .is_some_and(|s| !s.is_empty())
    });
    let mut chapters = Vec::with_capacity(folders.len());
    for (folder, title) in folders.into_iter().zip(titles) {
        let title = if numbered {
            title.split_once(' ').map(|(_, s)| s)
        } else {
            (!title.is_empty()).then_some(title.as_str())
        };
        let mut files = groups.remove(&folder).unwrap();
        sort_names(&mut files);
        chapters.push(json!({"title":title, "files":files}));
    }
    Ok(Value::Array(chapters))
}

fn extract(
    request: &Request<'_>,
    tick: &mut impl FnMut() -> Result<(), String>,
) -> ArchiveResult<Value> {
    let mut archive = open(request.path)?;
    fs::create_dir_all(request.output)?;
    let mut result = Vec::with_capacity(request.chapters.len());
    for (index, chapter) in request.chapters.iter().enumerate() {
        // Archive paths identify entries only. All staging paths are generated here.
        let dir = format!(
            "{}/{}",
            request.output,
            number(index, request.chapters.len())
        );
        fs::create_dir(&dir)?;
        let mut files = Vec::with_capacity(chapter.files.len());
        for (i, name) in chapter.files.iter().enumerate() {
            let mut entry = archive
                .by_name(name)
                .map_err(|e| zip_error(e, "压缩包内容已变化，请重新选择"))?;
            let ext =
                image_type(&entry, &request.extensions)?.ok_or("压缩包内容已变化，请重新选择")?;
            let path = format!("{dir}/{}.{ext}", number(i, chapter.files.len()));
            let size = entry.size();
            let mut output = BufWriter::new(File::create_new(&path)?);
            // Read through EOF for ZIP CRC checking, bounded by the declared output size.
            let copied = io::copy(
                &mut entry.by_ref().take(size.saturating_add(1)),
                &mut output,
            )
            .map_err(|e| zip_error(e, "压缩包中的图片损坏"))?;
            if copied != size {
                return Err("压缩包中的图片损坏".into());
            }
            output.flush()?;
            files.push(Value::String(path));
            tick()?;
        }
        result.push(Value::Array(files));
    }
    Ok(Value::Array(result))
}

fn encode(
    request: &Request<'_>,
    tick: &mut impl FnMut() -> Result<(), String>,
) -> ArchiveResult<Value> {
    let path = Path::new(request.path);
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent)?;
    }
    let mut writer = ZipWriter::new(BufWriter::new(File::create(path)?));
    let options = SimpleFileOptions::default().compression_method(CompressionMethod::Stored);
    for (index, chapter) in request.chapters.iter().enumerate() {
        let label = if chapter.title.is_empty() {
            "章节"
        } else {
            chapter.title
        };
        if label.contains(['/', '\\', ':']) {
            return Err("章节名包含无效字符".into());
        }
        let folder = format!("{} {:.80}", number(index, request.chapters.len()), label);
        for (i, path) in chapter.files.iter().enumerate() {
            let ext = extension(path, &request.extensions).ok_or("不支持的图片格式")?;
            let meta = fs::symlink_metadata(path)?;
            if meta.is_symlink() {
                return Err("图片不能是符号链接".into());
            }
            let mut image = File::open(path)?;
            let name = format!("{folder}/{}.{ext}", number(i, chapter.files.len()));
            writer
                .start_file(name, options.large_file(meta.len() >= u32::MAX as u64))
                .map_err(|e| zip_error(e, "无法写入压缩包"))?;
            if io::copy(&mut image, &mut writer)? != meta.len() {
                return Err("章节图片已变化，请刷新后重试".into());
            }
            tick()?;
        }
    }
    writer
        .finish()
        .map_err(|e| zip_error(e, "无法写入压缩包"))?
        .flush()?;
    Ok(Value::Null)
}

#[test]
fn distinguishes_storage_errors_from_invalid_archives() {
    let denied = ZipError::Io(io::ErrorKind::PermissionDenied.into());
    let error = zip_error(denied, "坏包");
    assert_eq!(
        error.downcast_ref::<io::Error>().unwrap().kind(),
        io::ErrorKind::PermissionDenied
    );
    for kind in [io::ErrorKind::InvalidData, io::ErrorKind::UnexpectedEof] {
        let error = zip_error(ZipError::Io(kind.into()), "坏包");
        assert!(!error.is::<io::Error>());
        assert_eq!(error.to_string(), "坏包");
    }
}
